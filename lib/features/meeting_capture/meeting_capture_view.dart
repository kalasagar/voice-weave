import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import 'live_transcriber.dart';
import 'meeting_capture_controller.dart';

const _ink = Color(0xFF1F2933);
const _mutedInk = Color(0xFF4A5560); // 7.3:1 on white
const _accent = Color(0xFF1F5F64); // 7.4:1 on white
const _errorInk = Color(0xFF9B1C1C);

/// Presentation for one meeting capture session. Recording state is always
/// paired with an icon and a label, never color alone; the selected source
/// and microphone state are spelled out explicitly, and Stop stays visible
/// and reachable regardless of phase.
class MeetingCaptureView extends StatelessWidget {
  const MeetingCaptureView(this.controller, {super.key});

  final MeetingCaptureController controller;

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
              const SizedBox(height: 12),
              Text(
                'Source: ${state.selectedSource?.name ?? 'None selected'}',
                style: const TextStyle(color: _ink),
              ),
              const SizedBox(height: 4),
              Text(
                'Microphone: ${state.micEnabled ? 'on' : 'off'}',
                style: const TextStyle(color: _ink),
              ),
              if (state.phase == MeetingCapturePhase.recording) ...[
                const SizedBox(height: 8),
                _LevelBar(label: 'Call audio', level: controller.sourceLevel),
                if (state.micEnabled)
                  _LevelBar(label: 'You (mic)', level: controller.micLevel),
                const SizedBox(height: 8),
                ValueListenableBuilder<List<LiveLine>>(
                  valueListenable: controller.liveLines,
                  builder: (_, lines, _) => Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'Live transcript',
                        style: TextStyle(fontWeight: FontWeight.w600),
                      ),
                      if (lines.isEmpty)
                        const Text(
                          'Text appears here a few seconds after people speak.',
                          style: TextStyle(color: Color(0xFF4A5560)),
                        ),
                      for (final line
                          in lines.length > 6
                              ? lines.sublist(lines.length - 6)
                              : lines)
                        Padding(
                          padding: const EdgeInsets.only(top: 2),
                          child: Text('${line.speaker}: ${line.text}'),
                        ),
                    ],
                  ),
                ),
              ],
              if (state.message != null) ...[
                const SizedBox(height: 8),
                Text(
                  state.message!,
                  style: TextStyle(
                    color: state.phase == MeetingCapturePhase.error
                        ? _errorInk
                        : _mutedInk,
                  ),
                ),
              ],
              if (!state.isActive) ...[
                const SizedBox(height: 12),
                _sourcePicker(state),
                TextButton(
                  onPressed: state.isActive || controller.busy
                      ? null
                      : () async {
                          await controller.loadCapability();
                          await controller.loadSources();
                        },
                  child: const Text('Refresh sources'),
                ),
                const SizedBox(height: 8),
                _micToggle(state),
              ],
              const SizedBox(height: 16),
              _actions(state),
            ],
          ),
        );
      },
    );
  }

  Widget _statusRow(MeetingCaptureState state) {
    final (icon, label, color) = switch (state.phase) {
      MeetingCapturePhase.idle => (
        Icons.remove_circle_outline,
        'Not started',
        _mutedInk,
      ),
      MeetingCapturePhase.loadingCapability => (
        Icons.hourglass_empty,
        'Checking availability',
        _accent,
      ),
      MeetingCapturePhase.unavailable => (
        Icons.lock_outline,
        'Not available',
        _mutedInk,
      ),
      MeetingCapturePhase.ready => (
        Icons.check_circle_outline,
        'Ready',
        _accent,
      ),
      MeetingCapturePhase.starting => (
        Icons.hourglass_empty,
        'Starting',
        _accent,
      ),
      MeetingCapturePhase.recording => (Icons.mic, 'Recording', _errorInk),
      MeetingCapturePhase.interrupted => (
        Icons.warning_amber_outlined,
        'Interrupted',
        _errorInk,
      ),
      MeetingCapturePhase.stopping => (
        Icons.hourglass_empty,
        'Stopping',
        _accent,
      ),
      MeetingCapturePhase.stopped => (
        Icons.check_circle_outline,
        'Saved',
        _accent,
      ),
      MeetingCapturePhase.error => (Icons.error_outline, 'Problem', _errorInk),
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

  Widget _sourcePicker(MeetingCaptureState state) {
    if (state.sources.isEmpty) {
      return const Text(
        'No other open applications were found. Refresh after opening one.',
        style: TextStyle(color: _mutedInk),
      );
    }
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        for (final source in state.sources)
          ChoiceChip(
            label: Text(source.name),
            selected: state.selectedSource?.pid == source.pid,
            onSelected: (selected) =>
                controller.selectSource(selected ? source : null),
          ),
      ],
    );
  }

  Widget _micToggle(MeetingCaptureState state) {
    return Row(
      children: [
        Switch(value: state.micEnabled, onChanged: controller.setMicEnabled),
        const SizedBox(width: 8),
        const Text(
          'Include my microphone as a separate recording',
          style: TextStyle(color: _ink),
        ),
      ],
    );
  }

  Widget _actions(MeetingCaptureState state) {
    final canStart =
        state.phase == MeetingCapturePhase.ready &&
        state.selectedSource != null &&
        !controller.busy;
    return Row(
      children: [
        if (!state.isActive)
          FilledButton(
            onPressed: canStart
                ? () => controller.start(meetingTitle: 'Meeting')
                : null,
            child: const Text('Start meeting capture'),
          ),
        if (!state.isActive) const SizedBox(width: 12),
        // Stop is always present and enabled unless a call is already in
        // flight, so there is never a state where recording cannot be ended.
        OutlinedButton(
          onPressed: controller.busy ? null : controller.stop,
          child: const Text('Stop'),
        ),
      ],
    );
  }
}

/// A live level meter fed by the audio chunks being saved.
class _LevelBar extends StatelessWidget {
  const _LevelBar({required this.label, required this.level});

  final String label;
  final ValueNotifier<double> level;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: Row(
        children: [
          SizedBox(width: 90, child: Text(label)),
          Expanded(
            child: ValueListenableBuilder<double>(
              valueListenable: level,
              builder: (_, value, _) => ClipRRect(
                borderRadius: BorderRadius.circular(4),
                child: LinearProgressIndicator(
                  // Square root so quiet speech still moves the bar.
                  value: math.sqrt(value.clamp(0.0, 1.0)),
                  minHeight: 8,
                  color: value > 0.9
                      ? const Color(0xFF9B1C1C)
                      : const Color(0xFF1F5F64),
                  backgroundColor: const Color(0xFFE3E7EA),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
