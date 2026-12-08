import 'package:material_ui/material_ui.dart';

import 'meeting_transcription_controller.dart';

const _ink = Color(0xFF1F2933);
const _mutedInk = Color(0xFF4A5560); // 7.3:1 on white
const _accent = Color(0xFF1F5F64); // 7.4:1 on white
const _errorInk = Color(0xFF9B1C1C);

/// Presentation for transcribing one meeting's saved audio into a single,
/// speaker-labeled transcript revision. Progress and errors are always
/// spelled out in text, never color alone, and the action button stays
/// visible and disabled (not hidden) while a run is active.
class MeetingTranscriptionView extends StatelessWidget {
  const MeetingTranscriptionView(this.controller, this.meetingId, {super.key});

  final MeetingTranscriptionController controller;
  final String meetingId;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: controller,
      builder: (context, _) {
        final state = controller.state;
        return Container(
          width: double.infinity,
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: const Color(0xFFD5DADD)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Semantics(liveRegion: true, child: _statusRow(state)),
              if (state.message != null) ...[
                const SizedBox(height: 8),
                Text(
                  state.message!,
                  style: TextStyle(
                    color: state.phase == MeetingTranscriptionPhase.error
                        ? _errorInk
                        : _mutedInk,
                  ),
                ),
              ],
              if (state.assets.isNotEmpty) ...[
                const SizedBox(height: 12),
                for (final asset in state.assets) _assetRow(asset),
              ],
              const SizedBox(height: 16),
              _actions(state),
            ],
          ),
        );
      },
    );
  }

  Widget _statusRow(MeetingTranscriptionState state) {
    final (icon, label, color) = switch (state.phase) {
      MeetingTranscriptionPhase.idle => (
        Icons.remove_circle_outline,
        'Not transcribed',
        _mutedInk,
      ),
      MeetingTranscriptionPhase.running => (
        Icons.hourglass_empty,
        'Transcribing',
        _accent,
      ),
      MeetingTranscriptionPhase.done => (
        Icons.check_circle_outline,
        'Transcript saved',
        _accent,
      ),
      MeetingTranscriptionPhase.error => (
        Icons.error_outline,
        'Problem',
        _errorInk,
      ),
    };
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 18, color: color),
        const SizedBox(width: 8),
        Text(
          label,
          style: TextStyle(color: color, fontWeight: FontWeight.w600),
        ),
      ],
    );
  }

  Widget _assetRow(AssetTranscriptionProgress asset) {
    final label = asset.sourceKind == 'microphone'
        ? 'Your microphone'
        : (asset.sourceLabel ?? 'Other app audio');
    final (icon, statusText, color) = switch (asset.state) {
      AssetTranscriptionState.pending => (
        Icons.hourglass_empty,
        'Waiting',
        _mutedInk,
      ),
      AssetTranscriptionState.transcribing => (
        Icons.graphic_eq,
        'Transcribing',
        _accent,
      ),
      AssetTranscriptionState.done => (
        Icons.check_circle_outline,
        'Done',
        _accent,
      ),
      AssetTranscriptionState.failed => (
        Icons.error_outline,
        asset.error ?? 'Failed',
        _errorInk,
      ),
      AssetTranscriptionState.skipped => (
        Icons.remove_circle_outline,
        'Skipped',
        _mutedInk,
      ),
    };
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Semantics(
        liveRegion: asset.state == AssetTranscriptionState.transcribing,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(icon, size: 16, color: color),
                const SizedBox(width: 8),
                Text('$label: $statusText', style: TextStyle(color: _ink)),
              ],
            ),
            if (asset.state == AssetTranscriptionState.transcribing &&
                asset.progress != null) ...[
              const SizedBox(height: 4),
              LinearProgressIndicator(
                value: asset.progress,
                semanticsLabel: '$label transcription progress',
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _actions(MeetingTranscriptionState state) {
    final canStart = !controller.isRunning;
    return Row(
      children: [
        FilledButton(
          onPressed: canStart && !controller.stopUnconfirmed
              ? () => controller.transcribeMeeting(meetingId)
              : null,
          child: const Text('Transcribe this meeting'),
        ),
        if (controller.isRunning) ...[
          const SizedBox(width: 12),
          OutlinedButton(
            onPressed: controller.cancel,
            child: const Text('Cancel'),
          ),
        ],
      ],
    );
  }
}
