import 'dart:async';

import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:material_ui/material_ui.dart';

import '../core_app/app_services.dart';
import '../core_app/commitments_board.dart';
import '../core_app/debug_hooks.dart';
import 'ds.dart';
import '../features/intelligence/meeting_summary_tab.dart';
import 'meeting_delete.dart';
import '../core_app/toaster.dart';
import '../features/memory/transcript_page.dart';

const _muted = Color(0xFF6B7780);
const _accent = Color(0xFF0F6B6B);

/// The open meeting: title, three tabs, and the body of the chosen tab. Both
/// new concepts use it; it holds only a tab choice and the notes field.
class MeetingDetail extends StatefulWidget {
  const MeetingDetail({super.key, required this.services, this.onClose});

  final AppServices services;

  /// Shown as a back/close button when not null (drawer or narrow layouts).
  final VoidCallback? onClose;

  @override
  State<MeetingDetail> createState() => _MeetingDetailState();
}

class _MeetingDetailState extends State<MeetingDetail> {
  int _tab = 0; // 0 Overview, 1 Summary, 2 Notes, 3 Transcript
  final _notes = TextEditingController();
  Timer? _saveTimer;
  String? _notesFor;

  @override
  void initState() {
    super.initState();
    debugMeetingTab.addListener(_fromHarness);
    debugUiAction.addListener(_uiHarness);
  }

  void _fromHarness() => setState(() => _tab = debugMeetingTab.value);

  void _uiHarness() {
    final open = widget.services.memory.open;
    if (debugUiAction.value == 'delnow' && open != null) {
      // Harness: the same delete and follow-up steps, without the dialog.
      final sv = widget.services;
      sv.store
          .deleteMeeting(open.id, choices: const {})
          .then((_) => afterMeetingDeleted(sv, open.id, open.title, true));
    }
    if (debugUiAction.value == 'deldlg' && open != null) {
      showMeetingDelete(context, widget.services, open.id, open.title);
    }
  }

  @override
  void dispose() {
    debugMeetingTab.removeListener(_fromHarness);
    debugUiAction.removeListener(_uiHarness);
    _saveTimer?.cancel();
    _notes.dispose();
    super.dispose();
  }

  String _sub(DateTime started, List<dynamic> segments) {
    final l = started.toLocal();
    final now = DateTime.now();
    final days = DateTime(
      now.year,
      now.month,
      now.day,
    ).difference(DateTime(l.year, l.month, l.day)).inDays;
    final day = days == 0
        ? 'Today'
        : days == 1
        ? 'Yesterday'
        : '${l.day}/${l.month}';
    final hm =
        '${l.hour.toString().padLeft(2, '0')}:${l.minute.toString().padLeft(2, '0')}';
    final parts = <String>['$day $hm'];
    if (segments.isNotEmpty) {
      final secs = (segments.last.end as Duration).inSeconds;
      parts.add(secs < 90 ? '$secs s' : '${(secs / 60).round()} min');
      final who = <String>{
        for (final g in segments)
          if ((g.speaker ?? '').toString().isNotEmpty) g.speaker.toString(),
      };
      if (who.isNotEmpty && who.length <= 4) parts.add(who.join(', '));
    }
    return parts.join(' · ');
  }

  void _syncNotes() {
    final memory = widget.services.memory;
    final open = memory.open;
    if (open == null) return;
    if (_notesFor != open.id ||
        (!memory.notesDirty && _notes.text != memory.draftNotes)) {
      _notesFor = open.id;
      _notes.text = memory.draftNotes;
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.services;
    return ListenableBuilder(
      listenable: s.memory,
      builder: (context, _) {
        final meeting = s.memory.open;
        if (meeting == null) {
          return Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 72,
                  height: 72,
                  decoration: BoxDecoration(
                    color: const Color(0xFFDDEDEB),
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: const Icon(
                    Icons.groups_outlined,
                    size: 34,
                    color: _accent,
                  ),
                ),
                const SizedBox(height: 14),
                Text(
                  s.memory.meetings.isEmpty
                      ? 'No meetings yet'
                      : 'Pick a meeting to read it',
                  style: const TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  s.memory.meetings.isEmpty
                      ? 'Record a call, or use New note, and it shows up here.'
                      : 'Its summary, commitments, notes and transcript open here.',
                  style: const TextStyle(color: _muted),
                ),
                if (s.memory.meetings.isEmpty) ...[
                  const SizedBox(height: 14),
                  FilledButton.icon(
                    icon: const Icon(Icons.fiber_manual_record, size: 14),
                    label: const Text('Record a meeting'),
                    onPressed: s.toggleRecording,
                  ),
                ],
              ],
            ),
          );
        }
        _syncNotes();
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 8, 0),
              child: Row(
                children: [
                  if (widget.onClose != null)
                    IconButton(
                      icon: const Icon(Icons.arrow_back, size: 18),
                      onPressed: widget.onClose,
                    ),
                  Text(
                    meeting.title == 'Meeting'
                        ? 'Untitled meeting'
                        : meeting.title,
                    style: const TextStyle(
                      fontSize: 22,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Text(
                      _tab == 3
                          ? 'You and Them are separate tracks'
                          : _sub(meeting.startedAt, s.memory.segments),
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 12.5, color: _muted),
                    ),
                  ),
                  if (_tab == 3 && s.memory.segments.isNotEmpty)
                    OutlinedButton.icon(
                      icon: const Icon(Icons.copy, size: 14),
                      label: const Text('Copy'),
                      onPressed: () => Clipboard.setData(
                        ClipboardData(
                          text: transcriptAsText(s.memory.segments),
                        ),
                      ),
                    ),
                  _copilotButton(s, meeting.id),
                  IconButton(
                    icon: const Icon(Icons.delete_outline, size: 18),
                    tooltip: 'Delete meeting',
                    onPressed: () => showMeetingDelete(
                      context,
                      s,
                      meeting.id,
                      meeting.title,
                    ),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Row(
                children: [
                  for (final (i, label) in const [
                    'Overview',
                    'Summary',
                    'Notes',
                    'Transcript',
                  ].indexed)
                    InkWell(
                      onTap: () => setState(() => _tab = i),
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 8,
                        ),
                        decoration: BoxDecoration(
                          border: Border(
                            bottom: BorderSide(
                              color: _tab == i ? _accent : Colors.transparent,
                              width: 2,
                            ),
                          ),
                        ),
                        child: Text(
                          label,
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: _tab == i
                                ? FontWeight.w600
                                : FontWeight.w400,
                            color: _tab == i ? _accent : _muted,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
            const Divider(),
            Expanded(child: _body(s, meeting.id)),
          ],
        );
      },
    );
  }

  /// Works on this meeting's commitments in Copilot. It replaces the
  /// board's current ticks with this meeting's, so the launch matches what
  /// the button promises.
  Widget _copilotButton(AppServices s, String meetingId) => ListenableBuilder(
    listenable: s.board,
    builder: (context, _) {
      final ids = [
        for (final i in s.board.items)
          if (i.meeting.id == meetingId) i.item.id,
      ];
      if (ids.isEmpty) return const SizedBox.shrink();
      return Padding(
        padding: const EdgeInsets.only(right: 6),
        child: FilledButton.icon(
          icon: const Icon(Icons.auto_awesome, size: 15),
          label: const Text('Work with Copilot'),
          onPressed: () async {
            s.board.selected
              ..clear()
              ..addAll(ids);
            final r = await s.board.workWithCopilot();
            if (r.problem != null) Toaster.instance.show(r.problem!);
          },
        ),
      );
    },
  );

  final _quotes = <String, String>{};
  String? _quotesFor;

  /// The quote behind each commitment, fetched once per meeting so the
  /// transcript can mark the lines they came from.
  void _loadQuotes(AppServices s, String meetingId, List<BoardItem> items) {
    final key = '$meetingId:${items.length}';
    if (_quotesFor == key) return;
    _quotesFor = key;
    () async {
      for (final i in items) {
        if (_quotes.containsKey(i.item.id)) continue;
        try {
          final page = await s.store.listFollowUpItemSources(
            i.item.id,
            limit: 1,
          );
          _quotes[i.item.id] =
              page.sources.firstOrNull?.source.reference?.quote ?? '';
        } catch (_) {
          _quotes[i.item.id] = '';
        }
      }
      if (mounted) setState(() {});
    }();
  }

  static String _norm(String t) => t
      .toLowerCase()
      .replaceAll(RegExp(r'[^a-z0-9 ]'), ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();

  Widget _overview(AppServices s, String meetingId) {
    return ListenableBuilder(
      listenable: s.board,
      builder: (context, _) {
        final mine = [
          for (final i in s.board.items)
            if (i.meeting.id == meetingId) i,
        ];
        _loadQuotes(s, meetingId, mine);
        final quotes = [
          for (final q in _quotes.entries)
            if (mine.any((i) => i.item.id == q.key) &&
                _norm(q.value).length >= 12)
              _norm(q.value),
        ];
        bool committed(String text) {
          final t = _norm(text);
          if (t.length < 8) return false;
          return quotes.any(
            (q) => t.contains(q) || (t.length >= 12 && q.contains(t)),
          );
        }

        final segments = s.memory.segments;
        final summary = _summaryText(s.memory.draftNotes);
        return Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Container(
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(color: line),
                  ),
                  child: segments.isEmpty
                      ? const Center(
                          child: Text(
                            'No transcript yet.',
                            style: TextStyle(color: _muted),
                          ),
                        )
                      : ListView.builder(
                          padding: const EdgeInsets.fromLTRB(18, 10, 18, 14),
                          itemCount: segments.length,
                          itemBuilder: (_, i) => TranscriptLine(
                            segments[i],
                            committed: committed(segments[i].text),
                          ),
                        ),
                ),
              ),
              const SizedBox(width: 16),
              SizedBox(
                width: 340,
                child: ListView(
                  children: [
                    _dockCard(
                      'COMMITMENTS',
                      mine.isEmpty
                          ? [
                              Text(
                                s.board.loading
                                    ? 'Loading...'
                                    : 'No commitments found in this meeting.',
                                style: const TextStyle(color: _muted),
                              ),
                            ]
                          : [
                              for (final e in mine)
                                CommitmentLine(
                                  store: s.store,
                                  board: s.board,
                                  entry: e,
                                  indent: 0,
                                ),
                            ],
                    ),
                    const SizedBox(height: 12),
                    _dockCard('SUMMARY', [
                      Text(
                        summary.isEmpty ? 'No summary yet.' : summary,
                        maxLines: 8,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(height: 1.5, color: _muted),
                      ),
                      const SizedBox(height: 8),
                      TextButton(
                        onPressed: () => setState(() => _tab = 1),
                        child: const Text('Open summary'),
                      ),
                    ]),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  /// The generated summary sits in the notes after this marker.
  static String _summaryText(String notes) {
    final at = notes.indexOf('AI summary');
    if (at < 0) return '';
    return notes
        .substring(at + 'AI summary'.length)
        .replaceFirst(RegExp(r'^[:\s-]+'), '')
        .trim();
  }

  Widget _dockCard(String title, List<Widget> children) => Container(
    padding: const EdgeInsets.all(16),
    decoration: BoxDecoration(
      color: Colors.white,
      borderRadius: BorderRadius.circular(16),
      border: Border.all(color: line),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title,
          style: const TextStyle(
            fontSize: 11,
            letterSpacing: .8,
            fontWeight: FontWeight.w700,
            color: _muted,
          ),
        ),
        const SizedBox(height: 10),
        ...children,
      ],
    ),
  );

  Widget _body(AppServices s, String meetingId) {
    switch (_tab) {
      case 0:
        return _overview(s, meetingId);
      case 2:
        return Padding(
          padding: const EdgeInsets.all(12),
          child: TextField(
            controller: _notes,
            maxLines: null,
            expands: true,
            textAlignVertical: TextAlignVertical.top,
            style: const TextStyle(fontSize: 13.5, height: 1.4),
            decoration: const InputDecoration(
              hintText: 'Your notes (saved automatically)',
              border: InputBorder.none,
            ),
            onChanged: (text) {
              s.memory.updateDraftNotes(text);
              _saveTimer?.cancel();
              _saveTimer = Timer(
                const Duration(milliseconds: 900),
                s.memory.saveNotes,
              );
            },
          ),
        );
      case 3:
        final segments = s.memory.segments;
        if (segments.isEmpty) {
          return const Center(
            child: Text('No transcript yet.', style: TextStyle(color: _muted)),
          );
        }
        return Stack(
          children: [
            ListView.builder(
              padding: const EdgeInsets.fromLTRB(16, 8, 24, 16),
              itemCount: segments.length,
              itemBuilder: (_, i) => TranscriptLine(segments[i]),
            ),
          ],
        );
      default:
        return MeetingSummaryTab(
          key: ValueKey(meetingId),
          meetingId: meetingId,
          store: s.store,
          memory: s.memory,
          settings: s.settings,
          autopilot: s.autopilot,
          board: s.board,
        );
    }
  }
}
