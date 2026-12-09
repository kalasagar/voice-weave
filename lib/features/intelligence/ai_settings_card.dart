import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../automation/meeting_autopilot.dart';
import '../../ui_kit/ds.dart';
import 'ai_settings.dart';
import 'summary_templates.dart';

const _localModels = ['qwen3.5:4b', 'qwen3.5:9b', 'llama3.1:8b'];

/// One place to choose how meetings are processed. After this, recording,
/// transcript and summary run without further choices.
class AiSettingsCard extends StatelessWidget {
  const AiSettingsCard(this.settings, {super.key});

  final AiSettings settings;

  Future<void> _openFile(String path) => Process.run('open', ['-t', path]);

  Future<void> _newTemplate() async {
    final path = await TemplateFiles.create();
    await settings.reloadTemplates();
    await _openFile(path);
  }

  static List<String> _sections(String instructions) {
    final first = instructions.split('\n').first;
    return [
      for (final m in RegExp(r'"([a-z_]+)"').allMatches(first))
        () {
          final w = m.group(1)!.replaceAll('_', ' ');
          return '${w[0].toUpperCase()}${w.substring(1)}';
        }(),
    ];
  }

  Widget _engine(
    BuildContext context, {
    required bool on,
    required String title,
    required String text,
    required Widget extra,
    required VoidCallback onTap,
    bool recommended = false,
  }) => Expanded(
    child: InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: on ? accent : line, width: 1.5),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(
              on ? Icons.radio_button_checked : Icons.radio_button_off,
              size: 20,
              color: on ? accent : muted,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Wrap(
                    spacing: 8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text(
                        title,
                        style: const TextStyle(fontWeight: FontWeight.w700),
                      ),
                      if (recommended) const Pill('Recommended'),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Text(
                    text,
                    style: const TextStyle(fontSize: 12.5, color: muted),
                  ),
                  const SizedBox(height: 8),
                  extra,
                ],
              ),
            ),
          ],
        ),
      ),
    ),
  );

  Widget _label(String t, [Widget? trailing]) => Padding(
    padding: const EdgeInsets.only(top: 18, bottom: 8),
    child: Row(
      children: [
        Expanded(
          child: Text(
            t.toUpperCase(),
            style: const TextStyle(
              fontSize: 11,
              letterSpacing: .8,
              color: muted,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
        if (trailing != null) trailing,
      ],
    ),
  );

  Widget _option(
    String title,
    String sub,
    bool value,
    ValueChanged<bool> on,
  ) => Container(
    padding: const EdgeInsets.fromLTRB(16, 8, 12, 8),
    child: Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title, style: const TextStyle(fontWeight: FontWeight.w600)),
              Text(sub, style: const TextStyle(fontSize: 12.5, color: muted)),
            ],
          ),
        ),
        Switch(value: value, onChanged: on),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: settings,
      builder: (context, _) {
        final copilot = settings.provider == AiProvider.copilot;
        final selectedId =
            settings.templates.any((x) => x.id == settings.templateId)
            ? settings.templateId
            : settings.templates.first.id;
        final options = [
          _option(
            'Summarize automatically',
            'As soon as the transcript is ready',
            settings.autoProcessMeetings,
            (v) => settings.update(autoProcessMeetings: v),
          ),
          _option(
            'Tell speakers apart',
            'Speaker 1, Speaker 2 on the call. Slower: about the length of the call',
            settings.tellSpeakersApart,
            (v) => settings.update(tellSpeakersApart: v),
          ),
          _option(
            'Ask me when a call starts',
            'Shows "Record this meeting?" when a meeting app is in a call',
            settings.detectMeetings,
            (v) => settings.update(detectMeetings: v),
          ),
          _option(
            'Show the floating pill',
            'Small control at the bottom of the screen',
            settings.showFloater,
            (v) => settings.update(showFloater: v),
          ),
        ];
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Pick once. Every meeting then runs on its own. '
              'Transcription always stays on this Mac.',
              style: TextStyle(color: muted),
            ),
            _label('Written by'),
            IntrinsicHeight(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _engine(
                    context,
                    on: copilot,
                    title: 'GitHub Copilot',
                    recommended: true,
                    text: 'Best quality. Sends transcript text only, never audio.',
                    onTap: () => settings.update(provider: AiProvider.copilot),
                    extra: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Switch(
                          value: settings.copilotConfirmed,
                          onChanged: (v) => settings.update(
                            provider: AiProvider.copilot,
                            copilotConfirmed: v,
                          ),
                        ),
                        const SizedBox(width: 6),
                        const Flexible(
                          child: Text(
                            'Allow sending transcript text',
                            style: TextStyle(fontSize: 12.5, color: muted),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 14),
                  _engine(
                    context,
                    on: !copilot,
                    title: 'Local model',
                    text: 'Nothing leaves this Mac. Slower on long calls.',
                    onTap: () => settings.update(provider: AiProvider.local),
                    extra: DropdownButton<String>(
                      value: _localModels.contains(settings.localModel)
                          ? settings.localModel
                          : _localModels.first,
                      onChanged: (v) => settings.update(
                        provider: AiProvider.local,
                        localModel: v,
                      ),
                      items: [
                        for (final m in _localModels)
                          DropdownMenuItem(value: m, child: Text(m)),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            if (copilot && !settings.copilotConfirmed)
              const Padding(
                padding: EdgeInsets.only(top: 8),
                child: Text(
                  'Sending is off, so the local model writes the summaries.',
                  style: TextStyle(fontSize: 12.5, color: amber),
                ),
              ),
            _label(
              'Template',
              Row(
                children: [
                  TextButton(
                    onPressed: () async {
                      final dir = await TemplateFiles.directory();
                      await Process.run('open', [dir.path]);
                    },
                    child: const Text('Open folder'),
                  ),
                  OutlinedButton.icon(
                    onPressed: _newTemplate,
                    icon: const Icon(Icons.add, size: 16),
                    label: const Text('New template'),
                  ),
                ],
              ),
            ),
            LayoutBuilder(
              builder: (context, c) {
                final cols = c.maxWidth > 760 ? 3 : 2;
                final w = (c.maxWidth - 12 * (cols - 1)) / cols;
                return Wrap(
                  spacing: 12,
                  runSpacing: 12,
                  children: [
                    for (final t in settings.templates)
                      SizedBox(
                        width: w,
                        child: InkWell(
                          borderRadius: BorderRadius.circular(12),
                          onTap: () => settings.update(templateId: t.id),
                          child: Container(
                            constraints: const BoxConstraints(minHeight: 104),
                            padding: const EdgeInsets.all(14),
                            decoration: BoxDecoration(
                              color: Colors.white,
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(
                                color: t.id == selectedId ? accent : line,
                                width: 1.5,
                              ),
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  children: [
                                    Expanded(
                                      child: Text(
                                        t.name,
                                        style: const TextStyle(
                                          fontWeight: FontWeight.w700,
                                        ),
                                      ),
                                    ),
                                    if (t.path != null)
                                      InkWell(
                                        onTap: () => _openFile(t.path!),
                                        child: const Text(
                                          'Edit',
                                          style: TextStyle(
                                            fontSize: 12.5,
                                            color: muted,
                                          ),
                                        ),
                                      ),
                                  ],
                                ),
                                const SizedBox(height: 8),
                                Wrap(
                                  spacing: 5,
                                  runSpacing: 5,
                                  children: [
                                    for (final x in _sections(t.instructions))
                                      Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 8,
                                          vertical: 2,
                                        ),
                                        decoration: BoxDecoration(
                                          color: const Color(0xFFF1F3F5),
                                          borderRadius: BorderRadius.circular(
                                            999,
                                          ),
                                        ),
                                        child: Text(
                                          x,
                                          style: const TextStyle(
                                            fontSize: 11,
                                            color: muted,
                                          ),
                                        ),
                                      ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                  ],
                );
              },
            ),
            _label('After a meeting'),
            Container(
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: line),
              ),
              child: Column(
                children: [
                  for (var i = 0; i < options.length; i++) ...[
                    if (i > 0) const Divider(height: 1, color: line),
                    options[i],
                  ],
                ],
              ),
            ),
            const SizedBox(height: 24),
          ],
        );
      },
    );
  }
}

/// Live progress of the automatic steps after a recording.
class AutopilotBanner extends StatelessWidget {
  const AutopilotBanner(this.autopilot, {super.key});

  final MeetingAutopilot autopilot;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: autopilot,
      builder: (context, _) {
        final status = autopilot.status;
        if (status.stage == AutopilotStage.idle) {
          return const SizedBox.shrink();
        }
        final busy =
            status.stage == AutopilotStage.transcribing ||
            status.stage == AutopilotStage.summarizing;
        final isError = status.stage == AutopilotStage.error;
        final scheme = Theme.of(context).colorScheme;
        return Card(
          margin: const EdgeInsets.symmetric(vertical: 8),
          color: isError ? scheme.errorContainer : null,
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Semantics(
              liveRegion: true,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(status.message ?? ''),
                  if (busy)
                    const Padding(
                      padding: EdgeInsets.only(top: 8),
                      child: LinearProgressIndicator(),
                    ),
                  if (isError)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: OutlinedButton(
                        onPressed: autopilot.retryLast,
                        child: const Text('Retry'),
                      ),
                    ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}
