import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../core_app/app_services.dart';
import '../core/follow_up.dart';
import '../core_app/commitments_board.dart';
import '../core_app/debug_hooks.dart';
import '../core_app/toaster.dart';
import '../storage/encrypted_meeting_store.dart';
import '../ui_kit/ds.dart';
import '../ui_kit/meeting_detail.dart';
import 'inbox_page.dart';

/// The meeting feed grouped by day, with the open meeting beside it. A Select
/// mode, and a banner for empty recordings, let several meetings be deleted
/// at once.
class MeetingsPage extends StatefulWidget {
  const MeetingsPage({super.key, required this.services});

  final AppServices services;

  @override
  State<MeetingsPage> createState() => _MeetingsPageState();
}

class _MeetingsPageState extends State<MeetingsPage> {
  AppServices get services => widget.services;

  bool _selecting = false;
  final _picked = <String>{};
  Set<String> _empty = {};
  String _emptyKey = '';
  bool _deleting = false;

  /// Meetings with no transcript, older than half an hour and not waiting in
  /// the processing queue, so a recording still being processed is never
  /// offered for clean-up.
  @override
  void initState() {
    super.initState();
    debugUiAction.addListener(_fromHarness);
  }

  @override
  void dispose() {
    debugUiAction.removeListener(_fromHarness);
    super.dispose();
  }

  void _fromHarness() {
    switch (debugUiAction.value) {
      case 'review':
        setState(() {
          _selecting = true;
          _picked
            ..clear()
            ..addAll(_empty);
        });
      case 'bulkdlg':
        unawaited(_deletePicked());
    }
  }

  Future<void> _findEmpty() async {
    final s = services;
    final key = s.memory.meetings.map((m) => m.id).join(',');
    if (key == _emptyKey) return;
    _emptyKey = key;
    final queued = {for (final j in s.queue.jobs) j.id};
    final cutoff = DateTime.now().subtract(const Duration(minutes: 30));
    final found = <String>{};
    for (final m in s.memory.meetings.take(40)) {
      if (m.startedAt.isAfter(cutoff) || queued.contains(m.id)) continue;
      try {
        final t = await s.store.readCurrentTranscript(m.id);
        if (t != null && t.segments.isNotEmpty) continue;
        final notes = await s.store.readMeetingNotes(m.id);
        if (notes.trim().isNotEmpty) continue;
        final impact = await s.store.meetingFollowUpImpact(m.id, limit: 1);
        if (impact.items.isNotEmpty) continue;
        found.add(m.id);
      } catch (_) {
        // A meeting that cannot be read is never offered for deletion.
      }
    }
    if (mounted) setState(() => _empty = found);
  }

  Future<void> _deletePicked() async {
    final s = services;
    final ids = _picked.toList();
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(
          'Delete ${ids.length} meeting${ids.length == 1 ? '' : 's'}?',
        ),
        content: SizedBox(
          width: 440,
          child: Text(
            ids.every(_empty.contains)
                ? 'These recordings have no transcript, notes or commitments. '
                      'The audio will be removed from this Mac. It cannot be '
                      'undone. Backups and system caches are not securely erased.'
                : 'This removes each meeting\u2019s audio, transcript and notes. '
                      'Commitments that cite them stay, with the source marked '
                      'as removed. It cannot be undone.',
            style: const TextStyle(height: 1.4),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Keep them'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: red),
            onPressed: () => Navigator.pop(context, true),
            child: Text('Delete ${ids.length}'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    setState(() => _deleting = true);
    var removed = 0;
    for (final id in ids) {
      try {
        final plan = await s.store.planMeetingDeletion(id);
        await s.store.deleteMeeting(
          id,
          choices: {
            for (final a in plan.affectedFollowUpItems.items)
              a.item.id: FollowUpDeletionChoice.keepDetached,
          },
        );
        removed++;
      } catch (_) {
        // Keep going; the toast reports how many were removed.
      }
    }
    if (s.memory.open != null && ids.contains(s.memory.open!.id)) {
      s.memory.closeMeeting();
    }
    await s.memory.refreshMeetings();
    await s.board.load();
    _emptyKey = '';
    if (!mounted) return;
    setState(() {
      _deleting = false;
      _selecting = false;
      _picked.clear();
    });
    final left = s.memory.meetings;
    if (s.memory.open == null && left.isNotEmpty) {
      await s.memory.openMeeting(
        meetingId: left.first.id,
        title: left.first.title,
        startedAt: left.first.startedAt,
      );
    }
    Toaster.instance.show(
      removed == ids.length
          ? 'Deleted $removed meeting${removed == 1 ? '' : 's'}.'
          : 'Deleted $removed of ${ids.length}. The rest could not be removed.',
    );
  }

  String _day(DateTime d) {
    final l = d.toLocal();
    final now = DateTime.now();
    final diff = DateTime(
      now.year,
      now.month,
      now.day,
    ).difference(DateTime(l.year, l.month, l.day)).inDays;
    if (diff == 0) return 'Today';
    if (diff == 1) return 'Yesterday';
    return '${l.day}/${l.month}/${l.year}';
  }

  @override
  Widget build(BuildContext context) {
    final s = services;
    return ListenableBuilder(
      listenable: Listenable.merge([s.memory, s.board, s.queue]),
      builder: (context, _) {
        unawaited(_findEmpty());
        final children = <Widget>[
          _listHeader(),
          if (!_selecting && _empty.isNotEmpty) _emptyBanner(),
        ];
        String? last;
        for (final m in s.memory.meetings) {
          final day = _day(m.startedAt);
          if (day != last) {
            last = day;
            children.add(
              Padding(
                padding: const EdgeInsets.fromLTRB(8, 12, 8, 6),
                child: Text(
                  day.toUpperCase(),
                  style: const TextStyle(
                    fontSize: 11,
                    letterSpacing: .8,
                    color: muted,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            );
          }
          children.add(_row(m));
        }
        if (s.memory.hasMoreMeetings) {
          children.add(
            TextButton(
              onPressed: s.memory.loadMoreMeetings,
              child: const Text('Load older meetings'),
            ),
          );
        }
        return Stack(
          children: [
            Row(
              children: [
                Container(
                  width: 330,
                  color: const Color(0xFFF8FAFB),
                  padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
                  child: ListView(children: children),
                ),
                const VerticalDivider(),
                Expanded(child: MeetingDetail(services: s)),
              ],
            ),
            if (_selecting) _selectBar(),
          ],
        );
      },
    );
  }

  Widget _listHeader() => Padding(
    padding: const EdgeInsets.fromLTRB(4, 6, 0, 0),
    child: Row(
      children: [
        Text(
          '${services.memory.meetings.length} meetings',
          style: const TextStyle(fontSize: 12.5, color: muted),
        ),
        const Spacer(),
        TextButton(
          onPressed: () => setState(() {
            _selecting = !_selecting;
            _picked.clear();
          }),
          child: Text(_selecting ? 'Cancel' : 'Select'),
        ),
      ],
    ),
  );

  Widget _emptyBanner() => Container(
    margin: const EdgeInsets.fromLTRB(0, 4, 0, 4),
    padding: const EdgeInsets.fromLTRB(12, 10, 8, 10),
    decoration: BoxDecoration(
      color: soft,
      borderRadius: BorderRadius.circular(12),
    ),
    child: Row(
      children: [
        const Icon(Icons.auto_awesome, size: 16, color: accent),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            '${_empty.length} empty recording${_empty.length == 1 ? '' : 's'}',
            style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13),
          ),
        ),
        TextButton(
          onPressed: () => setState(() {
            _selecting = true;
            _picked
              ..clear()
              ..addAll(_empty);
          }),
          child: const Text('Review'),
        ),
      ],
    ),
  );

  Widget _selectBar() => Positioned(
    left: 346,
    right: 24,
    bottom: 18,
    child: Material(
      elevation: 6,
      borderRadius: BorderRadius.circular(14),
      color: Colors.white,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        child: Row(
          children: [
            Text(
              '${_picked.length} selected',
              style: const TextStyle(fontWeight: FontWeight.w700),
            ),
            const Spacer(),
            if (_empty.isNotEmpty)
              TextButton(
                onPressed: () => setState(
                  () => _picked
                    ..clear()
                    ..addAll(_empty),
                ),
                child: const Text('Select all empty'),
              ),
            TextButton(
              onPressed: () => setState(() {
                _selecting = false;
                _picked.clear();
              }),
              child: const Text('Cancel'),
            ),
            const SizedBox(width: 6),
            FilledButton.icon(
              style: FilledButton.styleFrom(backgroundColor: red),
              onPressed: _picked.isEmpty || _deleting ? null : _deletePicked,
              icon: const Icon(Icons.delete_outline, size: 16),
              label: Text(
                _deleting
                    ? 'Deleting\u2026'
                    : 'Delete ${_picked.length} meeting${_picked.length == 1 ? '' : 's'}',
              ),
            ),
          ],
        ),
      ),
    ),
  );

  Widget _row(MeetingOverview m) {
    final s = services;
    final mine = [
      for (final i in s.board.items)
        if (i.meeting.id == m.id) i,
    ];
    final review = mine.where((i) => i.stage == Stage.review).length;
    final on = s.memory.open?.id == m.id;
    final t = m.startedAt.toLocal();
    final hm =
        '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';
    return InkWell(
      borderRadius: BorderRadius.circular(10),
      onTap: _selecting
          ? () => setState(() {
              if (!_picked.remove(m.id)) _picked.add(m.id);
            })
          : () => s.memory.openMeeting(
              meetingId: m.id,
              title: m.title,
              startedAt: m.startedAt,
            ),
      child: Container(
        margin: const EdgeInsets.only(bottom: 3),
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
        decoration: BoxDecoration(
          color: on ? soft : null,
          borderRadius: BorderRadius.circular(10),
        ),
        child: Row(
          children: [
            if (_selecting)
              Padding(
                padding: const EdgeInsets.only(right: 10),
                child: Icon(
                  _picked.contains(m.id)
                      ? Icons.check_box
                      : Icons.check_box_outline_blank,
                  size: 20,
                  color: _picked.contains(m.id) ? accent : muted,
                ),
              ),
            Expanded(child: _rowText(m, review, mine, hm)),
          ],
        ),
      ),
    );
  }

  Widget _rowText(
    MeetingOverview m,
    int review,
    List<BoardItem> mine,
    String hm,
  ) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          meetingTitle(m.title),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
        ),
        const SizedBox(height: 3),
        Row(
          children: [
            Text(hm, style: const TextStyle(fontSize: 12, color: muted)),
            const SizedBox(width: 8),
            if (review > 0)
              Pill('$review to review')
            else if (mine.isNotEmpty)
              const Pill('Done', color: muted, fill: Color(0xFFEEF0F2))
            else if (_empty.contains(m.id))
              const Pill('Empty', color: amber, fill: Color(0x1FB26A00)),
          ],
        ),
      ],
    );
  }
}
