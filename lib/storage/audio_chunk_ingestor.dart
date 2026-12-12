import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show ValueNotifier;
import 'package:flutter/services.dart';

import '../core/audio.dart';
import 'encrypted_meeting_store.dart';

/// One active channel for an explicitly selected encrypted audio asset.
///
/// The caller must not start private capture until the privacy gates pass.
/// An instance is single-use; create another after [close] completes.
/// A retry is refused while the previous write is still in flight.
class AudioChunkIngestor {
  AudioChunkIngestor(
    this._store,
    this.assetId, {
    this.encoding,
    this.level,
    this.onChunk,
  }) : _channel = MethodChannel('voiceweave/audio/$assetId') {
    if (!RegExp(r'^[0-9a-f]{32}$').hasMatch(assetId)) {
      throw const StorageFailure('The audio asset ID is invalid.');
    }
  }

  static final _activeAssets = <String>{};

  final EncryptedMeetingStore _store;
  final String assetId;
  final MethodChannel _channel;

  /// When both are set, the peak of each chunk (0 to 1) is published to
  /// [level] so the UI can show a live meter.
  final AudioEncoding? encoding;
  final ValueNotifier<double>? level;

  /// Receives each valid chunk's bytes as it arrives, before it is saved.
  final void Function(Uint8List bytes, int sequence, int startFrame)? onChunk;

  /// The loudest sample seen in any chunk so far (0 to 1), for telling a
  /// silent track from a quiet one. Sampled, not exhaustive.
  double peakSeen = 0;
  bool _active = false;
  int _inFlight = 0;
  Completer<void>? _closing;

  void start() {
    if (_active || _closing != null || !_activeAssets.add(assetId)) {
      throw const StorageFailure('Audio ingestion is already active.');
    }
    try {
      _channel.setMethodCallHandler(_handle);
      _active = true;
    } catch (_) {
      _activeAssets.remove(assetId);
      rethrow;
    }
  }

  void _publishLevel(Uint8List bytes) {
    final target = level;
    final format = encoding;
    if (target == null || format == null) return;
    final view = ByteData.sublistView(bytes);
    final step = format.bytesPerSample * 8;
    var peak = 0.0;
    for (var i = 0; i + format.bytesPerSample <= bytes.length; i += step) {
      final sample = format == AudioEncoding.float32LittleEndian
          ? view.getFloat32(i, Endian.little).abs()
          : view.getInt16(i, Endian.little).abs() / 32768;
      if (sample > peak) peak = sample;
    }
    target.value = peak.isNaN ? 0 : peak.clamp(0.0, 1.0);
    if (target.value > peakSeen) peakSeen = target.value;
  }

  /// Stops new requests and waits for already-started writes to finish.
  Future<void> close() {
    final closing = _closing;
    if (closing != null) return closing.future;
    if (!_active) return Future.value();
    _channel.setMethodCallHandler(null);
    _active = false;
    final completer = Completer<void>();
    _closing = completer;
    _finishCloseIfDrained();
    return completer.future;
  }

  Future<Object?> _handle(MethodCall call) async {
    if (call.method != 'appendChunk' && call.method != 'reconcileChunk') {
      throw MissingPluginException();
    }
    if (!_active) {
      throw PlatformException(
        code: 'audio_ingestion_closed',
        message: 'Audio ingestion is closed.',
      );
    }
    if (_inFlight != 0) {
      throw PlatformException(
        code: 'audio_write_in_progress',
        message:
            'An audio write is still being confirmed. Wait before retrying.',
      );
    }
    final arguments = call.arguments;
    if (arguments is! Map ||
        arguments['assetId'] != assetId ||
        arguments['sequence'] is! int ||
        arguments['startFrame'] is! int ||
        arguments['frames'] is! int ||
        arguments['bytes'] is! Uint8List) {
      throw PlatformException(
        code: 'invalid_audio_chunk',
        message: 'The audio chunk is invalid.',
      );
    }
    final sequence = arguments['sequence'] as int;
    final startFrame = arguments['startFrame'] as int;
    final frames = arguments['frames'] as int;
    final bytes = arguments['bytes'] as Uint8List;
    if (sequence < 0 ||
        sequence >= 0x7fffffffffffffff ||
        startFrame < 0 ||
        frames <= 0 ||
        startFrame > 0x7fffffffffffffff - frames ||
        bytes.isEmpty ||
        bytes.length > maxPcmChunkBytes) {
      throw PlatformException(
        code: 'invalid_audio_chunk',
        message: 'The audio chunk is invalid or too large.',
      );
    }
    _publishLevel(bytes);
    onChunk?.call(bytes, sequence, startFrame);
    _inFlight++;
    try {
      final chunks = [
        AudioChunk(
          sequence: sequence,
          startFrame: startFrame,
          frames: frames,
          bytes: bytes,
        ),
      ];
      final asset = call.method == 'reconcileChunk'
          ? await _store.reconcileAudioChunks(
              id: assetId,
              expectedNextSequence: sequence,
              chunks: chunks,
            )
          : await _store.appendAudioChunks(
              id: assetId,
              expectedNextSequence: sequence,
              chunks: chunks,
            );
      if (asset.nextSequence != sequence + 1 ||
          asset.frameCount != startFrame + frames) {
        throw const StorageFailure(
          'Audio storage returned an unexpected state.',
        );
      }
      return {
        'nextSequence': asset.nextSequence,
        'frameCount': asset.frameCount,
      };
    } catch (_) {
      throw PlatformException(
        code: 'audio_write_unconfirmed',
        message: 'Audio storage did not confirm the chunk. Inspect the asset before retrying.',
      );
    } finally {
      _inFlight--;
      _finishCloseIfDrained();
    }
  }

  void _finishCloseIfDrained() {
    final closing = _closing;
    if (closing == null || _inFlight != 0 || closing.isCompleted) return;
    _activeAssets.remove(assetId);
    closing.complete();
  }
}
