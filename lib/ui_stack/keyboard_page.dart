import 'package:material_ui/material_ui.dart';

import '../ui_kit/ds.dart';

/// Every keyboard shortcut in one place. Only shortcuts that exist are shown.
class KeyboardPage extends StatelessWidget {
  const KeyboardPage({super.key, required this.onBack});

  final VoidCallback onBack;

  Widget _key(String k) => Container(
    margin: const EdgeInsets.only(right: 6),
    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
    decoration: BoxDecoration(
      color: Colors.white,
      borderRadius: BorderRadius.circular(8),
      border: Border.all(color: line, width: 1.4),
    ),
    child: Text(
      k,
      style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13),
    ),
  );

  Widget _row(
    String name,
    String desc,
    List<String> keys, {
    String? note,
    bool active = false,
  }) => Container(
    decoration: const BoxDecoration(
      border: Border(top: BorderSide(color: line)),
    ),
    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 11),
    child: Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(name, style: const TextStyle(fontWeight: FontWeight.w600)),
              Text(desc, style: const TextStyle(fontSize: 12.5, color: muted)),
            ],
          ),
        ),
        if (note != null)
          Padding(
            padding: const EdgeInsets.only(right: 14),
            child: Text(
              note,
              style: const TextStyle(fontSize: 12.5, color: muted),
            ),
          ),
        Row(children: [for (final k in keys) _key(k)]),
        if (active) ...[
          const SizedBox(width: 12),
          const Pill('Active', color: green, fill: Color(0x1F1B7F3B)),
        ],
      ],
    ),
  );

  Widget _card(String title, List<Widget> rows) => Container(
    decoration: BoxDecoration(
      color: Colors.white,
      borderRadius: BorderRadius.circular(12),
      border: Border.all(color: line),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
          child: Text(
            title.toUpperCase(),
            style: const TextStyle(
              fontSize: 11,
              letterSpacing: .8,
              color: muted,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
        ...rows,
      ],
    ),
  );

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.fromLTRB(26, 18, 26, 24),
      children: [
        Row(
          children: [
            IconButton(
              icon: const Icon(Icons.arrow_back, size: 18),
              onPressed: onBack,
            ),
            const Text(
              'Keyboard',
              style: TextStyle(fontSize: 22, fontWeight: FontWeight.w700),
            ),
            const SizedBox(width: 14),
            const Text(
              'Every shortcut in one place.',
              style: TextStyle(fontSize: 12.5, color: muted),
            ),
          ],
        ),
        const SizedBox(height: 14),
        LayoutBuilder(
          builder: (context, c) {
            final global = _card('Anywhere on your Mac', [
              _row(
                'Dictate',
                'Hold to talk, release to paste',
                ['fn'],
                note: 'Hold',
                active: true,
              ),
              _row(
                'Dictate, hands free',
                'Tap to start, tap again to stop',
                ['fn'],
                note: 'Tap',
                active: true,
              ),
            ]);
            final inApp = _card('Inside Voice Weave', [
              _row(
                'Search everything',
                'Meetings, commitments and transcripts',
                ['⌘', 'K'],
              ),
              _row('Next / previous', 'On the Mine and Follow up lists', [
                'J',
                'K',
              ]),
              _row('Mark done', 'On the Mine and Follow up lists', ['D']),
              _row('Accept / reject', 'Use the tick and cross on each line', [
                'click',
              ]),
            ]);
            final perm = _card('Needs permission', [
              _row(
                'Accessibility',
                'Reads the Fn key and pastes at your cursor. Allow it in System Settings, Privacy & Security.',
                const [],
              ),
            ]);
            return c.maxWidth > 900
                ? Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        flex: 3,
                        child: Column(
                          children: [global, const SizedBox(height: 16), perm],
                        ),
                      ),
                      const SizedBox(width: 20),
                      Expanded(flex: 2, child: inApp),
                    ],
                  )
                : Column(
                    children: [
                      global,
                      const SizedBox(height: 16),
                      inApp,
                      const SizedBox(height: 16),
                      perm,
                    ],
                  );
          },
        ),
        const SizedBox(height: 14),
        const Text(
          'Custom shortcuts are not available yet. Fn is fixed in this version.',
          style: TextStyle(fontSize: 12.5, color: muted),
        ),
      ],
    );
  }
}
