import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../automation/meeting_autopilot.dart';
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

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: settings,
      builder: (context, _) {
        final theme = Theme.of(context);
        return Card(
          margin: const EdgeInsets.symmetric(vertical: 8),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Semantics(
                  header: true,
                  child: Text('Meeting AI', style: theme.textTheme.titleMedium),
                ),
                const SizedBox(height: 4),
                Text(
                  'Transcription always runs on this Mac. Summaries use: '
                  '${settings.explainProvider}.',
                ),
                const SizedBox(height: 12),
                SegmentedButton<AiProvider>(
                  segments: const [
                    ButtonSegment(
                      value: AiProvider.copilot,
                      label: Text('GitHub Copilot'),
                    ),
                    ButtonSegment(
                      value: AiProvider.local,
                      label: Text('Local model'),
                    ),
                  ],
                  selected: {settings.provider},
                  onSelectionChanged: (s) => settings.update(provider: s.first),
                ),
                if (settings.provider == AiProvider.copilot)
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text(
                      'Allow sending transcript text to Copilot',
                    ),
                    subtitle: const Text(
                      'Text only, never audio. Off: the local model is used.',
                    ),
                    value: settings.copilotConfirmed,
                    onChanged: (v) => settings.update(copilotConfirmed: v),
                  ),
                if (settings.provider == AiProvider.local ||
                    !settings.copilotConfirmed)
                  Row(
                    children: [
                      const Text('Local model'),
                      const SizedBox(width: 12),
                      DropdownButton<String>(
                        value: _localModels.contains(settings.localModel)
                            ? settings.localModel
                            : _localModels.first,
                        onChanged: (v) => settings.update(localModel: v),
                        items: [
                          for (final m in _localModels)
                            DropdownMenuItem(value: m, child: Text(m)),
                        ],
                      ),
                    ],
                  ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Text(
                      'Summary templates',
                      style: Theme.of(context).textTheme.titleSmall,
                    ),
                    const Spacer(),
                    TextButton(
                      onPressed: _newTemplate,
                      child: const Text('New'),
                    ),
                    TextButton(
                      onPressed: () async {
                        final dir = await TemplateFiles.directory();
                        await Process.run('open', [dir.path]);
                      },
                      child: const Text('Open folder'),
                    ),
                  ],
                ),
                for (final t in settings.templates)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    dense: true,
                    leading: Radio<String>(
                      value: t.id,
                      groupValue:
                          settings.templates.any(
                            (x) => x.id == settings.templateId,
                          )
                          ? settings.templateId
                          : settings.templates.first.id,
                      onChanged: (v) => settings.update(templateId: v),
                    ),
                    title: Text(t.name),
                    subtitle: Text(
                      t.instructions.split('\n').first,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 11.5),
                    ),
                    trailing: t.path == null
                        ? null
                        : TextButton(
                            onPressed: () => _openFile(t.path!),
                            child: const Text('Edit'),
                          ),
                  ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Summarize automatically after a meeting'),
                  value: settings.autoProcessMeetings,
                  onChanged: (v) => settings.update(autoProcessMeetings: v),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                  title: const Text('Tell speakers apart in meetings'),
                  subtitle: const Text(
                    'Speaker 1, Speaker 2 … on the call. Slow: about the length of the call.',
                  ),
                  value: settings.tellSpeakersApart,
                  onChanged: (v) => settings.update(tellSpeakersApart: v),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                  title: const Text('Show the floating pill'),
                  subtitle: const Text(
                    'Small control at the bottom of the screen.',
                  ),
                  value: settings.showFloater,
                  onChanged: (v) => settings.update(showFloater: v),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Ask me when a call starts'),
                  subtitle: const Text(
                    'Shows "Record this meeting?" when a meeting app is in a call.',
                  ),
                  value: settings.detectMeetings,
                  onChanged: (v) => settings.update(detectMeetings: v),
                ),
              ],
            ),
          ),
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
