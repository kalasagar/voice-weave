import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../ui_kit/ds.dart';

/// One row in the command palette.
class PaletteAction {
  const PaletteAction(this.label, this.icon, this.run, {this.hint});

  final String label;
  final IconData icon;
  final VoidCallback run;

  /// A real keyboard shortcut for this action, shown as a chip.
  final String? hint;
}

/// ⌘K palette: a centred card over a dim scrim. [actions] are filtered by
/// the typed text; [onSearch] adds a "Search meetings for …" row for it.
Future<void> showCommandPalette(
  BuildContext context, {
  required List<PaletteAction> actions,
  required void Function(String query) onSearch,
}) => showDialog<void>(
  context: context,
  barrierColor: const Color(0x8C16201F),
  builder: (_) => _Palette(actions: actions, onSearch: onSearch),
);

class _Palette extends StatefulWidget {
  const _Palette({required this.actions, required this.onSearch});

  final List<PaletteAction> actions;
  final void Function(String query) onSearch;

  @override
  State<_Palette> createState() => _PaletteState();
}

class _PaletteState extends State<_Palette> {
  final _text = TextEditingController();
  int _index = 0;

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  List<PaletteAction> get _rows {
    final q = _text.text.trim();
    final hits = q.isEmpty
        ? widget.actions
        : widget.actions
              .where((a) => a.label.toLowerCase().contains(q.toLowerCase()))
              .toList();
    // Enter on typed text searches, as the old search field did; commands
    // stay below it and are one arrow-key away.
    final search = q.length >= 2
        ? PaletteAction(
            'Search meetings for “$q”',
            Icons.search,
            () => widget.onSearch(q),
          )
        : null;
    return [?search, ...hits];
  }

  void _run(PaletteAction a) {
    Navigator.of(context).pop();
    a.run();
  }

  void _move(int d) {
    final n = _rows.length;
    if (n == 0) return;
    setState(() => _index = (_index + d) % n);
  }

  @override
  Widget build(BuildContext context) {
    final rows = _rows;
    if (_index >= rows.length) _index = rows.isEmpty ? 0 : rows.length - 1;
    return Dialog(
      alignment: const Alignment(0, -0.5),
      backgroundColor: Colors.white,
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: const BorderSide(color: line),
      ),
      child: CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.arrowDown): () => _move(1),
          const SingleActivator(LogicalKeyboardKey.arrowUp): () => _move(-1),
          const SingleActivator(LogicalKeyboardKey.escape): () =>
              Navigator.of(context).pop(),
        },
        child: SizedBox(
          width: 640,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 8, 18, 8),
                child: TextField(
                  controller: _text,
                  autofocus: true,
                  style: const TextStyle(fontSize: 16),
                  onChanged: (_) => setState(() => _index = 0),
                  onSubmitted: (_) {
                    if (rows.isNotEmpty) _run(rows[_index]);
                  },
                  decoration: const InputDecoration(
                    prefixIcon: Icon(Icons.search, size: 20, color: muted),
                    hintText: 'Type a command or search…',
                    border: InputBorder.none,
                    enabledBorder: InputBorder.none,
                    focusedBorder: InputBorder.none,
                    filled: false,
                  ),
                ),
              ),
              const Divider(height: 1),
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 520),
                child: ListView(
                  shrinkWrap: true,
                  padding: const EdgeInsets.all(8),
                  children: [
                    for (var i = 0; i < rows.length; i++)
                      _row(rows[i], i == _index),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _row(PaletteAction a, bool on) => InkWell(
    borderRadius: BorderRadius.circular(10),
    onTap: () => _run(a),
    child: Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: on ? soft : null,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(
        children: [
          Icon(a.icon, size: 18, color: on ? accent : muted),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              a.label,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 14,
                fontWeight: on ? FontWeight.w600 : FontWeight.w400,
                color: ink,
              ),
            ),
          ),
          if (a.hint != null) kbdChip(a.hint!),
        ],
      ),
    ),
  );
}

/// A small keyboard-key chip such as ⌘K.
Widget kbdChip(String text) => Container(
  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
  decoration: BoxDecoration(
    border: Border.all(color: line),
    borderRadius: BorderRadius.circular(5),
    color: Colors.white,
  ),
  child: Text(text, style: const TextStyle(fontSize: 11, color: muted)),
);
