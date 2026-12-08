import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../core_app/app_services.dart';
import '../features/automation/meeting_autopilot.dart';

const _ink = Color(0xFF1F2933);
const _muted = Color(0xFF6B7780);
const _accent = Color(0xFF1F5F64);
const _line = Color(0xFFE6E9EC);

/// Dictation at a glance: what is happening right now, what is queued or
/// being processed, and the last ten dictations, each with a visible Copy.
class DictatePanel extends StatelessWidget {
  const DictatePanel({
    super.key,
    required this.status,
    required this.active,
    required this.autopilot,
    required this.dictations,
    required this.onCopy,
    required this.onToggle,
  });

  /// One line: "Ready", "Listening…", "Transcribing…" and so on.
  final String status;

  /// True while a dictation is recording or being processed.
  final bool active;
  final MeetingAutopilot autopilot;
  final List<DictationEntry> dictations;
  final void Function(String id) onCopy;
  final VoidCallback onToggle;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: autopilot,
      builder: (context, _) {
        final stage = autopilot.status.stage;
        final queue = <String>[
          if (stage == AutopilotStage.transcribing ||
              stage == AutopilotStage.summarizing)
            autopilot.status.message ?? 'Processing a meeting…',
        ];
        return ListView(
          padding: const EdgeInsets.all(20),
          children: [
            Row(
              children: [
                Container(
                  width: 10,
                  height: 10,
                  decoration: BoxDecoration(
                    color: active
                        ? const Color(0xFFD93025)
                        : const Color(0xFF9AA5AE),
                    shape: BoxShape.circle,
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  status,
                  style: const TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const Spacer(),
                OutlinedButton(
                  onPressed: onToggle,
                  child: Text(active ? 'Stop' : 'Start dictating'),
                ),
              ],
            ),
            const SizedBox(height: 4),
            const Text(
              'Hold Fn to talk, or tap Fn to start and tap again to stop. '
              'The text is pasted at your cursor and copied.',
              style: TextStyle(fontSize: 12, color: _muted),
            ),
            const SizedBox(height: 18),
            const Text(
              'In progress',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w700,
                color: _muted,
              ),
            ),
            const SizedBox(height: 4),
            if (queue.isEmpty)
              const Text(
                'Nothing queued.',
                style: TextStyle(fontSize: 13, color: _muted),
              )
            else
              for (final q in queue)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 2),
                  child: Row(
                    children: [
                      const SizedBox(
                        width: 12,
                        height: 12,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(q, style: const TextStyle(fontSize: 13)),
                      ),
                    ],
                  ),
                ),
            const SizedBox(height: 18),
            const Text(
              'Last 10 dictations',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w700,
                color: _muted,
              ),
            ),
            const SizedBox(height: 4),
            if (dictations.isEmpty)
              const Text(
                'None yet.',
                style: TextStyle(fontSize: 13, color: _muted),
              ),
            for (final d in dictations)
              Container(
                padding: const EdgeInsets.symmetric(vertical: 6),
                decoration: const BoxDecoration(
                  border: Border(bottom: BorderSide(color: _line)),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SizedBox(
                      width: 44,
                      child: Text(
                        '${d.at.hour.toString().padLeft(2, '0')}:${d.at.minute.toString().padLeft(2, '0')}',
                        style: const TextStyle(fontSize: 11, color: _muted),
                      ),
                    ),
                    Expanded(
                      child: Text(
                        d.text.isEmpty ? '(nothing recognized)' : d.text,
                        maxLines: 3,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 13, color: _ink),
                      ),
                    ),
                    TextButton.icon(
                      icon: const Icon(Icons.copy, size: 14),
                      label: const Text('Copy'),
                      style: TextButton.styleFrom(foregroundColor: _accent),
                      onPressed: () => onCopy(d.id),
                    ),
                  ],
                ),
              ),
          ],
        );
      },
    );
  }
}
