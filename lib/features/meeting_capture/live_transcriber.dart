import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../../core/audio.dart';
import '../../dictation/saved_audio_transcriber.dart';

/// One line of the live transcript shown while a meeting is recording.
@immutable
class LiveLine {
  const LiveLine({
    required this.start,
    required this.speaker,
    required this.text,
  });

  final Duration start;
  final String speaker;
  final String text;
}

/// What live transcription finished for one saved audio stream: the first
/// [chunks] saved chunks ([frames] frames) are already transcribed, as
/// [segments] timed from the start of the stream. Only the audio after that
/// is left for the final pass.
@immutable
class LiveCommit {
  const LiveCommit({
    required this.chunks,
    required this.frames,
    required this.segments,
  });

  final int chunks;
  final int frames;
  final List<SavedAudioSegment> segments;
}

/// Turns the audio of one stream into live text while it is being recorded.
///
/// Audio is buffered in memory as it is saved and sent to the local speech
/// worker in windows, one window at a time. This is only a live preview: the
/// authoritative transcript is still made from the saved audio after the
/// recording, so a failure here never affects what is saved.
class LiveTranscriber {
  LiveTranscriber({
    required this.format,
    required this.speaker,
    required this.onLines,
    this.windowSeconds = 30,
    this.modelId = 'parakeet-ultra',
  });

  static const _channel = MethodChannel('voiceweave/dictation');

  /// The speech worker handles one session at a time, so all streams share it.
  static Future<void> _gate = Future.value();

  final AudioFormat format;
  final String speaker;
  final void Function(List<LiveLine>) onLines;
  final int windowSeconds;
  final String modelId;

  final _buffer = <Uint8List>[];
  int _bufferedFrames = 0;
  int _windowStartFrame = 0;
  int _nextSequence = 0;
  int _committedChunks = 0;
  int _committedFrames = 0;
  bool _contiguous = true;
  final _committedSegments = <SavedAudioSegment>[];

  /// Work finished so far, safe to use in place of transcribing that audio again.
  LiveCommit get commit => LiveCommit(
    chunks: _committedChunks,
    frames: _committedFrames,
    segments: List.unmodifiable(_committedSegments),
  );
  bool _busy = false;
  bool _stopped = false;
  int _failures = 0;

  int get _bytesPerFrame => format.channels * format.encoding.bytesPerSample;

  /// Adds saved audio. Cheap: transcription starts only when a window is full.
  void feed(Uint8List bytes, int sequence, int startFrame) {
    if (_stopped || _failures >= 3) return;
    // Chunks must arrive in order with no gap, or the commit cannot be trusted.
    if (sequence != _nextSequence ||
        startFrame != _windowStartFrame + _bufferedFrames) {
      _contiguous = false;
      _stopped = true;
      return;
    }
    _nextSequence = sequence + 1;
    _buffer.add(bytes);
    _bufferedFrames += bytes.length ~/ _bytesPerFrame;
    if (!_busy && _bufferedFrames >= windowSeconds * format.sampleRateHz) {
      unawaited(_flush());
    }
  }

  /// Stops live work. Returns once the speech worker is free again, so the
  /// final transcription can start.
  Future<void> stop() async {
    _stopped = true;
    _buffer.clear();
    if (_busy) {
      try {
        await _channel.invokeMethod<void>('cancelTranscription');
      } catch (_) {
        // The window call below fails or finishes on its own.
      }
    }
    await _gate;
  }

  Future<void> _flush() async {
    _busy = true;
    final chunks = List<Uint8List>.of(_buffer);
    final frames = _bufferedFrames;
    final windowStart = _windowStartFrame;
    _buffer.clear();
    _bufferedFrames = 0;
    _windowStartFrame += frames;
    final run = _gate.then((_) => _transcribe(chunks, windowStart));
    _gate = run.catchError((_) => <SavedAudioSegment>[]);
    try {
      final segments = await run;
      _failures = 0;
      if (_contiguous && !_stopped) {
        _committedSegments.addAll(segments);
        _committedChunks += chunks.length;
        _committedFrames += frames;
      }
    } catch (_) {
      _failures++;
      _contiguous = false; // Later windows would leave a hole; stop committing.
    } finally {
      _busy = false;
    }
  }

  Future<List<SavedAudioSegment>> _transcribe(
    List<Uint8List> chunks,
    int windowStartFrame,
  ) async {
    if (_stopped) return const [];
    if (await _channel.invokeMethod<bool>('privateProcessingAvailable') !=
            true ||
        await _channel.invokeMethod<bool>('memoryPressureNormal') != true) {
      throw StateError('speech unavailable');
    }
    await _channel.invokeMethod<void>('beginTranscription', {
      'model': modelId,
      'encoding': format.encoding.name,
      'sampleRateHz': format.sampleRateHz,
      'channels': format.channels,
      'interleaved': format.interleaved,
    });
    try {
      var frame = 0;
      for (var i = 0; i < chunks.length; i++) {
        final frames = chunks[i].length ~/ _bytesPerFrame;
        await _channel.invokeMethod<void>('appendTranscription', {
          'sequence': i,
          'startFrame': frame,
          'frames': frames,
          'bytes': chunks[i],
        });
        frame += frames;
      }
      final result = await _channel.invokeMapMethod<Object?, Object?>(
        'finishTranscription',
      );
      if (_stopped) return const [];
      final offset = Duration(
        microseconds: windowStartFrame * 1000000 ~/ format.sampleRateHz,
      );
      final segments = parseTranscriptionSegments(result?['segments']);
      final text = result?['text'];
      final windowSeconds = Duration(
        microseconds:
            chunks.fold<int>(0, (n, c) => n + c.length ~/ _bytesPerFrame) *
            1000000 ~/
            format.sampleRateHz,
      );
      final timed = <SavedAudioSegment>[
        if (segments.isNotEmpty)
          for (final s in segments)
            SavedAudioSegment(
              start: offset + s.start,
              end: offset + s.end,
              text: s.text,
            )
        else if (text is String && text.trim().isNotEmpty)
          SavedAudioSegment(
            start: offset,
            end: offset + windowSeconds,
            text: text.trim(),
          ),
      ];
      onLines([
        for (final s in timed)
          LiveLine(start: s.start, speaker: speaker, text: s.text),
      ]);
      return timed;
    } catch (_) {
      try {
        await _channel.invokeMethod<void>('cancelTranscription');
      } catch (_) {
        // Nothing more to do; the next window reports its own failure.
      }
      rethrow;
    }
  }
}
