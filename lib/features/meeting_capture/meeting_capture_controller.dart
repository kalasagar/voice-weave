import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../../core/audio.dart';
import '../../core_app/telemetry.dart';
import 'live_transcriber.dart';
import '../../storage/audio_chunk_ingestor.dart';
import '../../storage/encrypted_meeting_store.dart';

/// What native reports it can do on this OS, read without prompting.
@immutable
class MeetingCapabilityInfo {
  const MeetingCapabilityInfo({
    required this.available,
    this.backend,
    this.requiredPermission,
    this.limitations = const [],
  });

  final bool available;
  final String? backend;
  final String? requiredPermission;
  final List<String> limitations;
}

/// One running application the user may choose as the far-end audio source.
@immutable
class MeetingSourceInfo {
  const MeetingSourceInfo({
    required this.name,
    required this.pid,
    this.bundleId,
  });

  final String name;
  final int pid;
  final String? bundleId;

  /// Everything the Mac plays except Voice Weave (native maps pid 0).
  static const systemAudio = MeetingSourceInfo(name: 'System audio', pid: 0);
}

enum MeetingCapturePhase {
  idle,
  loadingCapability,
  unavailable,
  ready,
  starting,
  recording,
  interrupted,
  stopping,
  stopped,
  error,
}

@immutable
class MeetingCaptureState {
  const MeetingCaptureState({
    this.phase = MeetingCapturePhase.idle,
    this.capability,
    this.sources = const [],
    this.selectedSource,
    this.micEnabled = true,
    this.message,
    this.meetingId,
    this.sourceAssetId,
    this.micAssetId,
  });

  final MeetingCapturePhase phase;
  final MeetingCapabilityInfo? capability;
  final List<MeetingSourceInfo> sources;
  final MeetingSourceInfo? selectedSource;
  final bool micEnabled;
  final String? message;
  final String? meetingId;
  final String? sourceAssetId;
  final String? micAssetId;

  bool get isActive =>
      phase == MeetingCapturePhase.recording ||
      phase == MeetingCapturePhase.interrupted ||
      phase == MeetingCapturePhase.starting ||
      phase == MeetingCapturePhase.stopping;

  MeetingCaptureState copyWith({
    MeetingCapturePhase? phase,
    Object? capability = _unset,
    List<MeetingSourceInfo>? sources,
    Object? selectedSource = _unset,
    bool? micEnabled,
    Object? message = _unset,
    Object? meetingId = _unset,
    Object? sourceAssetId = _unset,
    Object? micAssetId = _unset,
  }) {
    return MeetingCaptureState(
      phase: phase ?? this.phase,
      capability: identical(capability, _unset)
          ? this.capability
          : capability as MeetingCapabilityInfo?,
      sources: sources ?? this.sources,
      selectedSource: identical(selectedSource, _unset)
          ? this.selectedSource
          : selectedSource as MeetingSourceInfo?,
      micEnabled: micEnabled ?? this.micEnabled,
      message: identical(message, _unset) ? this.message : message as String?,
      meetingId: identical(meetingId, _unset)
          ? this.meetingId
          : meetingId as String?,
      sourceAssetId: identical(sourceAssetId, _unset)
          ? this.sourceAssetId
          : sourceAssetId as String?,
      micAssetId: identical(micAssetId, _unset)
          ? this.micAssetId
          : micAssetId as String?,
    );
  }
}

const _unset = Object();

/// Coordinates one native meeting capture with its two separate encrypted
/// audio assets: the selected far-end source and, if enabled, the
/// microphone. The two streams are never mixed; each has its own asset,
/// its own ingestor and is sealed and finalized independently.
///
/// The owner must retain this controller until any active session ends.
class MeetingCaptureController extends ChangeNotifier {
  MeetingCaptureController(this._store) {
    _channel.setMethodCallHandler(_onNativeCall);
  }

  static const _channel = MethodChannel('voiceweave/meeting');
  static const _controlTimeout = Duration(seconds: 35);

  /// Rejoining the same call app within this long after a recording ended
  /// continues that meeting instead of starting a second one (a call dropped
  /// or ended by mistake and joined again).
  static const _continueWindow = Duration(minutes: 15);
  ({String id, String source, DateTime at})? _lastEnded;
  bool _continuing = false;
  static const _storageCloseTimeout = Duration(seconds: 30);

  final EncryptedMeetingStore _store;
  final _random = Random.secure();

  MeetingCaptureState _state = const MeetingCaptureState();
  MeetingCaptureState get state => _state;

  bool _busy = false;
  bool get busy => _busy;
  bool _disposed = false;

  AudioChunkIngestor? _sourceIngestor;
  AudioChunkIngestor? _micIngestor;

  void _emit(MeetingCaptureState next) {
    _state = next;
    notifyListeners();
  }

  /// The most recent lines of the live transcript while recording.
  final liveLines = ValueNotifier<List<LiveLine>>(const []);

  /// What live transcription finished for each audio asset of the recording
  /// that just stopped, so the final pass can skip that audio.
  Map<String, LiveCommit> liveCommits = const {};

  LiveTranscriber? _liveSource;
  LiveTranscriber? _liveMic;

  void _addLive(List<LiveLine> lines) {
    if (lines.isEmpty) return;
    final all = [...liveLines.value, ...lines]
      ..sort((a, b) => a.start.compareTo(b.start));
    liveLines.value = all.length > 60 ? all.sublist(all.length - 60) : all;
  }

  /// Live peak levels (0 to 1) of the far-end audio and the microphone.
  final sourceLevel = ValueNotifier<double>(0);
  final micLevel = ValueNotifier<double>(0);

  /// Frames saved for the far-end stream by the last stop; null if unknown.
  int? _lastSourceFrames;

  final _finishedController = StreamController<String>.broadcast();

  /// Emits a meeting ID once its recording is fully saved, so later steps can
  /// start without a click.
  Stream<String> get finishedMeetings => _finishedController.stream;

  /// Read-only; never prompts for a permission.
  Future<void> loadCapability() async {
    if (_busy) return;
    _emit(
      _state.copyWith(
        phase: MeetingCapturePhase.loadingCapability,
        message: null,
      ),
    );
    try {
      final capability = await _readCapability();
      _emit(
        _state.copyWith(
          phase: capability.available
              ? MeetingCapturePhase.ready
              : MeetingCapturePhase.unavailable,
          capability: capability,
          message: capability.available
              ? null
              : _limitationsMessage(capability),
        ),
      );
    } catch (e) {
      _emit(
        _state.copyWith(
          phase: MeetingCapturePhase.error,
          message: _messageOf(e),
        ),
      );
    }
  }

  /// Read-only; never prompts and never touches another process.
  Future<void> loadSources() async {
    if (_busy) return;
    try {
      final raw = await _channel
          .invokeListMethod<Object?>('availableSources')
          .timeout(
            _controlTimeout,
            onTimeout: () => throw const StorageFailure(
              'The source list did not respond. Try again.',
            ),
          );
      _emit(_state.copyWith(sources: _parseSources(raw)));
    } catch (e) {
      _emit(_state.copyWith(message: _messageOf(e)));
    }
  }

  void selectSource(MeetingSourceInfo? source) {
    if (_state.isActive) return;
    _emit(_state.copyWith(selectedSource: source));
  }

  void setMicEnabled(bool enabled) {
    if (_state.isActive) return;
    _emit(_state.copyWith(micEnabled: enabled));
  }

  /// Creates the meeting and its source-scoped audio asset(s), then asks
  /// native to start capture. A failure here never leaves half a meeting
  /// recording: any asset already created is sealed interrupted and its
  /// ingestor closed before the error is surfaced.
  DateTime? _recordingSince;
  final _trackStats = <String, ({int frames, int rate})>{};

  /// Per-track capture health, never audio: frames written, the loudest
  /// sample seen and the duration. A track that wrote frames but never rose
  /// above silence is flagged, which is how a silent call-audio capture
  /// shows up.
  void _recordTrackHealth(
    String? meetingId,
    String? assetId,
    String track,
    double? peak,
  ) {
    final stats = assetId == null ? null : _trackStats[assetId];
    if (stats == null || peak == null) return;
    final silent = stats.frames > 0 && peak < 0.002;
    Telemetry.instance.event(
      'capture.track',
      outcome: silent ? Telemetry.outcomeFailed : Telemetry.outcomeOk,
      meetingId: meetingId,
      durationMs: stats.rate > 0 ? stats.frames * 1000 ~/ stats.rate : null,
      counts: {
        'frames': stats.frames,
        'peak_permille': (peak * 1000).round(),
      },
      labels: {
        'track': track,
        'silent_track': silent,
        'source_app': _state.selectedSource?.name,
      },
      errorCode: silent ? 'silent_track' : null,
    );
  }

  Future<bool> start({required String meetingTitle}) async {
    if (_disposed) throw const StorageFailure('Meeting capture is closed.');
    if (_busy || _state.isActive) {
      _emit(_state.copyWith(message: 'Meeting capture is already changing.'));
      return false;
    }
    final source = _state.selectedSource;
    if (source == null) {
      _emit(
        _state.copyWith(
          message: 'Choose a source application before recording.',
        ),
      );
      return false;
    }
    _busy = true;
    _emit(_state.copyWith(phase: MeetingCapturePhase.starting, message: null));
    final startWatch = Stopwatch()..start();
    String? meetingId;
    String? sourceAssetId;
    String? micAssetId;
    try {
      final capability = await _readCapability();
      if (!capability.available) {
        throw StorageFailure(_limitationsMessage(capability));
      }
      final sourceFormat = await _readFormat('sourceFormat', source.pid);
      AudioFormat? micFormat;
      if (_state.micEnabled) {
        micFormat = await _readFormat('micInputFormat');
      }
      final startedAt = DateTime.now();
      final prev = _lastEnded;
      _continuing =
          prev != null &&
          prev.source == source.name &&
          startedAt.difference(prev.at) < _continueWindow;
      Telemetry.instance.event(
        'capture.rejoin_decision',
        labels: {
          'decision': _continuing ? 'continued' : 'new_meeting',
          'reason': prev == null
              ? 'no_previous_recording'
              : prev.source != source.name
              ? 'different_source'
              : _continuing
              ? 'same_source_within_window'
              : 'outside_window',
          'source_app': source.name,
        },
        counts: {
          if (prev != null) 'gap_s': startedAt.difference(prev.at).inSeconds,
        },
      );
      if (_continuing) {
        meetingId = prev!.id;
      } else {
        meetingId = _newId();
        await _store.createMeeting(
          id: meetingId,
          title: _titleOrDefault(meetingTitle),
          startedAt: startedAt,
        );
      }
      final sourceAsset = await _store.createAudioAsset(
        meetingId: meetingId,
        sourceKind: AudioSourceKind.selectedProcessOutput,
        format: sourceFormat,
        registeredAt: startedAt,
        sourceLabel: source.name,
      );
      sourceAssetId = sourceAsset.id;
      if (_state.micEnabled && micFormat != null) {
        final micAsset = await _store.createAudioAsset(
          meetingId: meetingId,
          sourceKind: AudioSourceKind.microphone,
          format: micFormat,
          registeredAt: startedAt,
        );
        micAssetId = micAsset.id;
      }
      final sourceIngestor = AudioChunkIngestor(
        _store,
        sourceAssetId,
        encoding: sourceFormat.encoding,
        level: sourceLevel,
        onChunk: (bytes, seq, start) => _liveSource?.feed(bytes, seq, start),
      );
      liveLines.value = const [];
      _liveSource = LiveTranscriber(
        format: sourceFormat,
        speaker: 'Call',
        onLines: _addLive,
      );
      sourceIngestor.start();
      _sourceIngestor = sourceIngestor;
      if (micAssetId != null) {
        final micIngestor = AudioChunkIngestor(
          _store,
          micAssetId,
          encoding: micFormat!.encoding,
          level: micLevel,
          onChunk: (bytes, seq, start) => _liveMic?.feed(bytes, seq, start),
        );
        _liveMic = LiveTranscriber(
          format: micFormat,
          speaker: 'You',
          onLines: _addLive,
        );
        micIngestor.start();
        _micIngestor = micIngestor;
      }
      final arguments = <String, Object?>{
        'assetId': sourceAssetId,
        'encoding': sourceFormat.encoding.name,
        'sampleRateHz': sourceFormat.sampleRateHz,
        'channels': sourceFormat.channels,
        'interleaved': sourceFormat.interleaved,
        'pid': source.pid,
        'micEnabled': micAssetId != null,
        'micAssetId': ?micAssetId,
        'micEncoding': ?micFormat?.encoding.name,
        'micSampleRateHz': ?micFormat?.sampleRateHz,
        'micChannels': ?micFormat?.channels,
        'micInterleaved': ?micFormat?.interleaved,
      };
      await _channel
          .invokeMethod<void>('start', arguments)
          .timeout(
            _controlTimeout,
            onTimeout: () => throw const StorageFailure(
              'Meeting capture did not respond. Keep the assets for recovery.',
            ),
          );
      _recordingSince = DateTime.now();
      Telemetry.instance.event(
        'record.start',
        durationMs: startWatch.elapsedMilliseconds,
        meetingId: meetingId,
        labels: {
          'source_app': source.name,
          'mic': micAssetId != null,
          'continued': _continuing,
        },
      );
      _emit(
        _state.copyWith(
          phase: MeetingCapturePhase.recording,
          meetingId: meetingId,
          sourceAssetId: sourceAssetId,
          micAssetId: micAssetId,
          message: _continuing
              ? 'Continuing your earlier recording of this call.'
              : null,
        ),
      );
      return true;
    } catch (e) {
      Telemetry.instance.event(
        'record.start',
        outcome: Telemetry.outcomeFailed,
        durationMs: startWatch.elapsedMilliseconds,
        meetingId: meetingId,
        labels: {'source_app': source.name},
        error: e,
      );
      await _rollbackFailedStart(
        sourceAssetId: sourceAssetId,
        micAssetId: micAssetId,
      );
      _emit(
        _state.copyWith(
          phase: MeetingCapturePhase.error,
          message: _messageOf(e),
          meetingId: null,
          sourceAssetId: null,
          micAssetId: null,
        ),
      );
      return false;
    } finally {
      _busy = false;
    }
  }

  Future<void> _rollbackFailedStart({
    String? sourceAssetId,
    String? micAssetId,
  }) async {
    for (final id in [sourceAssetId, micAssetId]) {
      if (id == null) continue;
      try {
        final asset = await _store.inspectAudioAsset(id);
        if (asset.state == AudioAssetState.recording) {
          await _store.sealAudioAsset(
            id: id,
            expectedNextSequence: asset.nextSequence,
            state: AudioAssetState.interrupted,
            interruptionReason: 'Meeting capture did not start.',
          );
        }
      } catch (_) {
        // Keep the asset's registration, file and key for manual recovery.
      }
    }
    final source = _sourceIngestor;
    final mic = _micIngestor;
    _sourceIngestor = null;
    _micIngestor = null;
    if (source != null) {
      try {
        await source.close();
      } catch (_) {
        // Already reported via the asset state above.
      }
    }
    if (mic != null) {
      try {
        await mic.close();
      } catch (_) {
        // Already reported via the asset state above.
      }
    }
  }

  /// Stops both streams (whichever are active), seals and finalizes each
  /// independently, and always runs even if one leg already ended on its
  /// own (an interruption). Returns false if any stream still needs
  /// recovery; call [reconcileSource] or [reconcileMic] before retrying.
  Future<bool> stop() async {
    if (_disposed) throw const StorageFailure('Meeting capture is closed.');
    if (_busy) return false;
    _busy = true;
    final stoppingMeetingId = _state.meetingId;
    _emit(_state.copyWith(phase: MeetingCapturePhase.stopping, message: null));
    // Free the speech worker before the final transcription needs it.
    await _liveSource?.stop();
    await _liveMic?.stop();
    liveCommits = {
      if (_state.sourceAssetId != null && _liveSource != null)
        _state.sourceAssetId!: _liveSource!.commit,
      if (_state.micAssetId != null && _liveMic != null)
        _state.micAssetId!: _liveMic!.commit,
    };
    _liveSource = null;
    _liveMic = null;
    try {
      final raw = await _channel
          .invokeMapMethod<Object?, Object?>('stop')
          .timeout(
            _controlTimeout,
            onTimeout: () => throw const StorageFailure(
              'Stopping meeting capture was not confirmed. Keep the session open and retry.',
            ),
          );
      final sourceLeg = raw?['source'] as Map<Object?, Object?>?;
      final micLeg = raw?['mic'] as Map<Object?, Object?>?;
      _lastSourceFrames = null;
      _trackStats.clear();
      final sourcePeak = _sourceIngestor?.peakSeen;
      final micPeak = _micIngestor?.peakSeen;
      final sourceOk = await _finishStream(
        assetId: _state.sourceAssetId,
        ingestor: _sourceIngestor,
        errorMessage: sourceLeg?['error'] as String?,
      );
      final micOk = await _finishStream(
        assetId: _state.micAssetId,
        ingestor: _micIngestor,
        errorMessage: micLeg?['error'] as String?,
      );
      _sourceIngestor = null;
      _micIngestor = null;
      sourceLevel.value = 0;
      micLevel.value = 0;
      final finished = sourceOk && micOk;
      final heardNothing = finished && _lastSourceFrames == 0;
      final since = _recordingSince;
      _recordingSince = null;
      Telemetry.instance.event(
        'record.stop',
        outcome: finished ? Telemetry.outcomeOk : Telemetry.outcomeFailed,
        durationMs: since == null
            ? null
            : DateTime.now().difference(since).inMilliseconds,
        meetingId: stoppingMeetingId,
        errorCode: finished ? null : 'audio_needs_recovery',
      );
      _recordTrackHealth(
        stoppingMeetingId,
        _state.sourceAssetId,
        'source',
        sourcePeak,
      );
      _recordTrackHealth(stoppingMeetingId, _state.micAssetId, 'mic', micPeak);
      if (finished &&
          !heardNothing &&
          stoppingMeetingId != null &&
          !_finishedController.isClosed) {
        _lastEnded = (
          id: stoppingMeetingId,
          source: _state.selectedSource?.name ?? '',
          at: DateTime.now(),
        );
        _finishedController.add(stoppingMeetingId);
      }
      _emit(
        _state.copyWith(
          phase: finished
              ? MeetingCapturePhase.stopped
              : MeetingCapturePhase.error,
          message: !finished
              ? 'Some audio needs recovery before it is finalized.'
              : heardNothing
              ? 'No audio was captured from the call app, so nothing was '
                    'transcribed. Check that the call had sound and try again.'
              : null,
          meetingId: finished ? null : _state.meetingId,
          sourceAssetId: finished ? null : _state.sourceAssetId,
          micAssetId: finished ? null : _state.micAssetId,
        ),
      );
      return finished;
    } catch (e) {
      Telemetry.instance.event(
        'record.stop',
        outcome: Telemetry.outcomeFailed,
        meetingId: stoppingMeetingId,
        error: e,
      );
      _emit(
        _state.copyWith(
          phase: MeetingCapturePhase.error,
          message: _messageOf(e),
        ),
      );
      return false;
    } finally {
      _busy = false;
    }
  }

  /// Seals and finalizes one stream's asset. Returns false (and leaves the
  /// asset and its channel registered) when the write could not be closed
  /// cleanly; the caller must recover it before the next start.
  Future<bool> _finishStream({
    required String? assetId,
    required AudioChunkIngestor? ingestor,
    required String? errorMessage,
  }) async {
    if (assetId == null) return true;
    if (ingestor != null) {
      try {
        await ingestor.close().timeout(
          _storageCloseTimeout,
          onTimeout: () => throw const StorageFailure(
            'Audio storage is still finishing. Keep the session open and retry.',
          ),
        );
      } catch (_) {
        return false;
      }
    }
    final AudioAsset current;
    try {
      current = await _store.inspectAudioAsset(assetId);
    } catch (_) {
      return false;
    }
    if (assetId == _state.sourceAssetId) _lastSourceFrames = current.frameCount;
    _trackStats[assetId] = (
      frames: current.frameCount,
      rate: current.format.sampleRateHz,
    );
    if (current.registrationState != AudioRegistrationState.ready) return false;
    if (current.state == AudioAssetState.recording) {
      final complete = errorMessage == null && current.frameCount > 0;
      try {
        await _store.sealAudioAsset(
          id: assetId,
          expectedNextSequence: current.nextSequence,
          state: complete
              ? AudioAssetState.complete
              : AudioAssetState.interrupted,
          interruptionReason: complete
              ? null
              : (errorMessage ?? 'Meeting capture ended before completion.'),
        );
      } catch (_) {
        return false;
      }
    }
    try {
      await _channel
          .invokeMethod<void>('storageFinalized', assetId)
          .timeout(
            _controlTimeout,
            onTimeout: () => throw const StorageFailure(
              'Audio was saved, but closing the session was not confirmed. Retry stop.',
            ),
          );
    } catch (_) {
      return false;
    }
    return true;
  }

  /// Recovers retained chunks for the far-end stream, then finalizes it.
  Future<bool> reconcileSource() => _reconcile(isSource: true);

  /// Recovers retained chunks for the microphone stream, then finalizes it.
  Future<bool> reconcileMic() => _reconcile(isSource: false);

  Future<bool> _reconcile({required bool isSource}) async {
    if (_busy) return false;
    final assetId = isSource ? _state.sourceAssetId : _state.micAssetId;
    if (assetId == null) {
      _emit(_state.copyWith(message: 'No native audio recovery is pending.'));
      return false;
    }
    _busy = true;
    try {
      final raw = await _channel
          .invokeMapMethod<Object?, Object?>(
            'reconcile',
            isSource ? 'source' : 'mic',
          )
          .timeout(
            _controlTimeout,
            onTimeout: () => throw const StorageFailure(
              'Audio recovery was not confirmed. Keep the asset and try again.',
            ),
          );
      final unresolved = raw?['unresolvedChunks'];
      if (unresolved is! int || unresolved != 0) {
        _emit(_state.copyWith(message: 'Audio recovery is still pending.'));
        return false;
      }
      final current = await _store.inspectAudioAsset(assetId);
      if (current.state == AudioAssetState.recording) {
        await _store.sealAudioAsset(
          id: assetId,
          expectedNextSequence: current.nextSequence,
          state: AudioAssetState.interrupted,
          interruptionReason:
              'Recording stopped early; the retained audio was recovered.',
        );
      }
      await _channel
          .invokeMethod<void>('storageFinalized', assetId)
          .timeout(
            _controlTimeout,
            onTimeout: () => throw const StorageFailure(
              'Audio was recovered, but closing the session was not confirmed. Retry recovery.',
            ),
          );
      final stillPending = isSource
          ? _state.micAssetId != null
          : _state.sourceAssetId != null;
      _emit(
        _state.copyWith(
          sourceAssetId: isSource ? null : _state.sourceAssetId,
          micAssetId: isSource ? _state.micAssetId : null,
          phase: stillPending ? _state.phase : MeetingCapturePhase.stopped,
          message: null,
        ),
      );
      return true;
    } catch (e) {
      _emit(_state.copyWith(message: _messageOf(e)));
      return false;
    } finally {
      _busy = false;
    }
  }

  Future<MeetingCapabilityInfo> _readCapability() async {
    final raw = await _channel
        .invokeMapMethod<Object?, Object?>('capability')
        .timeout(
          _controlTimeout,
          onTimeout: () => throw const StorageFailure(
            'Meeting capability could not be checked. Try again.',
          ),
        );
    if (raw == null || raw['available'] is! bool) {
      throw const StorageFailure('Meeting capability is unavailable.');
    }
    return MeetingCapabilityInfo(
      available: raw['available'] as bool,
      backend: raw['backend'] as String?,
      requiredPermission: raw['requiredPermission'] as String?,
      limitations: (raw['limitations'] as List<Object?>? ?? const [])
          .whereType<String>()
          .toList(growable: false),
    );
  }

  Future<AudioFormat> _readFormat(String method, [Object? arguments]) async {
    final raw = await _channel
        .invokeMapMethod<Object?, Object?>(method, arguments)
        .timeout(
          _controlTimeout,
          onTimeout: () => throw StorageFailure(
            'The $method audio format could not be checked. Try again.',
          ),
        );
    if (raw == null ||
        raw['encoding'] is! String ||
        raw['sampleRateHz'] is! int ||
        raw['channels'] is! int ||
        raw['interleaved'] is! bool) {
      throw const StorageFailure('The audio format is unavailable.');
    }
    try {
      return AudioFormat(
        encoding: AudioEncoding.values.byName(raw['encoding'] as String),
        sampleRateHz: raw['sampleRateHz'] as int,
        channels: raw['channels'] as int,
        interleaved: raw['interleaved'] as bool,
      );
    } on ArgumentError {
      throw const StorageFailure('The audio format is not supported.');
    }
  }

  Future<Object?> _onNativeCall(MethodCall call) async {
    switch (call.method) {
      case 'sourceEvent':
        _handleSourceEvent(call.arguments as Map<Object?, Object?>?);
        return null;
      case 'micCaptureEnded':
        _handleMicEvent(call.arguments as Map<Object?, Object?>?);
        return null;
      case 'sourceCaptureFailed':
        _emit(_state.copyWith(message: call.arguments as String?));
        return null;
      default:
        throw MissingPluginException();
    }
  }

  void _handleSourceEvent(Map<Object?, Object?>? event) {
    final rawState = event?['state'] as String?;
    final message = event?['message'] as String?;
    if (rawState == 'interrupted' || rawState == 'failed') {
      Telemetry.instance.event(
        'record.interrupted',
        outcome: rawState == 'failed'
            ? Telemetry.outcomeFailed
            : Telemetry.outcomeSkipped,
        meetingId: _state.meetingId,
        labels: {'state': rawState},
        error: message,
        errorCode: rawState,
      );
    }
    switch (rawState) {
      case 'interrupted':
        _emit(
          _state.copyWith(
            phase: MeetingCapturePhase.interrupted,
            message: message,
          ),
        );
      case 'failed':
        _emit(
          _state.copyWith(phase: MeetingCapturePhase.error, message: message),
        );
      case 'stopped':
        if (message != null) _emit(_state.copyWith(message: message));
      default:
        break;
    }
  }

  void _handleMicEvent(Map<Object?, Object?>? event) {
    final error = event?['error'] as String?;
    if (error != null) _emit(_state.copyWith(message: error));
  }

  String _newId() => List<int>.generate(
    16,
    (_) => _random.nextInt(256),
  ).map((byte) => byte.toRadixString(16).padLeft(2, '0')).join();

  String _titleOrDefault(String title) =>
      title.trim().isEmpty ? 'Meeting' : title.trim();

  String _limitationsMessage(MeetingCapabilityInfo capability) =>
      capability.limitations.isNotEmpty
      ? capability.limitations.join(' ')
      : 'Meeting capture is unavailable.';

  String _messageOf(Object error) {
    if (error is StorageFailure) return error.message;
    if (error is PlatformException) {
      return error.message ?? 'Something went wrong. Try again.';
    }
    return 'Something went wrong. Try again.';
  }

  List<MeetingSourceInfo> _parseSources(List<Object?>? raw) {
    if (raw == null) return const [];
    return raw
        .whereType<Map<Object?, Object?>>()
        .where((entry) => entry['name'] is String && entry['pid'] is int)
        .map(
          (entry) => MeetingSourceInfo(
            name: entry['name'] as String,
            pid: entry['pid'] as int,
            bundleId: entry['bundleId'] as String?,
          ),
        )
        .toList(growable: false);
  }

  /// Refuses to detach while a stream is still active or unfinalized.
  @override
  void dispose() {
    if (_busy ||
        _state.isActive ||
        _state.sourceAssetId != null ||
        _state.micAssetId != null) {
      throw const StorageFailure(
        'Finish meeting capture before closing its controller.',
      );
    }
    _channel.setMethodCallHandler(null);
    _disposed = true;
    unawaited(_finishedController.close());
    super.dispose();
  }
}
