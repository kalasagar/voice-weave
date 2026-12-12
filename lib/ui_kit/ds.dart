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

/// One commitment: the sentence, its quote, a due date, and only the actions
/// that still apply. Proposed items get tick and cross; accepted items are
/// assigned (Me or Follow up) once, and then the choice is gone.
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
    final trailing = switch (item.status) {
      'proposed' => [
        roundIcon(
          Icons.check,
          green,
          'Accept',
          () => board.setStatus(item, 'open'),
        ),
        const SizedBox(width: 8),
        roundIcon(
          Icons.close,
          red,
          'Reject',
          () => board.setStatusUndoable(
            [item],
            'dropped',
            'Rejected 1 commitment',
          ),
        ),
      ],
      'open' => [
        _assign('Me', () => board.setStatus(item, 'mine')),
        const SizedBox(width: 6),
        _assign('Follow up', () => board.setStatus(item, 'followup')),
        const SizedBox(width: 8),
        roundIcon(
          Icons.close,
          red,
          'Reject',
          () => board.setStatusUndoable(
            [item],
            'dropped',
            'Rejected 1 commitment',
          ),
        ),
      ],
      'mine' || 'followup' => [
        roundIcon(
          Icons.check,
          green,
          'Mark done',
          () => board.setStatus(item, 'done'),
        ),
      ],
      'dropped' => [
        OutlinedButton(
          onPressed: () => board.setStatus(item, 'proposed'),
          child: const Text('Restore'),
        ),
      ],
      _ => const <Widget>[],
    };
    final muted_ = item.status == 'done' || item.status == 'dropped';
    return Container(
      decoration: const BoxDecoration(
        border: Border(top: BorderSide(color: line)),
      ),
      padding: EdgeInsets.fromLTRB(indent, 11, 16, 11),
      child: Row(
        children: [
          Expanded(
            child: InkWell(
              onTap: onOpen,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text.rich(
                    _withOwner(item.text, muted_),
                    style: TextStyle(
                      fontSize: 14.5,
                      height: 1.35,
                      color: muted_ ? muted : ink,
                      decoration: item.status == 'done'
                          ? TextDecoration.lineThrough
                          : null,
                    ),
                  ),
                  ItemQuote(
                    key: ValueKey(item.id),
                    store: store,
                    itemId: item.id,
                  ),
                ],
              ),
            ),
          ),
          if (due.isNotEmpty) ...[
            const SizedBox(width: 10),
            Pill(due, color: amber, fill: const Color(0x1FB26A00)),
          ],
          const SizedBox(width: 12),
          ...trailing,
        ],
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

  Widget _assign(String label, VoidCallback onTap) => OutlinedButton(
    style: OutlinedButton.styleFrom(
      foregroundColor: accent,
      minimumSize: const Size(0, 30),
      padding: const EdgeInsets.symmetric(horizontal: 10),
    ),
    onPressed: onTap,
    child: Text(label),
  );
}
