import 'dart:async';

import 'package:flutter/services.dart';

import '../core/audio.dart';
import '../storage/audio_chunk_ingestor.dart';
import '../storage/encrypted_meeting_store.dart';

class DictationOutcome {
  const DictationOutcome({
    required this.assetId,
    required this.modelId,
    required this.complete,
    required this.nextSequence,
    required this.frameCount,
    required this.unresolvedChunks,
    required this.rejectedFrames,
    required this.finalized,
    this.reason,
  });

  final String assetId;
  final String modelId;
  final bool complete;
  final int nextSequence;
  final int frameCount;
  final int unresolvedChunks;
  final int? rejectedFrames;
  final bool finalized;
  final String? reason;
}

class DictationTargetSelection {
  const DictationTargetSelection({required this.token, this.application});

  final String token;
  final String? application;
}

/// Coordinates one native dictation with its encrypted, standalone audio asset.
///
/// The owner must retain this controller until the session is finalized.
class DictationController {
  DictationController(this._store, {this.onCaptureEnded, this.onShortcut}) {
    if (_controllerActive) {
      throw const StorageFailure('A dictation controller is already active.');
    }
    _controllerActive = true;
    try {
      _channel.setMethodCallHandler(_onNativeCall);
    } catch (_) {
      _controllerActive = false;
      rethrow;
    }
  }

  static const _channel = MethodChannel('voiceweave/dictation');
  static const _storageCloseTimeout = Duration(seconds: 30);
  static const _controlTimeout = Duration(seconds: 35);
  static bool _controllerActive = false;

  final EncryptedMeetingStore _store;
  final void Function(DictationOutcome)? onCaptureEnded;
  final void Function()? onShortcut;
  AudioChunkIngestor? _ingestor;
  String? _assetId;
  String? _modelId;
  DictationOutcome? _finishedCapture;
  bool _nativeAttempted = false;
  bool _busy = false;
  bool _startingNative = false;
  bool _stopping = false;
  bool _stopRequestedDuringStart = false;
  bool _cancelPreparation = false;
  bool _shortcutMayBeRegistered = false;
  String? _targetToken;
  Completer<void>? _preparationDone;
  bool _disposed = false;

  String? get activeAssetId => _assetId;

  /// Prompts only when the caller explicitly requests microphone access.
  Future<String> requestPermission() => _run(() async {
    final status = await _channel.invokeMethod<String>('requestPermission');
    if (status == null) {
      throw const StorageFailure('Microphone permission could not be checked.');
    }
    return status;
  });

  /// Creates the asset and receiver before asking native capture to start.
  Future<String> start({required String modelId, String? targetToken}) async {
    if (_disposed) throw const StorageFailure('Dictation is closed.');
    if (onCaptureEnded == null) {
      throw const StorageFailure('Recording status handling is unavailable.');
    }
    if (_busy || _stopping || _preparationDone != null) {
      throw const StorageFailure('Dictation is already changing.');
    }
    final preparation = Completer<void>();
    _preparationDone = preparation;
    _cancelPreparation = false;
    try {
      return await _run(() async {
        if (_assetId != null) {
          throw const StorageFailure(
            'Finish the existing dictation before starting another.',
          );
        }
        final available = await _channel
            .invokeMethod<bool>('privateProcessingAvailable')
            .timeout(
              _controlTimeout,
              onTimeout: () => throw const StorageFailure(
                'Dictation readiness could not be checked. Try again.',
              ),
            );
        if (available != true) {
          throw const StorageFailure(
            'Recording is off. You haven\'t agreed to the recording terms yet. Agree in Settings > Privacy & data to use dictation and meeting recording.',
          );
        }
        if (_cancelPreparation) {
          throw const StorageFailure(
            'Dictation was cancelled before recording.',
          );
        }
        final modelAvailable = await _channel
            .invokeMethod<bool>('modelProcessingAvailable', modelId)
            .timeout(
              _controlTimeout,
              onTimeout: () => throw const StorageFailure(
                'Model readiness could not be checked. Try again.',
              ),
            );
        if (modelAvailable != true) {
          throw const StorageFailure(
            'The selected model is not yet verified for private audio. Choose another model or wait.',
          );
        }
        if (_cancelPreparation) {
          throw const StorageFailure(
            'Dictation was cancelled before recording.',
          );
        }
        final rawFormat = await _channel
            .invokeMapMethod<Object?, Object?>('inputFormat')
            .timeout(
              _controlTimeout,
              onTimeout: () => throw const StorageFailure(
                'The microphone did not respond. Try again.',
              ),
            );
        final format = _parseFormat(rawFormat);
        if (_cancelPreparation) {
          throw const StorageFailure(
            'Dictation was cancelled before recording.',
          );
        }
        final asset = await _store.createAudioAsset(
          meetingId: null,
          sourceKind: AudioSourceKind.microphone,
          format: format,
          registeredAt: DateTime.now(),
        );
        _assetId = asset.id;
        _modelId = modelId;
        if (_cancelPreparation) {
          throw const StorageFailure(
            'Dictation was cancelled before recording.',
          );
        }
        final ingestor = AudioChunkIngestor(_store, asset.id);
        _ingestor = ingestor;
        ingestor.start();
        _nativeAttempted = true;
        _startingNative = true;
        _stopRequestedDuringStart = false;
        try {
          await _channel
              .invokeMethod<void>('start', {
                'assetId': asset.id,
                'encoding': format.encoding.name,
                'sampleRateHz': format.sampleRateHz,
                'channels': format.channels,
                'interleaved': format.interleaved,
                'targetToken': ?targetToken,
              })
              .timeout(
                _controlTimeout,
                onTimeout: () => throw const StorageFailure(
                  'Dictation start did not respond. Stop the session and keep its audio.',
                ),
              );
          if (_stopRequestedDuringStart) {
            throw const StorageFailure(
              'A stop was requested while dictation was starting.',
            );
          }
        } on PlatformException catch (error) {
          if (_stopRequestedDuringStart) {
            throw const StorageFailure(
              'A stop was requested while dictation was starting. Check its result.',
            );
          }
          throw StorageFailure(
            '${error.message ?? 'Dictation start was not confirmed.'} Stop the session to preserve and inspect its audio.',
          );
        } on StorageFailure {
          rethrow;
        } catch (_) {
          throw const StorageFailure(
            'Dictation start was not confirmed. Stop the session to preserve and inspect its audio.',
          );
        } finally {
          _startingNative = false;
        }
        return asset.id;
      });
    } finally {
      _preparationDone = null;
      preparation.complete();
    }
  }

  Future<DictationOutcome> stop() => _requestFinish('stop');

  /// Cancellation keeps recorded audio and finalizes it as interrupted.
  Future<DictationOutcome> cancel() => _requestFinish('cancel');

  /// Prompts only when the caller explicitly requests text-insertion access.
  Future<bool> requestInsertionPermission() => _run(() async {
    final granted = await _channel.invokeMethod<bool>(
      'requestInsertionPermission',
    );
    if (granted == null) {
      throw const StorageFailure('Text-insertion permission is unavailable.');
    }
    return granted;
  });

  /// Registers a user-chosen macOS virtual key and modifier bitmask.
  Future<void> registerMacShortcut({
    required int keyCode,
    required int modifiers,
  }) => _run(
    () => _registerShortcut('registerShortcut', {
      'keyCode': keyCode,
      'modifiers': modifiers,
    }),
  );

  Future<void> registerDefaultMacShortcut() =>
      _run(() => _registerShortcut('registerDefaultShortcut'));

  Future<void> _registerShortcut(String method, [Object? arguments]) async {
    if (onShortcut == null) {
      throw const StorageFailure(
        'The dictation shortcut action is unavailable.',
      );
    }
    _shortcutMayBeRegistered = true;
    await _channel
        .invokeMethod<void>(method, arguments)
        .timeout(
          _controlTimeout,
          onTimeout: () => throw const StorageFailure(
            'Shortcut registration was not confirmed. Unregister it before retrying.',
          ),
        );
  }

  Future<void> unregisterMacShortcut() => _run(_unregisterShortcutIfNeeded);

  /// Captures the current focused target without changing focus.
  Future<DictationTargetSelection> captureTarget() => _run(() async {
    final raw = await _channel.invokeMapMethod<Object?, Object?>(
      'captureTarget',
    );
    if (raw == null ||
        raw['token'] is! String ||
        (raw['application'] != null && raw['application'] is! String)) {
      throw const StorageFailure('The dictation target is unavailable.');
    }
    final token = raw['token'] as String;
    if (token.isEmpty) {
      throw const StorageFailure('The dictation target is unavailable.');
    }
    _targetToken = token;
    return DictationTargetSelection(
      token: token,
      application: raw['application'] as String?,
    );
  });

  Future<void> discardTarget(String token) => _run(() async {
    await _channel.invokeMethod<void>('discardTarget', token);
    if (_targetToken == token) _targetToken = null;
  });

  /// A false result means insertion may have happened but could not be verified.
  /// Retain the text for manual copy and do not retry automatically.
  Future<bool> insertTranscription({
    required String assetId,
    required String targetToken,
    required String text,
  }) => _run(() async {
    if (_assetId != null) {
      throw const StorageFailure(
        'Finish the active dictation before inserting text.',
      );
    }
    final result = await _channel.invokeMapMethod<Object?, Object?>(
      'insertTranscription',
      {'assetId': assetId, 'targetToken': targetToken, 'text': text},
    );
    if (result?['confirmed'] is! bool) {
      throw const StorageFailure(
        'Text insertion was not confirmed. Check the target before retrying.',
      );
    }
    if (_targetToken == targetToken) _targetToken = null;
    return result!['confirmed'] as bool;
  });

  /// Recovers native-held chunks, then finalizes the asset once confirmed.
  Future<DictationOutcome> reconcile() => _run(() async {
    final id = _requireAsset();
    final modelId = _requireModel();
    if (!_nativeAttempted) {
      throw const StorageFailure('No native audio recovery is pending.');
    }
    final raw = await _channel.invokeMapMethod<Object?, Object?>('reconcile');
    final outcome = _parseOutcome(raw, id, modelId);
    if (outcome.unresolvedChunks != 0) return outcome;
    return _finish('stop');
  });

  /// Refuses to detach while audio or a storage outcome is still unresolved.
  Future<void> dispose() async {
    if (_disposed) return;
    if (_busy || _stopping || _preparationDone != null || _assetId != null) {
      throw const StorageFailure(
        'Finish dictation before closing its controller.',
      );
    }
    _busy = true;
    try {
      await _unregisterShortcutIfNeeded();
      final target = _targetToken;
      if (target != null) {
        await _channel.invokeMethod<void>('discardTarget', target);
        _targetToken = null;
      }
      _channel.setMethodCallHandler(null);
      _controllerActive = false;
      _disposed = true;
    } finally {
      _busy = false;
    }
  }

  Future<void> _unregisterShortcutIfNeeded() async {
    if (!_shortcutMayBeRegistered) return;
    await _channel
        .invokeMethod<void>('unregisterShortcut')
        .timeout(
          _controlTimeout,
          onTimeout: () => throw const StorageFailure(
            'Shortcut removal was not confirmed. Retry before closing dictation.',
          ),
        );
    _shortcutMayBeRegistered = false;
  }

  Future<DictationOutcome> _requestFinish(String method) {
    if (_startingNative) return _finishDuringStart(method);
    final preparation = _preparationDone;
    if (preparation != null) {
      // Do not start recording after a stop arrived during async preparation.
      _cancelPreparation = true;
      return _finishAfterPreparation(preparation, method);
    }
    return _run(() => _finish(method));
  }

  Future<DictationOutcome> _finishAfterPreparation(
    Completer<void> preparation,
    String method,
  ) async {
    await preparation.future;
    if (_assetId == null) {
      throw const StorageFailure('Dictation was cancelled before recording.');
    }
    return _run(() => _finish(method));
  }

  Future<DictationOutcome> _finishDuringStart(String method) async {
    if (_stopping) {
      throw const StorageFailure('Dictation is already stopping.');
    }
    // Both calls share a FIFO MethodChannel, so stop cannot precede native start.
    _stopRequestedDuringStart = true;
    _stopping = true;
    try {
      return await _finish(method);
    } finally {
      _stopping = false;
    }
  }

  Future<DictationOutcome> _finish(String method) async {
    final id = _requireAsset();
    final modelId = _requireModel();
    var outcome = _finishedCapture;
    if (outcome == null && _nativeAttempted) {
      try {
        final raw = await _channel
            .invokeMapMethod<Object?, Object?>(method)
            .timeout(
              _controlTimeout,
              onTimeout: () => throw const StorageFailure(
                'Stopping dictation was not confirmed. Keep the session open and retry.',
              ),
            );
        outcome = _parseOutcome(raw, id, modelId);
      } on PlatformException catch (error) {
        if (error.code != 'dictation_not_recording') rethrow;
      }
      if (outcome != null && outcome.unresolvedChunks > 0) return outcome;
      if (outcome != null) {
        _finishedCapture = outcome;
        _nativeAttempted = false;
      }
    }

    final ingestor = _ingestor;
    if (ingestor != null) {
      await ingestor.close().timeout(
        _storageCloseTimeout,
        onTimeout: () => throw const StorageFailure(
          'Audio storage is still finishing. Keep the session open and retry.',
        ),
      );
    }
    final current = await _store.inspectAudioAsset(id);
    if (current.registrationState != AudioRegistrationState.ready) {
      throw const StorageFailure(
        'Audio initialization is incomplete. Keep the asset for recovery.',
      );
    }
    outcome ??= DictationOutcome(
      assetId: id,
      modelId: modelId,
      complete: false,
      nextSequence: current.nextSequence,
      frameCount: current.frameCount,
      unresolvedChunks: 0,
      rejectedFrames: _nativeAttempted ? null : 0,
      finalized: false,
      reason: _nativeAttempted
          ? 'The native capture result was unavailable; inspect the saved audio.'
          : 'Dictation did not start.',
    );
    _finishedCapture = outcome;
    _nativeAttempted = false;
    if (current.nextSequence != outcome.nextSequence ||
        current.frameCount != outcome.frameCount) {
      throw const StorageFailure(
        'Saved audio does not match the capture result. Keep the asset for recovery.',
      );
    }
    final desiredState = outcome.complete
        ? AudioAssetState.complete
        : AudioAssetState.interrupted;
    final sealed = current.state == AudioAssetState.recording
        ? await _store.sealAudioAsset(
            id: id,
            expectedNextSequence: outcome.nextSequence,
            state: desiredState,
            interruptionReason: outcome.complete
                ? null
                : outcome.reason ?? 'Dictation ended before completion.',
          )
        : current;
    if (sealed.state != desiredState) {
      throw const StorageFailure(
        'The audio asset was finalized differently. Keep it for recovery.',
      );
    }
    await _channel
        .invokeMethod<void>('storageFinalized', id)
        .timeout(
          _controlTimeout,
          onTimeout: () => throw const StorageFailure(
            'Audio was saved, but closing the session was not confirmed. Retry stop.',
          ),
        );
    final finalized = DictationOutcome(
      assetId: id,
      modelId: modelId,
      complete: outcome.complete,
      nextSequence: sealed.nextSequence,
      frameCount: sealed.frameCount,
      unresolvedChunks: 0,
      rejectedFrames: outcome.rejectedFrames,
      finalized: true,
      reason: outcome.reason,
    );
    _assetId = null;
    _modelId = null;
    _ingestor = null;
    _finishedCapture = null;
    return finalized;
  }

  Future<Object?> _onNativeCall(MethodCall call) async {
    if (call.method == 'shortcutPressed') {
      onShortcut?.call();
      return null;
    }
    if (call.method != 'captureEnded') throw MissingPluginException();
    final id = _assetId;
    final modelId = _modelId;
    if (id == null || modelId == null) return null;
    onCaptureEnded?.call(_parseOutcome(call.arguments, id, modelId));
    return null;
  }

  String _requireAsset() {
    final id = _assetId;
    if (id == null) {
      throw const StorageFailure('No dictation session is available.');
    }
    return id;
  }

  String _requireModel() {
    final modelId = _modelId;
    if (modelId == null) {
      throw const StorageFailure('The dictation model is unavailable.');
    }
    return modelId;
  }

  Future<T> _run<T>(Future<T> Function() action) async {
    if (_disposed) throw const StorageFailure('Dictation is closed.');
    if (_busy || _stopping) {
      throw const StorageFailure('Dictation is already changing.');
    }
    _busy = true;
    try {
      return await action();
    } finally {
      _busy = false;
    }
  }
}

AudioFormat _parseFormat(Map<Object?, Object?>? raw) {
  if (raw == null ||
      raw['encoding'] is! String ||
      raw['sampleRateHz'] is! int ||
      raw['channels'] is! int ||
      raw['interleaved'] is! bool) {
    throw const StorageFailure('The microphone format is unavailable.');
  }
  try {
    return AudioFormat(
      encoding: AudioEncoding.values.byName(raw['encoding'] as String),
      sampleRateHz: raw['sampleRateHz'] as int,
      channels: raw['channels'] as int,
      interleaved: raw['interleaved'] as bool,
    );
  } on ArgumentError {
    throw const StorageFailure('The microphone format is not supported.');
  }
}

DictationOutcome _parseOutcome(Object? raw, String assetId, String modelId) {
  if (raw is! Map ||
      raw['assetId'] != assetId ||
      raw['complete'] is! bool ||
      raw['nextSequence'] is! int ||
      raw['frameCount'] is! int ||
      raw['unresolvedChunks'] is! int ||
      raw['rejectedFrames'] is! int ||
      (raw['reason'] != null && raw['reason'] is! String)) {
    throw const StorageFailure(
      'The dictation result is invalid. Keep the audio asset for recovery.',
    );
  }
  final nextSequence = raw['nextSequence'] as int;
  final frameCount = raw['frameCount'] as int;
  final unresolved = raw['unresolvedChunks'] as int;
  final rejected = raw['rejectedFrames'] as int;
  final complete = raw['complete'] as bool;
  final reason = raw['reason'] as String?;
  if (nextSequence < 0 ||
      frameCount < 0 ||
      unresolved < 0 ||
      rejected < 0 ||
      ((nextSequence == 0) != (frameCount == 0)) ||
      (complete &&
          (frameCount == 0 ||
              unresolved != 0 ||
              rejected != 0 ||
              reason != null)) ||
      (!complete && (reason == null || reason.trim().isEmpty))) {
    throw const StorageFailure(
      'The dictation result is inconsistent. Keep the audio asset for recovery.',
    );
  }
  return DictationOutcome(
    assetId: assetId,
    modelId: modelId,
    complete: complete,
    nextSequence: nextSequence,
    frameCount: frameCount,
    unresolvedChunks: unresolved,
    rejectedFrames: rejected,
    finalized: false,
    reason: reason,
  );
}
