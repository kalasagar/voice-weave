import 'package:material_ui/material_ui.dart';

import '../core_app/commitments_board.dart';
import '../storage/encrypted_meeting_store.dart';

/// Colours shared by every Voice Weave screen.
const ink = Color(0xFF16201F);
const muted = Color(0xFF5E6B69);
const accent = Color(0xFF0F6B6B);
const soft = Color(0xFFDDEDEB);
const line = Color(0xFFE4E0D6);
const green = Color(0xFF1B7A43);
const red = Color(0xFFD9482B);
const amber = Color(0xFFA8640A);
const paper = Color(0xFFF5F3EE);
const sideBg = Color(0xFFEDEAE2);
const redSoft = Color(0xFFFBE6E0);
const amberSoft = Color(0xFFF8ECD3);
const greenSoft = Color(0xFFDFF1E5);

/// A small rounded label.
class Pill extends StatelessWidget {
  const Pill(this.text, {super.key, this.color = accent, this.fill = soft});

  final String text;
  final Color color;
  final Color fill;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
    decoration: BoxDecoration(
      color: fill,
      borderRadius: BorderRadius.circular(999),
    ),
    child: Text(
      text,
      style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: color),
    ),
  );
}

/// The quoted sentence a commitment was taken from, fetched once.
class ItemQuote extends StatefulWidget {
  const ItemQuote({super.key, required this.store, required this.itemId});

  final EncryptedMeetingStore store;
  final String itemId;

  @override
  State<ItemQuote> createState() => _ItemQuoteState();
}

class _ItemQuoteState extends State<ItemQuote> {
  late final Future<String> _quote = () async {
    try {
      final page = await widget.store.listFollowUpItemSources(
        widget.itemId,
        limit: 1,
      );
      return page.sources.firstOrNull?.source.reference?.quote ?? '';
    } catch (_) {
      return '';
    }
  }();

  @override
  Widget build(BuildContext context) => FutureBuilder<String>(
    future: _quote,
    builder: (_, snap) => (snap.data ?? '').isEmpty
        ? const SizedBox.shrink()
        : Padding(
            padding: const EdgeInsets.only(top: 3),
            child: Text(
              '“${snap.data}”',
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: 12.5,
                fontStyle: FontStyle.italic,
                color: muted,
              ),
            ),
          ),
  );
}

String dueLabel(DateTime? due) {
  if (due == null) return '';
  const d = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
  final l = due.toLocal();
  return '${d[l.weekday - 1]} ${l.day}/${l.month}';
}

Widget roundIcon(IconData icon, Color color, String tip, VoidCallback onTap) =>
    Tooltip(
      message: tip,
      child: InkWell(
        customBorder: const CircleBorder(),
        onTap: onTap,
        child: Container(
          width: 28,
          height: 28,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            border: Border.all(color: color, width: 1.6),
          ),
          child: Icon(icon, size: 15, color: color),
        ),
      ),
    );

/// One commitment, kept light: a round check, the sentence, and a menu for
/// every other move. The round check accepts a proposed item, completes an
/// accepted one, and puts a finished one back.
class CommitmentLine extends StatelessWidget {
  const CommitmentLine({
    super.key,
    required this.store,
    required this.board,
    required this.entry,
    this.indent = 42.0,
    this.onOpen,
  });

  final EncryptedMeetingStore store;
  final CommitmentsBoard board;
  final BoardItem entry;
  final double indent;
  final VoidCallback? onOpen;

  @override
  Widget build(BuildContext context) {
    final item = entry.item;
    final due = dueLabel(item.dueAt);
    final moves = movesFor(item.status);
    final done = item.status == 'done';
    final rejected = item.status == 'dropped';
    final dim = done || rejected;
    // The round check is the primary move; the rest go in the menu.
    final primary = switch (item.status) {
      'proposed' => moves.first,
      'mine' || 'followup' => moves.firstWhere((m) => m.status == 'done'),
      'done' => moves.first,
      _ => null,
    };
    final rest = [
      for (final m in moves)
        if (m != primary) m,
    ];
    return InkWell(
      onTap: onOpen,
      child: Padding(
        padding: EdgeInsets.fromLTRB(indent, 9, 8, 9),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (primary != null)
              Padding(
                padding: const EdgeInsets.only(top: 1, right: 10),
                child: Tooltip(
                  message: done ? 'Put back' : primary.label,
                  child: InkWell(
                    customBorder: const CircleBorder(),
                    onTap: () => _go(primary),
                    child: Container(
                      width: 20,
                      height: 20,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: done ? green : null,
                        border: Border.all(
                          color: done ? green : muted,
                          width: 1.5,
                        ),
                      ),
                      child: done
                          ? const Icon(
                              Icons.check,
                              size: 13,
                              color: Colors.white,
                            )
                          : null,
                    ),
                  ),
                ),
              )
            else
              const SizedBox(width: 30),
            Expanded(
              child: Text.rich(
                _withOwner(item.text, dim),
                style: TextStyle(
                  fontSize: 14.5,
                  height: 1.35,
                  color: dim ? muted : ink,
                  decoration: done ? TextDecoration.lineThrough : null,
                ),
              ),
            ),
            if (due.isNotEmpty) ...[
              const SizedBox(width: 8),
              Pill(due, color: amber, fill: const Color(0x1FB26A00)),
            ],
            if (rest.isNotEmpty)
              PopupMenuButton<StatusMove>(
                tooltip: 'More',
                padding: EdgeInsets.zero,
                iconSize: 18,
                icon: const Icon(Icons.more_horiz, color: muted),
                onSelected: _go,
                itemBuilder: (_) => [
                  for (final m in rest)
                    PopupMenuItem(value: m, child: Text(m.label)),
                ],
              ),
          ],
        ),
      ),
    );
  }

  /// "Maya will send…": the owner in bold accent, the rest as written.
  TextSpan _withOwner(String text, bool dim) {
    final m = RegExp(r'^([A-Z][\w.\-]*(?: [A-Z][\w.\-]*)?) (will|to|should) ')
        .firstMatch(text);
    if (m == null || dim) return TextSpan(text: text);
    return TextSpan(
      children: [
        TextSpan(
          text: m.group(1),
          style: const TextStyle(fontWeight: FontWeight.w700, color: accent),
        ),
        TextSpan(text: text.substring(m.group(1)!.length)),
      ],
    );
  }

  void _go(StatusMove m) =>
      board.setStatusUndoable([entry.item], m.status, m.message);
}
