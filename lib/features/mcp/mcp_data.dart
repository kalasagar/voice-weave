import 'dart:async';

import '../../core/evidence.dart';
import '../../core/meeting.dart';
import '../../core/follow_up.dart';
import '../../storage/encrypted_meeting_store.dart';
import '../automation/meeting_autopilot.dart';
import '../intelligence/ai_settings.dart';
import '../meeting_capture/meeting_capture_controller.dart';
import '../queue/processing_queue.dart';
import 'mcp_views.dart';

/// What the MCP tools reach in the running app. Getters, not values, because
/// the controllers are created after the server starts.
class McpServices {
  McpServices({
    required this.store,
    required this.settings,
    required this.autopilot,
    required this.capture,
    required this.onChanged,
    required this.appVersion,
    this.queue = _noQueue,
  });

  final EncryptedMeetingStore store;
  final AiSettings? Function() settings;
  final MeetingAutopilot? Function() autopilot;
  final MeetingCaptureController? Function() capture;

  /// Called after a tool changed data, so the app's boards reload.
  final Future<void> Function() onChanged;
  final Future<String?> Function() appVersion;
  final ProcessingQueue? Function() queue;

  static ProcessingQueue? _noQueue() => null;

  bool get enabled => settings()?.mcpEnabled ?? true;
}

/// One commitment the user ticked in Focus.
class McpPickedCommitment {
  const McpPickedCommitment({
    required this.id,
    required this.text,
    required this.status,
    required this.createdAt,
    required this.meetingId,
    required this.meetingTitle,
  });

  final String id;
  final String text;
  final String status;
  final DateTime createdAt;
  final String meetingId;
  final String meetingTitle;
}

/// A meeting the user pointed the session at, and which material they ticked.
class McpPickedMeeting {
  const McpPickedMeeting({
    required this.id,
    required this.title,
    required this.startedAt,
    this.summary = false,
    this.transcript = false,
    this.notes = false,
  });

  final String id;
  final String title;
  final DateTime startedAt;
  final bool summary;
  final bool transcript;
  final bool notes;
}

/// The last Focus selection. Context for GetSelection, never a limit.
class McpSelection {
  McpSelection({
    required this.commitments,
    required this.meetings,
    DateTime? at,
  }) : at = at ?? DateTime.now(),
       id = 'sel-${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}';

  /// Opaque id so the activity log can link a launch to the call that read it.
  final String id;

  final List<McpPickedCommitment> commitments;
  final List<McpPickedMeeting> meetings;
  final DateTime at;
}

class CommitRow {
  const CommitRow(this.item, this.meeting);

  final FollowUpItem item;
  final MeetingOverview meeting;
}

/// Meetings and commitments at one moment. Built a page at a time from the
/// store, the same way the Focus board loads them.
class McpSnapshot {
  McpSnapshot(this.meetings, this.commitments, this.at)
    : byId = {for (final m in meetings) m.id: m} {
    for (final c in commitments) {
      (byMeeting[c.meeting.id] ??= []).add(c);
    }
  }

  final List<MeetingOverview> meetings;
  final List<CommitRow> commitments;
  final DateTime at;
  final Map<String, MeetingOverview> byId;
  final Map<String, List<CommitRow>> byMeeting = {};

  CommitRow? commitment(String id) {
    for (final c in commitments) {
      if (c.item.id == id) return c;
    }
    return null;
  }
}

/// Facts derived from one meeting's transcript and notes. Never the text.
class MeetingStats {
  MeetingStats({
    required this.lines,
    required this.turns,
    required this.speakers,
    required this.firstStart,
    required this.lastEnd,
    required this.summaryCount,
    required this.template,
    required this.hasNotes,
  });

  final int lines;
  final int turns;
  final List<String> speakers;
  final Duration? firstStart;
  final Duration? lastEnd;
  final int summaryCount;
  final String? template;
  final bool hasNotes;

  bool get hasTranscript => lines > 0;
  bool get hasSummary => summaryCount > 0;
  int get durationSeconds => lastEnd?.inSeconds ?? 0;

  String get status => !hasTranscript
      ? 'empty'
      : hasSummary
      ? 'processed'
      : 'no_summary';
}

class _Cached<T> {
  _Cached(this.value) : at = DateTime.now();
  final T value;
  final DateTime at;
  bool fresh(Duration ttl) => DateTime.now().difference(at) < ttl;
}

/// Reads the store for the tools and keeps short-lived caches, so a client
/// paging or filtering does not re-open the database for every row. Caches
/// are cleared by [invalidate] whenever a tool writes.
class McpData {
  McpData(this.store);

  final EncryptedMeetingStore store;

  static const _snapshotTtl = Duration(seconds: 20);
  static const _statsTtl = Duration(minutes: 2);
  static const _transcriptTtl = Duration(seconds: 30);

  _Cached<McpSnapshot>? _snapshot;
  Future<McpSnapshot>? _loading;
  final _stats = <String, _Cached<MeetingStats>>{};
  final _notes = <String, _Cached<String>>{};
  final _transcripts = <String, _Cached<TranscriptRevision?>>{};

  void invalidate() {
    _snapshot = null;
    _stats.clear();
    _notes.clear();
    _transcripts.clear();
  }

  Future<McpSnapshot> snapshot({bool fresh = false}) {
    final cached = _snapshot;
    if (!fresh && cached != null && cached.fresh(_snapshotTtl)) {
      return Future.value(cached.value);
    }
    return _loading ??= _load().whenComplete(() => _loading = null);
  }

  Future<McpSnapshot> _load() async {
    final meetings = <MeetingOverview>[];
    final commitments = <CommitRow>[];
    String? before;
    do {
      final page = await store.listMeetings(limit: 25, beforeId: before);
      for (final meeting in page.meetings) {
        meetings.add(meeting);
        String? after;
        do {
          final impact = await store.meetingFollowUpImpact(
            meeting.id,
            limit: 25,
            afterId: after,
          );
          for (final e in impact.items) {
            if (e.item.kind == FollowUpKind.commitment) {
              commitments.add(CommitRow(e.item, meeting));
            }
          }
          after = impact.nextAfterId;
        } while (after != null);
      }
      before = page.nextBeforeId;
    } while (before != null);
    final snap = McpSnapshot(meetings, commitments, DateTime.now());
    _snapshot = _Cached(snap);
    return snap;
  }

  /// The meeting, or an error that says how to find a valid id.
  Future<MeetingOverview> meeting(Object? id) async {
    final key = '${id ?? ''}'.trim();
    if (key.isEmpty) {
      throw McpToolError(
        'meeting_id is missing. Get one from ListMeetings, Search or '
        'GetDigest.',
      );
    }
    var snap = await snapshot();
    var m = snap.byId[key];
    if (m == null) {
      snap = await snapshot(fresh: true);
      m = snap.byId[key];
    }
    if (m == null) {
      throw McpToolError(
        'No meeting has the id "$key". Ids come from ListMeetings, Search '
        'or GetDigest; copy one exactly.',
      );
    }
    return m;
  }

  Future<String> notes(String meetingId) async {
    final c = _notes[meetingId];
    if (c != null && c.fresh(_statsTtl)) return c.value;
    final text = await store.readMeetingNotes(meetingId);
    _notes[meetingId] = _Cached(text);
    return text;
  }

  Future<TranscriptRevision?> transcript(String meetingId) async {
    final c = _transcripts[meetingId];
    if (c != null && c.fresh(_transcriptTtl)) return c.value;
    final t = await store.readCurrentTranscript(meetingId);
    if (_transcripts.length >= 6) _transcripts.remove(_transcripts.keys.first);
    _transcripts[meetingId] = _Cached(t);
    return t;
  }

  Future<MeetingStats> stats(String meetingId) async {
    final c = _stats[meetingId];
    if (c != null && c.fresh(_statsTtl)) return c.value;
    final t = await store.readCurrentTranscript(meetingId);
    final notesText = await notes(meetingId);
    final parts = parseNotes(notesText);
    final segs = t?.segments ?? const <TranscriptSegment>[];
    final speakers = <String>[];
    for (final s in segs) {
      final who = speakerOf(s);
      if (!speakers.contains(who)) speakers.add(who);
    }
    final value = MeetingStats(
      lines: segs.length,
      turns: mergeTurns(segs).length,
      speakers: speakers,
      firstStart: segs.isEmpty ? null : segs.first.start,
      lastEnd: segs.isEmpty ? null : segs.last.end,
      summaryCount: parts.summaries.length,
      template: parts.summaries.isEmpty ? null : parts.summaries.last.template,
      hasNotes: parts.userNotes.isNotEmpty,
    );
    _stats[meetingId] = _Cached(value);
    return value;
  }

  /// Stats for several meetings, a few at a time.
  Future<Map<String, MeetingStats>> statsFor(Iterable<String> ids) async {
    final queue = ids.toList();
    final out = <String, MeetingStats>{};
    Future<void> worker() async {
      while (queue.isNotEmpty) {
        final id = queue.removeLast();
        try {
          out[id] = await stats(id);
        } catch (_) {
          // An unreadable meeting is left out of filtered results.
        }
      }
    }

    await Future.wait([for (var i = 0; i < 4; i++) worker()]);
    return out;
  }

  /// Sources of one commitment, oldest first. Detached sources are skipped.
  Future<List<SourceReference>> sources(String itemId, {int max = 10}) async {
    final out = <SourceReference>[];
    int? after;
    try {
      do {
        final page = await store.listFollowUpItemSources(
          itemId,
          limit: 10,
          afterPosition: after,
        );
        for (final e in page.sources) {
          final r = e.source.reference;
          if (r != null) out.add(r);
        }
        after = page.nextAfterPosition;
      } while (after != null && out.length < max);
    } catch (_) {
      // A commitment whose sources cannot be read is still listed.
    }
    return out;
  }

  /// The line number of a source in its meeting's current transcript, or
  /// null when that revision is no longer current.
  Future<int?> lineOf(SourceReference ref) async {
    try {
      final t = await transcript(ref.meetingId);
      if (t == null) return null;
      final i = t.segments.indexWhere((s) => s.id == ref.segmentId);
      return i < 0 ? null : i;
    } catch (_) {
      return null;
    }
  }
}
