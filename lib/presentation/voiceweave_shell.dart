import 'package:material_ui/material_ui.dart';

import 'presentation_state.dart';

const _ink = Color(0xFF1F2933);
const _mutedInk = Color(0xFF4A5560); // 7.3:1 on white
const _accent = Color(0xFF1F5F64); // 7.4:1 on white
const _surface = Color(0xFFF7F8F8);
const _errorInk = Color(0xFF9B1C1C);

/// Calm, restrained theme using system typography only.
ThemeData voiceWeaveTheme() {
  final scheme = ColorScheme.fromSeed(
    seedColor: _accent,
    brightness: Brightness.light,
  ).copyWith(primary: _accent, onPrimary: Colors.white, error: _errorInk);
  return ThemeData(
    useMaterial3: true,
    colorScheme: scheme,
    scaffoldBackgroundColor: _surface,
    textTheme: Typography.blackCupertino.apply(
      bodyColor: _ink,
      displayColor: _ink,
    ),
    focusColor: _accent.withValues(alpha: 0.18),
    visualDensity: VisualDensity.compact,
    dividerTheme: const DividerThemeData(
      space: 1,
      thickness: 1,
      color: Color(0xFFE6E9EC),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        minimumSize: const Size(0, 28),
        padding: const EdgeInsets.symmetric(horizontal: 8),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        textStyle: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w500),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        minimumSize: const Size(0, 30),
        padding: const EdgeInsets.symmetric(horizontal: 10),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        textStyle: const TextStyle(fontSize: 12.5),
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        minimumSize: const Size(0, 30),
        padding: const EdgeInsets.symmetric(horizontal: 12),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        textStyle: const TextStyle(fontSize: 12.5),
      ),
    ),
  );
}

/// Presentation-only shell. It renders [state] and reports intent through
/// [callbacks]; it holds no domain state and performs no native work.
class VoiceWeaveShell extends StatefulWidget {
  const VoiceWeaveShell({
    super.key,
    required this.state,
    this.callbacks = const PresentationCallbacks(),
    this.initialSection = VoiceWeaveSection.dictate,
    this.sectionBuilders = const {},
  });

  final PresentationState state;
  final PresentationCallbacks callbacks;
  final VoiceWeaveSection initialSection;

  /// Feature screens that replace a section's status panel once they exist.
  final Map<VoiceWeaveSection, WidgetBuilder> sectionBuilders;

  @override
  State<VoiceWeaveShell> createState() => _VoiceWeaveShellState();
}

class _VoiceWeaveShellState extends State<VoiceWeaveShell> {
  late VoiceWeaveSection _section = widget.initialSection;

  static const _icons = {
    VoiceWeaveSection.dictate: Icons.mic_none,
    VoiceWeaveSection.meetings: Icons.groups_outlined,
    VoiceWeaveSection.memory: Icons.history,
    VoiceWeaveSection.commitments: Icons.checklist,
    VoiceWeaveSection.preparation: Icons.event_note_outlined,
    VoiceWeaveSection.settings: Icons.tune,
  };

  void _select(int index) =>
      setState(() => _section = VoiceWeaveSection.values[index]);

  @override
  Widget build(BuildContext context) {
    final body = _SectionBody(
      key: ValueKey(_section),
      section: _section,
      state: widget.state,
      callbacks: widget.callbacks,
      builder: widget.sectionBuilders[_section],
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        final wide = constraints.maxWidth >= 720;
        final destinations = VoiceWeaveSection.values;
        if (wide) {
          return Scaffold(
            body: SafeArea(
              child: Row(
                children: [
                  NavigationRail(
                    selectedIndex: _section.index,
                    onDestinationSelected: _select,
                    labelType: NavigationRailLabelType.all,
                    backgroundColor: Colors.white,
                    selectedIconTheme: const IconThemeData(color: _accent),
                    selectedLabelTextStyle: const TextStyle(
                      color: _accent,
                      fontWeight: FontWeight.w600,
                    ),
                    unselectedLabelTextStyle: const TextStyle(color: _mutedInk),
                    unselectedIconTheme: const IconThemeData(color: _mutedInk),
                    destinations: [
                      for (final s in destinations)
                        NavigationRailDestination(
                          icon: Icon(_icons[s]),
                          label: Text(s.label),
                        ),
                    ],
                  ),
                  const VerticalDivider(width: 1),
                  Expanded(child: body),
                ],
              ),
            ),
          );
        }
        return Scaffold(
          body: SafeArea(child: body),
          bottomNavigationBar: NavigationBar(
            selectedIndex: _section.index,
            onDestinationSelected: _select,
            labelBehavior: NavigationDestinationLabelBehavior.alwaysShow,
            destinations: [
              for (final s in destinations)
                NavigationDestination(icon: Icon(_icons[s]), label: s.label),
            ],
          ),
        );
      },
    );
  }
}

class _SectionBody extends StatelessWidget {
  const _SectionBody({
    super.key,
    required this.section,
    required this.state,
    required this.callbacks,
    this.builder,
  });

  final VoiceWeaveSection section;
  final PresentationState state;
  final PresentationCallbacks callbacks;
  final WidgetBuilder? builder;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 760),
        child: ListView(
          padding: const EdgeInsets.all(24),
          children: [
            Semantics(
              header: true,
              child: Text(
                section.label,
                style: theme.textTheme.headlineMedium?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            const SizedBox(height: 4),
            Text(
              section.summary,
              style: theme.textTheme.bodyLarge?.copyWith(color: _mutedInk),
            ),
            const SizedBox(height: 20),
            if (section == VoiceWeaveSection.settings) ...[
              SettingsPanel(state: state, callbacks: callbacks),
              if (builder != null) ...[
                const SizedBox(height: 12),
                builder!(context),
              ],
            ] else if (builder != null)
              builder!(context)
            else
              _CapabilityPanel(
                section: section,
                sectionState: state.sectionOf(section),
                callbacks: callbacks,
              ),
            if (section == VoiceWeaveSection.dictate &&
                state.dictationHistory.isNotEmpty) ...[
              const SizedBox(height: 12),
              _LastDictation(state: state, callbacks: callbacks),
            ],
            const SizedBox(height: 20),
            _PrivacyNote(text: state.privacyNote),
          ],
        ),
      ),
    );
  }
}

/// Only the latest dictation, two lines at most, with Copy.
class _LastDictation extends StatelessWidget {
  const _LastDictation({required this.state, required this.callbacks});

  final PresentationState state;
  final PresentationCallbacks callbacks;

  @override
  Widget build(BuildContext context) {
    final entry = state.dictationHistory.first;
    final text = state.historyText ?? entry.preview;
    return _Panel(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Last dictation',
                  style: Theme.of(context).textTheme.titleSmall,
                ),
                const SizedBox(height: 4),
                Text(
                  text.isEmpty ? 'No speech recognized.' : text,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
          TextButton.icon(
            icon: const Icon(Icons.copy, size: 16),
            label: const Text('Copy'),
            onPressed: () async {
              // The full text loads asynchronously once the entry is opened.
              if (state.historyText == null) {
                callbacks.onOpenHistory?.call(entry.id);
                await Future<void>.delayed(const Duration(milliseconds: 500));
              }
              callbacks.onCopyHistory?.call();
            },
          ),
        ],
      ),
    );
  }
}

class _StatusBadge extends StatelessWidget {
  const _StatusBadge(this.status);

  final CapabilityStatus status;

  @override
  Widget build(BuildContext context) {
    final (icon, label, color) = switch (status) {
      CapabilityStatus.unavailable => (
        Icons.remove_circle_outline,
        'Not available yet',
        _mutedInk,
      ),
      CapabilityStatus.loading => (Icons.hourglass_empty, 'Loading', _accent),
      CapabilityStatus.working => (
        Icons.hourglass_empty,
        'In progress',
        _accent,
      ),
      CapabilityStatus.recording => (Icons.mic, 'Recording', _errorInk),
      CapabilityStatus.needsPermission => (
        Icons.lock_outline,
        'Permission needed',
        _accent,
      ),
      CapabilityStatus.needsSetup => (
        Icons.folder_open_outlined,
        'Workspace not open',
        _accent,
      ),
      CapabilityStatus.available => (
        Icons.check_circle_outline,
        'Ready',
        _accent,
      ),
      CapabilityStatus.error => (Icons.error_outline, 'Problem', _errorInk),
    };
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (status == CapabilityStatus.loading)
          SizedBox(
            width: 18,
            height: 18,
            child: CircularProgressIndicator(
              strokeWidth: 2,
              color: color,
              semanticsLabel: 'Loading',
            ),
          )
        else
          Icon(icon, size: 18, color: color),
        const SizedBox(width: 8),
        Text(
          label,
          style: TextStyle(color: color, fontWeight: FontWeight.w600),
        ),
      ],
    );
  }
}

class _CapabilityPanel extends StatelessWidget {
  const _CapabilityPanel({
    required this.section,
    required this.sectionState,
    required this.callbacks,
  });

  final VoiceWeaveSection section;
  final SectionState sectionState;
  final PresentationCallbacks callbacks;

  @override
  Widget build(BuildContext context) {
    final status = sectionState.status;
    final actionable =
        status == CapabilityStatus.available ||
        status == CapabilityStatus.needsPermission ||
        status == CapabilityStatus.needsSetup ||
        status == CapabilityStatus.working ||
        status == CapabilityStatus.recording ||
        status == CapabilityStatus.error;
    final onAction = actionable && callbacks.onSectionAction != null
        ? () => callbacks.onSectionAction!(section)
        : null;
    final label = sectionState.actionLabel;
    return _Panel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Semantics(liveRegion: true, child: _StatusBadge(status)),
          const SizedBox(height: 8),
          Text(
            sectionState.message,
            style: TextStyle(
              color: status == CapabilityStatus.error ? _errorInk : _ink,
            ),
          ),
          if (sectionState.progressLabel != null) ...[
            const SizedBox(height: 12),
            Text(sectionState.progressLabel!),
            const SizedBox(height: 4),
            LinearProgressIndicator(
              value: sectionState.progress,
              semanticsLabel: sectionState.progressLabel,
            ),
          ],
          if (sectionState.details.isNotEmpty) ...[
            const SizedBox(height: 12),
            SelectableText(sectionState.details.join('\n')),
            if (section == VoiceWeaveSection.dictate &&
                callbacks.onCopyText != null)
              OutlinedButton(
                onPressed: callbacks.onCopyText,
                child: const Text('Copy text'),
              ),
          ],
          if (label != null) ...[
            const SizedBox(height: 16),
            FilledButton(onPressed: onAction, child: Text(label)),
            if (onAction == null)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                  'This action is disabled until it is connected and ready.',
                  style: const TextStyle(color: _mutedInk),
                ),
              ),
          ],
        ],
      ),
    );
  }
}

class SettingsPanel extends StatelessWidget {
  const SettingsPanel({required this.state, required this.callbacks});

  final PresentationState state;
  final PresentationCallbacks callbacks;

  @override
  Widget build(BuildContext context) {
    final message = state.settingsMessage;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _Panel(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Semantics(
                header: true,
                child: Text(
                  'Speech model',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
              ),
              const SizedBox(height: 8),
              if (state.models.isEmpty)
                const Text('No speech models are reported yet.')
              else
                for (final model in state.models)
                  _ModelTile(
                    model: model,
                    selected: model.id == state.selectedModelId,
                    onSelected: callbacks.onModelSelected == null
                        ? null
                        : () => callbacks.onModelSelected!(model.id),
                  ),
              if (message != null) ...[
                const SizedBox(height: 8),
                Semantics(
                  liveRegion: true,
                  child: Text(
                    message,
                    style: const TextStyle(color: _errorInk),
                  ),
                ),
              ],
              const SizedBox(height: 12),
              OutlinedButton(
                onPressed: () => showLicensePage(
                  context: context,
                  applicationName: 'Voice Weave',
                ),
                child: const Text('Open-source and model licenses'),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        _Panel(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Semantics(
                header: true,
                child: Text(
                  'Personal-use mode',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
              ),
              const SizedBox(height: 8),
              const Text(
                'Required for recording. Use only your own non-work audio.',
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('I will only use my own non-work audio'),
                value: state.personalUseEnabled,
                onChanged:
                    state.personalUseBusy ||
                        callbacks.onPersonalUseChanged == null
                    ? null
                    : callbacks.onPersonalUseChanged,
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Insert my vocabulary and clean-up'),
                subtitle: const Text(
                  'When on and an app has the clean-up style, the suggested '
                  'text is inserted. Your original words are always saved.',
                ),
                value: state.vocabularyReplacements,
                onChanged: callbacks.onVocabularyReplacementsChanged,
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _ModelTile extends StatelessWidget {
  const _ModelTile({
    required this.model,
    required this.selected,
    required this.onSelected,
  });

  final ModelChoice model;
  final bool selected;
  final VoidCallback? onSelected;

  @override
  Widget build(BuildContext context) {
    final enabled = model.enabled && onSelected != null;
    final reason = model.unavailableReason;
    final hint = [
      if (model.description.isNotEmpty) model.description,
      ?reason,
    ].join(' ');
    final color = enabled ? _ink : _mutedInk;
    return Semantics(
      inMutuallyExclusiveGroup: true,
      checked: selected,
      enabled: enabled,
      button: true,
      label: model.label,
      hint: hint.isEmpty ? null : hint,
      onTap: enabled ? onSelected : null,
      child: ExcludeSemantics(
        child: InkWell(
          onTap: enabled ? onSelected : null,
          borderRadius: BorderRadius.circular(8),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 4),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(
                  selected
                      ? Icons.radio_button_checked
                      : Icons.radio_button_unchecked,
                  color: enabled ? _accent : _mutedInk,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        model.label,
                        style: TextStyle(
                          color: color,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      if (model.description.isNotEmpty)
                        Text(
                          model.description,
                          style: const TextStyle(color: _mutedInk),
                        ),
                      if (reason != null)
                        Text(reason, style: const TextStyle(color: _errorInk)),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _Panel extends StatelessWidget {
  const _Panel({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xFFD5DADD)),
      ),
      child: child,
    );
  }
}

class _PrivacyNote extends StatelessWidget {
  const _PrivacyNote({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Icon(Icons.shield_outlined, size: 18, color: _mutedInk),
        const SizedBox(width: 8),
        Expanded(
          child: Text(text, style: const TextStyle(color: _mutedInk)),
        ),
      ],
    );
  }
}
