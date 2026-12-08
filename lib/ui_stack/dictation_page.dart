import 'package:material_ui/material_ui.dart';

import '../core_app/app_services.dart';
import '../features/automation/meeting_autopilot.dart';
import '../ui_kit/ds.dart';

/// Dictation: how to start it, where it is in the pipeline, and the last ten
/// results with a visible Copy.
class DictationPage extends StatelessWidget {
  const DictationPage({
    super.key,
    required this.services,
    required this.onShowKeyboard,
  });

  final AppServices services;
  final VoidCallback onShowKeyboard;

  @override
  Widget build(BuildContext context) {
    final d = services.dictation;
    final status = d.status;
    final lower = status.toLowerCase();
    final step = lower.contains('listen')
        ? 0
        : lower.contains('transcrib')
        ? 1
        : lower.contains('saving') || lower.contains('clean')
        ? 2
        : -1;
    return ListenableBuilder(
      listenable: services.autopilot,
      builder: (context, _) {
        final stage = services.autopilot.status.stage;
        final processing =
            stage == AutopilotStage.transcribing ||
            stage == AutopilotStage.summarizing;
        return ListView(
          padding: const EdgeInsets.fromLTRB(26, 18, 26, 24),
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.baseline,
              textBaseline: TextBaseline.alphabetic,
              children: [
                const Text(
                  'Dictation',
                  style: TextStyle(fontSize: 22, fontWeight: FontWeight.w700),
                ),
                const SizedBox(width: 14),
                const Expanded(
                  child: Text(
                    'Works in every app. Hold Fn, speak, release.',
                    style: TextStyle(fontSize: 12.5, color: muted),
                  ),
                ),
                TextButton.icon(
                  icon: const Icon(Icons.keyboard_outlined, size: 16),
                  label: const Text('Keyboard'),
                  onPressed: onShowKeyboard,
                ),
              ],
            ),
            const SizedBox(height: 14),
            LayoutBuilder(
              builder: (context, c) {
                final wide = c.maxWidth > 900;
                final left = Column(
                  children: [
                    _hold(d, status),
                    const SizedBox(height: 16),
                    _steps(step),
                    if (processing) ...[
                      const SizedBox(height: 16),
                      _card(
                        title: 'In progress',
                        child: Row(
                          children: [
                            const SizedBox(
                              width: 14,
                              height: 14,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Text(
                                services.autopilot.status.message ??
                                    'Processing a meeting…',
                                style: const TextStyle(fontSize: 13.5),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ],
                );
                final right = _history(d);
                return wide
                    ? Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(flex: 11, child: left),
                          const SizedBox(width: 20),
                          Expanded(flex: 10, child: right),
                        ],
                      )
                    : Column(
                        children: [left, const SizedBox(height: 16), right],
                      );
              },
            ),
          ],
        );
      },
    );
  }

  Widget _card({String? title, required Widget child, double pad = 18}) =>
      Container(
        width: double.infinity,
        padding: EdgeInsets.all(pad),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: line),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (title != null) ...[
              Text(
                title.toUpperCase(),
                style: const TextStyle(
                  fontSize: 11,
                  letterSpacing: .8,
                  color: muted,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 10),
            ],
            child,
          ],
        ),
      );

  Widget _hold(DictationInfo d, String status) => _card(
    child: Column(
      children: [
        Row(
          children: [
            Container(
              width: 10,
              height: 10,
              decoration: BoxDecoration(
                color: d.active ? red : const Color(0xFF9AA5AE),
                shape: BoxShape.circle,
              ),
            ),
            const SizedBox(width: 8),
            Text(
              status,
              style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
            ),
            const Spacer(),
            OutlinedButton(
              onPressed: d.onToggle,
              child: Text(d.active ? 'Stop' : 'Start dictating'),
            ),
          ],
        ),
        const SizedBox(height: 18),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: line, width: 1.5),
          ),
          child: const Text(
            'fn',
            style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
          ),
        ),
        const SizedBox(height: 12),
        const Text(
          'Hold to talk, or tap once to start and again to stop. The text is '
          'pasted where your cursor is and copied.',
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: 13, color: muted, height: 1.4),
        ),
      ],
    ),
  );

  Widget _steps(int current) {
    const names = [
      ('Listening', 'Hold Fn'),
      ('Transcribing', 'On this Mac'),
      ('Cleaning up', 'Fillers, corrections'),
      ('Pasted', 'At your cursor'),
    ];
    return _card(
      title: 'What happens next',
      child: Row(
        children: [
          for (final (i, n) in names.indexed)
            Expanded(
              child: Column(
                children: [
                  Pill(
                    n.$1,
                    color: i == current ? accent : muted,
                    fill: i == current ? soft : const Color(0xFFEEF0F2),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    n.$2,
                    style: const TextStyle(fontSize: 12, color: muted),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _history(DictationInfo d) => Container(
    decoration: BoxDecoration(
      color: Colors.white,
      borderRadius: BorderRadius.circular(12),
      border: Border.all(color: line),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Padding(
          padding: EdgeInsets.fromLTRB(16, 14, 16, 8),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  'LAST 10 DICTATIONS',
                  style: TextStyle(
                    fontSize: 11,
                    letterSpacing: .8,
                    color: muted,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              Text(
                'Copy any to reuse',
                style: TextStyle(fontSize: 12, color: muted),
              ),
            ],
          ),
        ),
        if (d.items.isEmpty)
          const Padding(
            padding: EdgeInsets.fromLTRB(16, 4, 16, 18),
            child: Text(
              'None yet. Hold Fn and speak.',
              style: TextStyle(color: muted),
            ),
          ),
        for (final e in d.items.take(10))
          Container(
            decoration: const BoxDecoration(
              border: Border(top: BorderSide(color: line)),
            ),
            padding: const EdgeInsets.fromLTRB(16, 10, 12, 10),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        e.text,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 14, height: 1.35),
                      ),
                      Text(
                        _ago(e.at),
                        style: const TextStyle(fontSize: 12, color: muted),
                      ),
                    ],
                  ),
                ),
                OutlinedButton.icon(
                  icon: const Icon(Icons.copy, size: 14),
                  label: const Text('Copy'),
                  onPressed: () => d.onCopy(e.id),
                ),
              ],
            ),
          ),
      ],
    ),
  );

  String _ago(DateTime t) {
    final m = DateTime.now().difference(t).inMinutes;
    if (m < 1) return 'just now';
    if (m < 60) return '$m min ago';
    final h = m ~/ 60;
    if (h < 24) return '$h h ago';
    return '${t.toLocal().day}/${t.toLocal().month}';
  }
}
