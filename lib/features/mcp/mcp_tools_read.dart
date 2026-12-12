import 'dart:async';
import 'dart:convert';

import '../../core/meeting.dart';
import '../../core/follow_up.dart';
import '../../core_app/telemetry.dart';
import '../../storage/encrypted_meeting_store.dart';
import '../meeting_capture/meeting_capture_controller.dart';
import 'mcp_data.dart';
import 'mcp_tool_defs.dart';
import 'mcp_views.dart';

const _finished = {'done', 'dropped'};

/// What this server cannot do. Shown by GetStatus; kept in one place so the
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

  /// A line about the last write or summary job, for GetStatus.
  final String? Function() lastNote;

  bool handles(String name) => const {
    'GetStatus',
    'ListMeetings',
    'GetMeeting',
    'GetSummary',
    'GetTranscript',
    'Search',
    'ListCommitments',
    'GetCommitment',
    'ListPeople',
    'GetDigest',
    'GetLiveRecording',
    'ListDictations',
    'GetDictation',
    'ListTemplates',
    'ListVocabulary',
    'GetSelection',
    'GetActivity',
    'GetHealth',
  }.contains(name);

  Future<String> call(String name, Map<String, Object?> a) async {
    try {
      return switch (name) {
        'GetStatus' => await _status(),
        'ListMeetings' => await _listMeetings(a),
        'GetMeeting' => await _getMeeting(a),
        'GetSummary' => await _getSummary(a),
        'GetTranscript' => await _getTranscript(a),
        'Search' => await _search(a),
        'ListCommitments' => await _listCommitments(a),
        'GetCommitment' => await _getCommitment(a),
        'ListPeople' => await _listPeople(a),
        'GetDigest' => await _digest(a),
        'GetLiveRecording' => await _live(),
        'ListDictations' => await _listDictations(a),
        'GetDictation' => await _getDictation(a),
        'ListTemplates' => _templates(),
        'ListVocabulary' => await _vocabulary(a),
        'GetSelection' => await _selection(),
        'GetActivity' => _activity(a),
        'GetHealth' => await _health(),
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

  // -------------------------------------------------------------- activity

  String _activity(Map<String, Object?> a) {
    final since = parseWhen(a['since'], 'since');
    final until = parseWhen(a['until'], 'until', end: true);
    final outcome = a['outcome'] == null ? null : '${a['outcome']}';
    const outcomes = {'ok', 'failed', 'skipped', 'started'};
    if (outcome != null && !outcomes.contains(outcome)) {
      throw McpToolError(
        'outcome "$outcome" is not one of ok, failed, skipped or started.',
      );
    }
    final fp = McpCursor.fingerprint(a);
    final offset = McpCursor.decode(a['cursor'], fp);
    final limit = pageLimit(a['limit']);
    final page = Telemetry.read(
      since: since,
      until: until,
      eventPrefix: a['event_prefix'] == null ? null : '${a['event_prefix']}',
      outcome: outcome,
      meetingId: a['meeting_id'] == null ? null : '${a['meeting_id']}',
      limit: limit,
      cursor: offset,
    );
    return objectJson({
      'events': page.events,
      'count': page.events.length,
      'page_size': limit,
      'next_cursor': page.nextCursor == null
          ? null
          : McpCursor.encode(page.nextCursor!, fp),
      'order': 'newest first',
      'retention_days': Telemetry.retentionDays,
      'content_free': true,
      'note': page.events.isEmpty
          ? 'No events matched. The log only covers the retained days, and '
                'only what the app itself recorded.'
          : 'delivered means it reached Notification Center, not that it '
                'was seen. skipped is not an error.',
    });
  }

  // ---------------------------------------------------------------- health

  // Only features not yet proven in use are instrumented; see ADR 003. A
  // stage can be dropped here once it is verified.
  static const _stages = <String, List<String>>{
    'notifications': [
      'notification.request',
      'notification.delivered',
      'notification.response',
    ],
    'toast': ['toast.shown', 'toast.dismissed'],
    'detection': [
      'detect.found',
      'detect.accepted',
      'detect.dismissed',
      'detect.expired',
      'detect.end_of_call',
    ],
    'capture': [
      'record.start',
      'record.stop',
      'record.interrupted',
      'capture.rejoin_decision',
      'capture.track',
    ],
    'request_summary': ['mcp.request_summary', 'mcp.request_summary_done'],
    'copilot_registration': ['copilot.mcp_register'],
    'copilot_launch': ['copilot.launch', 'copilot.terminal_open'],
    'vaani': ['vaani.import', 'vaani.import_item', 'vaani.cleanup'],
    'focus_actions': ['focus.pin', 'focus.nudge_draft', 'focus.done'],
    'queue': ['queue.hold', 'queue.job'],
    'pipeline_errors': ['pipeline.error'],
    'app': ['app.start', 'app.quit'],
  };

  // Rows that are signals rather than attempts: not counted as ok or failed.
  static const _signals = {
    'record.interrupted',
    'capture.rejoin_decision',
    'notification.response',
    'toast.dismissed',
    'detect.found',
    'detect.end_of_call',
    'app.quit',
  };

  /// Every event since [since], newest first, paged so one huge log cannot
  /// stall the app.
  List<Map<String, Object?>> _events(DateTime since, {String? prefix}) {
    final out = <Map<String, Object?>>[];
    var cursor = 0;
    while (out.length < 40000) {
      final page = Telemetry.read(
        since: since,
        eventPrefix: prefix,
        limit: 2000,
        cursor: cursor,
      );
      out.addAll(page.events);
      if (page.nextCursor == null) break;
      cursor = page.nextCursor!;
    }
    return out;
  }

  static Map<String, int> _tally(
    Iterable<Map<String, Object?>> events,
    DateTime since,
  ) {
    final t = {'ok': 0, 'failed': 0, 'skipped': 0, 'started': 0};
    for (final e in events) {
      final ts = DateTime.tryParse('${e['ts']}');
      final o = '${e['outcome']}';
      if (ts != null && !ts.isBefore(since) && t.containsKey(o)) {
        t[o] = t[o]! + 1;
      }
    }
    return t;
  }

  static Map<String, Object?> _slim(Map<String, Object?> e) => {
    'ts': e['ts'],
    'event': e['event'],
    'outcome': e['outcome'],
    if (e['meeting_id'] != null) 'meeting_id': e['meeting_id'],
    if (e['labels'] != null) 'labels': e['labels'],
    if (e['error_code'] != null) 'error_code': e['error_code'],
    if (e['error_message'] != null) 'error_message': e['error_message'],
  };

  Future<String> _health() async {
    final now = DateTime.now();
    final day = now.subtract(const Duration(days: 1));
    final week = now.subtract(const Duration(days: 7));
    // The whole retained log, so "never fired" really means never.
    final events = _events(
      now.subtract(const Duration(days: Telemetry.retentionDays)),
    );
    final attention = <String>[];

    final stages = <String, Object?>{};
    for (final entry in _stages.entries) {
      final mine = [
        for (final e in events)
          if (entry.value.contains(e['event'])) e,
      ];
      if (mine.isEmpty) {
        stages[entry.key] = <String, Object?>{
          'status': 'no data yet',
          'last': null,
        };
        if (entry.key != 'pipeline_errors') {
          attention.add(
            'Stage "${entry.key}": no data yet. It has not fired since the '
            'log began, so nothing is known about it.',
          );
        }
        continue;
      }
      final counted = [
        for (final e in mine)
          if (!_signals.contains(e['event'])) e,
      ];
      stages[entry.key] = <String, Object?>{
        'last': _slim(mine.first),
        'last_24h': _tally(counted, day),
        'last_7d': _tally(counted, week),
      };
      final lastAttempt = counted.isEmpty ? null : counted.first;
      if (lastAttempt != null && lastAttempt['outcome'] == 'failed') {
        attention.add(
          'Stage "${entry.key}": the latest attempt failed '
          '(${lastAttempt['error_code'] ?? 'no code'}) at '
          '${lastAttempt['ts']}.',
        );
      }
    }

    // Notifications also report permission state, which can be known before
    // any post.
    stages['notifications'] = <String, Object?>{
      ...(stages['notifications'] as Map<String, Object?>),
      ..._notificationDetail(events, now, day, week, attention),
    };

    // Capture health: a track with frames and no sound.
    final silent = [
      for (final e in events)
        if (e['event'] == 'capture.track' &&
            (e['labels'] as Map?)?['silent_track'] == true &&
            !DateTime.parse('${e['ts']}').isBefore(week))
          e,
    ];
    final tracks = [
      for (final e in events)
        if (e['event'] == 'capture.track') e,
    ];
    if (silent.isNotEmpty) {
      attention.add(
        '${silent.length} recorded track(s) in the last 7 days had audio '
        'frames but stayed silent (latest: ${(silent.first['labels'] as Map?)?['track']} '
        'track, meeting ${silent.first['meeting_id']}). Call-audio capture '
        'may not be hearing the call.',
      );
    }
    (stages['capture'] as Map<String, Object?>)['tracks'] = {
      'recorded_7d': _tally(tracks, week),
      'silent_7d': silent.length,
      'last_rejoin_decision': events
          .where((e) => e['event'] == 'capture.rejoin_decision')
          .map(_slim)
          .firstOrNull,
    };

    // Launches and whether Copilot read the selection that came with them.
    final reads = <String, String>{};
    for (final e in events.reversed) {
      if (e['event'] != 'mcp.selection_read') continue;
      final id = '${(e['labels'] as Map?)?['selection_id']}';
      reads.putIfAbsent(id, () => '${e['ts']}');
    }
    final launches = [
      for (final e in events)
        if (e['event'] == 'copilot.launch' && e['outcome'] == 'ok') e,
    ].take(5).toList();
    final launchRows = <Map<String, Object?>>[];
    for (final l in launches) {
      final id = '${(l['labels'] as Map?)?['selection_id']}';
      final readAt = reads[id];
      final launchedAt = DateTime.parse('${l['ts']}');
      launchRows.add({
        'ts': l['ts'],
        'selection_id': id,
        'status': readAt != null
            ? 'launched, selection read by Copilot'
            : 'launched, never read',
        'read_at': ?readAt,
      });
      if (readAt == null &&
          now.difference(launchedAt) > const Duration(minutes: 5) &&
          l == launches.first) {
        attention.add(
          'The latest Copilot launch (${l['ts']}) was never followed by a '
          'GetSelection call: the session may not have started, or the '
          'VoiceWeave MCP server is not registered in Copilot.',
        );
      }
    }
    (stages['copilot_launch'] as Map<String, Object?>)['recent_launches'] =
        launchRows;

    final importFailures = [
      for (final e in events)
        if (e['event'] == 'vaani.import_item' &&
            !DateTime.parse('${e['ts']}').isBefore(week))
          e,
    ];
    if (importFailures.isNotEmpty) {
      attention.add(
        '${importFailures.length} Vaani meeting(s) failed part-way in the '
        'last 7 days (latest: ${importFailures.first['meeting_id']}, at '
        'stage ${(importFailures.first['labels'] as Map?)?['stage']}).',
      );
    }

    // Live state.
    final capture = s.capture();
    final recording = capture?.state.phase == MeetingCapturePhase.recording;
    final q = s.queue();
    Map<String, Object?>? queue;
    var memory = 'unknown';
    if (q != null) {
      try {
        memory = await q.memoryNormal() ? 'normal' : 'elevated';
      } catch (_) {
        memory = 'unknown';
      }
      queue = {
        'waiting': q.waiting.length,
        'failed': q.failedJobs.length,
        'running': q.current == null
            ? null
            : {'kind': q.current!.kind.name, 'id': q.current!.id},
        'hold_reason': q.holdReason,
        'failed_jobs': [
          for (final j in q.failedJobs.take(10))
            {
              'kind': j.kind.name,
              'id': j.id,
              'stage': j.stage,
              if (j.message != null) 'message': Telemetry.sanitize(j.message!),
            },
        ],
      };
      if (q.failedJobs.isNotEmpty) {
        attention.add(
          '${q.failedJobs.length} queued job(s) failed and wait for a retry '
          'in the app.',
        );
      }
      if (q.holdReason != null) {
        attention.add('The queue is holding: ${q.holdReason}.');
      }
    }
    if (memory == 'elevated') {
      attention.add(
        'Memory pressure is not normal, so transcription and summaries '
        'wait.',
      );
    }

    final starts = [
      for (final e in events)
        if (e['event'] == 'app.start') e,
    ];
    final failures = [
      for (final e in events)
        if (e['outcome'] == 'failed' &&
            !DateTime.parse('${e['ts']}').isBefore(week))
          _slim(e),
    ].take(10).toList();

    return objectJson({
      'generated_at': isoLocal(now),
      'app_version': await s.appVersion(),
      'last_app_start': starts.isEmpty ? null : starts.first['ts'],
      'recording_now': recording,
      'memory_pressure': memory,
      'stages': stages,
      'recent_failures': failures,
      'queue': queue ?? 'unavailable',
      'attention': attention.isEmpty
          ? ['Nothing needs action based on the log and live state.']
          : attention,
      'content_free': true,
      'notes': [
        'Only features not yet proven in use are logged, so a stage that '
            'works and is verified (for example transcription, summaries, '
            'commitment extraction) appears only through pipeline_errors '
            'when it fails.',
        '"no data yet" means the stage has never fired in the retained log; '
            'it does not mean it is healthy.',
        'skipped means not done on purpose or not applicable; it is not a '
            'failure.',
        'delivered means a notification reached Notification Center. macOS '
            'does not say whether a banner was seen or held back by a Focus.',
      ],
    });
  }

  Map<String, Object?> _notificationDetail(
    List<Map<String, Object?>> events,
    DateTime now,
    DateTime day,
    DateTime week,
    List<String> attention,
  ) {
    List<Map<String, Object?>> of(String name) => [
      for (final e in events)
        if (e['event'] == name) e,
    ];
    final auth = of('notification.authorization');
    final request = of('notification.request');
    final delivered = of('notification.delivered');
    final presented = of('notification.presented');
    final response = of('notification.response');
    final inbox = of('notification.inbox_opened');
    final authLabels = auth.isEmpty
        ? null
        : (auth.first['labels'] as Map?)?.cast<String, Object?>();
    final posted24 = _tally(request, day)['ok']!;
    final delivered24 = _tally(delivered, day)['ok']!;
    final actions = <String, int>{};
    for (final e in response) {
      final ts = DateTime.tryParse('${e['ts']}');
      if (ts == null || ts.isBefore(week)) continue;
      final action = '${(e['labels'] as Map?)?['action']}';
      actions[action] = (actions[action] ?? 0) + 1;
    }
    final status = authLabels?['status'];
    if (status == 'denied') {
      attention.add(
        'Notifications are denied in System Settings > Notifications > '
        'Voice Weave, so summary-ready and record prompts cannot reach the '
        'user.',
      );
    } else if (status == 'notDetermined') {
      attention.add('Notification permission has not been decided yet.');
    } else if (authLabels != null &&
        (authLabels['alertStyle'] == 'none' ||
            authLabels['alertSetting'] == 'disabled')) {
      attention.add(
        'Notifications are allowed but banners are off (alert style none), '
        'so they land in Notification Center without a banner.',
      );
    }
    if (posted24 > 0 && delivered24 == 0) {
      attention.add(
        'Notifications: posted $posted24, delivered 0 in the last 24 h.',
      );
    } else if (posted24 > delivered24) {
      attention.add(
        'Notifications: posted $posted24, delivered $delivered24 in the last '
        '24 h.',
      );
    }
    final failed24 = _tally(request, day)['failed']!;
    if (failed24 > 0) {
      attention.add(
        '$failed24 notification request(s) were refused by macOS in the last '
        '24 h.',
      );
    }
    return {
      'authorization': authLabels == null
          ? 'unknown (no authorization event logged yet)'
          : {'as_of': auth.first['ts'], ...authLabels},
      'last_post': request.isEmpty ? null : _slim(request.first),
      'last_delivery': delivered.isEmpty ? null : _slim(delivered.first),
      'last_response': response.isEmpty ? null : _slim(response.first),
      'counts_24h': {
        'posted': posted24,
        'delivered': delivered24,
        'presented': _tally(presented, day)['ok'],
        'responses': _tally(response, day)['ok'],
        'inbox_opened': _tally(inbox, day)['ok'],
      },
      'counts_7d': {
        'posted': _tally(request, week)['ok'],
        'delivered': _tally(delivered, week)['ok'],
        'presented': _tally(presented, week)['ok'],
        'responses_by_action': actions,
        'inbox_opened': _tally(inbox, week)['ok'],
      },
      'limitation':
          'delivered means it reached Notification Center; macOS does not '
          'say whether a banner was seen or suppressed by a Focus.',
    };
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
            ? '\n## Summary\n(No summary yet. RequestSummary can queue one.)'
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
        'The meeting "${m.title}" has no summary yet. Call RequestSummary '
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
        ..writeln(
          '\n## ${b.template ?? 'Summary'} (${b.stamp ?? ''}'
          '${b.model == null ? '' : ', ${b.model}'})',
        )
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
        'or not transcribed yet). GetMeeting shows its status.',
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
      throw McpToolError('query is empty. Give one or more words to look for.');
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
      final exhaustive =
          only != null || since != null || until != null || speaker.isNotEmpty;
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
        'No commitment has the id "$id". Ids come from ListCommitments; '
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
          'note': 'Counts are complete; each list shows at most $cap rows.',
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
    if (capture == null ||
        capture.state.phase != MeetingCapturePhase.recording) {
      return objectJson({
        'recording': false,
        'phase': capture?.state.phase.name ?? 'unavailable',
        'note':
            'No recording is running. Finished meetings are in '
            'ListMeetings.',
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
        'No dictation has the id "$id". Ids come from ListDictations; '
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
    // Links a Copilot session to the launch that published this selection.
    Telemetry.instance.event(
      'mcp.selection_read',
      labels: {'selection_id': sel?.id ?? 'none'},
      counts: {
        'commitments': sel?.commitments.length ?? 0,
        'meetings': sel?.meetings.length ?? 0,
      },
    );
    if (sel == null) {
      return objectJson({
        'selected': false,
        'note':
            'Nothing has been selected since Voice Weave started. The user '
            'did not open this session from the Focus screen, so there is '
            'no pre-chosen context. Use GetDigest or ListCommitments to '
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
              'Context only. Read the ticked material with GetMeeting, '
              'GetSummary and GetTranscript as needed; you may read '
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
