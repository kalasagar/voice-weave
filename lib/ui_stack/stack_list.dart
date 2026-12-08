import 'package:material_ui/material_ui.dart';

import '../core_app/app_services.dart';
import '../core_app/commitments_board.dart';

const _ink = Color(0xFF1F2933);
const _muted = Color(0xFF6B7780);
const _green = Color(0xFF1B7F3B);
const _red = Color(0xFFB3261E);

/// Concept B1 "Stack": one card per meeting holding the commitments waiting
/// for a decision. The newest meeting starts open; deciding the whole meeting
/// takes one click, deciding a line takes a tick or a cross.
class StackList extends StatefulWidget {
  const StackList({
    super.key,
    required this.services,
    required this.onOpenSource,
  });

  final AppServices services;
  final void Function(BoardItem item) onOpenSource;

  @override
  State<StackList> createState() => _StackListState();
}

class _StackListState extends State<StackList> {
  final _collapsed = <String>{};
  bool _seeded = false;

  @override
  Widget build(BuildContext context) {
    final board = widget.services.board;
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
        if (groups.isEmpty) {
          return Center(
            child: Text(
              board.loading ? 'Loading...' : 'Inbox zero. Nothing to decide.',
              style: const TextStyle(color: _muted, fontSize: 15),
            ),
          );
        }
        return ListView(
          padding: const EdgeInsets.all(20),
          children: [for (final g in groups.values) _card(g)],
        );
      },
    );
  }

  Widget _card(List<BoardItem> group) {
    final board = widget.services.board;
    final meeting = group.first.meeting;
    final open = !_collapsed.contains(meeting.id);
    final title = meeting.title == 'Meeting'
        ? 'Untitled meeting'
        : meeting.title;
    final t = meeting.startedAt.toLocal();
    final when =
        '${t.day}/${t.month}  ${t.hour.toString().padLeft(2, '0')}:'
        '${t.minute.toString().padLeft(2, '0')}';
    void all(String status) {
      for (final e in group) {
        board.setStatus(e.item, status);
      }
    }

    return Container(
      margin: const EdgeInsets.only(bottom: 14),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xFFE6E9EC)),
      ),
      child: Column(
        children: [
          InkWell(
            onTap: () => setState(
              () => open
                  ? _collapsed.add(meeting.id)
                  : _collapsed.remove(meeting.id),
            ),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(14, 12, 10, 12),
              child: Row(
                children: [
                  Icon(
                    open ? Icons.expand_more : Icons.chevron_right,
                    size: 20,
                    color: _muted,
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      title,
                      style: const TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                        color: _ink,
                      ),
                    ),
                  ),
                  Text(
                    '$when  ·  ${group.length} to review',
                    style: const TextStyle(fontSize: 12, color: _muted),
                  ),
                  const SizedBox(width: 10),
                  TextButton(
                    onPressed: () => all('open'),
                    child: const Text(
                      'Accept all',
                      style: TextStyle(color: _green),
                    ),
                  ),
                  TextButton(
                    onPressed: () => all('dropped'),
                    child: const Text(
                      'Reject all',
                      style: TextStyle(color: _red),
                    ),
                  ),
                ],
              ),
            ),
          ),
          if (open)
            for (final e in group) _line(e),
        ],
      ),
    );
  }

  Widget _line(BoardItem e) {
    final board = widget.services.board;
    return Container(
      decoration: const BoxDecoration(
        border: Border(top: BorderSide(color: Color(0xFFF0F2F4))),
      ),
      padding: const EdgeInsets.fromLTRB(14, 6, 6, 6),
      child: Row(
        children: [
          Expanded(
            child: InkWell(
              onTap: () => widget.onOpenSource(e),
              child: Text(
                e.item.text,
                style: const TextStyle(
                  fontSize: 14.5,
                  height: 1.35,
                  color: _ink,
                ),
              ),
            ),
          ),
          IconButton(
            tooltip: 'Accept',
            icon: const Icon(Icons.check_circle_outline, color: _green),
            onPressed: () => board.setStatus(e.item, 'open'),
          ),
          IconButton(
            tooltip: 'Reject',
            icon: const Icon(Icons.cancel_outlined, color: _red),
            onPressed: () => board.setStatus(e.item, 'dropped'),
          ),
        ],
      ),
    );
  }
}
