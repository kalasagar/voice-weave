import 'dart:async';
import 'dart:convert';

import '../../core/meeting.dart';
import '../../core/follow_up.dart';
import '../../storage/encrypted_meeting_store.dart';
import '../meeting_capture/meeting_capture_controller.dart';
import 'mcp_data.dart';
import 'mcp_tool_defs.dart';
import 'mcp_views.dart';

const _finished = {'done', 'dropped'};

/// What this server cannot do. Shown by VoiceWeaveGetStatus; kept in one place so the
/// answer never contradicts the tool list.
const mcpCannotDo = [
  'Read or return audio.',
  'Delete a meeting, commitment, note or dictation.',
  'Send anything anywhere (no email, chat or upload).',
  'Start, stop or pause a recording.',
  'Edit or remove existing notes or transcripts.',
];

/// A commitment as one answer row, with its first source quote and line.
Future<Map<String, Object?>> commitmentRow(
  McpData d,
  CommitRow c, {
  bool withSource = true,
}) async {
  final i = c.item;
  String? quote;
  int? line;
  if (withSource) {
    final src = await d.sources(i.id, max: 1);
    if (src.isNotEmpty) {
      quote = src.first.quote;
      line = await d.lineOf(src.first);
    }
  }
  return {
    'id': i.id,
    'text': i.text,
    'owner': i.owner,
    'status': i.status,
    'age_days': DateTime.now().difference(i.createdAt).inDays,
    'created_at': isoLocal(i.createdAt),
    'due': i.dueAt == null ? null : isoLocal(i.dueAt!),
    'meeting': {'id': c.meeting.id, 'title': c.meeting.title},
    'quote': quote,
    'line': line,
  };
}

bool _overdue(FollowUpItem i, DateTime now) =>
    i.dueAt != null && i.dueAt!.isBefore(now) && !_finished.contains(i.status);

/// The read tools. Each returns the text of one MCP answer or throws a
/// [McpToolError].
class McpReadTools {
  McpReadTools(this.s, this.d, this.selection, this.lastNote);

  final McpServices s;
  final McpData d;
  final McpSelection? Function() selection;

  /// A line about the last write or summary job, for VoiceWeaveGetStatus.
  final String? Function() lastNote;

  bool handles(String name) => const {
    'VoiceWeaveGetStatus',
    'VoiceWeaveListMeetings',
    'VoiceWeaveGetMeeting',
    'VoiceWeaveGetSummary',
    'VoiceWeaveGetTranscript',
    'VoiceWeaveSearch',
    'VoiceWeaveListCommitments',
    'VoiceWeaveGetCommitment',
    'VoiceWeaveListPeople',
    'VoiceWeaveGetDigest',
    'VoiceWeaveGetLiveRecording',
    'VoiceWeaveListDictations',
    'VoiceWeaveGetDictation',
    'VoiceWeaveListTemplates',
    'VoiceWeaveListVocabulary',
    'VoiceWeaveGetSelection',
  }.contains(name);

  Future<String> call(String name, Map<String, Object?> a) async {
    try {
      return switch (name) {
        'VoiceWeaveGetStatus' => await _status(),
        'VoiceWeaveListMeetings' => await _listMeetings(a),
        'VoiceWeaveGetMeeting' => await _getMeeting(a),
        'VoiceWeaveGetSummary' => await _getSummary(a),
        'VoiceWeaveGetTranscript' => await _getTranscript(a),
        'VoiceWeaveSearch' => await _search(a),
        'VoiceWeaveListCommitments' => await _listCommitments(a),
        'VoiceWeaveGetCommitment' => await _getCommitment(a),
        'VoiceWeaveListPeople' => await _listPeople(a),
        'VoiceWeaveGetDigest' => await _digest(a),
        'VoiceWeaveGetLiveRecording' => await _live(),
        'VoiceWeaveListDictations' => await _listDictations(a),
        'VoiceWeaveGetDictation' => await _getDictation(a),
        'VoiceWeaveListTemplates' => _templates(),
        'VoiceWeaveListVocabulary' => await _vocabulary(a),
        'VoiceWeaveGetSelection' => await _selection(),
        _ => throw McpToolError('Voice Weave has no read tool "$name".'),
      };
    } on StorageFailure catch (e) {
      throw McpToolError(
        '${e.message} Voice Weave could not read its store for this call; '
        'try again, and if it keeps failing ask the user to open the '
        'meeting in the app.',
      );
    }
  }

  // ---------------------------------------------------------------- status

  Future<String> _status() async {
    final snap = await d.snapshot();
    final byStatus = <String, int>{};
    for (final c in snap.commitments) {
      byStatus[c.item.status] = (byStatus[c.item.status] ?? 0) + 1;
    }
    var dictations = 0;
    try {
      String? before;
      do {
        final page = await s.store.listDictationTranscripts(
          limit: 25,
          beforeId: before,
        );
        dictations += page.transcripts.length;
        before = page.nextBeforeId;
      } while (before != null);
    } catch (_) {
      dictations = -1;
    }
    final capture = s.capture();
    final recording = capture?.state.phase == MeetingCapturePhase.recording;
    final autopilot = s.autopilot();
    final newest = snap.meetings.isEmpty ? null : snap.meetings.first;
    return objectJson({
      'app_version': await s.appVersion(),
      'server_version': mcpServerVersion,
      'recording_now': recording,
      'meetings': snap.meetings.length,
      'commitments': {'total': snap.commitments.length, 'by_status': byStatus},
      'dictations': dictations < 0 ? 'could not be counted' : dictations,
      'newest_meeting': newest == null
          ? null
          : {
              'id': newest.id,
              'title': newest.title,
              'started_at': isoLocal(newest.startedAt),
            },
      'summary_job': autopilot == null
          ? 'unavailable'
          : {
              'busy': autopilot.isBusy,
              'stage': autopilot.status.stage.name,
              'message': autopilot.status.message,
            },
      'last_change': lastNote(),
      'tools': [for (final t in mcpTools) t.name],
      'cannot_do': mcpCannotDo,
      'data_as_of': isoLocal(snap.at),
    });
  }

  // -------------------------------------------------------------- meetings

  Future<String> _listMeetings(Map<String, Object?> a) async {
    final since = parseWhen(a['since'], 'since');
    final until = parseWhen(a['until'], 'until', end: true);
    final title = '${a['title_contains'] ?? ''}'.trim().toLowerCase();
    final speaker = '${a['speaker'] ?? ''}'.trim().toLowerCase();
    final template = '${a['template'] ?? ''}'.trim().toLowerCase();
    final status = a['status'] == null ? null : '${a['status']}';
    final open = a['has_open_commitments'];
    final sort = '${a['sort'] ?? 'newest'}';
    const statuses = {'processed', 'no_summary', 'empty'};
    if (status != null && !statuses.contains(status)) {
      throw McpToolError(
        'status "$status" is not one of processed, no_summary or empty. '
        'A failed status is not available.',
      );
    }
    const sorts = {'newest', 'oldest', 'longest', 'title'};
    if (!sorts.contains(sort)) {
      throw McpToolError(
        'sort "$sort" is not one of newest, oldest, longest or title.',
      );
    }
    final fp = McpCursor.fingerprint(a);
    final offset = McpCursor.decode(a['cursor'], fp);
    final limit = pageLimit(a['limit']);

    final snap = await d.snapshot();
    var rows = [
      for (final m in snap.meetings)
        if ((since == null || !m.startedAt.isBefore(since)) &&
            (until == null || m.startedAt.isBefore(until)) &&
            (title.isEmpty || m.title.toLowerCase().contains(title)) &&
            (open is! bool ||
                open ==
                    (snap.byMeeting[m.id] ?? const []).any(
                      (c) => !_finished.contains(c.item.status),
                    )))
          m,
    ];
    final needsStats =
        speaker.isNotEmpty ||
        template.isNotEmpty ||
        status != null ||
        sort == 'longest';
    Map<String, MeetingStats> stats = {};
    if (needsStats) {
      stats = await d.statsFor(rows.map((m) => m.id));
      rows = [
        for (final m in rows)
          if (stats[m.id] != null &&
              (speaker.isEmpty ||
                  stats[m.id]!.speakers.any(
                    (x) => x.toLowerCase().contains(speaker),
                  )) &&
              (template.isEmpty ||
                  (stats[m.id]!.template ?? '').toLowerCase() == template ||
                  (stats[m.id]!.template ?? '').toLowerCase().contains(
                    template,
                  )) &&
              (status == null || stats[m.id]!.status == status))
            m,
      ];
    }
    switch (sort) {
      case 'oldest':
        rows = rows.reversed.toList();
      case 'title':
        rows.sort(
          (x, y) => x.title.toLowerCase().compareTo(y.title.toLowerCase()),
        );
      case 'longest':
        rows.sort(
          (x, y) => stats[y.id]!.durationSeconds.compareTo(
            stats[x.id]!.durationSeconds,
          ),
        );
    }
    if (offset > rows.length) {
      throw McpToolError(
        'That cursor is past the end of the list, which changed. Start '
        'again without a cursor.',
      );
    }
    final page = rows.skip(offset).take(limit).toList();
    final pageStats = await d.statsFor(page.map((m) => m.id));
    final out = <Map<String, Object?>>[];
    for (final m in page) {
      final st = pageStats[m.id];
      final counts = <String, int>{};
      for (final c in snap.byMeeting[m.id] ?? const <CommitRow>[]) {
        counts[c.item.status] = (counts[c.item.status] ?? 0) + 1;
      }
      out.add({
        'id': m.id,
        'title': m.title,
        'started_at': isoLocal(m.startedAt),
        'duration_s': st?.durationSeconds,
        'speakers': st?.speakers,
        'template': st?.template,
        'commitments': counts,
        'has_summary': st?.hasSummary,
        'has_transcript': st?.hasTranscript,
        'has_notes': st?.hasNotes,
      });
    }
    final next = offset + page.length < rows.length
        ? McpCursor.encode(offset + page.length, fp)
        : null;
    return untrustedFrame +
        rowsJson(
          'meetings',
          out,
          tail: {
            'matching': rows.length,
            'page_size': limit,
            'next_cursor': next,
          },
        );
  }

  Future<String> _getMeeting(Map<String, Object?> a) async {
    final m = await d.meeting(a['meeting_id']);
    final include = stringList(a['include']);
    const known = {'summary', 'notes', 'commitments', 'outline'};
    final bad = include.where((e) => !known.contains(e)).toList();
    if (bad.isNotEmpty) {
      throw McpToolError(
        'include has unknown part "${bad.first}". Use summary, notes, '
        'commitments or outline.',
      );
    }
    bool want(String p) => include.isEmpty || include.contains(p);
    final snap = await d.snapshot();
    final st = await d.stats(m.id);
    final parts = parseNotes(await d.notes(m.id));
    final head = <String, Object?>{
      'id': m.id,
      'title': m.title,
      'started_at': isoLocal(m.startedAt),
      'duration_s': st.durationSeconds,
      'status': st.status,
      'template': st.template,
      'summaries': st.summaryCount,
      if (want('outline'))
        'transcript_outline': {
          'lines': st.lines,
          'turns': st.turns,
          'speakers': st.speakers,
          'first_time': st.firstStart == null ? null : clock(st.firstStart!),
          'last_time': st.lastEnd == null ? null : clock(st.lastEnd!),
        },
    };
    final out = StringBuffer(untrustedFrame)..writeln(objectJson(head));
    if (want('commitments')) {
      final rows = <Map<String, Object?>>[];
      for (final c in snap.byMeeting[m.id] ?? const <CommitRow>[]) {
        rows.add(await commitmentRow(d, c));
      }
      out
        ..writeln('\n## Commitments (${rows.length})')
        ..writeln(rowsJson('commitments', rows));
    }
    if (want('summary')) {
      out.writeln(
        parts.summaries.isEmpty
            ? '\n## Summary\n(No summary yet. VoiceWeaveRequestSummary can queue one.)'
            : '\n## Summary (${parts.summaries.last.template ?? 'template unknown'}, '
                  '${parts.summaries.last.stamp ?? 'time unknown'})\n'
                  '${parts.summaries.last.body}',
      );
    }
    if (want('notes')) {
      out.writeln(
        parts.userNotes.isEmpty
            ? '\n## Notes\n(No notes written.)'
            : '\n## Notes\n${parts.userNotes}',
      );
    }
    return out.toString();
  }

  Future<String> _getSummary(Map<String, Object?> a) async {
    final m = await d.meeting(a['meeting_id']);
    final parts = parseNotes(await d.notes(m.id));
    if (parts.summaries.isEmpty) {
      throw McpToolError(
        'The meeting "${m.title}" has no summary yet. Call VoiceWeaveRequestSummary '
        'to have the app write one, then check again in a few minutes.',
      );
    }
    final all = a['all'] == true;
    final list = all ? parts.summaries : [parts.summaries.last];
    final out = StringBuffer(untrustedFrame)
      ..writeln(
        '${m.title} (${m.id}): ${all ? 'all ${list.length} summaries' : 'latest of ${parts.summaries.length} summaries'}',
      );
    for (final b in list) {
      out
        ..writeln('\n## ${b.template ?? 'Summary'} (${b.stamp ?? ''}'
            '${b.model == null ? '' : ', ${b.model}'})')
        ..writeln(b.body);
    }
    return out.toString();
  }

  // ------------------------------------------------------------ transcript

  Future<String> _getTranscript(Map<String, Object?> a) async {
    final m = await d.meeting(a['meeting_id']);
    final format = '${a['format'] ?? 'turns'}';
    if (format != 'turns' && format != 'lines') {
      throw McpToolError('format "$format" is not turns or lines.');
    }
    final speaker = '${a['speaker'] ?? ''}'.trim().toLowerCase();
    final fp = McpCursor.fingerprint(a);
    final limit = pageLimit(a['limit']);
    final t = await d.transcript(m.id);
    final segs = t?.segments ?? const <TranscriptSegment>[];
    if (segs.isEmpty) {
      throw McpToolError(
        'The meeting "${m.title}" has no transcript text (it may be empty, '
        'or not transcribed yet). VoiceWeaveGetMeeting shows its status.',
      );
    }
    var start = 0;
    if (a['cursor'] != null && '${a['cursor']}'.isNotEmpty) {
      start = McpCursor.decode(a['cursor'], fp);
    } else if (a['from_line'] != null) {
      start = (int.tryParse('${a['from_line']}') ?? 0).clamp(0, segs.length);
    } else if (a['from_time'] != null) {
      final at = parseClock(a['from_time'])!;
      final i = segs.indexWhere((s) => s.end >= at);
      start = i < 0 ? segs.length : i;
    }
    final rows = <String>[];
    int? next;
    if (format == 'lines') {
      var shown = 0;
      for (var i = start; i < segs.length; i++) {
        final sg = segs[i];
        if (speaker.isNotEmpty &&
            !speakerOf(sg).toLowerCase().contains(speaker)) {
          continue;
        }
        if (shown == limit) {
          next = i;
          break;
        }
        rows.add(
          'L$i [${clock(sg.start)}] ${speakerOf(sg)}: ${sg.text.trim()}',
        );
        shown++;
      }
    } else {
      final turns = [
        for (final t in mergeTurns(segs))
          if (t.firstLine >= start &&
              (speaker.isEmpty || t.speaker.toLowerCase().contains(speaker)))
            t,
      ];
      for (final t in turns.take(limit)) {
        rows.add(
          '${t.firstLine == t.lastLine ? 'L${t.firstLine}' : 'L${t.firstLine}-${t.lastLine}'} '
          '[${clock(t.start)}] ${t.speaker}: ${t.text}',
        );
      }
      if (turns.length > limit) next = turns[limit].firstLine;
    }
    final out = StringBuffer(untrustedFrame)
      ..writeln(
        '${m.title} (${m.id}) | $format | ${segs.length} lines | '
        'page size $limit | returned ${rows.length}',
      )
      ..writeln()
      ..writeAll(rows, '\n')
      ..writeln();
    out.writeln(
      next == null
          ? '\n(end of transcript${speaker.isEmpty ? '' : ' for that speaker'})'
          : '\nnext_cursor: ${McpCursor.encode(next, fp)}',
    );
    return out.toString();
  }

  // ---------------------------------------------------------------- search

  Future<String> _search(Map<String, Object?> a) async {
    final query = '${a['query'] ?? ''}'.trim();
    final terms = queryTerms(query);
    if (terms.isEmpty) {
      throw McpToolError(
        'query is empty. Give one or more words to look for.',
      );
    }
    const allKinds = ['transcript', 'summary', 'notes', 'commitments'];
    final kinds = stringList(a['kinds']);
    for (final k in kinds) {
      if (!allKinds.contains(k)) {
        throw McpToolError(
          'kinds has unknown "$k". Use transcript, summary, notes or '
          'commitments.',
        );
      }
    }
    final want = kinds.isEmpty ? allKinds : kinds;
    final since = parseWhen(a['since'], 'since');
    final until = parseWhen(a['until'], 'until', end: true);
    final speaker = '${a['speaker'] ?? ''}'.trim().toLowerCase();
    final fp = McpCursor.fingerprint(a);
    final offset = McpCursor.decode(a['cursor'], fp);
    final limit = pageLimit(a['limit']);
    final snap = await d.snapshot();
    MeetingOverview? only;
    if (a['meeting_id'] != null) only = await d.meeting(a['meeting_id']);
    final candidates = [
      for (final m in snap.meetings)
        if ((only == null || m.id == only.id) &&
            (since == null || !m.startedAt.isBefore(since)) &&
            (until == null || m.startedAt.isBefore(until)))
          m,
    ];
    final ids = {for (final m in candidates) m.id};

    final hits = <_Hit>[];
    var indexCapped = false;

    if (want.contains('transcript')) {
      final exhaustive = only != null || since != null || until != null || speaker.isNotEmpty;
      if (exhaustive) {
        final queue = candidates.toList();
        Future<void> worker() async {
          while (queue.isNotEmpty) {
            final m = queue.removeLast();
            try {
              final t = await s.store.readCurrentTranscript(m.id);
              final segs = t?.segments ?? const <TranscriptSegment>[];
              for (var i = 0; i < segs.length; i++) {
                final sg = segs[i];
                if (speaker.isNotEmpty &&
                    !speakerOf(sg).toLowerCase().contains(speaker)) {
                  continue;
                }
                final score = matchCount(sg.text, terms);
                if (score == 0) continue;
                hits.add(
                  _Hit(
                    'transcript',
                    m,
                    score,
                    snippet(sg.text, terms),
                    line: i,
                    time: sg.start,
                    speaker: speakerOf(sg),
                  ),
                );
              }
            } catch (_) {
              // One unreadable transcript should not hide the others.
            }
          }
        }

        await Future.wait([for (var i = 0; i < 4; i++) worker()]);
      } else {
        const indexLimit = 100;
        final found = await s.store.searchTranscripts(query, limit: indexLimit);
        indexCapped = found.length >= indexLimit;
        for (final r in found) {
          final m = snap.byId[r.source.meetingId];
          if (m == null || !ids.contains(m.id)) continue;
          hits.add(
            _Hit(
              'transcript',
              m,
              matchCount(r.source.quote, terms).clamp(1, 99),
              snippet(r.source.quote, terms),
              segmentId: r.source.segmentId,
              time: r.segmentStart,
              speaker: r.speaker ?? 'Speaker',
            ),
          );
        }
      }
    }

    if (want.contains('summary') || want.contains('notes')) {
      final queue = candidates.toList();
      Future<void> worker() async {
        while (queue.isNotEmpty) {
          final m = queue.removeLast();
          try {
            final parts = parseNotes(await d.notes(m.id));
            if (want.contains('summary')) {
              for (final b in parts.summaries) {
                final score = matchCount(b.body, terms);
                if (score > 0) {
                  hits.add(_Hit('summary', m, score, snippet(b.body, terms)));
                }
              }
            }
            if (want.contains('notes')) {
              final score = matchCount(parts.userNotes, terms);
              if (score > 0) {
                hits.add(
                  _Hit('notes', m, score, snippet(parts.userNotes, terms)),
                );
              }
            }
          } catch (_) {
            // Unreadable notes are skipped.
          }
        }
      }

      await Future.wait([for (var i = 0; i < 4; i++) worker()]);
    }

    if (want.contains('commitments')) {
      for (final c in snap.commitments) {
        if (!ids.contains(c.meeting.id)) continue;
        final text = '${c.item.text} ${c.item.owner ?? ''}';
        final score = matchCount(text, terms);
        if (score > 0) {
          hits.add(
            _Hit(
              'commitments',
              c.meeting,
              score,
              snippet(c.item.text, terms),
              commitmentId: c.item.id,
              commitmentStatus: c.item.status,
            ),
          );
        }
      }
    }

    const order = {'transcript': 0, 'summary': 1, 'notes': 2, 'commitments': 3};
    hits.sort((x, y) {
      final byScore = y.score.compareTo(x.score);
      if (byScore != 0) return byScore;
      final byDate = y.meeting.startedAt.compareTo(x.meeting.startedAt);
      if (byDate != 0) return byDate;
      final byKind = order[x.kind]!.compareTo(order[y.kind]!);
      return byKind != 0 ? byKind : (x.line ?? 0).compareTo(y.line ?? 0);
    });
    if (offset > hits.length) {
      throw McpToolError(
        'That cursor is past the end of the results, which changed. Start '
        'again without a cursor.',
      );
    }
    final page = hits.skip(offset).take(limit).toList();
    final rows = <Map<String, Object?>>[];
    for (final h in page) {
      var line = h.line;
      if (line == null && h.segmentId != null) {
        final t = await d.transcript(h.meeting.id);
        final i = t?.segments.indexWhere((s) => s.id == h.segmentId) ?? -1;
        line = i < 0 ? null : i;
      }
      rows.add({
        'kind': h.kind,
        'meeting_id': h.meeting.id,
        'meeting_title': h.meeting.title,
        'meeting_started_at': isoLocal(h.meeting.startedAt),
        if (h.kind == 'transcript') 'line': line,
        if (h.time != null) 'time': clock(h.time!),
        if (h.speaker != null) 'speaker': h.speaker,
        if (h.commitmentId != null) 'commitment_id': h.commitmentId,
        if (h.commitmentStatus != null) 'status': h.commitmentStatus,
        'snippet': h.snippet,
      });
    }
    final next = offset + page.length < hits.length
        ? McpCursor.encode(offset + page.length, fp)
        : null;
    return untrustedFrame +
        rowsJson(
          'hits',
          rows,
          tail: {
            'total_found': hits.length,
            'page_size': limit,
            'next_cursor': next,
            if (indexCapped)
              'note':
                  'The transcript index returned only its best matches and '
                  'more lines may match. Search again with meeting_id, or '
                  'with since and until, to read transcripts exhaustively.',
          },
        );
  }

  // ----------------------------------------------------------- commitments

  Future<String> _listCommitments(Map<String, Object?> a) async {
    const known = {'proposed', 'open', 'mine', 'followup', 'done', 'dropped'};
    final statuses = stringList(a['status']);
    for (final st in statuses) {
      if (!known.contains(st)) {
        throw McpToolError(
          'status "$st" is not one of proposed, open, mine, followup, done '
          'or dropped.',
        );
      }
    }
    final direction = a['direction'] == null ? null : '${a['direction']}';
    if (direction != null &&
        direction != 'mine' &&
        direction != 'waiting_on_others') {
      throw McpToolError('direction must be mine or waiting_on_others.');
    }
    final sort = '${a['sort'] ?? 'oldest'}';
    if (!{'oldest', 'newest', 'due'}.contains(sort)) {
      throw McpToolError('sort must be oldest, newest or due.');
    }
    final owner = '${a['owner'] ?? ''}'.trim().toLowerCase();
    final query = '${a['query'] ?? ''}'.trim().toLowerCase();
    final since = parseWhen(a['since'], 'since');
    final until = parseWhen(a['until'], 'until', end: true);
    final overdue = a['overdue'];
    final fp = McpCursor.fingerprint(a);
    final offset = McpCursor.decode(a['cursor'], fp);
    final limit = pageLimit(a['limit']);
    MeetingOverview? only;
    if (a['meeting_id'] != null) only = await d.meeting(a['meeting_id']);
    final snap = await d.snapshot();
    final now = DateTime.now();
    final directionStatus = direction == null
        ? null
        : direction == 'mine'
        ? 'mine'
        : 'followup';
    var rows = [
      for (final c in snap.commitments)
        if ((only == null || c.meeting.id == only.id) &&
            (statuses.isEmpty
                ? c.item.status != 'dropped'
                : statuses.contains(c.item.status)) &&
            (directionStatus == null || c.item.status == directionStatus) &&
            (owner.isEmpty ||
                (c.item.owner ?? '').toLowerCase().contains(owner)) &&
            (query.isEmpty || c.item.text.toLowerCase().contains(query)) &&
            (since == null || !c.item.createdAt.isBefore(since)) &&
            (until == null || c.item.createdAt.isBefore(until)) &&
            (overdue is! bool || overdue == _overdue(c.item, now)))
          c,
    ];
    switch (sort) {
      case 'newest':
        rows.sort((x, y) => y.item.createdAt.compareTo(x.item.createdAt));
      case 'due':
        rows.sort((x, y) {
          final dx = x.item.dueAt, dy = y.item.dueAt;
          if (dx == null && dy == null) return 0;
          if (dx == null) return 1;
          if (dy == null) return -1;
          return dx.compareTo(dy);
        });
      default:
        rows.sort((x, y) => x.item.createdAt.compareTo(y.item.createdAt));
    }
    if (offset > rows.length) {
      throw McpToolError(
        'That cursor is past the end of the list, which changed. Start '
        'again without a cursor.',
      );
    }
    final page = rows.skip(offset).take(limit).toList();
    final out = [for (final c in page) await commitmentRow(d, c)];
    final next = offset + page.length < rows.length
        ? McpCursor.encode(offset + page.length, fp)
        : null;
    return untrustedFrame +
        rowsJson(
          'commitments',
          out,
          tail: {
            'matching': rows.length,
            'page_size': limit,
            'next_cursor': next,
          },
        );
  }

  Future<String> _getCommitment(Map<String, Object?> a) async {
    final id = '${a['id'] ?? ''}'.trim();
    var snap = await d.snapshot();
    var c = snap.commitment(id);
    if (c == null) {
      snap = await d.snapshot(fresh: true);
      c = snap.commitment(id);
    }
    if (c == null) {
      throw McpToolError(
        'No commitment has the id "$id". Ids come from VoiceWeaveListCommitments; '
        'copy one exactly.',
      );
    }
    final row = await commitmentRow(d, c, withSource: false);
    final sources = <Map<String, Object?>>[];
    for (final r in await d.sources(id)) {
      sources.add({
        'meeting_id': r.meetingId,
        'meeting_title': snap.byId[r.meetingId]?.title,
        'line': await d.lineOf(r),
        'quote': r.quote,
      });
    }
    row['sources'] = sources;
    row['updated_at'] = isoLocal(c.item.updatedAt);
    return untrustedFrame + objectJson(row);
  }

  Future<String> _listPeople(Map<String, Object?> a) async {
    final fp = McpCursor.fingerprint(a);
    final offset = McpCursor.decode(a['cursor'], fp);
    final limit = pageLimit(a['limit']);
    final snap = await d.snapshot();
    final now = DateTime.now();
    final people = <String, _Person>{};
    for (final c in snap.commitments) {
      final raw = (c.item.owner ?? '').trim();
      final key = raw.isEmpty ? '(no owner)' : raw;
      final p = people.putIfAbsent(key.toLowerCase(), () => _Person(key));
      switch (c.item.status) {
        case 'mine':
          p.mine++;
        case 'followup':
          p.waiting++;
          final age = now.difference(c.item.createdAt).inDays;
          if (age > p.oldestWaiting) p.oldestWaiting = age;
        case 'done':
          p.done++;
        case 'dropped':
          break;
        default:
          p.other++;
      }
      if (p.last == null || c.meeting.startedAt.isAfter(p.last!.startedAt)) {
        p.last = c.meeting;
      }
    }
    final list = people.values.toList()
      ..sort((x, y) {
        final w = y.waiting.compareTo(x.waiting);
        return w != 0 ? w : y.mine.compareTo(x.mine);
      });
    if (offset > list.length) {
      throw McpToolError(
        'That cursor is past the end of the list, which changed. Start '
        'again without a cursor.',
      );
    }
    final page = list.skip(offset).take(limit).toList();
    return untrustedFrame +
        rowsJson(
          'people',
          [
            for (final p in page)
              {
                'person': p.name,
                'mine': p.mine,
                'waiting_on_them': p.waiting,
                'proposed_or_open': p.other,
                'done': p.done,
                'oldest_waiting_age_days': p.waiting == 0
                    ? null
                    : p.oldestWaiting,
                'last_meeting': p.last == null
                    ? null
                    : {
                        'id': p.last!.id,
                        'title': p.last!.title,
                        'started_at': isoLocal(p.last!.startedAt),
                      },
              },
          ],
          tail: {
            'total': list.length,
            'page_size': limit,
            'next_cursor': offset + page.length < list.length
                ? McpCursor.encode(offset + page.length, fp)
                : null,
          },
        );
  }

  Future<String> _digest(Map<String, Object?> a) async {
    final period = '${a['period'] ?? 'week'}';
    final now = DateTime.now();
    DateTime since;
    DateTime until = now;
    switch (period) {
      case 'day':
        since = DateTime(now.year, now.month, now.day);
      case 'week':
        since = now.subtract(const Duration(days: 7));
      case 'custom':
        final s0 = parseWhen(a['since'], 'since');
        if (s0 == null) {
          throw McpToolError(
            'period custom needs since (and optionally until), as ISO 8601.',
          );
        }
        since = s0;
        until = parseWhen(a['until'], 'until', end: true) ?? now;
      default:
        throw McpToolError('period must be day, week or custom.');
    }
    final snap = await d.snapshot();
    bool within(DateTime t) => !t.isBefore(since) && t.isBefore(until);
    const cap = 50;
    final meetings = [
      for (final m in snap.meetings)
        if (within(m.startedAt)) m,
    ];
    final stats = await d.statsFor(meetings.map((m) => m.id));
    final attention = [
      for (final m in meetings)
        if (stats[m.id] != null && stats[m.id]!.status != 'processed')
          {
            'id': m.id,
            'title': m.title,
            'started_at': isoLocal(m.startedAt),
            'status': stats[m.id]!.status,
          },
    ];
    Map<String, Object?> brief(CommitRow c) => {
      'id': c.item.id,
      'text': c.item.text,
      'owner': c.item.owner,
      'status': c.item.status,
      'meeting': {'id': c.meeting.id, 'title': c.meeting.title},
    };
    final created = [
      for (final c in snap.commitments)
        if (within(c.item.createdAt)) c,
    ];
    final closed = [
      for (final c in snap.commitments)
        if (c.item.status == 'done' && within(c.item.updatedAt)) c,
    ];
    final overdue = [
      for (final c in snap.commitments)
        if (_overdue(c.item, now)) c,
    ];
    final waiting = <String, List<CommitRow>>{};
    for (final c in snap.commitments) {
      if (c.item.status != 'followup') continue;
      final who = (c.item.owner ?? '').trim();
      (waiting[who.isEmpty ? '(no owner)' : who] ??= []).add(c);
    }
    final createdByStatus = <String, int>{};
    for (final c in created) {
      createdByStatus[c.item.status] =
          (createdByStatus[c.item.status] ?? 0) + 1;
    }
    return untrustedFrame +
        objectJson({
          'period': {
            'kind': period,
            'since': isoLocal(since),
            'until': isoLocal(until),
          },
          'note':
              'Counts are complete; each list shows at most $cap rows.',
          'meetings': {
            'count': meetings.length,
            'list': [
              for (final m in meetings.take(cap))
                {
                  'id': m.id,
                  'title': m.title,
                  'started_at': isoLocal(m.startedAt),
                  'duration_s': stats[m.id]?.durationSeconds,
                  'open_commitments': (snap.byMeeting[m.id] ?? const [])
                      .where((c) => !_finished.contains(c.item.status))
                      .length,
                },
            ],
          },
          'needs_attention': {
            'count': attention.length,
            'list': attention.take(cap).toList(),
          },
          'commitments_created': {
            'count': created.length,
            'by_status': createdByStatus,
            'list': created.take(cap).map(brief).toList(),
          },
          'commitments_closed': {
            'count': closed.length,
            'list': closed.take(cap).map(brief).toList(),
          },
          'overdue_now': {
            'count': overdue.length,
            'list': overdue.take(cap).map(brief).toList(),
          },
          'waiting_on': [
            for (final e
                in (waiting.entries.toList()
                  ..sort((x, y) => y.value.length.compareTo(x.value.length))))
              {
                'person': e.key,
                'count': e.value.length,
                'oldest_age_days': e.value
                    .map((c) => now.difference(c.item.createdAt).inDays)
                    .reduce((x, y) => x > y ? x : y),
                'items': e.value.take(5).map((c) => c.item.text).toList(),
              },
          ],
        });
  }

  // ------------------------------------------------------------------ live

  Future<String> _live() async {
    final capture = s.capture();
    if (capture == null || capture.state.phase != MeetingCapturePhase.recording) {
      return objectJson({
        'recording': false,
        'phase': capture?.state.phase.name ?? 'unavailable',
        'note': 'No recording is running. Finished meetings are in '
            'VoiceWeaveListMeetings.',
      });
    }
    final id = capture.state.meetingId;
    MeetingOverview? m;
    if (id != null) {
      final snap = await d.snapshot(fresh: true);
      m = snap.byId[id];
    }
    final lines = capture.liveLines.value;
    return untrustedFrame +
        objectJson({
          'recording': true,
          'meeting_id': id,
          'title': m?.title,
          'started_at': m == null ? null : isoLocal(m.startedAt),
          'elapsed_s': m == null
              ? null
              : DateTime.now().difference(m.startedAt).inSeconds,
          'live_lines_note':
              'Provisional recent lines only; the saved transcript appears '
              'after the recording ends.',
          'live_lines': [
            for (final l in lines)
              {'time': clock(l.start), 'speaker': l.speaker, 'text': l.text},
          ],
        });
  }

  // ------------------------------------------------------------ dictations

  String _pageToken(String id) => base64Url.encode(utf8.encode('d:$id'));

  String? _fromToken(Object? token) {
    if (token == null || '$token'.isEmpty) return null;
    try {
      final s = utf8.decode(base64Url.decode('$token'));
      if (s.startsWith('d:')) return s.substring(2);
    } catch (_) {}
    throw McpToolError(
      'That cursor is not valid. Use next_cursor from the previous '
      'response exactly, or start again without a cursor.',
    );
  }

  Future<String> _listDictations(Map<String, Object?> a) async {
    final limit = pageLimit(a['limit']);
    var before = _fromToken(a['cursor']);
    final rows = <Map<String, Object?>>[];
    String? next;
    while (true) {
      final page = await s.store.listDictationTranscripts(
        limit: 25,
        beforeId: before,
      );
      for (final t in page.transcripts) {
        if (rows.length == limit) break;
        rows.add({
          'id': t.id,
          'created_at': isoLocal(t.createdAt),
          'model': t.modelId,
          'partial': t.isPartial,
          'preview': t.preview,
        });
      }
      final more = page.nextBeforeId != null;
      if (rows.length == limit) {
        final extra = page.transcripts.length > rows.length || more;
        next = extra ? _pageToken(rows.last['id']! as String) : null;
        break;
      }
      if (!more) break;
      before = page.nextBeforeId;
    }
    return untrustedFrame +
        rowsJson(
          'dictations',
          rows,
          tail: {'page_size': limit, 'next_cursor': next},
        );
  }

  Future<String> _getDictation(Map<String, Object?> a) async {
    final id = '${a['id'] ?? ''}'.trim();
    try {
      final t = await s.store.readDictationTranscript(id);
      return untrustedFrame +
          objectJson({
            'id': t.id,
            'created_at': isoLocal(t.createdAt),
            'model': t.modelId,
            'partial': t.isPartial,
            'text': t.text,
          });
    } on StorageFailure {
      throw McpToolError(
        'No dictation has the id "$id". Ids come from VoiceWeaveListDictations; '
        'copy one exactly.',
      );
    }
  }

  // ------------------------------------------------------ templates, vocab

  String _templates() {
    final st = s.settings();
    if (st == null) {
      throw McpToolError('Settings are not loaded yet. Try again shortly.');
    }
    return objectJson({
      'default_template_id': st.templateId,
      'templates': [
        for (final t in st.templates)
          {
            'id': t.id,
            'name': t.name,
            'description': t.description,
            'built_in': t.builtIn,
          },
      ],
    });
  }

  Future<String> _vocabulary(Map<String, Object?> a) async {
    final limit = pageLimit(a['limit']);
    final fp = McpCursor.fingerprint(a);
    // Vocabulary is a short personal list: read it all and slice by offset.
    final offset = McpCursor.decode(a['cursor'], fp);
    final all = <VocabularyTerm>[];
    String? after;
    do {
      final page = await s.store.listVocabularyTerms(limit: 25, afterId: after);
      all.addAll(page.terms);
      after = page.nextAfterId;
    } while (after != null);
    final slice = all.skip(offset).take(limit).toList();
    return untrustedFrame +
        rowsJson(
          'terms',
          [
            for (final t in slice)
              {'term': t.term, 'spoken_form': t.spokenForm},
          ],
          tail: {
            'total': all.length,
            'page_size': limit,
            'next_cursor': offset + slice.length < all.length
                ? McpCursor.encode(offset + slice.length, fp)
                : null,
          },
        );
  }

  // ------------------------------------------------------------- selection

  Future<String> _selection() async {
    final sel = selection();
    if (sel == null) {
      return objectJson({
        'selected': false,
        'note':
            'Nothing has been selected since Voice Weave started. The user '
            'did not open this session from the Focus screen, so there is '
            'no pre-chosen context. Use VoiceWeaveGetDigest or VoiceWeaveListCommitments to '
            'see what is open.',
      });
    }
    final snap = await d.snapshot();
    final rows = <Map<String, Object?>>[];
    for (final p in sel.commitments) {
      final current = snap.commitment(p.id);
      if (current != null) {
        rows.add(await commitmentRow(d, current));
      } else {
        rows.add({
          'id': p.id,
          'text': p.text,
          'status': p.status,
          'meeting': {'id': p.meetingId, 'title': p.meetingTitle},
          'note': 'No longer found in the app; shown as it was selected.',
        });
      }
    }
    return untrustedFrame +
        objectJson({
          'selected': true,
          'selected_at': isoLocal(sel.at),
          'commitments_to_work_on': rows,
          'meetings': [
            for (final m in sel.meetings)
              {
                'id': m.id,
                'title': m.title,
                'started_at': isoLocal(m.startedAt),
                'material_the_user_ticked': {
                  'summary': m.summary,
                  'transcript': m.transcript,
                  'notes': m.notes,
                },
              },
          ],
          'note':
              'Context only. Read the ticked material with VoiceWeaveGetMeeting, '
              'VoiceWeaveGetSummary and VoiceWeaveGetTranscript as needed; you may read '
              'anything else in Voice Weave too.',
        });
  }
}

class _Hit {
  _Hit(
    this.kind,
    this.meeting,
    this.score,
    this.snippet, {
    this.line,
    this.segmentId,
    this.time,
    this.speaker,
    this.commitmentId,
    this.commitmentStatus,
  });

  final String kind;
  final MeetingOverview meeting;
  final int score;
  final String snippet;
  final int? line;
  final String? segmentId;
  final Duration? time;
  final String? speaker;
  final String? commitmentId;
  final String? commitmentStatus;
}

class _Person {
  _Person(this.name);

  final String name;
  int mine = 0, waiting = 0, other = 0, done = 0, oldestWaiting = 0;
  MeetingOverview? last;
}
