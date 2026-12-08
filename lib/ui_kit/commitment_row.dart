import 'package:material_ui/material_ui.dart';

import '../core_app/commitments_board.dart';

const _ink = Color(0xFF1F2933);
const _muted = Color(0xFF6B7780);
const _accent = Color(0xFF1F5F64);
const _green = Color(0xFF1B7F3B);
const _red = Color(0xFFB3261E);

/// One commitment row: text, then only the actions that still apply.
class CommitmentRow extends StatelessWidget {
  const CommitmentRow({
    super.key,
    required this.entry,
    required this.board,
    this.selectable = true,
  });

  final BoardItem entry;
  final CommitmentsBoard board;
  final bool selectable;

  @override
  Widget build(BuildContext context) {
    final item = entry.item;
    final status = item.status;
    final isDone = status == 'done';
    final selected = board.selected.contains(item.id);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (selectable && status != 'dropped')
                SizedBox(
                  width: 30,
                  child: Checkbox(
                    value: selected,
                    visualDensity: VisualDensity.compact,
                    onChanged: (_) => board.toggle(item.id),
                  ),
                ),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(
                    item.text,
                    style: TextStyle(
                      fontSize: 14.5,
                      height: 1.35,
                      color: status == 'dropped' || isDone ? _muted : _ink,
                      decoration: isDone ? TextDecoration.lineThrough : null,
                    ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Padding(
            padding: EdgeInsets.only(
              left: selectable && status != 'dropped' ? 30 : 0,
            ),
            child: Wrap(spacing: 0, runSpacing: 6, children: _actions()),
          ),
        ],
      ),
    );
  }

  List<Widget> _actions() {
    final item = entry.item;
    switch (item.status) {
      case 'proposed':
        return [
          _button(
            Icons.check,
            'Accept',
            _green,
            () => board.setStatus(item, 'open'),
          ),
          const SizedBox(width: 6),
          _button(
            Icons.close,
            'Reject',
            _red,
            () => board.setStatus(item, 'dropped'),
          ),
        ];
      case 'open':
        return [
          _button(
            Icons.person_outline,
            'Mine',
            _accent,
            () => board.setStatus(item, 'mine'),
          ),
          const SizedBox(width: 6),
          _button(
            Icons.forward_to_inbox_outlined,
            'Follow up',
            _accent,
            () => board.setStatus(item, 'followup'),
          ),
          const SizedBox(width: 6),
          _button(
            Icons.close,
            'Reject',
            _red,
            () => board.setStatus(item, 'dropped'),
          ),
        ];
      case 'mine':
      case 'followup':
        return [
          _button(
            Icons.task_alt,
            'Done',
            _green,
            () => board.setStatus(item, 'done'),
          ),
        ];
      case 'dropped':
        return [
          _button(
            Icons.undo,
            'Restore',
            _muted,
            () => board.setStatus(item, 'proposed'),
          ),
        ];
      default:
        return const [];
    }
  }

  /// A labelled action: icon and word, so nothing has to be guessed.
  Widget _button(
    IconData icon,
    String label,
    Color color,
    VoidCallback onTap,
  ) => OutlinedButton.icon(
    icon: Icon(icon, size: 16, color: color),
    label: Text(label, style: TextStyle(color: color, fontSize: 13)),
    style: OutlinedButton.styleFrom(
      minimumSize: const Size(0, 32),
      padding: const EdgeInsets.symmetric(horizontal: 10),
      side: BorderSide(color: color.withValues(alpha: 0.45)),
    ),
    onPressed: onTap,
  );
}
