import 'package:material_ui/material_ui.dart';

import '../core_app/app_services.dart';
import '../core_app/toaster.dart';
import '../features/queue/processing_queue.dart';
import '../features/automation/meeting_autopilot.dart';
import '../ui_kit/ds.dart';
import '../ui_kit/recording_terms.dart';
import '../features/personalization/personalization_controller.dart';

/// Dictation: how to start it, where it is in the pipeline, and the last ten
/// results with a visible Copy.
class DictationPage extends StatelessWidget {
  const DictationPage({
    super.key,
    required this.services,
    required this.onShowKeyboard,
    required this.onShowAll,
  });

  final AppServices services;
  final VoidCallback onShowKeyboard;
  final VoidCallback onShowAll;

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
                    _hold(context, d, status),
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
                final right = Column(
                  children: [
                    _queue(),
                    _history(d),
                    const SizedBox(height: 16),
                    _styles(),
                  ],
                );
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

  /// Work waiting for the speech model, newest first. Each row shows how far
  /// it got, where it stopped, and a Retry that resumes from that step.
  Widget _queue() => ListenableBuilder(
    listenable: services.queue,
    builder: (context, _) {
      final q = services.queue;
      final open = [
        for (final j in q.recent)
          if (!q.isDone(j)) j,
      ];
      final failed = q.failedJobs.length;
      final working = q.current == null ? 0 : 1;
      final waiting = q.waiting.length - working;
      final done = q.recent.where(q.isDone).length;
      Widget count(String text, Color color, Color fill) => Padding(
        padding: const EdgeInsets.only(right: 6),
        child: Pill(text, color: color, fill: fill),
      );
      Widget step(String name, int state) {
        // 0 pending, 1 done, 2 working, 3 failed
        final (mark, color, fill) = switch (state) {
          1 => ('\u2713 ', green, const Color(0x1F1B7F3B)),
          2 => ('\u2026 ', accent, soft),
          3 => ('\u2715 ', red, const Color(0x1FB3261E)),
          _ => ('', muted, const Color(0xFFF1F3F5)),
        };
        return Padding(
          padding: const EdgeInsets.only(right: 4),
          child: Pill('$mark$name', color: color, fill: fill),
        );
      }

      Widget row(QueueJob j) {
        final running = identical(q.current, j);
        const order = ['transcribe', 'clean', 'save'];
        final at = j.stage == null ? -1 : order.indexOf(j.stage!);
        int state(int i) {
          // i: 0 recorded, 1 transcribed, 2 cleaned up, 3 saved
          if (i == 0) return 1;
          if (j.failed || (j.stage != null && !running)) {
            if (at < 0) return 0;
            return i - 1 < at ? 1 : (i - 1 == at ? 3 : 0);
          }
          if (running) return i == 1 ? 2 : 0;
          return 0;
        }

        final what = j.kind == JobKind.dictation
            ? 'Dictation'
            : (j.title.isEmpty ? 'Meeting' : j.title);
        final note = j.failed
            ? (j.message ?? 'Could not be finished.')
            : running
            ? 'Working on it now.'
            : (q.holdReason ??
                  'Next in line. Starts when the one above finishes.');
        return Container(
          decoration: const BoxDecoration(
            border: Border(top: BorderSide(color: line)),
          ),
          padding: const EdgeInsets.symmetric(vertical: 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      '$what  \u00b7  recorded ${_ago(j.addedAt)}',
                      style: const TextStyle(
                        fontWeight: FontWeight.w600,
                        fontSize: 13.5,
                      ),
                    ),
                  ),
                  if (j.failed) ...[
                    TextButton(
                      onPressed: () async {
                        await q.dismiss(j.kind, j.id);
                        Toaster.instance.show(
                          'Dismissed. The audio is kept.',
                          actionLabel: 'Undo',
                          onAction: () => q.undismiss(j.kind, j.id),
                        );
                      },
                      child: const Text('Dismiss'),
                    ),
                    const SizedBox(width: 6),
                    OutlinedButton(
                      onPressed: () => q.retry(j.kind, j.id),
                      child: const Text('Retry from here'),
                    ),
                  ] else
                    Pill(
                      running ? 'Transcribing' : 'Waiting',
                      color: running ? accent : amber,
                      fill: running ? soft : const Color(0x1FB26A00),
                    ),
                ],
              ),
              const SizedBox(height: 8),
              Wrap(
                runSpacing: 4,
                children: [
                  step('Recorded', state(0)),
                  step('Transcribed', state(1)),
                  step('Cleaned up', state(2)),
                  step('Saved', state(3)),
                ],
              ),
              const SizedBox(height: 5),
              Text(
                note,
                style: const TextStyle(
                  fontSize: 12,
                  color: muted,
                  height: 1.35,
                ),
              ),
            ],
          ),
        );
      }

      return Padding(
        padding: const EdgeInsets.only(bottom: 16),
        child: _card(
          title: 'QUEUE',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  if (failed > 0)
                    count('$failed failed', red, const Color(0x1FB3261E)),
                  if (waiting > 0)
                    count('$waiting waiting', amber, const Color(0x1FB26A00)),
                  if (working > 0) count('$working working', accent, soft),
                  count('$done done', green, const Color(0x1F1B7F3B)),
                  const Spacer(),
                  if (failed > 1)
                    OutlinedButton(
                      onPressed: q.retryAllFailed,
                      child: const Text('Retry all failed'),
                    ),
                ],
              ),
              if (open.isEmpty)
                const Padding(
                  padding: EdgeInsets.only(top: 10),
                  child: Text(
                    'Nothing waiting. Every recording has been transcribed. '
                    'If the Mac is short of memory, recordings wait here and '
                    'finish on their own.',
                    style: TextStyle(color: muted, height: 1.4),
                  ),
                )
              else ...[
                const SizedBox(height: 6),
                for (final j in open) row(j),
                const Padding(
                  padding: EdgeInsets.only(top: 6),
                  child: Text(
                    'Retry resumes at the step that failed. Audio is never re-recorded.',
                    style: TextStyle(fontSize: 12, color: muted),
                  ),
                ),
              ],
            ],
          ),
        ),
      );
    },
  );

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

  Widget _hold(BuildContext context, DictationInfo d, String status) => _card(
    child: Column(
      children: [
        const Text(
          'HOLD TO TALK',
          style: TextStyle(
            fontSize: 11,
            letterSpacing: .8,
            color: muted,
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: 12),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: line, width: 1.6),
          ),
          child: const Text(
            'fn',
            style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700),
          ),
        ),
        const SizedBox(height: 14),
        _wave(true, dim: !d.active),
        const SizedBox(height: 14),
        const Text(
          'Or tap Fn once to start and again to stop. Text is pasted where '
          'your cursor is and copied.',
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: 12.5, color: muted, height: 1.4),
        ),
        const SizedBox(height: 12),
        if (!services.settings.recordingConsent)
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: const Color(0x14B26A00),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: const Color(0x4DB26A00)),
            ),
            child: Column(
              children: [
                const Text(
                  'Recording is off until you agree to the recording terms.',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 10),
                FilledButton(
                  onPressed: () =>
                      showRecordingTerms(context, services.settings),
                  child: const Text('Review and agree'),
                ),
              ],
            ),
          )
        else
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Container(
                width: 8,
                height: 8,
                decoration: BoxDecoration(
                  color: d.active ? red : const Color(0xFF9AA5AE),
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  status,
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
              ),
              const SizedBox(width: 12),
              TextButton(
                onPressed: d.onToggle,
                child: Text(d.active ? 'Stop' : 'Start dictating'),
              ),
            ],
          ),
      ],
    ),
  );

  /// A row of bars: coloured while listening, grey when idle.
  Widget _wave(bool active, {bool dim = false}) {
    const h = <double>[
      6.0,
      12,
      20,
      14,
      26,
      10,
      18,
      8,
      22,
      12,
      28,
      10,
      16,
      24,
      8,
      18,
      12,
      6,
      20,
      14,
      10,
      22,
      8,
      16,
    ];
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        for (final v in h)
          Container(
            width: 3,
            height: active ? v * 1.3 : 4,
            margin: const EdgeInsets.symmetric(horizontal: 1.5),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(2),
              gradient: active
                  ? LinearGradient(
                      colors: dim
                          ? [const Color(0x8812D9C0), const Color(0x880B5CF0)]
                          : [const Color(0xFF12D9C0), const Color(0xFF0B5CF0)],
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                    )
                  : null,
              color: active ? null : const Color(0xFFC9D0D6),
            ),
          ),
      ],
    );
  }

  /// Style per app, from the app styles saved on the Vocabulary page.
  Widget _styles() {
    final c = services.personalization;
    return ListenableBuilder(
      listenable: c,
      builder: (context, _) {
        final styles = c.appStyles.styles;
        return _card(
          title: 'Style per app',
          child: styles.isEmpty
              ? const Text(
                  'Every app uses Clean-up. Add an app on the Vocabulary page '
                  '(App styles) to change it.',
                  style: TextStyle(fontSize: 13, color: muted, height: 1.4),
                )
              : Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final s in styles.take(10))
                      Pill('${s.appKey} · ${s.style}'),
                  ],
                ),
        );
      },
    );
  }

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
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 8, 4),
          child: Row(
            children: [
              const Expanded(
                child: Text(
                  'ALL DICTATIONS',
                  style: TextStyle(
                    fontSize: 11,
                    letterSpacing: .8,
                    color: muted,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              TextButton.icon(
                onPressed: onShowAll,
                icon: const Icon(Icons.arrow_forward, size: 14),
                iconAlignment: IconAlignment.end,
                label: Text(
                  d.items.isEmpty
                      ? 'Show all'
                      : 'Show all ${d.items.length}${d.hasMore ? '+' : ''}',
                ),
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
        for (final e in d.items.take(4))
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
        const Padding(
          padding: EdgeInsets.fromLTRB(16, 4, 16, 12),
          child: Text(
            'Shown cleaned up: fillers removed, your vocabulary applied.',
            style: TextStyle(fontSize: 12, color: muted),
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
