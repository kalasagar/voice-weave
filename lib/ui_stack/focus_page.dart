import 'package:material_ui/material_ui.dart';

import '../core_app/app_services.dart';
import '../core_app/commitments_board.dart';
import '../core_app/toaster.dart';
import '../ui_kit/ds.dart';
import 'inbox_page.dart';

/// The home screen: what you promised, ordered by when it matters, with one
/// tap to work on it with Copilot. New commitments that still need a decision
/// are a single banner that opens the Inbox.
class FocusPage extends StatelessWidget {
  const FocusPage({
    super.key,
    required this.services,
    required this.onOpenSource,
    required this.onReview,
    required this.onShowStage,
  });

  final AppServices services;
  final void Function(BoardItem item) onOpenSource;
  final VoidCallback onReview;
  final void Function(Stage stage) onShowStage;

  static const _groups = ['Overdue', 'Today', 'This week', 'Up next'];

  /// Which group a commitment belongs to; undated ones are "Up next".
  static String _groupOf(DateTime? due) {
    if (due == null) return 'Up next';
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final l = due.toLocal();
    final day = DateTime(l.year, l.month, l.day);
    if (day.isBefore(today)) return 'Overdue';
    if (day == today) return 'Today';
    if (day.difference(today).inDays < 7) return 'This week';
    return 'Up next';
  }

  @override
  Widget build(BuildContext context) {
    final board = services.board;
    return ListenableBuilder(
      listenable: board,
      builder: (context, _) {
        final todo = [
          for (final i in board.items)
            if (i.item.status == 'mine') i,
        ];
        final waiting = [
          for (final i in board.items)
            if (i.stage == Stage.followUp) i,
        ]..sort((a, b) => a.item.updatedAt.compareTo(b.item.updatedAt));
        final byGroup = <String, List<BoardItem>>{
          for (final g in _groups) g: [],
        };
        for (final i in todo) {
          byGroup[_groupOf(i.item.dueAt)]!.add(i);
        }
        for (final list in byGroup.values) {
          list.sort((a, b) {
            final x = a.item.dueAt, y = b.item.dueAt;
            if (x != null && y != null) return x.compareTo(y);
            return b.item.createdAt.compareTo(a.item.createdAt);
          });
        }
        return Stack(
          children: [
            LayoutBuilder(
              builder: (context, c) {
                final wide = c.maxWidth >= 980;
                final main = _main(board, byGroup, todo.isEmpty);
                final side = _waiting(waiting);
                return ListView(
                  padding: const EdgeInsets.fromLTRB(26, 18, 26, 90),
                  children: [
                    _header(board),
                    const SizedBox(height: 14),
                    if (wide)
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(flex: 16, child: main),
                          const SizedBox(width: 20),
                          SizedBox(width: 340, child: side),
                        ],
                      )
                    else ...[
                      main,
                      const SizedBox(height: 18),
                      side,
                    ],
                  ],
                );
              },
            ),
            if (board.selected.isNotEmpty) _dock(board),
          ],
        );
      },
    );
  }

  Widget _header(CommitmentsBoard board) {
    final since = DateTime.now().subtract(const Duration(days: 7));
    final week = board.items
        .where(
          (i) => i.item.createdAt.isAfter(since) && i.stage != Stage.rejected,
        )
        .toList();
    final done = week.where((i) => i.item.status == 'done').length;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        const Text(
          'Focus',
          style: TextStyle(fontSize: 22, fontWeight: FontWeight.w700),
        ),
        const SizedBox(width: 14),
        const Expanded(
          child: Text(
            'What you promised, and what to do about it today.',
            style: TextStyle(fontSize: 12.5, color: muted),
            overflow: TextOverflow.ellipsis,
          ),
        ),
        if (week.isNotEmpty) ...[
          const Text(
            'THIS WEEK',
            style: TextStyle(
              fontSize: 11,
              letterSpacing: .8,
              color: muted,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(width: 10),
          Text(
            '$done of ${week.length} done',
            style: const TextStyle(fontWeight: FontWeight.w600),
          ),
          const SizedBox(width: 10),
          ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: SizedBox(
              width: 120,
              height: 8,
              child: LinearProgressIndicator(
                value: done / week.length,
                backgroundColor: line,
                color: green,
              ),
            ),
          ),
        ],
      ],
    );
  }

  Widget _banner(CommitmentsBoard board) {
    final n = board.count(Stage.review);
    if (n == 0) return const SizedBox.shrink();
    final meetings = <String>{
      for (final i in board.items)
        if (i.stage == Stage.review) meetingTitle(i.meeting.title),
    }.toList();
    final where = meetings.length == 1
        ? 'from ${meetings.first}'
        : 'from ${meetings.first} and ${meetings.length - 1} more';
    return Container(
      margin: const EdgeInsets.only(bottom: 14),
      padding: const EdgeInsets.fromLTRB(16, 10, 10, 10),
      decoration: BoxDecoration(
        color: soft,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        children: [
          const Icon(Icons.inbox_outlined, color: accent, size: 20),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              '$n new commitment${n == 1 ? '' : 's'} $where',
              style: const TextStyle(
                color: accent,
                fontWeight: FontWeight.w600,
              ),
              overflow: TextOverflow.ellipsis,
            ),
          ),
          FilledButton(onPressed: onReview, child: const Text('Review them')),
        ],
      ),
    );
  }

  Widget _main(
    CommitmentsBoard board,
    Map<String, List<BoardItem>> byGroup,
    bool empty,
  ) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _banner(board),
        if (empty)
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(28),
            decoration: _card,
            child: Column(
              children: [
                const Icon(Icons.check_circle_outline, color: green, size: 34),
                const SizedBox(height: 10),
                const Text(
                  'Nothing to do right now',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 4),
                Text(
                  board.count(Stage.review) > 0
                      ? 'Review the new commitments to add some here.'
                      : 'Commitments you accept from a call land here.',
                  style: const TextStyle(color: muted),
                ),
              ],
            ),
          )
        else
          Container(
            width: double.infinity,
            decoration: _card,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final g in _groups)
                  if (byGroup[g]!.isNotEmpty) ...[
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 12, 16, 2),
                      child: Text(
                        g.toUpperCase(),
                        style: TextStyle(
                          fontSize: 11,
                          letterSpacing: .8,
                          fontWeight: FontWeight.w600,
                          color: g == 'Overdue' ? amber : muted,
                        ),
                      ),
                    ),
                    for (final i in byGroup[g]!) _row(board, i, g),
                  ],
                const SizedBox(height: 6),
              ],
            ),
          ),
      ],
    );
  }

  Widget _row(CommitmentsBoard board, BoardItem e, String group) {
    final picked = board.selected.contains(e.item.id);
    return Container(
      color: picked ? const Color(0x0F1F5F64) : null,
      padding: const EdgeInsets.fromLTRB(10, 6, 12, 6),
      child: Row(
        children: [
          Checkbox(
            visualDensity: VisualDensity.compact,
            value: picked,
            onChanged: (_) => board.toggle(e.item.id),
          ),
          Expanded(
            child: InkWell(
              onTap: () => onOpenSource(e),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    railText(e.item.text, keepVerb: true, size: 14.5),
                    const SizedBox(height: 2),
                    Text(
                      '${meetingTitle(e.meeting.title)} · ${whenLabel(e.meeting.startedAt)}',
                      style: const TextStyle(fontSize: 12, color: muted),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ),
              ),
            ),
          ),
          if (e.item.dueAt != null)
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: Pill(
                group == 'Overdue' ? 'late' : dueLabel(e.item.dueAt),
                color: group == 'Overdue' ? amber : muted,
                fill: group == 'Overdue'
                    ? const Color(0x1FB26A00)
                    : const Color(0xFFF1F3F5),
              ),
            ),
          TextButton.icon(
            icon: const Icon(Icons.play_arrow, size: 16),
            label: const Text('Copilot'),
            onPressed: () async {
              board.selected
                ..clear()
                ..add(e.item.id);
              final problem = await board.workWithCopilot();
              if (problem != null) Toaster.instance.show(problem);
            },
          ),
          TextButton.icon(
            style: TextButton.styleFrom(foregroundColor: green),
            icon: const Icon(Icons.check, size: 16),
            label: const Text('Done'),
            onPressed: () =>
                board.setStatusUndoable([e.item], 'done', 'Marked as done'),
          ),
        ],
      ),
    );
  }

  Widget _waiting(List<BoardItem> waiting) {
    String ago(DateTime d) {
      final days = DateTime.now().difference(d).inDays;
      return days <= 0 ? 'today' : '$days day${days == 1 ? '' : 's'}';
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            const Text(
              'WAITING ON OTHERS',
              style: TextStyle(
                fontSize: 11,
                letterSpacing: .8,
                color: muted,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(width: 8),
            Pill(
              '${waiting.length}',
              color: muted,
              fill: const Color(0xFFF1F3F5),
            ),
            const Spacer(),
            if (waiting.length > 5)
              TextButton(
                onPressed: () => onShowStage(Stage.followUp),
                child: const Text('See all'),
              ),
          ],
        ),
        const SizedBox(height: 6),
        Container(
          width: double.infinity,
          decoration: _card,
          child: waiting.isEmpty
              ? const Padding(
                  padding: EdgeInsets.all(16),
                  child: Text(
                    'Nobody owes you anything right now.',
                    style: TextStyle(color: muted, fontSize: 12.5),
                  ),
                )
              : Column(
                  children: [
                    for (final e in waiting.take(5))
                      InkWell(
                        onTap: () => onOpenSource(e),
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
                          child: Row(
                            children: [
                              Expanded(
                                child: railText(e.item.text, keepVerb: true),
                              ),
                              const SizedBox(width: 10),
                              Text(
                                ago(e.item.updatedAt),
                                style: const TextStyle(
                                  fontSize: 12,
                                  color: amber,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                  ],
                ),
        ),
      ],
    );
  }

  Widget _dock(CommitmentsBoard board) => Positioned(
    left: 0,
    right: 0,
    bottom: 22,
    child: Center(
      child: Container(
        padding: const EdgeInsets.fromLTRB(22, 8, 8, 8),
        decoration: BoxDecoration(
          color: const Color(0xFF101820),
          borderRadius: BorderRadius.circular(999),
          boxShadow: const [
            BoxShadow(color: Color(0x59000000), blurRadius: 24),
          ],
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              '${board.selected.length} selected',
              style: const TextStyle(color: Colors.white),
            ),
            const SizedBox(width: 14),
            FilledButton.icon(
              style: FilledButton.styleFrom(
                backgroundColor: const Color(0xFF5CE0CF),
                foregroundColor: const Color(0xFF06201C),
              ),
              icon: const Icon(Icons.play_arrow, size: 18),
              label: const Text('Work on these with Copilot'),
              onPressed: () async {
                final problem = await board.workWithCopilot();
                if (problem != null) Toaster.instance.show(problem);
              },
            ),
          ],
        ),
      ),
    ),
  );

  static final _card = BoxDecoration(
    color: Colors.white,
    borderRadius: BorderRadius.circular(12),
    border: Border.all(color: line),
  );
}
