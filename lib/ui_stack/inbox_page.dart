import 'package:material_ui/material_ui.dart';

import '../core_app/app_services.dart';
import '../core_app/commitments_board.dart';
import '../ui_kit/ds.dart';

String meetingTitle(String t) => t == 'Meeting' ? 'Untitled meeting' : t;

String whenLabel(DateTime d) {
  final l = d.toLocal();
  final now = DateTime.now();
  final today = DateTime(now.year, now.month, now.day);
  final day = DateTime(l.year, l.month, l.day);
  final diff = today.difference(day).inDays;
  final hm =
      '${l.hour.toString().padLeft(2, '0')}:${l.minute.toString().padLeft(2, '0')}';
  final name = diff == 0
      ? 'Today'
      : diff == 1
      ? 'Yesterday'
      : '${l.day}/${l.month}';
  return '$name $hm';
}

/// The home screen: one card per meeting holding the commitments that still
/// need a decision. The newest card starts open.
class InboxPage extends StatefulWidget {
  const InboxPage({
    super.key,
    required this.services,
    required this.onOpenSource,
    required this.onShowRejected,
  });

  final AppServices services;
  final void Function(BoardItem item) onOpenSource;
  final VoidCallback onShowRejected;

  @override
  State<InboxPage> createState() => _InboxPageState();
}

class _InboxPageState extends State<InboxPage> {
  final _collapsed = <String>{};
  bool _seeded = false;

  @override
  Widget build(BuildContext context) {
    final s = widget.services;
    final board = s.board;
    return ListenableBuilder(
      listenable: board,
      builder: (context, _) {
        final groups = <String, List<BoardItem>>{};
        for (final i in board.items) {
          if (i.stage == Stage.review) {
            groups.putIfAbsent(i.meeting.id, () => []).add(i);
          }
        }
        if (!_seeded && groups.isNotEmpty) {
          _seeded = true;
          _collapsed.addAll(groups.keys.skip(1));
        }
        return ListView(
          padding: const EdgeInsets.fromLTRB(26, 18, 26, 24),
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.baseline,
              textBaseline: TextBaseline.alphabetic,
              children: [
                const Text(
                  'Inbox',
                  style: TextStyle(fontSize: 22, fontWeight: FontWeight.w700),
                ),
                const SizedBox(width: 14),
                const Expanded(
                  child: Text(
                    'Decide what to commit to. The rest is already done for you.',
                    style: TextStyle(fontSize: 12.5, color: muted),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                TextButton(
                  onPressed: widget.onShowRejected,
                  child: Text('Rejected · ${board.count(Stage.rejected)}'),
                ),
                TextButton.icon(
                  icon: const Icon(Icons.manage_search, size: 16),
                  label: Text(board.scanning ? 'Scanning…' : 'Scan older'),
                  onPressed: board.scanning ? null : board.scan,
                ),
              ],
            ),
            const SizedBox(height: 10),
            _weekStrip(board),
            const SizedBox(height: 14),
            if (groups.isEmpty) _empty(board),
            for (final g in groups.values) _card(g),
          ],
        );
      },
    );
  }

  /// This week's promises at a glance: proposed, accepted and done.
  Widget _weekStrip(CommitmentsBoard board) {
    final since = DateTime.now().subtract(const Duration(days: 7));
    final week = board.items
        .where(
          (i) => i.item.createdAt.isAfter(since) && i.stage != Stage.rejected,
        )
        .toList();
    if (week.isEmpty) return const SizedBox.shrink();
    final accepted = week
        .where((i) => i.stage != Stage.review && i.stage != Stage.rejected)
        .length;
    final done = week.where((i) => i.item.status == 'done').length;
    Widget chip(String n, String label, Color c) => Padding(
      padding: const EdgeInsets.only(right: 22),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.baseline,
        textBaseline: TextBaseline.alphabetic,
        children: [
          Text(
            n,
            style: TextStyle(
              fontSize: 20,
              fontWeight: FontWeight.w700,
              color: c,
            ),
          ),
          const SizedBox(width: 6),
          Text(label, style: const TextStyle(fontSize: 12.5, color: muted)),
        ],
      ),
    );
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 9),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(11),
        border: Border.all(color: line),
      ),
      child: Row(
        children: [
          const Text(
            'THIS WEEK',
            style: TextStyle(
              fontSize: 11,
              letterSpacing: .8,
              color: muted,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(width: 18),
          chip('${week.length}', 'promised', ink),
          chip('$accepted', 'accepted', accent),
          chip('$done', 'done', green),
        ],
      ),
    );
  }

  /// Nothing to decide: say so warmly, show what was done, and offer the
  /// next useful step.
  Widget _empty(CommitmentsBoard board) {
    if (board.loading && board.items.isEmpty) {
      return const Padding(
        padding: EdgeInsets.only(top: 80),
        child: Center(child: CircularProgressIndicator()),
      );
    }
    final s = widget.services;
    final mine = board.count(Stage.mine);
    final follow = board.count(Stage.followUp);
    final rejected = board.count(Stage.rejected);
    Widget stat(String n, String label) => Expanded(
      child: Column(
        children: [
          Text(
            n,
            style: const TextStyle(fontSize: 26, fontWeight: FontWeight.w700),
          ),
          Text(label, style: const TextStyle(fontSize: 12.5, color: muted)),
        ],
      ),
    );
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 640),
        child: Container(
          margin: const EdgeInsets.only(top: 24),
          padding: const EdgeInsets.fromLTRB(30, 30, 30, 26),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: line),
          ),
          child: Column(
            children: [
              Container(
                width: 84,
                height: 84,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(24),
                  gradient: const LinearGradient(
                    colors: [Color(0xFFE0EEEE), Color(0xFFDCE8FB)],
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                  ),
                ),
                child: const Icon(Icons.check, size: 40, color: accent),
              ),
              const SizedBox(height: 18),
              const Text(
                'Inbox zero. Nothing to decide.',
                style: TextStyle(fontSize: 21, fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 6),
              const Text(
                'New commitments from your calls land here for a quick yes or no.',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 14, color: muted, height: 1.45),
              ),
              if (mine + follow + rejected > 0) ...[
                const SizedBox(height: 22),
                Row(
                  children: [
                    stat('$mine', 'Mine'),
                    stat('$follow', 'Follow up'),
                    stat('$rejected', 'Rejected'),
                  ],
                ),
              ],
              const SizedBox(height: 22),
              Wrap(
                spacing: 10,
                runSpacing: 8,
                alignment: WrapAlignment.center,
                children: [
                  FilledButton.icon(
                    icon: const Icon(Icons.fiber_manual_record, size: 14),
                    label: const Text('Record a meeting'),
                    onPressed: s.toggleRecording,
                  ),
                  OutlinedButton.icon(
                    icon: const Icon(Icons.manage_search, size: 16),
                    label: Text(
                      board.scanning ? 'Scanning…' : 'Scan older meetings',
                    ),
                    onPressed: board.scanning ? null : board.scan,
                  ),
                  if (rejected > 0)
                    OutlinedButton(
                      onPressed: widget.onShowRejected,
                      child: const Text('Review rejected'),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _card(List<BoardItem> group) {
    final s = widget.services;
    final meeting = group.first.meeting;
    final open = !_collapsed.contains(meeting.id);
    final proposed = [
      for (final e in group)
        if (e.item.status == 'proposed') e.item,
    ];
    final all = [for (final e in group) e.item];
    return Container(
      margin: const EdgeInsets.only(bottom: 14),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: line),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          InkWell(
            onTap: () => setState(
              () => open
                  ? _collapsed.add(meeting.id)
                  : _collapsed.remove(meeting.id),
            ),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(14, 12, 12, 12),
              child: Row(
                children: [
                  Icon(
                    open ? Icons.expand_more : Icons.chevron_right,
                    size: 20,
                    color: muted,
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      meetingTitle(meeting.title),
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 15.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  Text(
                    '${whenLabel(meeting.startedAt)} · ${group.length} to review',
                    style: const TextStyle(fontSize: 12.5, color: muted),
                  ),
                  const SizedBox(width: 8),
                  if (proposed.isNotEmpty)
                    OutlinedButton(
                      style: OutlinedButton.styleFrom(foregroundColor: green),
                      onPressed: () => s.board.setStatusMany(proposed, 'open'),
                      child: const Text('Accept all'),
                    ),
                  const SizedBox(width: 6),
                  OutlinedButton(
                    style: OutlinedButton.styleFrom(foregroundColor: red),
                    onPressed: () => s.board.setStatusUndoable(
                      all,
                      'dropped',
                      'Rejected ${all.length} commitment${all.length == 1 ? '' : 's'}',
                    ),
                    child: const Text('Reject all'),
                  ),
                ],
              ),
            ),
          ),
          if (open)
            for (final e in group)
              CommitmentLine(
                store: s.store,
                board: s.board,
                entry: e,
                onOpen: () => widget.onOpenSource(e),
              ),
        ],
      ),
    );
  }
}

/// Mine and Follow up, always visible beside the inbox and the meetings.
/// "Dev will size…" shown as a bold owner then the task.
Widget railText(String text, {bool keepVerb = false, double size = 13}) {
  final m = RegExp(
    r'^([A-Z][\w.\-]*(?: [A-Z][\w.\-]*)?) (will|to|should) (.*)$',
  ).firstMatch(text);
  final style = TextStyle(fontSize: size, height: 1.3, color: ink);
  if (m == null) {
    return Text(
      text,
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
      style: style,
    );
  }
  var rest = m.group(3)!;
  if (keepVerb) {
    rest = '${m.group(2)} $rest';
  } else {
    rest = rest[0].toUpperCase() + rest.substring(1);
  }
  return Text.rich(
    TextSpan(
      style: style,
      children: [
        TextSpan(
          text: m.group(1),
          style: const TextStyle(fontWeight: FontWeight.w700, color: accent),
        ),
        TextSpan(text: ' $rest'),
      ],
    ),
    maxLines: 2,
    overflow: TextOverflow.ellipsis,
  );
}

class CommitmentsRail extends StatelessWidget {
  const CommitmentsRail({
    super.key,
    required this.services,
    required this.onOpenSource,
    required this.onShowStage,
  });

  final AppServices services;
  final void Function(BoardItem item) onOpenSource;
  final void Function(Stage stage) onShowStage;

  @override
  Widget build(BuildContext context) {
    final board = services.board;
    return ListenableBuilder(
      listenable: board,
      builder: (context, _) {
        Widget group(String title, Stage stage) {
          final items = [
            for (final i in board.items)
              if (i.stage == stage && i.item.status != 'done') i,
          ];
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              InkWell(
                onTap: () => onShowStage(stage),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: Row(
                    children: [
                      Text(
                        title.toUpperCase(),
                        style: const TextStyle(
                          fontSize: 11,
                          letterSpacing: .8,
                          color: muted,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const Spacer(),
                      Text(
                        '${items.length}',
                        style: const TextStyle(fontSize: 12, color: muted),
                      ),
                      const Icon(Icons.chevron_right, size: 16, color: muted),
                    ],
                  ),
                ),
              ),
              if (items.isEmpty)
                const Padding(
                  padding: EdgeInsets.only(bottom: 14),
                  child: Text(
                    'Nothing here.',
                    style: TextStyle(fontSize: 12.5, color: muted),
                  ),
                ),
              for (final e in items.take(6))
                Container(
                  decoration: const BoxDecoration(
                    border: Border(top: BorderSide(color: line)),
                  ),
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: Row(
                    children: [
                      SizedBox(
                        width: 28,
                        child: Checkbox(
                          visualDensity: VisualDensity.compact,
                          value: board.selected.contains(e.item.id),
                          onChanged: (_) => board.toggle(e.item.id),
                        ),
                      ),
                      Expanded(
                        child: InkWell(
                          onTap: () => onOpenSource(e),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(vertical: 4),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                railText(e.item.text),
                                if (e.item.dueAt != null)
                                  Text(
                                    'due ${dueLabel(e.item.dueAt)}',
                                    style: const TextStyle(
                                      fontSize: 12,
                                      color: muted,
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              if (items.length > 6)
                TextButton(
                  onPressed: () => onShowStage(stage),
                  child: Text('See all ${items.length}'),
                ),
              const SizedBox(height: 10),
            ],
          );
        }

        return Container(
          width: 300,
          color: const Color(0xFFF1F3F4),
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 12),
          child: Column(
            children: [
              Expanded(
                child: ListView(
                  children: [
                    const Padding(
                      padding: EdgeInsets.only(bottom: 12),
                      child: Text(
                        'YOUR COMMITMENTS',
                        style: TextStyle(
                          fontSize: 11,
                          letterSpacing: .8,
                          fontWeight: FontWeight.w600,
                          color: muted,
                        ),
                      ),
                    ),
                    group('Mine', Stage.mine),
                    group('Follow up', Stage.followUp),
                  ],
                ),
              ),
              SizedBox(
                width: double.infinity,
                child: Tooltip(
                  message: board.selected.isEmpty
                      ? 'Tick commitments above, then work on them together'
                      : '',
                  child: FilledButton.icon(
                    icon: const Icon(Icons.terminal, size: 15),
                    label: Text(
                      board.selected.isEmpty
                          ? 'Work with Copilot'
                          : 'Work on ${board.selected.length} with Copilot',
                    ),
                    onPressed: board.selected.isEmpty
                        ? null
                        : () async {
                            final messenger = ScaffoldMessenger.of(context);
                            final problem = await board.workWithCopilot();
                            if (problem != null) {
                              messenger.showSnackBar(
                                SnackBar(content: Text(problem)),
                              );
                            }
                          },
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}
