import 'dart:typed_data';

import 'package:flutter/services.dart';

import '../core/audio.dart';
import '../storage/encrypted_meeting_store.dart';

class SavedAudioSegment {
  const SavedAudioSegment({
    required this.start,
    required this.end,
    required this.text,
  });

  final Duration start;
  final Duration end;
  final String text;
}

class SavedAudioTranscription {
  const SavedAudioTranscription({
    required this.assetId,
    required this.modelId,
    required this.text,
    required this.duration,
    required this.isPartial,
    this.segments = const [],
    this.timingsEstimated = true,
  });

  final String assetId;
  final String modelId;
  final String text;
  final Duration duration;
  final bool isPartial;

  /// Time-ordered, non-overlapping where the native worker can determine
  /// that; empty when the worker returned no usable per-segment timing.
  final List<SavedAudioSegment> segments;

  /// True unless the native worker reported real decoder-derived timing for
  /// every segment. Dictation ignores this field; it exists for callers
  /// (e.g. meeting transcription) that must not present estimated times as
  /// precise.
  final bool timingsEstimated;
}

/// Streams one finalized asset to the isolated local speech worker.
class SavedAudioTranscriber {
  SavedAudioTranscriber(this._store);

  static const _channel = MethodChannel('voiceweave/dictation');
  final EncryptedMeetingStore _store;
  bool _busy = false;
  bool _nativeRequested = false;
  bool _cancelRequested = false;
  bool _stopUnconfirmed = false;

  bool get stopUnconfirmed => _stopUnconfirmed;

  /// Progress reports submitted frames, not transcription completion.
  Future<SavedAudioTranscription> transcribe({
    required String assetId,
    required String modelId,
    int startSequence = 0,
    int startFrame = 0,
    void Function(int submittedFrames, int totalFrames)? onProgress,
  }) async {
    if (_busy) {
      throw const StorageFailure('Another transcription is already running.');
    }
    _busy = true;
    _nativeRequested = false;
    _cancelRequested = false;
    try {
      final available = await _channel.invokeMethod<bool>(
        'privateProcessingAvailable',
      );
      if (available != true) {
        throw const StorageFailure(
          'Recording is off. You haven\'t agreed to the recording terms yet. Agree in Settings > Privacy & data to use transcription.',
        );
      }
      _checkCancelled();
      final modelAvailable = await _channel.invokeMethod<bool>(
        'modelProcessingAvailable',
        modelId,
      );
      if (modelAvailable != true) {
        throw const StorageFailure(
          'The selected model is not available. Check that its files are installed.',
        );
      }
      _checkCancelled();
      final asset = await _store.inspectAudioAsset(assetId);
      _checkCancelled();
      if (asset.registrationState != AudioRegistrationState.ready ||
          asset.state == AudioAssetState.recording ||
          asset.frameCount == 0) {
        throw const StorageFailure(
          'Finish the audio asset before transcribing it.',
        );
      }
      _nativeRequested = true;
      await _channel.invokeMethod<void>('beginTranscription', {
        'model': modelId,
        'encoding': asset.format.encoding.name,
        'sampleRateHz': asset.format.sampleRateHz,
        'channels': asset.format.channels,
        'interleaved': asset.format.interleaved,
      });
      _stopUnconfirmed = false;
      _checkCancelled();
      // A non-zero start skips chunks that were already transcribed live.
      var afterSequence = startSequence - 1;
      var nextSequence = startSequence;
      var nextFrame = startFrame;
      while (true) {
        // Many chunks per read: opening the encrypted audio file once per
        // 256 KB made long recordings take almost as long as they ran.
        final page = await _store.readAudioChunks(
          assetId,
          limit: 32,
          afterSequence: afterSequence,
        );
        _checkCancelled();
        _checkAsset(page.asset, asset);
        if (page.chunks.isEmpty) {
          throw const StorageFailure(
            'Saved audio is incomplete. Keep the asset for recovery.',
          );
        }
        for (final chunk in page.chunks) {
          if (chunk.sequence != nextSequence || chunk.startFrame != nextFrame) {
            throw const StorageFailure(
              'Saved audio is out of order. Keep the asset for recovery.',
            );
          }
          await _channel.invokeMethod<void>('appendTranscription', {
            // The worker numbers a stream from zero, even when it starts partway.
            'sequence': chunk.sequence - startSequence,
            'startFrame': chunk.startFrame - startFrame,
            'frames': chunk.frames,
            'bytes': chunk.bytes,
          });
          _checkCancelled();
          nextSequence++;
          nextFrame += chunk.frames;
          onProgress?.call(nextFrame, asset.frameCount);
        }
        final cursor = page.nextAfterSequence;
        if (cursor == null) break;
        if (cursor != page.chunks.last.sequence) {
          throw const StorageFailure(
            'The audio cursor is invalid. Keep the asset for recovery.',
          );
        }
        afterSequence = cursor;
      }
      if (nextSequence != asset.nextSequence || nextFrame != asset.frameCount) {
        throw const StorageFailure(
          'Saved audio is incomplete. Keep the asset for recovery.',
        );
      }
      final result = await _channel.invokeMapMethod<Object?, Object?>(
        'finishTranscription',
      );
      _nativeRequested = false;
      _stopUnconfirmed = false;
      _checkCancelled();
      final startOffset = Duration(
        microseconds: startFrame * 1000000 ~/ asset.format.sampleRateHz,
      );
      final text = result?['text'];
      final seconds = result?['duration'];
      final expectedSeconds =
          (asset.frameCount - startFrame) / asset.format.sampleRateHz;
      if (text is! String ||
          seconds is! num ||
          !seconds.isFinite ||
          seconds < 0 ||
          (seconds - expectedSeconds).abs() > 1 / asset.format.sampleRateHz) {
        throw const StorageFailure(
          'The transcription result is incomplete. Keep the saved audio and retry.',
        );
      }
      return SavedAudioTranscription(
        assetId: assetId,
        modelId: modelId,
        text: text,
        duration: Duration(microseconds: (seconds * 1000000).round()),
        isPartial: asset.state == AudioAssetState.interrupted,
        segments: [
          for (final s in _parseSegments(result?['segments']))
            SavedAudioSegment(
              start: s.start + startOffset,
              end: s.end + startOffset,
              text: s.text,
            ),
        ],
        timingsEstimated: result?['timingsEstimated'] != false,
      );
    } catch (error, stack) {
      if (_nativeRequested) {
        try {
          await _channel.invokeMethod<void>('cancelTranscription');
          _stopUnconfirmed = false;
        } catch (_) {
          _stopUnconfirmed = true;
          throw const StorageFailure(
            'Transcription may still be stopping. Keep the saved audio and wait before retrying.',
          );
        }
      }
      Error.throwWithStackTrace(error, stack);
    } finally {
      _nativeRequested = false;
      _busy = false;
    }
  }

  /// Runs one second of silence through [modelId] so the model is compiled and
  /// cached before the first real dictation. Best effort: any failure, or a
  /// real job already running, is ignored.
  Future<void> warmUp(String modelId) async {
    if (_busy) return;
    _busy = true;
    var started = false;
    try {
      final ok = await _channel.invokeMethod<bool>(
        'modelProcessingAvailable',
        modelId,
      );
      if (ok != true) return;
      started = true;
      await _channel.invokeMethod<void>('beginTranscription', {
        'model': modelId,
        'encoding': AudioEncoding.float32LittleEndian.name,
        'sampleRateHz': 16000,
        'channels': 1,
        'interleaved': true,
      });
      await _channel.invokeMethod<void>('appendTranscription', {
        'sequence': 0,
        'startFrame': 0,
        'frames': 16000,
        'bytes': Uint8List(16000 * 4),
      });
      await _channel.invokeMapMethod<Object?, Object?>('finishTranscription');
      started = false;
    } catch (_) {
      if (started) {
        try {
          await _channel.invokeMethod<void>('cancelTranscription');
        } catch (_) {}
      }
    } finally {
      _busy = false;
    }
  }

  /// Cancels inference without deleting the saved audio.
  Future<void> cancel() async {
    if (!_busy) {
      if (_stopUnconfirmed) {
        throw const StorageFailure(
          'Transcription may still be stopping. Wait before retrying.',
        );
      }
      return;
    }
    _cancelRequested = true;
    if (_nativeRequested) {
      try {
        await _channel.invokeMethod<void>('cancelTranscription');
        _stopUnconfirmed = false;
      } catch (_) {
        _stopUnconfirmed = true;
        throw const StorageFailure(
          'Transcription may still be stopping. Keep the saved audio and wait before retrying.',
        );
      }
    }
  }

  void _checkCancelled() {
    if (_cancelRequested) {
      throw const StorageFailure(
        'Transcription was cancelled. The audio remains saved.',
      );
    }
  }
}

/// Parses the native worker's `segments` list defensively: any entry that
/// does not decode to a valid, non-negative, ordered range is dropped rather
/// than surfaced as a fabricated time.
List<SavedAudioSegment> _parseSegments(Object? raw) {
  if (raw is! List) return const [];
  final segments = <SavedAudioSegment>[];
  for (final entry in raw) {
    if (entry is! Map) continue;
    final text = entry['text'];
    final startMs = entry['startMs'];
    final endMs = entry['endMs'];
    if (text is! String ||
        startMs is! num ||
        endMs is! num ||
        !startMs.isFinite ||
        !endMs.isFinite ||
        startMs < 0 ||
        endMs < startMs) {
      continue;
    }
    segments.add(
      SavedAudioSegment(
        start: Duration(milliseconds: startMs.round()),
        end: Duration(milliseconds: endMs.round()),
        text: text,
      ),
    );
  }
  return segments;
}

void _checkAsset(AudioAsset current, AudioAsset original) {
  if (current.id != original.id ||
      current.registrationState != AudioRegistrationState.ready ||
      current.state != original.state ||
      current.nextSequence != original.nextSequence ||
      current.frameCount != original.frameCount ||
      current.format.encoding != original.format.encoding ||
      current.format.sampleRateHz != original.format.sampleRateHz ||
      current.format.channels != original.format.channels ||
      current.format.interleaved != original.format.interleaved) {
    throw const StorageFailure(
      'The audio asset changed during transcription. Keep it and retry.',
    );
  }
}

/// Public form of the segment parser for live transcription windows.
List<SavedAudioSegment> parseTranscriptionSegments(Object? raw) =>
    _parseSegments(raw);
