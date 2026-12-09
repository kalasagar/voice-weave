import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../../core/follow_up.dart';
import '../../storage/encrypted_meeting_store.dart';
import '../intelligence/ai_settings.dart';
import '../intelligence/local_model_client.dart';
import '../intelligence/meeting_intelligence.dart';
import '../intelligence/meeting_prefs.dart';
import '../../core_app/dev_flags.dart';
import '../intelligence/summary_templates.dart';
import '../meeting_transcription/meeting_transcription_controller.dart';
import '../memory/memory_controller.dart';

enum AutopilotStage { idle, transcribing, summarizing, done, error }

class AutopilotStatus {
  const AutopilotStatus(this.stage, [this.message]);

  final AutopilotStage stage;
  final String? message;
}

/// Runs the steps after a recording with no clicks: transcribe, then write
/// an AI summary into the meeting's notes, then open the meeting.
///
/// A failed step stays visible in [status] and the audio and transcript are
/// kept, so the user can retry from the meeting screen.
class MeetingAutopilot extends ChangeNotifier {
  MeetingAutopilot({
    required EncryptedMeetingStore store,
    required MeetingTranscriptionController transcription,
    required MemoryController memory,
    required AiSettings settings,
  }) : _store = store,
       _transcription = transcription,
       _memory = memory,
       _settings = settings;

  static const _channel = MethodChannel('voiceweave/dictation');

  final EncryptedMeetingStore _store;
  final MeetingTranscriptionController _transcription;
  final MemoryController _memory;
  final AiSettings _settings;
  AutopilotStatus _status = const AutopilotStatus(AutopilotStage.idle);
  bool _running = false;

  /// True when the last failure was a temporary one (memory pressure), so
  /// the queue should wait and try again instead of giving up.
  bool lastFailureRetryable = false;

  static bool looksLikeMemoryPressure(String? text) =>
      text != null &&
      RegExp(r'memory.{0,12}pressure', caseSensitive: false).hasMatch(text);

  bool get isBusy => _running;

  /// Commitments proposed by the last run, for the "ready" message.
  int lastCommitmentCount = 0;
  ({String meetingId, String title, DateTime startedAt})? _last;

  AutopilotStatus get status => _status;

  void _set(AutopilotStage stage, [String? message]) {
    _status = AutopilotStatus(stage, message);
    notifyListeners();
  }

  Future<bool> _memoryNormal() async {
    try {
      return await _channel.invokeMethod<bool>('memoryPressureNormal') ?? false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  /// Runs the whole chain again for the last meeting after a failure.
  Future<void> retryLast() async {
    final last = _last;
    if (last == null) return;
    await run(
      meetingId: last.meetingId,
      title: last.title,
      startedAt: last.startedAt,
    );
  }

  /// Returns true when every step finished.
  Future<bool> run({
    required String meetingId,
    required String title,
    required DateTime startedAt,
  }) async {
    if (_running) {
      lastFailureRetryable = true;
      return false;
    }
    _running = true;
    lastFailureRetryable = false;
    var ok = false;
    _last = (meetingId: meetingId, title: title, startedAt: startedAt);
    try {
      _set(AutopilotStage.transcribing, 'Transcribing the recording…');
      await _transcription.transcribeMeeting(meetingId);
      final transcription = _transcription.state;
      if (transcription.phase != MeetingTranscriptionPhase.done) {
        final why =
            transcription.message ?? 'The recording could not be transcribed.';
        lastFailureRetryable = looksLikeMemoryPressure(why);
        _set(AutopilotStage.error, why);
        return false;
      }
      await _openMeeting(meetingId, title, startedAt);
      if (!_settings.autoProcessMeetings) {
        _set(AutopilotStage.done, 'Transcript ready.');
        return true;
      }
      _set(
        AutopilotStage.summarizing,
        'Writing the summary with ${_settings.explainProvider}…',
      );
      final template = _settings.template;
      final summary = await _generate(
        (intelligence) => intelligence.summarize(
          meetingId,
          templateInstructions: template.instructions,
        ),
      );
      await _appendToNotes(meetingId, summary, template);
      title = await _autoTitle(meetingId, title);
      await _openMeeting(meetingId, title, startedAt);
      _set(AutopilotStage.summarizing, 'Finding commitments…');
      final followUpOk = await _createFollowUps(
        meetingId,
        title,
        summary,
        withDraft: false,
      );
      await _openMeeting(meetingId, title, startedAt);
      _set(
        AutopilotStage.done,
        followUpOk
            ? 'Transcript, summary, commitments and follow-up draft are ready.'
            : 'Transcript and summary are ready. The follow-up draft failed; '
                  'open the meeting to retry.',
      );
      ok = true;
    } on LocalModelFailure catch (e) {
      lastFailureRetryable =
          e.kind == LocalModelFailureKind.memoryPressure ||
          looksLikeMemoryPressure(e.message);
      _set(AutopilotStage.error, 'The summary failed: ${e.message}');
    } on MeetingIntelligenceFailure catch (e) {
      lastFailureRetryable = looksLikeMemoryPressure(e.message);
      _set(AutopilotStage.error, 'The summary failed: ${e.message}');
    } on StorageFailure catch (e) {
      lastFailureRetryable = looksLikeMemoryPressure(e.message);
      _set(AutopilotStage.error, e.message);
    } catch (_) {
      _set(AutopilotStage.error, 'Something went wrong after recording.');
    } finally {
      _running = false;
    }
    return ok;
  }

  /// Summarizes an already-transcribed meeting again with [template], adds
  /// the result to the meeting's notes and proposes its action items.
  Future<void> rerun({
    required String meetingId,
    required String title,
    required DateTime startedAt,
    required SummaryTemplate template,
    String? newInstruction,
  }) async {
    if (_running) return;
    _running = true;
    try {
      if (newInstruction != null && newInstruction.trim().isNotEmpty) {
        await MeetingPrefs.addInstruction(meetingId, newInstruction.trim());
      }
      final history = await MeetingPrefs.instructionsFor(meetingId);
      final instructions = history.isEmpty
          ? template.instructions
          : '${template.instructions}\nThe reader has also given these '
                'instructions for this meeting, oldest first; follow all of '
                'them and let the latest win where they conflict:\n'
                '${[for (final (i, h) in history.indexed) '${i + 1}. $h'].join('\n')}';
      _set(AutopilotStage.summarizing, 'Writing "${template.name}"…');
      final summary = await _generate(
        (intelligence) => intelligence.summarize(
          meetingId,
          templateInstructions: instructions,
        ),
      );
      await _appendToNotes(meetingId, summary, template);
      await _createFollowUps(meetingId, title, summary, withDraft: false);
      await _openMeeting(meetingId, title, startedAt);
      _set(AutopilotStage.done, '"${template.name}" summary is ready.');
    } on LocalModelFailure catch (e) {
      _set(AutopilotStage.error, 'The summary failed: ${e.message}');
    } on MeetingIntelligenceFailure catch (e) {
      _set(AutopilotStage.error, 'The summary failed: ${e.message}');
    } on StorageFailure catch (e) {
      _set(AutopilotStage.error, e.message);
    } catch (_) {
      _set(AutopilotStage.error, 'The summary could not be written.');
    } finally {
      _running = false;
    }
  }

  /// Finds commitments for a meeting that already has a transcript, without
  /// rewriting its summary. Used for meetings processed before extraction.
  Future<int> findCommitments(String meetingId) async {
    final page = await _store.listMeetings(limit: 25);
    final meeting = page.meetings.where((m) => m.id == meetingId).firstOrNull;
    final summary = IntelligenceResult(
      text: '',
      modelId: '',
      windowed: false,
      unsupportedClaimCount: 0,
      sources: const [],
    );
    await _createFollowUps(
      meetingId,
      meeting?.title ?? 'Meeting',
      summary,
      withDraft: false,
    );
    return lastCommitmentCount;
  }

  bool _backfilling = false;

  /// Walks meetings that have a transcript but still the placeholder title
  /// and, for up to [limit] of them, writes a title and finds commitments if
  /// none exist. One at a time, in the background; never blocks a live run.
  Future<void> backfill({int limit = 5}) async {
    void trace(String m) {
      if (DevFlags.enabled) {
        File('/tmp/vw-backfill.log')
            .writeAsStringSync('$m\n', mode: FileMode.append);
      }
    }

    trace('start backfilling=$_backfilling running=$_running');
    if (_backfilling || _running) return;
    _backfilling = true;
    try {
      final page = await _store.listMeetings(limit: 25);
      var done = 0;
      for (final meeting in page.meetings) {
        if (done >= limit || _running) break;
        final revision = await _store.readCurrentTranscript(meeting.id);
        trace('meeting ${meeting.id} segments=${revision?.segments.length}');
        if (revision == null || revision.segments.isEmpty) continue;
        final impact = await _store.meetingFollowUpImpact(meeting.id, limit: 1);
        final needsTitle = meeting.title == 'Meeting';
        final needsCommitments = impact.items.isEmpty;
        if (!needsTitle && !needsCommitments) continue;
        done++;
        try {
          if (needsTitle) await _autoTitle(meeting.id, meeting.title);
          if (needsCommitments) await findCommitments(meeting.id);
        } catch (e) {
          // One meeting failing must not stop the others.
          if (DevFlags.enabled) {
            File(
              '/tmp/vw-backfill.log',
            ).writeAsStringSync('${meeting.id}: $e\n', mode: FileMode.append);
          }
        }
      }
      if (done > 0) await _memory.refreshMeetings();
    } catch (_) {
      // Backfill is best effort.
    } finally {
      _backfilling = false;
      notifyListeners();
    }
  }

  /// Replaces the placeholder "Meeting" title with a model-written one. Any
  /// failure keeps the old title; the title is never worth failing the run.
  Future<String> _autoTitle(String meetingId, String current) async {
    if (current != 'Meeting') return current;
    try {
      final result = await _generate<String?>(
        (intelligence) => intelligence.suggestTitle(meetingId),
      );
      if (result == null) return current;
      await _store.renameMeeting(meetingId, result);
      return result;
    } catch (_) {
      return current;
    }
  }

  /// Saves each cited action item as a *proposed* commitment (the user
  /// accepts or rejects it), then optionally a follow-up draft grounded in
  /// the transcript. Returns false if something failed; the summary and any
  /// commitments already saved are kept.
  Future<bool> _createFollowUps(
    String meetingId,
    String title,
    IntelligenceResult summary, {
    required bool withDraft,
  }) async {
    final now = DateTime.now();
    try {
      // A dedicated pass finds commitments; the summary's action items are
      // the fallback if it fails.
      List<IntelligenceClaim> claims;
      try {
        claims = (await _generate(
          (intelligence) => intelligence.extractCommitments(meetingId),
        )).claims;
      } catch (e) {
        if (DevFlags.enabled) {
          File('/tmp/vw-backfill.log')
              .writeAsStringSync('extract failed: $e\n', mode: FileMode.append);
        }
        claims = [
          for (final c in summary.claims)
            if (c.label == 'action_items') c,
        ];
      }
      final existing = <String>{};
      try {
        final page = await _store.meetingFollowUpImpact(meetingId, limit: 25);
        existing.addAll(
          page.items.map((i) => i.item.text.trim().toLowerCase()),
        );
      } catch (_) {
        // Without the list, duplicates are possible but nothing is lost.
      }
      lastCommitmentCount = 0;
      if (DevFlags.enabled) {
        File('/tmp/vw-backfill.log').writeAsStringSync(
          'claims for $meetingId: ${claims.length}\n',
          mode: FileMode.append,
        );
      }
      for (final claim in claims.where((c) => c.sources.isNotEmpty)) {
        if (!existing.add(claim.text.trim().toLowerCase())) continue;
        lastCommitmentCount++;
        final id = _newId();
        await _store.createFollowUpItem(
          FollowUpItem(
            id: id,
            kind: FollowUpKind.commitment,
            text: claim.text,
            status: 'proposed',
            version: 0,
            createdAt: now,
            updatedAt: now,
          ),
        );
        var version = 0;
        for (final source in claim.sources) {
          version = await _store.addFollowUpItemSource(
            itemId: id,
            expectedVersion: version,
            reference: source,
            updatedAt: now,
          );
        }
      }
      if (!withDraft) return true;
      final draftId = _newId();
      await _store.createFollowUpItem(
        FollowUpItem(
          id: draftId,
          kind: FollowUpKind.draft,
          text: 'Follow-up: $title',
          status: 'draft',
          version: 0,
          createdAt: now,
          updatedAt: now,
        ),
      );
      await _generate(
        (intelligence) => intelligence.draftFollowUp(
          meetingId: meetingId,
          itemId: draftId,
          instructions:
              'Write a short follow-up message to the attendees. Recap '
              'decisions and list action items. Name an owner or date only '
              'if the transcript states it.',
          suggestionId: _newId(),
          createdAt: now,
        ),
      );
      return true;
    } catch (_) {
      return false;
    }
  }

  static final _random = Random.secure();

  static String _newId() => List<int>.generate(
    16,
    (_) => _random.nextInt(256),
  ).map((b) => b.toRadixString(16).padLeft(2, '0')).join();

  Future<T> _generate<T>(
    Future<T> Function(MeetingIntelligence) operation,
  ) async {
    final healthy = await _memoryNormal();
    var fellBack = false;
    for (final forceLocal in [false, true]) {
      if (forceLocal && !_settings.copilotUsable) break;
      final client = _settings.newClient(
        isMemoryHealthy: () => healthy,
        forceLocal: forceLocal,
      );
      try {
        final result = await operation(
          MeetingIntelligence(store: _store, modelClient: client),
        );
        return fellBack && result is IntelligenceResult
            ? IntelligenceResult(
                text: result.text,
                modelId: '${result.modelId} (Copilot was unavailable)',
                windowed: result.windowed,
                unsupportedClaimCount: result.unsupportedClaimCount,
                sources: result.sources,
                claims: result.claims,
              ) as T
            : result;
      } on LocalModelFailure catch (e) {
        final retryable =
            !forceLocal &&
            _settings.copilotUsable &&
            (e.kind == LocalModelFailureKind.timeout ||
                e.kind == LocalModelFailureKind.unavailable ||
                e.kind == LocalModelFailureKind.badResponse);
        if (!retryable) rethrow;
        fellBack = true;
      } finally {
        client.dispose();
      }
    }
    throw const LocalModelFailure(
      LocalModelFailureKind.unavailable,
      'No model answered.',
    );
  }

  Future<void> _appendToNotes(
    String meetingId,
    IntelligenceResult r,
    SummaryTemplate template,
  ) async {
    final existing = await _store.readMeetingNotes(meetingId);
    final stamp = DateTime.now().toIso8601String().substring(0, 16);
    final dropped = r.unsupportedClaimCount == 0
        ? ''
        : ' · ${r.unsupportedClaimCount} unverified point(s) left out';
    final body = r.text.trim().isEmpty
        ? 'No points could be verified against the transcript.'
        : r.text.trim();
    final block =
        'AI summary — ${template.name} ($stamp · ${r.modelId}$dropped)\n$body';
    await _store.saveNotes(
      meetingId,
      existing.isEmpty ? block : '$existing\n\n$block',
      expectedNotes: existing,
    );
  }

  Future<void> _openMeeting(
    String meetingId,
    String title,
    DateTime startedAt,
  ) async {
    await _memory.refreshMeetings();
    await _memory.openMeeting(
      meetingId: meetingId,
      title: title,
      startedAt: startedAt,
    );
  }
}
