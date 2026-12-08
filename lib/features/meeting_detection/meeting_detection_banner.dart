import 'package:material_ui/material_ui.dart';

import 'meeting_detection_controller.dart';

const _ink = Color(0xFF1F2933);
const _borderColor = Color(0xFFD5DADD);
const _background = Color(0xFFF5F7F8);
const _minTarget = 44.0;

/// A banner offering to record the app [MeetingDetectionController.pending]
/// detected. Presentation-only: the coordinator places it and owns what
/// happens on "Record" (typically starting capture against that pid) and on
/// "Not now" (calling [MeetingDetectionController.dismiss]).
class MeetingDetectionBanner extends StatelessWidget {
  const MeetingDetectionBanner({
    super.key,
    required this.controller,
    required this.onRecord,
    required this.onDismiss,
  });

  final MeetingDetectionController controller;
  final VoidCallback onRecord;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final meeting = controller.pending;
        if (meeting == null) return const SizedBox.shrink();
        return Semantics(
          container: true,
          liveRegion: true,
          child: Container(
            width: double.infinity,
            margin: const EdgeInsets.only(bottom: 4),
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: _background,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: _borderColor),
            ),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    '${meeting.name} is in a call. Record this meeting?',
                    style: Theme.of(context).textTheme.bodyMedium
                        ?.copyWith(color: _ink),
                  ),
                ),
                const SizedBox(width: 12),
                SizedBox(
                  height: _minTarget,
                  child: TextButton(
                    onPressed: onDismiss,
                    child: const Text('Not now'),
                  ),
                ),
                const SizedBox(width: 8),
                SizedBox(
                  height: _minTarget,
                  child: FilledButton(
                    onPressed: onRecord,
                    child: const Text('Record'),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
