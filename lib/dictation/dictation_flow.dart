import 'dart:async';
import 'dart:math';

import 'package:flutter/services.dart';

import '../core/audio.dart';
import 'dictation_controller.dart';
import 'saved_audio_transcriber.dart';
import '../storage/encrypted_meeting_store.dart';
import '../features/personalization/dictation_rendering.dart';
import '../features/personalization/vocabulary_apply.dart'
    show vocabularyApplyMaxTerms;

enum DictationPhase {
  ready,
  preparing,
  recording,
  stopping,
  recovery,
  loadingSavedAudio,
  transcribing,
  saving,
  saveFailed,
  needsProtectionRelease,
  workerStopUnconfirmed,
  review,
  needsStop,
  needsTargetCleanup,
  error,
}

class DictationFlowState {
  const DictationFlowState({
    required this.phase,
    required this.message,
    this.transcript,
    this.progress,
    this.suggestedText,
    this.renderingNotes,
  });

  final DictationPhase phase;
  final String message;
  final String? transcript;
  final double? progress;

  /// A separate, personalization-suggested rendering of [transcript] for
  /// the shell to show alongside the verbatim source (e.g. a "Source" and
  /// "Suggested" pane, each with its own copy button). Null until a
  /// rendering has been computed for the current transcript; never a
  /// silent substitute for [transcript], which always remains the
  /// unaltered source text.
  final String? suggestedText;

  /// Explanations for how [suggestedText] was produced or why it falls
  /// back to the source text (personalization load failure, unavailable
  /// style, skipped vocabulary, which text was inserted into the target
  /// app). Null when no rendering has been computed.
  final List<String>? renderingNotes;
}

/// Coordinates a user-requested dictation without activating another app.
class DictationFlow {
  DictationFlow(
    EncryptedMeetingStore store, {
    required this.selectedModel,
    required this.onState,
    required this.onTranscriptSaved,
    required this.onAudioSaved,
    this.onFailed,
  }) : _store = store,
       _transcriber = SavedAudioTranscriber(store) {
    _controller = DictationController(
      store,
      onCaptureEnded: _captureEnded,
      onShortcut: _shortcutPressed,
    );
  }

  final String? Function() selectedModel;
  final void Function(DictationFlowState) onState;
  final void Function() onTranscriptSaved;
  final void Function() onAudioSaved;

  /// Called when a dictation's audio is safe but a later step failed, so it
  /// can be queued and retried from that step. [stage] is 'transcribe' or
  /// 'save'; [memoryBusy] means the Mac was short of memory, which clears
  /// by itself.
  final void Function(
    String assetId,
    String stage,
    String message,
    bool memoryBusy,
  )?
  onFailed;
  final EncryptedMeetingStore _store;
  final SavedAudioTranscriber _transcriber;
  static const _channel = MethodChannel('voiceweave/dictation');
  late final DictationController _controller;
  DictationFlowState _state = const DictationFlowState(
    phase: DictationPhase.ready,
    message: 'Ready to start dictation.',
  );
  DictationOutcome? _lastAudio;
  DictationTranscript? _pendingTranscript;
  String? _targetToken;
  String? _targetApplication;
  bool _vocabularyReplacementsEnabled = true;
  bool _startIssued = false;
  bool _cancelBeforeStart = false;
  bool _finishing = false;
  bool _cancelledCapture = false;
  bool _cancelTranscription = false;
  String? _deferredFailure;

  DictationFlowState get state => _state;
  bool get canRetryTranscription => _lastAudio?.finalized == true;

  /// Whether a saved 'clean-up' app style is allowed to also apply
  /// vocabulary replacements when choosing what to insert into the target
  /// app. Defaults to off: with it off, insertion always uses the verbatim
  /// source text regardless of the saved style. This never affects what is
  /// stored (always verbatim) or what is shown as the suggested rendering.
  bool get vocabularyReplacementsEnabled => _vocabularyReplacementsEnabled;

  void setVocabularyReplacementsEnabled(bool enabled) {
    _vocabularyReplacementsEnabled = enabled;
  }

  /// Starts from the app for manual copy, or from the shortcut for insertion.
  Future<void> start({bool fromShortcut = false}) async {
    if (_controller.activeAssetId != null || _finishing) return;
    if (_state.phase != DictationPhase.ready &&
        _state.phase != DictationPhase.review &&
        _state.phase != DictationPhase.error) {
      return;
    }
    if (_targetToken != null) {
      _set(
        DictationPhase.needsTargetCleanup,
        'Discard the previous target before starting another dictation.',
        transcript: _state.transcript,
      );
      return;
    }
    final model = selectedModel();
    if (model == null) {
      _set(DictationPhase.error, 'Choose a speech model before recording.');
      return;
    }
    _lastAudio = null;
    _cancelBeforeStart = false;
    _cancelTranscription = false;
    _cancelledCapture = false;
    _startIssued = false;
    _set(DictationPhase.preparing, 'Preparing dictation. You can cancel.');
    try {
      if (fromShortcut) {
        final target = await _controller.captureTarget();
        _targetToken = target.token;
        _targetApplication = target.application;
        if (_cancelBeforeStart) {
          await _discardTarget();
          _set(DictationPhase.ready, 'Dictation was cancelled.');
          return;
        }
      }
      final permission = await _controller.requestPermission();
      if (_cancelBeforeStart) {
        await _discardTarget();
        _set(DictationPhase.ready, 'Dictation was cancelled.');
        return;
      }
      if (permission != 'authorized') {
        throw const StorageFailure(
          'Microphone access is not available. Allow Voice Weave in '
          'System Settings > Privacy & Security > Microphone, then retry.',
        );
      }
      _startIssued = true;
      await _controller.start(modelId: model, targetToken: _targetToken);
      if (_state.phase == DictationPhase.preparing) {
        _set(
          DictationPhase.recording,
          'Recording. Stop when you are finished.',
        );
      }
    } catch (error) {
      if (_finishing) return;
      if (_controller.activeAssetId != null) {
        _set(
          DictationPhase.needsStop,
          '${_message(error)} Stop and save the audio before continuing.',
        );
      } else {
        await _showStartFailure(error);
      }
    } finally {
      _startIssued = false;
    }
  }

  Future<void> stop() async {
    if (_finishing) return;
    if (_state.phase == DictationPhase.preparing && !_startIssued) {
      _cancelBeforeStart = true;
      _set(DictationPhase.stopping, 'Cancelling preparation.');
      return;
    }
    final cancel = _state.phase == DictationPhase.preparing;
    if (cancel) _cancelledCapture = true;
    await _finish(
      recover: _state.phase == DictationPhase.recovery,
      cancel: cancel,
    );
  }

  Future<void> retryTranscription() async {
    final audio = _lastAudio;
    if (audio == null || !audio.finalized || _finishing) return;
    final model = selectedModel();
    if (model == null) {
      _set(DictationPhase.error, 'Choose a speech model before retrying.');
      return;
    }
    await _transcribe(audio, modelId: model);
  }

  /// Reuses a finalized standalone recording with the currently selected model.
  Future<void> transcribeSavedAudio(
    String assetId, {
    bool fromQueue = false,
  }) async {
    if (_controller.activeAssetId != null || _finishing) return;
    if (_state.phase != DictationPhase.ready &&
        _state.phase != DictationPhase.review &&
        _state.phase != DictationPhase.error) {
      return;
    }
    if (_targetToken != null) {
      _set(
        DictationPhase.needsTargetCleanup,
        'Discard the previous target before opening saved audio.',
        transcript: _state.transcript,
      );
      return;
    }
    final model = selectedModel();
    if (model == null) {
      _set(DictationPhase.error, 'Choose a speech model before transcribing.');
      return;
    }
    _lastAudio = null;
    _set(DictationPhase.loadingSavedAudio, 'Opening saved audio.');
    try {
      final asset = await _store.inspectAudioAsset(assetId);
      if (asset.meetingId != null ||
          asset.sourceKind != AudioSourceKind.microphone ||
          asset.registrationState != AudioRegistrationState.ready ||
          asset.state == AudioAssetState.recording ||
          asset.frameCount == 0) {
        throw const StorageFailure(
          'This audio is unfinished or unavailable. Keep it for recovery.',
        );
      }
      final audio = DictationOutcome(
        assetId: asset.id,
        modelId: model,
        complete: asset.state == AudioAssetState.complete,
        nextSequence: asset.nextSequence,
        frameCount: asset.frameCount,
        unresolvedChunks: 0,
        rejectedFrames: null,
        finalized: true,
        reason: asset.interruptionReason,
      );
      _lastAudio = audio;
      await _transcribe(audio, fromQueue: fromQueue);
    } catch (error) {
      _set(DictationPhase.error, _message(error));
    }
  }

  /// Loads the selected speech model in the background so the first dictation
  /// is not slowed by model compilation.
  Future<void> warmUp() async {
    final model = selectedModel();
    if (model == null) return;
    await _transcriber.warmUp(model);
  }

  Future<void> cancelTranscription() async {
    if (_state.phase != DictationPhase.transcribing) return;
    _cancelTranscription = true;
    try {
      await _transcriber.cancel();
      if (_state.phase == DictationPhase.transcribing) {
        _set(
          DictationPhase.transcribing,
          'Stopping transcription; the saved audio is retained.',
          progress: _state.progress,
        );
      }
    } catch (error) {
      if (_state.phase == DictationPhase.transcribing) {
        _set(
          DictationPhase.transcribing,
          _message(error),
          progress: _state.progress,
        );
      }
    }
  }

  Future<void> retrySaveTranscript() async {
    if (_state.phase != DictationPhase.saveFailed || _finishing) return;
    await _savePendingTranscript();
  }

  Future<void> retryProtectionRelease() async {
    if (_state.phase != DictationPhase.needsProtectionRelease) return;
    await _releaseAfterFailure(
      _deferredFailure ?? 'Transcription did not finish.',
    );
  }

  Future<void> discardTarget() async {
    try {
      await _discardTarget();
      _set(
        _lastAudio == null ? DictationPhase.ready : DictationPhase.review,
        _lastAudio == null
            ? 'The prepared target was discarded.'
            : 'Text is available to select and copy.',
        transcript: _state.transcript,
      );
    } catch (error) {
      _set(
        DictationPhase.needsTargetCleanup,
        _message(error),
        transcript: _state.transcript,
      );
    }
  }

  Future<bool> requestInsertionPermission() =>
      _controller.requestInsertionPermission();

  Future<void> enableDefaultMacShortcut() =>
      _controller.registerDefaultMacShortcut();

  Future<void> disableMacShortcut() => _controller.unregisterMacShortcut();

  Future<void> close() => _controller.dispose();

  void _shortcutPressed() {
    switch (_state.phase) {
      case DictationPhase.ready:
      case DictationPhase.review:
        unawaited(start(fromShortcut: true));
      case DictationPhase.error:
        if (canRetryTranscription) {
          unawaited(retryTranscription());
        } else {
          unawaited(start(fromShortcut: true));
        }
      case DictationPhase.preparing:
      case DictationPhase.recording:
      case DictationPhase.needsStop:
      case DictationPhase.recovery:
        unawaited(stop());
      case DictationPhase.transcribing:
        unawaited(cancelTranscription());
      case DictationPhase.stopping:
      case DictationPhase.loadingSavedAudio:
      case DictationPhase.saving:
      case DictationPhase.saveFailed:
      case DictationPhase.needsProtectionRelease:
      case DictationPhase.workerStopUnconfirmed:
      case DictationPhase.needsTargetCleanup:
        break;
    }
  }

  void _captureEnded(DictationOutcome outcome) {
    if (_finishing || _controller.activeAssetId != outcome.assetId) return;
    unawaited(_finish(recover: false));
  }

  Future<void> _finish({required bool recover, bool cancel = false}) async {
    if (_finishing) return;
    _finishing = true;
    _set(DictationPhase.stopping, 'Stopping and saving audio.');
    try {
      var outcome = recover
          ? await _controller.reconcile()
          : cancel
          ? await _controller.cancel()
          : await _controller.stop();
      if (!outcome.finalized && outcome.unresolvedChunks > 0) {
        _set(DictationPhase.stopping, 'Recovering unconfirmed audio.');
        try {
          outcome = await _controller.reconcile();
        } catch (error) {
          _set(
            DictationPhase.recovery,
            '${_message(error)} The remaining audio is retained.',
          );
          return;
        }
      }
      if (!outcome.finalized) {
        _set(DictationPhase.needsStop, 'Audio is not finalized. Retry stop.');
        return;
      }
      _lastAudio = outcome;
      onAudioSaved();
      if (_cancelledCapture) {
        await _discardTarget();
        _set(DictationPhase.review, 'Dictation was cancelled. Audio is saved.');
        return;
      }
      if (outcome.frameCount == 0) {
        await _discardTarget();
        _set(DictationPhase.ready, 'No audio was recorded.');
        return;
      }
      await _transcribe(outcome);
    } catch (error) {
      if (_controller.activeAssetId != null) {
        _set(DictationPhase.needsStop, _message(error));
      } else if (_targetToken != null) {
        await _showStartFailure(error);
      } else {
        _set(DictationPhase.error, _message(error));
      }
    } finally {
      _finishing = false;
    }
  }

  Future<void> _transcribe(
    DictationOutcome audio, {
    String? modelId,
    bool fromQueue = false,
  }) async {
    _cancelTranscription = false;
    _set(
      DictationPhase.transcribing,
      'Transcribing saved audio locally. You can cancel.',
      progress: 0,
    );
    try {
      final random = Random.secure();
      final transcriptId = List<int>.generate(
        16,
        (_) => random.nextInt(256),
      ).map((byte) => byte.toRadixString(16).padLeft(2, '0')).join();
      // Arm the quit guard before inference can return unsaved text.
      await _channel.invokeMethod<void>('holdTranscriptProtection');
      if (_cancelTranscription) {
        throw const StorageFailure(
          'Transcription was cancelled. The audio remains saved.',
        );
      }
      final result = await _transcriber.transcribe(
        assetId: audio.assetId,
        modelId: modelId ?? audio.modelId,
        onProgress: (sent, total) {
          if (total > 0 && _state.phase == DictationPhase.transcribing) {
            _set(
              DictationPhase.transcribing,
              'Preparing saved audio for local transcription.',
              progress: sent / total,
            );
          }
        },
      );
      _pendingTranscript = DictationTranscript(
        id: transcriptId,
        assetId: result.assetId,
        modelId: result.modelId,
        text: result.text,
        createdAt: DateTime.now().toUtc(),
        isPartial: result.isPartial,
      );
      await _savePendingTranscript();
    } catch (error) {
      var message = _message(error);
      final memoryBusy = RegExp(
        r'memory.{0,12}pressure',
        caseSensitive: false,
      ).hasMatch('$error $message');
      final handler = onFailed;
      if (!fromQueue && !_cancelTranscription && handler != null) {
        handler(audio.assetId, 'transcribe', message, memoryBusy);
        message = memoryBusy
            ? 'The Mac is short of memory. Your audio is saved and queued; '
                  'it will be transcribed automatically.'
            : '$message Your audio is saved. Retry it from the queue.';
      }
      await _releaseAfterFailure(message);
    }
  }

  Future<void> _releaseAfterFailure(String message) async {
    if (_transcriber.stopUnconfirmed) {
      _set(
        DictationPhase.workerStopUnconfirmed,
        'The local speech worker did not confirm shutdown. Audio is saved. '
        'Keep Voice Weave open; transcription cannot safely retry yet.',
      );
      return;
    }
    _set(DictationPhase.saving, 'Finishing the local operation.');
    try {
      await _channel.invokeMethod<void>('releaseTranscriptProtection');
      _deferredFailure = null;
      _set(DictationPhase.error, message);
    } catch (_) {
      _deferredFailure = message;
      _set(
        DictationPhase.needsProtectionRelease,
        '$message Could not finish the local operation. Retry before quitting.',
      );
    }
  }

  Future<void> _savePendingTranscript() async {
    final pending = _pendingTranscript;
    if (pending == null) return;
    _set(DictationPhase.saving, 'Saving the transcript securely.');
    try {
      await _store.saveDictationTranscript(pending);
      await _channel.invokeMethod<void>('releaseTranscriptProtection');
    } catch (error) {
      onFailed?.call(pending.assetId, 'save', _message(error), false);
      _set(
        DictationPhase.saveFailed,
        '${_message(error)} Copy the text if needed, then retry saving.',
        transcript: pending.text,
      );
      return;
    }
    _pendingTranscript = null;
    onTranscriptSaved();
    final text = pending.text;
    try {
      if (text.isEmpty) {
        await _discardTarget();
        _set(DictationPhase.review, 'No speech was recognized.');
        return;
      }
      final rendering = await _renderForCurrentTarget(text);
      final token = _targetToken;
      if (token != null && !pending.isPartial && !_cancelTranscription) {
        final useSuggestion =
            rendering.styleUsed == 'clean-up' && _vocabularyReplacementsEnabled;
        final textToInsert = useSuggestion ? rendering.suggestedText : text;
        final notes = [
          ...rendering.notes,
          useSuggestion
              ? 'Inserted the suggested (clean-up) rendering.'
              : 'Inserted the source text.',
        ];
        try {
          final confirmed = await _controller.insertTranscription(
            assetId: pending.assetId,
            targetToken: token,
            text: textToInsert,
          );
          _targetToken = null;
          _targetApplication = null;
          _set(
            DictationPhase.review,
            confirmed ? 'Text was inserted into the original target.' : 'Insertion was not confirmed. Check the target before copying.',
            transcript: text,
            suggestedText: rendering.suggestedText,
            renderingNotes: notes,
          );
        } catch (error) {
          _set(
            DictationPhase.needsTargetCleanup,
            '${_message(error)} The text is retained below.',
            transcript: text,
            suggestedText: rendering.suggestedText,
            renderingNotes: notes,
          );
        }
      } else {
        try {
          await _discardTarget();
        } catch (error) {
          _set(
            DictationPhase.needsTargetCleanup,
            '${_message(error)} The text is retained below.',
            transcript: text,
            suggestedText: rendering.suggestedText,
            renderingNotes: rendering.notes,
          );
          return;
        }
        _set(
          DictationPhase.review,
          pending.isPartial
              ? 'The recording was interrupted. Review and copy the partial text.'
              : 'Text is ready to select and copy.',
          transcript: text,
          suggestedText: rendering.suggestedText,
          renderingNotes: rendering.notes,
        );
      }
    } catch (error) {
      _set(
        _targetToken == null
            ? DictationPhase.error
            : DictationPhase.needsTargetCleanup,
        _message(error),
        transcript: text,
      );
    }
  }

  /// Loads vocabulary and the app style for the currently captured target
  /// (if any) and builds a [DictationRendering]. A personalization load
  /// failure never blocks dictation: it falls back to the source text with
  /// an explanatory note instead of throwing.
  Future<DictationRendering> _renderForCurrentTarget(String sourceText) async {
    try {
      final vocabulary = await _loadVocabulary();
      final appStyle = await _lookupAppStyle(_targetApplication);
      return renderForTarget(
        sourceText: sourceText,
        vocabulary: vocabulary,
        appStyle: appStyle,
      );
    } catch (error) {
      return DictationRendering(
        sourceText: sourceText,
        suggestedText: sourceText,
        appliedChanges: const [],
        styleUsed: 'verbatim',
        notes: [
          'Personalization could not be loaded (${_message(error)}); '
              'showing the source text.',
        ],
      );
    }
  }

  /// Pages through vocabulary terms (<=25 per page) up to the same total
  /// cap [applyVocabulary] enforces, so this never silently loads an
  /// unbounded list.
  Future<List<VocabularyTerm>> _loadVocabulary() async {
    final terms = <VocabularyTerm>[];
    String? afterId;
    do {
      final page = await _store.listVocabularyTerms(
        limit: 25,
        afterId: afterId,
      );
      terms.addAll(page.terms);
      afterId = page.nextAfterId;
    } while (afterId != null && terms.length < vocabularyApplyMaxTerms);
    return terms.length > vocabularyApplyMaxTerms
        ? terms.sublist(0, vocabularyApplyMaxTerms)
        : terms;
  }

  /// Pages through app styles (<=25 per page, same total cap as
  /// vocabulary) looking for one whose `appKey` matches [appKey] -
  /// currently the target app's localized display name, the only
  /// identifier the capture channel exposes to Dart (see dictation_flow
  /// handoff notes: no bundle identifier is plumbed through yet).
  Future<String?> _lookupAppStyle(String? appKey) async {
    if (appKey == null || appKey.isEmpty) return null;
    String? afterId;
    var loaded = 0;
    do {
      final page = await _store.listAppStyles(limit: 25, afterId: afterId);
      for (final style in page.styles) {
        if (style.appKey == appKey) return style.style;
      }
      loaded += page.styles.length;
      afterId = page.nextAfterId;
    } while (afterId != null && loaded < vocabularyApplyMaxTerms);
    return null;
  }

  Future<void> _showStartFailure(Object error) async {
    try {
      await _discardTarget();
      _set(DictationPhase.error, _message(error));
    } catch (cleanupError) {
      _set(DictationPhase.needsTargetCleanup, _message(cleanupError));
    }
  }

  Future<void> _discardTarget() async {
    final token = _targetToken;
    if (token == null) return;
    await _controller.discardTarget(token);
    _targetToken = null;
    _targetApplication = null;
  }

  void _set(
    DictationPhase phase,
    String message, {
    String? transcript,
    double? progress,
    String? suggestedText,
    List<String>? renderingNotes,
  }) {
    _state = DictationFlowState(
      phase: phase,
      message: message,
      transcript: transcript,
      progress: progress,
      suggestedText: suggestedText,
      renderingNotes: renderingNotes,
    );
    onState(_state);
  }
}

String _message(Object error) {
  if (error is StorageFailure) return error.message;
  if (error is PlatformException) {
    return error.message ?? 'The local operation could not be completed.';
  }
  return 'The local operation could not be completed. Keep the saved audio.';
}
