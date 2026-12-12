import 'dart:async';
import 'dart:math';

import '../../core/evidence.dart';
import '../../core/follow_up.dart';
import '../../core/meeting.dart';
import '../../core_app/telemetry.dart';
import '../../storage/encrypted_meeting_store.dart';
import 'mcp_data.dart';
import 'mcp_views.dart';

/// The write tools. They only add or re-label: no tool deletes, overwrites
/// or sends. Each is logged by the host without its content.
class McpWriteTools {
  McpWriteTools(this.s, this.d, this.note);

  final McpServices s;
  final McpData d;

  /// Records a content-free line about the last change, for GetStatus.
  final void Function(String) note;

  static const _statuses = {'open', 'mine', 'followup', 'done', 'dropped'};
  static const _proposalWindow = Duration(minutes: 10);
  static const _proposalsPerWindow = 30;
  static const _maxNoteChars = 10000;

  final _proposals = <DateTime>[];
  static final _random = Random.secure();

  bool handles(String name) => const {
    'ProposeCommitment',
    'SetCommitmentStatus',
    'AddNote',
    'RequestSummary',
  }.contains(name);

  Future<String> call(String name, Map<String, Object?> a) async {
    try {
      return switch (name) {
        'ProposeCommitment' => await _propose(a),
        'SetCommitmentStatus' => await _setStatus(a),
        'AddNote' => await _addNote(a),
        'RequestSummary' => await _requestSummaryLogged(a),
        _ => throw McpToolError('Voice Weave has no write tool "$name".'),
      };
    } on StorageFailure catch (e) {
      throw McpToolError(
        '${e.message} Nothing was changed by this call; check the result '
        'with the matching read tool before trying again.',
      );
    }
  }

  static String _norm(String t) =>
      t.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), ' ').trim();

  Future<String> _propose(Map<String, Object?> a) async {
    final m = await d.meeting(a['meeting_id']);
    final text = '${a['text'] ?? ''}'.trim();
    final quote = '${a['quote'] ?? ''}'.trim();
    final owner = '${a['owner'] ?? ''}'.trim();
    if (text.isEmpty || text.length > 300) {
      throw McpToolError(
        'text must be a short statement of the commitment (up to 300 '
        'characters), e.g. "Priya will send the deck".',
      );
    }
    if (quote.isEmpty) {
      throw McpToolError(
        'quote is required: copy the exact words from the transcript '
        'line (see GetTranscript or Search).',
      );
    }
    if (owner.length > 80) {
      throw McpToolError('owner must be a name of up to 80 characters.');
    }
    final now = DateTime.now();
    _proposals.removeWhere((t) => now.difference(t) > _proposalWindow);
    if (_proposals.length >= _proposalsPerWindow) {
      final wait = _proposalWindow - now.difference(_proposals.first);
      throw McpToolError(
        'Too many proposals just now (the limit protects the user\'s '
        'Inbox from a flood). Wait about ${wait.inMinutes + 1} minute(s), '
        'then continue.',
      );
    }
    final t = await s.store.readCurrentTranscript(m.id);
    final segs = t?.segments ?? const <TranscriptSegment>[];
    if (t == null || segs.isEmpty) {
      throw McpToolError(
        '"${m.title}" has no transcript text, so the quote cannot be '
        'checked and nothing was proposed.',
      );
    }
    int? line;
    if (a['line'] != null) {
      line = int.tryParse('${a['line']}');
      if (line == null || line < 0 || line >= segs.length) {
        throw McpToolError(
          'There is no line ${a['line']} in that transcript (it has '
          '${segs.length} lines, counted from 0). Use a line from '
          'GetTranscript, or omit line.',
        );
      }
      if (!segs[line].text.contains(quote)) {
        throw McpToolError(
          'That quote is not word for word in line $line, so nothing was '
          'proposed. Copy it exactly from GetTranscript. A quote must sit '
          'inside one line.',
        );
      }
    } else {
      final i = segs.indexWhere((sg) => sg.text.contains(quote));
      if (i < 0) {
        throw McpToolError(
          'That quote is not word for word in any single line of the '
          'transcript, so nothing was proposed. Copy it exactly from '
          'GetTranscript; a quote must sit inside one line.',
        );
      }
      line = i;
    }
    final snap = await d.snapshot(fresh: true);
    final key = _norm(text);
    for (final c in snap.byMeeting[m.id] ?? const <CommitRow>[]) {
      if (_norm(c.item.text) == key) {
        throw McpToolError(
          'This meeting already has that commitment (id ${c.item.id}, status '
          '${c.item.status}), so nothing was added. Use '
          'SetCommitmentStatus to change it.',
        );
      }
    }
    final seg = segs[line];
    final at = seg.text.indexOf(quote);
    final id = List.generate(
      16,
      (_) => _random.nextInt(256),
    ).map((b) => b.toRadixString(16).padLeft(2, '0')).join();
    _proposals.add(now);
    try {
      await s.store.createFollowUpItem(
        FollowUpItem(
          id: id,
          kind: FollowUpKind.commitment,
          text: text,
          status: 'proposed',
          version: 0,
          createdAt: now,
          updatedAt: now,
          owner: owner.isEmpty ? null : owner,
        ),
      );
      await s.store.addFollowUpItemSource(
        itemId: id,
        expectedVersion: 0,
        reference: SourceReference(
          meetingId: m.id,
          revisionId: t.id,
          segmentId: seg.id,
          startOffset: at,
          endOffset: at + quote.length,
          quote: quote,
        ),
        updatedAt: now,
      );
    } catch (_) {
      _proposals.remove(now);
      throw McpToolError(
        'The commitment could not be saved. It may exist without its '
        'source; check ListCommitments with status proposed for meeting '
        '${m.id} before trying again.',
      );
    }
    d.invalidate();
    note('ProposeCommitment at ${isoLocal(DateTime.now())}');
    unawaited(s.onChanged());
    return objectJson({
      'proposed': true,
      'id': id,
      'status': 'proposed',
      'meeting_id': m.id,
      'line': line,
      'next':
          'It is in the user\'s Inbox to accept or reject. Do not treat it '
          'as accepted.',
    });
  }

  Future<String> _setStatus(Map<String, Object?> a) async {
    final id = '${a['id'] ?? ''}'.trim();
    final status = '${a['status'] ?? ''}'.trim();
    if (!_statuses.contains(status)) {
      throw McpToolError(
        'status "$status" is not one of open, mine, followup, done or '
        'dropped.',
      );
    }
    for (var attempt = 0; attempt < 2; attempt++) {
      final snap = await d.snapshot(fresh: attempt > 0);
      var row = snap.commitment(id);
      if (row == null && attempt == 0) {
        row = (await d.snapshot(fresh: true)).commitment(id);
      }
      if (row == null) {
        throw McpToolError(
          'No commitment has the id "$id". Ids come from ListCommitments; '
          'copy one exactly.',
        );
      }
      final item = row.item;
      if (item.status == status) {
        return objectJson({
          'changed': false,
          'id': id,
          'status': status,
          'note': 'It already had that status; nothing was changed.',
        });
      }
      try {
        await s.store.updateFollowUpItem(
          id: item.id,
          expectedVersion: item.version,
          text: item.text,
          status: status,
          owner: item.owner,
          dueAt: item.dueAt,
          updatedAt: DateTime.now().toUtc(),
        );
      } on StorageFailure {
        // The user changed it in the app since the snapshot: read again once.
        if (attempt == 0) {
          d.invalidate();
          continue;
        }
        throw McpToolError(
          'The commitment changed in the app while this call ran, so '
          'nothing was changed. Read it again with GetCommitment and '
          'retry if you still want the change.',
        );
      }
      d.invalidate();
      note('SetCommitmentStatus at ${isoLocal(DateTime.now())}');
      unawaited(s.onChanged());
      return objectJson({
        'changed': true,
        'id': id,
        'previous_status': item.status,
        'status': status,
        'undo':
            'Call SetCommitmentStatus with status "${item.status == 'proposed' ? 'open' : item.status}"'
            '${item.status == 'proposed' ? ' (a proposed item cannot be restored to proposed)' : ''}.',
      });
    }
    throw McpToolError('The commitment could not be changed. Try again.');
  }

  Future<String> _addNote(Map<String, Object?> a) async {
    final m = await d.meeting(a['meeting_id']);
    final text = '${a['text'] ?? ''}'.trim();
    if (text.isEmpty) {
      throw McpToolError('text is empty. Give the note to append.');
    }
    if (text.length > _maxNoteChars) {
      throw McpToolError(
        'text is too long for one note. Split it into several AddNote '
        'calls.',
      );
    }
    final safe = text.replaceAllMapped(
      RegExp(r'^AI summary', multiLine: true),
      (x) => ' ${x.group(0)}',
    );
    final existing = await s.store.readMeetingNotes(m.id);
    final n = DateTime.now();
    String two(int v) => v.toString().padLeft(2, '0');
    final stamp =
        '${n.year}-${two(n.month)}-${two(n.day)} ${two(n.hour)}:${two(n.minute)}';
    final block = '## Copilot ($stamp)\n$safe';
    try {
      await s.store.saveNotes(
        m.id,
        existing.isEmpty ? block : '$existing\n\n$block',
        expectedNotes: existing,
      );
    } on StorageFailure {
      throw McpToolError(
        'The notes changed while this call ran, so nothing was appended. '
        'Try AddNote again.',
      );
    }
    d.invalidate();
    note('AddNote at ${isoLocal(DateTime.now())}');
    unawaited(s.onChanged());
    return objectJson({
      'added': true,
      'meeting_id': m.id,
      'heading': '## Copilot ($stamp)',
      'note':
          'Appended under its own heading; existing notes were not changed. '
          'This server cannot remove it.',
    });
  }

  /// RequestSummary is not yet proven in use, so its outcome is recorded.
  /// Refusals keep a code only: their text can quote a meeting title.
  Future<String> _requestSummaryLogged(Map<String, Object?> a) async {
    final watch = Stopwatch()..start();
    final id = a['meeting_id'] is String ? a['meeting_id'] as String : null;
    try {
      final result = await _requestSummary(a);
      Telemetry.instance.event(
        'mcp.request_summary',
        outcome: Telemetry.outcomeStarted,
        durationMs: watch.elapsedMilliseconds,
        meetingId: id,
        labels: {'template': '${a['template_id'] ?? 'default'}'},
      );
      return result;
    } on McpToolError catch (e) {
      final m = e.message;
      Telemetry.instance.event(
        'mcp.request_summary',
        outcome: Telemetry.outcomeFailed,
        durationMs: watch.elapsedMilliseconds,
        meetingId: id,
        errorCode: m.contains('already running')
            ? 'busy'
            : m.contains('no transcript')
            ? 'no_transcript'
            : m.startsWith('No template')
            ? 'unknown_template'
            : m.contains('still starting')
            ? 'app_starting'
            : m.startsWith('No meeting') || m.startsWith('meeting_id')
            ? 'bad_meeting_id'
            : 'refused',
      );
      rethrow;
    } catch (e) {
      Telemetry.instance.event(
        'mcp.request_summary',
        outcome: Telemetry.outcomeFailed,
        durationMs: watch.elapsedMilliseconds,
        meetingId: id,
        error: e,
      );
      rethrow;
    }
  }

  Future<String> _requestSummary(Map<String, Object?> a) async {
    final m = await d.meeting(a['meeting_id']);
    final autopilot = s.autopilot();
    final settings = s.settings();
    if (autopilot == null || settings == null) {
      throw McpToolError(
        'Voice Weave is still starting. Try again in a few seconds.',
      );
    }
    if (autopilot.isBusy) {
      throw McpToolError(
        'A summary job is already running (${autopilot.status.stage.name}). '
        'Only one runs at a time; check GetStatus and call again when '
        'summary_job.busy is false. Nothing was queued.',
      );
    }
    final stats = await d.stats(m.id);
    if (!stats.hasTranscript) {
      throw McpToolError(
        '"${m.title}" has no transcript text to summarize, so nothing was '
        'queued. GetMeeting shows its status.',
      );
    }
    final wanted = '${a['template_id'] ?? ''}'.trim();
    var template = settings.template;
    if (wanted.isNotEmpty) {
      final found = settings.templates.where((t) => t.id == wanted);
      if (found.isEmpty) {
        throw McpToolError(
          'No template has the id "$wanted". Ids come from ListTemplates.',
        );
      }
      template = found.first;
    }
    unawaited(
      autopilot
          .rerun(
            meetingId: m.id,
            title: m.title,
            startedAt: m.startedAt,
            template: template,
          )
          .whenComplete(() async {
            final failed = autopilot.status.stage.name == 'error';
            Telemetry.instance.event(
              'mcp.request_summary_done',
              outcome: failed ? Telemetry.outcomeFailed : Telemetry.outcomeOk,
              meetingId: m.id,
              error: failed ? autopilot.status.message : null,
              errorCode: failed ? 'summary_failed' : null,
            );
            d.invalidate();
            await s.onChanged();
          }),
    );
    note('RequestSummary at ${isoLocal(DateTime.now())}');
    return objectJson({
      'queued': true,
      'meeting_id': m.id,
      'template': template.name,
      'next':
          'The summary job runs in the app. Check GetStatus (summary_job) or '
          'call GetSummary in a few minutes. If it fails, GetStatus shows the '
          'reason.',
    });
  }
}
