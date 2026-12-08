import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../core_app/app_services.dart';
import '../core_app/commitments_board.dart';

const _ink = Color(0xFF1F2933);
const _muted = Color(0xFF6B7780);
const _accent = Color(0xFF1F5F64);
const _green = Color(0xFF1B7F3B);
const _red = Color(0xFFB3261E);

/// Commitments of one state as large cards you clear from the keyboard:
/// J/K move, A accept, R reject, M mine, F follow up, D done, Space select,
/// Enter open the meeting behind the card.
class TriageList extends StatefulWidget {
  const TriageList({
    super.key,
    required this.services,
    required this.stage,
    required this.onOpenSource,
  });

  final AppServices services;
  final Stage stage;
  final void Function(BoardItem item) onOpenSource;

  @override
  State<TriageList> createState() => _TriageListState();
}

class _TriageListState extends State<TriageList> {
  int _index = 0;
  final _quotes = <String, Future<String>>{};
  final _focus = FocusNode();

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  List<BoardItem> get _items => [
    for (final i in widget.services.board.items)
      if (i.stage == widget.stage) i,
  ];

  Future<String> _quote(BoardItem item) =>
      _quotes.putIfAbsent(item.item.id, () async {
        try {
          final page = await widget.services.store.listFollowUpItemSources(
            item.item.id,
            limit: 1,
          );
          final ref = page.sources.firstOrNull?.source.reference;
          return ref?.quote ?? '';
        } catch (_) {
          return '';
        }
      });

  KeyEventResult _key(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final items = _items;
    if (items.isEmpty) return KeyEventResult.ignored;
    final i = _index.clamp(0, items.length - 1);
    final item = items[i];
    final board = widget.services.board;
    final k = event.logicalKey;
    if (k == LogicalKeyboardKey.keyJ || k == LogicalKeyboardKey.arrowDown) {
      setState(() => _index = (i + 1).clamp(0, items.length - 1));
    } else if (k == LogicalKeyboardKey.keyK ||
        k == LogicalKeyboardKey.arrowUp) {
      setState(() => _index = (i - 1).clamp(0, items.length - 1));
    } else if (k == LogicalKeyboardKey.keyA && item.item.status == 'proposed') {
      board.setStatus(item.item, 'open');
    } else if (k == LogicalKeyboardKey.keyR && item.item.status != 'dropped') {
      board.setStatus(item.item, 'dropped');
    } else if (k == LogicalKeyboardKey.keyM && item.item.status == 'open') {
      board.setStatus(item.item, 'mine');
    } else if (k == LogicalKeyboardKey.keyF && item.item.status == 'open') {
      board.setStatus(item.item, 'followup');
    } else if (k == LogicalKeyboardKey.keyD &&
        (item.item.status == 'mine' || item.item.status == 'followup')) {
      board.setStatus(item.item, 'done');
    } else if (k == LogicalKeyboardKey.space) {
      board.toggle(item.item.id);
      setState(() {});
    } else if (k == LogicalKeyboardKey.enter) {
      widget.onOpenSource(item);
    } else {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final board = widget.services.board;
    return ListenableBuilder(
      listenable: board,
      builder: (context, _) {
        final items = _items;
        if (board.loading && board.items.isEmpty) {
          return const Center(child: CircularProgressIndicator());
        }
        if (items.isEmpty) {
          return Center(
            child: Text(
              widget.stage == Stage.review
                  ? 'Inbox zero. Nothing to decide.'
                  : 'Nothing here.',
              style: const TextStyle(color: _muted, fontSize: 15),
            ),
          );
        }
        final sel = _index.clamp(0, items.length - 1);
        return Focus(
          focusNode: _focus,
          autofocus: true,
          onKeyEvent: _key,
          child: GestureDetector(
            onTap: _focus.requestFocus,
            child: ListView(
              padding: const EdgeInsets.fromLTRB(20, 14, 20, 20),
              children: [
                for (var i = 0; i < items.length; i++) ...[
                  if (i == 0 || items[i].meeting.id != items[i - 1].meeting.id)
                    _groupHeader(items, i),
                  _card(items[i], i == sel, i),
                ],
              ],
            ),
          ),
        );
      },
    );
  }

  /// Header for the run of cards from one meeting: select the whole group,
  /// or decide it in one click.
  Widget _groupHeader(List<BoardItem> items, int start) {
    final board = widget.services.board;
    final meeting = items[start].meeting;
    final group = [
      for (final i in items)
        if (i.meeting.id == meeting.id) i,
    ];
    final allOn = group.every((e) => board.selected.contains(e.item.id));
    final title = meeting.title == 'Meeting'
        ? 'Untitled meeting'
        : meeting.title;
    final t = meeting.startedAt.toLocal();
    final when =
        '${t.day}/${t.month} ${t.hour.toString().padLeft(2, '0')}:'
        '${t.minute.toString().padLeft(2, '0')}';
    void setAll(String status) {
      for (final e in group) {
        board.setStatus(e.item, status);
      }
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(0, 8, 0, 6),
      child: Row(
        children: [
          Checkbox(
            value: allOn,
            onChanged: (v) {
              for (final e in group) {
                if (board.selected.contains(e.item.id) != (v ?? false)) {
                  board.toggle(e.item.id);
                }
              }
            },
          ),
          Expanded(
            child: InkWell(
              onTap: () => widget.onOpenSource(items[start]),
              child: Text(
                '$title  ·  $when  ·  ${group.length}',
                style: const TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w600,
                  color: _accent,
                ),
              ),
            ),
          ),
          if (widget.stage == Stage.review) ...[
            TextButton(
              onPressed: () => setAll('open'),
              child: const Text('Accept all', style: TextStyle(color: _green)),
            ),
            TextButton(
              onPressed: () => setAll('dropped'),
              child: const Text('Reject all', style: TextStyle(color: _red)),
            ),
          ],
        ],
      ),
    );
  }

  Widget _card(BoardItem entry, bool selected, int index) {
    final item = entry.item;
    final board = widget.services.board;
    final ticked = board.selected.contains(item.id);
    final title = entry.meeting.title == 'Meeting'
        ? 'Untitled meeting'
        : entry.meeting.title;
    return GestureDetector(
      onTap: () {
        setState(() => _index = index);
        _focus.requestFocus();
      },
      child: Container(
        margin: const EdgeInsets.only(bottom: 10),
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 10),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: selected ? _accent : const Color(0xFFE6E9EC),
            width: selected ? 1.6 : 1,
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (item.status != 'dropped')
                  Checkbox(
                    value: ticked,
                    onChanged: (_) => board.toggle(item.id),
                  ),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Text(
                      item.text,
                      style: TextStyle(
                        fontSize: 16,
                        height: 1.35,
                        color: item.status == 'dropped' || item.status == 'done'
                            ? _muted
                            : _ink,
                        decoration: item.status == 'done'
                            ? TextDecoration.lineThrough
                            : null,
                      ),
                    ),
                  ),
                ),
              ],
            ),
            FutureBuilder<String>(
              future: _quote(entry),
              builder: (_, snap) => (snap.data ?? '').isEmpty
                  ? const SizedBox(height: 4)
                  : Padding(
                      padding: const EdgeInsets.fromLTRB(4, 6, 4, 4),
                      child: Text(
                        '“${snap.data}”',
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 12.5,
                          fontStyle: FontStyle.italic,
                          color: _muted,
                        ),
                      ),
                    ),
            ),
            Row(
              children: [
                InkWell(
                  onTap: () => widget.onOpenSource(entry),
                  child: Text(
                    '$title  ›',
                    style: const TextStyle(fontSize: 12, color: _accent),
                  ),
                ),
                const Spacer(),
                ..._buttons(item, selected),
              ],
            ),
          ],
        ),
      ),
    );
  }

  List<Widget> _buttons(item, bool selected) {
    final board = widget.services.board;
    Widget b(String label, String key, Color c, String status) => Padding(
      padding: const EdgeInsets.only(left: 8),
      child: OutlinedButton(
        style: OutlinedButton.styleFrom(
          foregroundColor: c,
          side: BorderSide(color: c.withValues(alpha: 0.5)),
          minimumSize: const Size(0, 34),
        ),
        onPressed: () => board.setStatus(item, status),
        child: Text(selected ? '$label  $key' : label),
      ),
    );
    switch (item.status) {
      case 'proposed':
        return [
          b('Accept', 'A', _green, 'open'),
          b('Reject', 'R', _red, 'dropped'),
        ];
      case 'open':
        return [
          b('Mine', 'M', _accent, 'mine'),
          b('Follow up', 'F', _accent, 'followup'),
          b('Reject', 'R', _red, 'dropped'),
        ];
      case 'mine':
      case 'followup':
        return [b('Done', 'D', _green, 'done')];
      case 'dropped':
        return [b('Restore', '', _muted, 'proposed')];
      default:
        return const [];
    }
  }
}
