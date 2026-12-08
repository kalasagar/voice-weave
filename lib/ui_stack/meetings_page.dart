import 'package:material_ui/material_ui.dart';

import '../core_app/app_services.dart';
import '../core_app/commitments_board.dart';
import '../storage/encrypted_meeting_store.dart';
import '../ui_kit/ds.dart';
import '../ui_kit/meeting_detail.dart';
import 'inbox_page.dart';

/// The meeting feed grouped by day, with the open meeting beside it.
class MeetingsPage extends StatelessWidget {
  const MeetingsPage({super.key, required this.services});

  final AppServices services;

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
      listenable: Listenable.merge([s.memory, s.board]),
      builder: (context, _) {
        final children = <Widget>[];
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
        return Row(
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
        );
      },
    );
  }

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
      onTap: () => s.memory.openMeeting(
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
        child: Column(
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
                  const Pill('Done', color: muted, fill: Color(0xFFEEF0F2)),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
