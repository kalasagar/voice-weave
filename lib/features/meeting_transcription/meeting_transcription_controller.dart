import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../../core/audio.dart';
import '../../core/meeting.dart';
import '../../core_app/telemetry.dart';
import '../../dictation/saved_audio_transcriber.dart';
import '../../storage/encrypted_meeting_store.dart';
import '../meeting_capture/live_transcriber.dart';
import '../personalization/vocabulary_apply.dart';

/// Per-asset lifecycle while [MeetingTranscriptionController] works through
/// a meeting's finalized audio assets one at a time.
enum AssetTranscriptionState { pending, transcribing, done, failed, skipped }

class AssetTranscriptionProgress {
  const AssetTranscriptionProgress({
    required this.assetId,
    required this.sourceKind,
    required this.sourceLabel,
    required this.state,
    this.progress,
    this.error,
  });

  final String assetId;
  final String sourceKind;
  final String? sourceLabel;
  final AssetTranscriptionState state;

  /// Submitted-frame progress for the asset currently transcribing; null
  /// otherwise.
  final double? progress;
  final String? error;

  AssetTranscriptionProgress copyWith({
    AssetTranscriptionState? state,
    double? progress,
    String? error,
  }) {
    return AssetTranscriptionProgress(
      assetId: assetId,
      sourceKind: sourceKind,
      sourceLabel: sourceLabel,
      state: state ?? this.state,
      progress: progress ?? this.progress,
      error: error ?? this.error,
    );
  }
}

enum MeetingTranscriptionPhase { idle, running, done, error }

class MeetingTranscriptionState {
  const MeetingTranscriptionState({
    required this.phase,
    required this.assets,
    this.message,
    this.revisionId,
    this.disposition,
  });

  final MeetingTranscriptionPhase phase;
  final List<AssetTranscriptionProgress> assets;
  final String? message;
  final String? revisionId;
  final TranscriptRevisionDisposition? disposition;
}

/// Transcribes every finalized audio asset for one meeting, one job at a
/// time, and merges the results into a single transcript revision ordered
/// by real time across sources.
///
/// No voice identification is performed: speaker labels come only from each
/// asset's source kind/label ('You' for the microphone, `Far end (<app>)`
/// for the captured application audio).
class MeetingTranscriptionController extends ChangeNotifier {
  MeetingTranscriptionController(
    EncryptedMeetingStore store, {
    String modelId = 'parakeet-ultra',
    this.diarizeEnabled,
  }) : _store = store,
       _modelId = modelId,
       _transcriber = SavedAudioTranscriber(store);

  /// Whether to tell the people on the far-end track apart. Off or null: one
  /// "Them" label.
  final bool Function()? diarizeEnabled;

  /// How long the last speaker-separation took, for display and tuning.
  String? lastDiarizationNote;

  /// Audio already transcribed live during the call, by asset id. Used once:
  /// a later retry transcribes everything again.
  Map<String, LiveCommit> precomputed = const {};

  LiveCommit? _usableCommit(AudioAsset asset, Map<String, LiveCommit> from) {
    final c = from[asset.id];
    if (c == null || c.chunks <= 0 || c.segments.isEmpty) return null;
    if (c.frames > asset.frameCount || c.chunks > asset.nextSequence) {
      return null;
    }
    return c;
  }

  static const _assetPageLimit = 25;

  final EncryptedMeetingStore _store;
  final String _modelId;
  final SavedAudioTranscriber _transcriber;

  MeetingTranscriptionState _state = const MeetingTranscriptionState(
    phase: MeetingTranscriptionPhase.idle,
    assets: [],
  );
  bool _running = false;
  bool _cancelRequested = false;

  MeetingTranscriptionState get state => _state;
  bool get isRunning => _running;

  /// True once a transcription stop could not be confirmed; mirrors
  /// [SavedAudioTranscriber.stopUnconfirmed] so the view can keep the app
  /// open rather than retry into an unconfirmed native session.
  bool get stopUnconfirmed => _transcriber.stopUnconfirmed;

  /// Transcribes [meetingId]'s finalized audio, one asset at a time, and
  /// writes one merged transcript revision. Safe to call again after a
  /// partial failure: it re-lists and re-transcribes from scratch and
  /// writes a new revision (pending review if a current one already
  /// exists), rather than leaving any half-written state.
  Future<void> transcribeMeeting(String meetingId) async {
    if (_running) {
      return;
    }
    _running = true;
    _cancelRequested = false;
    final watch = Stopwatch()..start();
    var assetCount = 0;
    var assetsOk = 0;
    final live = precomputed;
    precomputed = const {};
    _set(
      const MeetingTranscriptionState(
        phase: MeetingTranscriptionPhase.running,
        assets: [],
        message: 'Looking for this meeting\'s saved audio.',
      ),
    );
    try {
      final assets = await _listFinalizedAssets(meetingId);
      assetCount = assets.length;
      if (assets.isEmpty) {
        _set(
          const MeetingTranscriptionState(
            phase: MeetingTranscriptionPhase.error,
            assets: [],
            message: 'No finished audio was found for this meeting.',
          ),
        );
        return;
      }

      var progress = [
        for (final asset in assets)
          AssetTranscriptionProgress(
            assetId: asset.id,
            sourceKind: asset.sourceKind,
            sourceLabel: asset.sourceLabel,
            state: AssetTranscriptionState.pending,
          ),
      ];
      _set(
        MeetingTranscriptionState(
          phase: MeetingTranscriptionPhase.running,
          assets: progress,
        ),
      );

      final collected = <_AssetTranscript>[];
      final remaining = <String>[];
      for (var index = 0; index < assets.length; index++) {
        if (_cancelRequested) {
          progress = [
            for (var j = 0; j < progress.length; j++)
              j < index
                  ? progress[j]
                  : progress[j].copyWith(
                      state: AssetTranscriptionState.skipped,
                    ),
          ];
          remaining.add('cancelled before all assets finished');
          break;
        }
        final asset = assets[index];
        void updateCurrent(
          AssetTranscriptionProgress Function(AssetTranscriptionProgress)
          update,
        ) {
          progress = [
            for (var j = 0; j < progress.length; j++)
              j == index ? update(progress[j]) : progress[j],
          ];
          _set(
            MeetingTranscriptionState(
              phase: MeetingTranscriptionPhase.running,
              assets: progress,
              message: 'Transcribing ${_sourceDescription(asset)}.',
            ),
          );
        }

        updateCurrent(
          (p) => p.copyWith(
            state: AssetTranscriptionState.transcribing,
            progress: 0,
          ),
        );
        try {
          // A long track can be cancelled when macOS signals memory pressure.
          // Wait for it to ease and try again before giving the track up.
          SavedAudioTranscription? attempt;
          Object? lastError;
          final commit = _usableCommit(asset, live);
          // Everything was transcribed during the call: nothing left to do.
          if (commit != null && commit.frames == asset.frameCount) {
            attempt = SavedAudioTranscription(
              assetId: asset.id,
              modelId: _modelId,
              text: commit.segments.map((s) => s.text).join(' '),
              duration: Duration(
                microseconds:
                    asset.frameCount * 1000000 ~/ asset.format.sampleRateHz,
              ),
              isPartial: asset.state == AudioAssetState.interrupted,
              segments: commit.segments,
              timingsEstimated: false,
            );
          }
          for (var tryNo = 0; tryNo < 3 && attempt == null; tryNo++) {
            if (tryNo > 0) {
              updateCurrent((p) => p.copyWith(progress: 0));
              await Future<void>.delayed(const Duration(seconds: 30));
              if (_cancelRequested) break;
            }
            try {
              attempt = await _transcriber.transcribe(
                assetId: asset.id,
                modelId: _modelId,
                startSequence: commit?.chunks ?? 0,
                startFrame: commit?.frames ?? 0,
                onProgress: (sent, total) {
                  if (total <= 0) return;
                  updateCurrent((p) => p.copyWith(progress: sent / total));
                },
              );
            } catch (e) {
              lastError = e;
              if (_transcriber.stopUnconfirmed) rethrow;
            }
          }
          if (attempt == null) throw lastError ?? StateError('cancelled');
          var result = attempt;
          // Join what was done live with the tail transcribed now.
          if (commit != null && commit.frames < asset.frameCount) {
            result = SavedAudioTranscription(
              assetId: asset.id,
              modelId: _modelId,
              text:
                  '${commit.segments.map((s) => s.text).join(' ')} ${result.text}'
                      .trim(),
              duration: Duration(
                microseconds:
                    asset.frameCount * 1000000 ~/ asset.format.sampleRateHz,
              ),
              isPartial: result.isPartial,
              segments: [...commit.segments, ...result.segments],
              timingsEstimated: result.timingsEstimated,
            );
          }
          final item = _AssetTranscript(asset: asset, result: result);
          if (asset.sourceKind != AudioSourceKind.microphone &&
              (diarizeEnabled?.call() ?? false)) {
            item.speakers = await _diarize(asset);
          }
          collected.add(item);
          assetsOk++;
          updateCurrent(
            (p) => p.copyWith(state: AssetTranscriptionState.done, progress: 1),
          );
        } catch (error) {
          final message = _message(error);
          remaining.add('${_sourceDescription(asset)}: $message');
          updateCurrent(
            (p) => p.copyWith(
              state: AssetTranscriptionState.failed,
              error: message,
            ),
          );
          if (_transcriber.stopUnconfirmed) {
            _set(
              MeetingTranscriptionState(
                phase: MeetingTranscriptionPhase.error,
                assets: progress,
                message:
                    'The local speech worker did not confirm shutdown. Keep '
                    'Voice Weave open; transcription cannot safely retry yet.',
              ),
            );
            return;
          }
        }
      }

      if (collected.isEmpty) {
        _set(
          MeetingTranscriptionState(
            phase: MeetingTranscriptionPhase.error,
            assets: progress,
            message: 'Nothing could be transcribed: ${remaining.join('; ')}',
          ),
        );
        return;
      }

      await _separateRoomSpeakers(collected);
      final segments = await _applyGlossary(_mergeSegments(collected));
      final revisionId = _randomId();
      final disposition = await _store.appendTranscriptRevision(
        meetingId: meetingId,
        revisionId: revisionId,
        modelId: _modelId,
        createdAt: DateTime.now().toUtc(),
        segments: segments,
      );

      // A retry exists to replace a poor transcript, so a newer one becomes
      // current at once. The older revision stays in history.
      var shown = disposition;
      if (disposition == TranscriptRevisionDisposition.pendingReview &&
          remaining.isEmpty) {
        try {
          final current = await _store.readCurrentTranscript(meetingId);
          if (current != null) {
            await _store.acceptTranscriptRevision(
              meetingId: meetingId,
              expectedRevisionId: current.id,
              revisionId: revisionId,
            );
            shown = TranscriptRevisionDisposition.current;
          }
        } catch (_) {
          // Left pending; the old transcript stays current.
        }
      }
      final summary = remaining.isEmpty
          ? (shown == TranscriptRevisionDisposition.pendingReview
                ? 'Transcript saved for review; an existing transcript is still current.'
                : 'Transcript saved.')
          : 'Saved with ${collected.length} of ${assets.length} assets. '
                'Remaining: ${remaining.join('; ')}';
      _set(
        MeetingTranscriptionState(
          phase: MeetingTranscriptionPhase.done,
          assets: progress,
          message: summary,
          revisionId: revisionId,
          disposition: shown,
        ),
      );
    } catch (error) {
      _set(
        MeetingTranscriptionState(
          phase: MeetingTranscriptionPhase.error,
          assets: _state.assets,
          message: _message(error),
        ),
      );
    } finally {
      _running = false;
      // Only a failed run is recorded: local transcription is verified.
      if (_state.phase != MeetingTranscriptionPhase.done) {
        Telemetry.instance.event(
          'pipeline.error',
          outcome: Telemetry.outcomeFailed,
          durationMs: watch.elapsedMilliseconds,
          meetingId: meetingId,
          counts: {'assets': assetCount, 'assets_ok': assetsOk},
          labels: {'stage': 'transcribe', 'engine': _modelId},
          error: _state.message,
          errorCode: 'transcribe_failed',
        );
      }
    }
  }

  /// Cancels the asset currently transcribing; assets already merged are
  /// not discarded, but the run stops before writing a revision for the
  /// remainder.
  Future<void> cancel() async {
    if (!_running) return;
    _cancelRequested = true;
    await _transcriber.cancel();
  }

  Future<List<AudioAsset>> _listFinalizedAssets(String meetingId) async {
    final registrations = <String>[];
    String? afterId;
    while (true) {
      final page = await _store.listAudioAssets(
        meetingId,
        limit: _assetPageLimit,
        afterId: afterId,
      );
      for (final registration in page.assets) {
        if (registration.state == AudioRegistrationState.ready) {
          registrations.add(registration.id);
        }
      }
      afterId = page.nextAfterId;
      if (afterId == null) break;
    }
    final finalized = <AudioAsset>[];
    for (final id in registrations) {
      try {
        final asset = await _store.inspectAudioAsset(id);
        if (asset.registrationState == AudioRegistrationState.ready &&
            asset.state != AudioAssetState.recording &&
            asset.frameCount > 0) {
          finalized.add(asset);
        }
      } on StorageFailure {
        // Unreadable asset: skip it rather than fail the whole meeting.
      }
    }
    return finalized;
  }

  /// Orders segments by real time across sources, using each asset's
  /// registration time as its timeline offset since sources do not share a
  /// single recorded start sample.
  List<TranscriptSegment> _mergeSegments(List<_AssetTranscript> collected) {
    final baseline = collected
        .map((c) => c.asset.registeredAt)
        .reduce((a, b) => a.isBefore(b) ? a : b);
    final merged = <TranscriptSegment>[];
    for (final item in collected) {
      final offset = item.asset.registeredAt.difference(baseline);
      final speaker = _speakerLabel(item.asset);
      final names = _speakerNames(item.speakers);
      final segments = item.result.segments.isEmpty
          ? [
              SavedAudioSegment(
                start: Duration.zero,
                end: item.result.duration,
                text: item.result.text,
              ),
            ]
          : item.result.segments;
      for (final segment in segments) {
        merged.add(
          TranscriptSegment(
            id: _randomId(),
            text: segment.text,
            start: offset + segment.start,
            end: offset + segment.end,
            speaker: names.isEmpty
                ? speaker
                : _speakerAt(item.speakers, names, segment, speaker),
          ),
        );
      }
    }
    final deduped = _dropEcho(merged);
    deduped.sort((a, b) => a.start.compareTo(b.start));
    return deduped;
  }

  /// Writes the user's vocabulary (names, products, jargon, and what they
  /// tend to be heard as) into the transcript, so the saved text, search and
  /// summaries all use the right spelling.
  Future<List<TranscriptSegment>> _applyGlossary(
    List<TranscriptSegment> segments,
  ) async {
    try {
      final terms = <VocabularyTerm>[];
      String? after;
      do {
        final page = await _store.listVocabularyTerms(
          limit: 25,
          afterId: after,
        );
        terms.addAll(page.terms);
        after = page.nextAfterId;
      } while (after != null && terms.length < 400);
      if (terms.isEmpty) return segments;
      return [
        for (final s in segments)
          TranscriptSegment(
            id: s.id,
            text: _replaceTerms(s.text, terms),
            start: s.start,
            end: s.end,
            speaker: s.speaker,
          ),
      ];
    } catch (_) {
      return segments; // The glossary is an improvement, never a blocker.
    }
  }

  static String _replaceTerms(String text, List<VocabularyTerm> terms) {
    final suggestions = applyVocabulary(text, terms);
    if (suggestions.isEmpty) return text;
    final out = StringBuffer();
    var cursor = 0;
    for (final s in suggestions) {
      if (s.start < cursor) continue;
      out
        ..write(text.substring(cursor, s.start))
        ..write(s.suggestedText);
      cursor = s.end;
    }
    return (out..write(text.substring(cursor))).toString();
  }

  static Set<String> _words(String text) => {
    for (final w in text.toLowerCase().split(RegExp(r'[^a-z0-9]+')))
      if (w.length > 2) w,
  };

  /// Without headphones the microphone also hears the call. A microphone line
  /// that overlaps a far-end line and says nearly the same words is that echo,
  /// not you speaking, so it is dropped.
  List<TranscriptSegment> _dropEcho(List<TranscriptSegment> all) {
    final far = [
      for (final s in all)
        if ((s.speaker ?? '').toLowerCase() != 'you') s,
    ];
    if (far.isEmpty) return all;
    return [
      for (final s in all)
        if ((s.speaker ?? '').toLowerCase() != 'you' || !_isEcho(s, far)) s,
    ];
  }

  bool _isEcho(TranscriptSegment mic, List<TranscriptSegment> far) {
    final mine = _words(mic.text);
    if (mine.length < 3) return false;
    for (final f in far) {
      final overlaps =
          f.start < mic.end + const Duration(seconds: 3) &&
          f.end > mic.start - const Duration(seconds: 3);
      if (!overlaps) continue;
      final theirs = _words(f.text);
      final common = mine.intersection(theirs).length;
      if (common / mine.length >= 0.6) return true;
    }
    return false;
  }

  /// A call where the far end never reached a track (everyone was in the
  /// room, or the call audio failed) leaves every voice on the microphone,
  /// all labelled "You". When the far-end tracks carry almost no speech, the
  /// microphone is separated into speakers as well.
  Future<void> _separateRoomSpeakers(List<_AssetTranscript> collected) async {
    if (!(diarizeEnabled?.call() ?? false)) return;
    int words(_AssetTranscript t) => t.result.text.trim().isEmpty
        ? 0
        : t.result.text.trim().split(RegExp(r'\s+')).length;
    final mics = [
      for (final t in collected)
        if (t.asset.sourceKind == AudioSourceKind.microphone) t,
    ];
    if (mics.isEmpty) return;
    final farWords = collected
        .where((t) => t.asset.sourceKind != AudioSourceKind.microphone)
        .fold<int>(0, (n, t) => n + words(t));
    final micWords = mics.fold<int>(0, (n, t) => n + words(t));
    // A short far-end snippet next to a long microphone track means the call
    // audio was missing, not that the other side said little.
    if (micWords < 60 || farWords * 10 >= micWords) return;
    for (final t in mics) {
      t.speakers = await _diarize(t.asset);
    }
  }

  /// Speaker ids in order of first appearance, as "Speaker 1", "Speaker 2"...
  /// Empty when fewer than two distinct speakers were found, so a one-voice
  /// track keeps its plain label.
  Map<String, String> _speakerNames(List<SavedAudioSegment> spans) {
    final order = <String>[];
    for (final s in spans) {
      if (!order.contains(s.text)) order.add(s.text);
    }
    if (order.length < 2) return const {};
    return {for (final (i, id) in order.indexed) id: 'Speaker ${i + 1}'};
  }

  /// The speaker whose span overlaps [segment] the most; [fallback] if none.
  String _speakerAt(
    List<SavedAudioSegment> spans,
    Map<String, String> names,
    SavedAudioSegment segment,
    String fallback,
  ) {
    final best = <String, int>{};
    for (final s in spans) {
      final overlap =
          (s.end < segment.end ? s.end : segment.end) -
          (s.start > segment.start ? s.start : segment.start);
      if (overlap > Duration.zero) {
        best[s.text] = (best[s.text] ?? 0) + overlap.inMilliseconds;
      }
    }
    if (best.isEmpty) return fallback;
    final top = best.entries.reduce((a, b) => a.value >= b.value ? a : b);
    return names[top.key] ?? fallback;
  }

  /// Runs the offline diarizer over one asset. Any failure leaves the track
  /// with its single label: speaker separation never costs a transcript.
  Future<List<SavedAudioSegment>> _diarize(AudioAsset asset) async {
    final started = DateTime.now();
    Object? failure;
    // Speaker separation has failed once in a while for no lasting reason (a
    // busy model runtime, a locked database), so it gets a second attempt.
    for (var attempt = 1; attempt <= 2; attempt++) {
      try {
        final result = await _transcriber.transcribe(
          assetId: asset.id,
          modelId: 'speaker-diarizer',
        );
        final seconds =
            DateTime.now().difference(started).inMilliseconds / 1000;
        final speakers = _speakerNames(result.segments).length;
        lastDiarizationNote =
            '$speakers speakers in ${seconds.toStringAsFixed(1)} s';
        Telemetry.instance.event(
          'transcribe.diarize',
          outcome: Telemetry.outcomeOk,
          durationMs: DateTime.now().difference(started).inMilliseconds,
          counts: {'speakers': speakers, 'attempt': attempt},
          labels: {'track': asset.sourceKind},
        );
        return result.segments;
      } catch (e) {
        failure = e;
        if (attempt == 1)
          await Future<void>.delayed(const Duration(seconds: 8));
      }
    }
    lastDiarizationNote = 'speaker separation skipped: $failure';
    Telemetry.instance.event(
      'transcribe.diarize',
      outcome: Telemetry.outcomeFailed,
      durationMs: DateTime.now().difference(started).inMilliseconds,
      labels: {'track': asset.sourceKind},
      error: failure,
    );
    return const [];
  }

  String _speakerLabel(AudioAsset asset) {
    if (asset.sourceKind == AudioSourceKind.microphone) return 'You';
    // Everyone on the call arrives on one track, so they share one label.
    return 'Them';
  }

  String _sourceDescription(AudioAsset asset) =>
      asset.sourceKind == AudioSourceKind.microphone
      ? 'your microphone'
      : (asset.sourceLabel ?? 'the other app');

  String _randomId() {
    final random = Random.secure();
    return List<int>.generate(
      16,
      (_) => random.nextInt(256),
    ).map((byte) => byte.toRadixString(16).padLeft(2, '0')).join();
  }

  void _set(MeetingTranscriptionState state) {
    _state = state;
    notifyListeners();
  }
}

String _message(Object error) {
  if (error is StorageFailure) return error.message;
  if (error is PlatformException) {
    return error.message ?? 'The local operation could not be completed.';
  }
  return 'The local operation could not be completed. Keep the saved audio.';
}

class _AssetTranscript {
  _AssetTranscript({required this.asset, required this.result});

  List<SavedAudioSegment> speakers = const [];

  final AudioAsset asset;
  final SavedAudioTranscription result;
}
