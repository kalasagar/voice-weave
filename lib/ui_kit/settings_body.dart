import 'package:material_ui/material_ui.dart';

import 'dart:io';

import '../core_app/app_services.dart';
import '../core_app/debug_hooks.dart';
import '../features/intelligence/ai_settings_card.dart';
import 'ds.dart';

/// Settings in sections: summaries and meetings, speech, and appearance with
/// the developer switches. Every change applies straight away.
class SettingsBody extends StatefulWidget {
  const SettingsBody({super.key, required this.services});

  final AppServices services;

  @override
  State<SettingsBody> createState() => _SettingsBodyState();
}

class _SettingsBodyState extends State<SettingsBody> {
  String _section = 'summaries';

  void _fromHarness() {
    if (debugSettingsSection.value.isNotEmpty) {
      setState(() => _section = debugSettingsSection.value);
    }
  }

  @override
  void initState() {
    super.initState();
    debugSettingsSection.addListener(_fromHarness);
  }

  @override
  void dispose() {
    debugSettingsSection.removeListener(_fromHarness);
    super.dispose();
  }

  static const _sections = [
    ('summaries', 'Summaries & meetings'),
    ('speech', 'Speech'),
    ('privacy', 'Privacy & data'),
    ('appearance', 'Appearance & advanced'),
  ];

  Widget _heading(String t) => Padding(
    padding: const EdgeInsets.only(bottom: 12),
    child: Text(
      t,
      style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w700),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final s = widget.services;
    return Padding(
      padding: const EdgeInsets.fromLTRB(26, 18, 26, 0),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 210,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Settings',
                  style: TextStyle(fontSize: 22, fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 14),
                for (final (id, label) in _sections)
                  InkWell(
                    borderRadius: BorderRadius.circular(9),
                    onTap: () => setState(() => _section = id),
                    child: Container(
                      width: double.infinity,
                      margin: const EdgeInsets.only(bottom: 2),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 10,
                      ),
                      decoration: BoxDecoration(
                        color: _section == id ? soft : null,
                        borderRadius: BorderRadius.circular(9),
                      ),
                      child: Text(
                        label,
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: _section == id
                              ? FontWeight.w600
                              : FontWeight.w400,
                          color: _section == id ? accent : muted,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(width: 24),
          Expanded(
            child: SingleChildScrollView(
              padding: const EdgeInsets.only(bottom: 24),
              child: switch (_section) {
                'speech' => Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [_heading('Speech'), s.speechSettings(context)],
                ),
                'privacy' => Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [_heading('Privacy & data'), const _Privacy()],
                ),
                'appearance' => _Appearance(services: s),
                _ => Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _heading('Summaries & meetings'),
                    AiSettingsCard(s.settings),
                  ],
                ),
              },
            ),
          ),
        ],
      ),
    );
  }
}

class _Appearance extends StatelessWidget {
  const _Appearance({required this.services});

  final AppServices services;

  Widget _label(String t) => Text(
    t.toUpperCase(),
    style: const TextStyle(
      fontSize: 11,
      letterSpacing: .8,
      color: muted,
      fontWeight: FontWeight.w600,
    ),
  );

  Widget _card(String title, List<Widget> rows) => Container(
    width: double.infinity,
    margin: const EdgeInsets.only(bottom: 16),
    decoration: BoxDecoration(
      color: Colors.white,
      borderRadius: BorderRadius.circular(12),
      border: Border.all(color: line),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 6),
          child: _label(title),
        ),
        ...rows,
      ],
    ),
  );

  Widget _switch(
    String title,
    String? sub,
    bool value,
    ValueChanged<bool> onChanged,
  ) => Container(
    decoration: const BoxDecoration(
      border: Border(top: BorderSide(color: line)),
    ),
    padding: const EdgeInsets.fromLTRB(16, 8, 12, 8),
    child: Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title, style: const TextStyle(fontWeight: FontWeight.w600)),
              if (sub != null)
                Text(sub, style: const TextStyle(fontSize: 12.5, color: muted)),
            ],
          ),
        ),
        Switch(value: value, onChanged: onChanged),
      ],
    ),
  );

  Widget _barChoice(String id, String label, String current) {
    final on = current == id;
    final bar = switch (id) {
      'full' => Row(
        children: [
          const Text('Title', style: TextStyle(fontSize: 9.5, color: muted)),
          const SizedBox(width: 8),
          Expanded(
            child: Container(
              height: 12,
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(5),
                border: Border.all(color: line),
              ),
            ),
          ),
        ],
      ),
      'compact' => const Align(
        alignment: Alignment.centerRight,
        child: Icon(Icons.search, size: 12, color: muted),
      ),
      _ => const SizedBox.shrink(),
    };
    return Expanded(
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: () => services.settings.update(topBar: id),
        child: Container(
          margin: const EdgeInsets.only(right: 12),
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: on ? accent : line,
              width: on ? 1.8 : 1.2,
            ),
          ),
          child: Column(
            children: [
              Container(
                height: id == 'hidden' ? 6 : 24,
                padding: const EdgeInsets.symmetric(horizontal: 8),
                decoration: BoxDecoration(
                  color: const Color(0xFFF1F3F5),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: bar,
              ),
              const SizedBox(height: 6),
              Container(
                height: 40,
                decoration: BoxDecoration(
                  color: const Color(0xFFF1F3F5),
                  borderRadius: BorderRadius.circular(6),
                ),
              ),
              const SizedBox(height: 8),
              Text(
                label,
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: on ? FontWeight.w700 : FontWeight.w500,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final st = services.settings;
    return ListenableBuilder(
      listenable: st,
      builder: (context, _) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Padding(
            padding: EdgeInsets.only(bottom: 12),
            child: Text(
              'Appearance & advanced',
              style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700),
            ),
          ),
          Container(
            width: double.infinity,
            margin: const EdgeInsets.only(bottom: 16),
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: line),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _label('Top bar'),
                const SizedBox(height: 10),
                Row(
                  children: [
                    _barChoice('full', 'Full: title and search', st.topBar),
                    _barChoice('compact', 'Compact: search icon', st.topBar),
                    _barChoice('hidden', 'Hidden: ⌘K only', st.topBar),
                  ],
                ),
                const SizedBox(height: 10),
                const Text(
                  'Shown by default. ⌘K opens search from anywhere, even when '
                  'the bar is hidden.',
                  style: TextStyle(fontSize: 12.5, color: muted),
                ),
              ],
            ),
          ),
          _card('Layout', [
            _switch(
              'Show page names beside the icons',
              'Widens the left rail',
              st.railLabels,
              (v) => st.update(railLabels: v),
            ),
            _switch(
              'Always show Mine and Follow up',
              'The commitments rail beside the inbox and meetings',
              st.commitmentsRail,
              (v) => st.update(commitmentsRail: v),
            ),
          ]),
          _card('Developer', [
            _switch(
              'Developer tools',
              'Off for everyday use. Turns on trace logs and remote test '
                  'commands. Exists only in debug builds.',
              st.developerTools,
              (v) => st.update(developerTools: v),
            ),
            _switch(
              'Show development checks',
              'Hardware and model self-tests',
              st.developmentChecks,
              (v) => st.update(developmentChecks: v),
            ),
          ]),
        ],
      ),
    );
  }
}

class _Privacy extends StatelessWidget {
  const _Privacy();

  Widget _row(String a, String b, String c) => Container(
    decoration: const BoxDecoration(
      border: Border(top: BorderSide(color: line)),
    ),
    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 11),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 190,
          child: Text(a, style: const TextStyle(fontWeight: FontWeight.w600)),
        ),
        Expanded(child: Text(b, style: const TextStyle(height: 1.4))),
        Pill(
          c,
          color: c == 'No' ? green : amber,
          fill: c == 'No' ? const Color(0x1F1B7F3B) : const Color(0x1FB26A00),
        ),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) => Container(
    width: double.infinity,
    decoration: BoxDecoration(
      color: Colors.white,
      borderRadius: BorderRadius.circular(12),
      border: Border.all(color: line),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Padding(
          padding: EdgeInsets.fromLTRB(16, 12, 16, 8),
          child: Text(
            'WHAT LEAVES THIS MAC',
            style: TextStyle(
              fontSize: 11,
              letterSpacing: .8,
              color: muted,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
        _row(
          'Audio',
          'Stored encrypted on this Mac. Speech recognition runs here.',
          'No',
        ),
        _row(
          'Transcripts and notes',
          'Encrypted database; the key is in your Keychain.',
          'No',
        ),
        _row(
          'Summaries',
          'Only the transcript text, and only if you allow Copilot. Otherwise a local model is used.',
          'Text only',
        ),
        const Padding(
          padding: EdgeInsets.all(16),
          child: Text(
            'No analytics, no accounts, no telemetry.',
            style: TextStyle(fontSize: 12.5, color: muted),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          child: OutlinedButton.icon(
            icon: const Icon(Icons.folder_open, size: 16),
            label: const Text('Show data folder'),
            onPressed: () {
              final home = Platform.environment['HOME'];
              if (home != null) {
                Process.run('open', [
                  '$home/Library/Application Support/com.voiceweave.voiceweave',
                ]);
              }
            },
          ),
        ),
      ],
    ),
  );
}
