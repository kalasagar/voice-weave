import 'package:material_ui/material_ui.dart';

import 'dart:io';

import 'package:flutter/foundation.dart';

import '../core_app/app_services.dart';
import '../core_app/debug_hooks.dart';
import '../features/intelligence/ai_settings_card.dart';
import '../features/intelligence/ai_settings.dart';
import '../features/permissions/permissions_strip.dart';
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
  String _section = 'general';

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
    ('general', 'General'),
    ('summaries', 'Summaries'),
    ('speech', 'Speech'),
    ('meetings', 'Meetings'),
    ('permissions', 'Permissions'),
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
                'general' => _General(
                  services: s,
                  onGo: (id) => setState(() => _section = id),
                ),
                'meetings' => Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _heading('Meetings'),
                    _MeetingToggles(services: s),
                  ],
                ),
                'permissions' => Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _heading('Permissions'),
                    _Permissions(settings: s.settings),
                  ],
                ),
                'privacy' => Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [_heading('Privacy & data'), const _Privacy()],
                ),
                'appearance' => _Appearance(services: s),
                _ => Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [_heading('Summaries'), AiSettingsCard(s.settings)],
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

Widget _sectionCard(String title, List<Widget> rows) => Container(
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
        child: Text(
          title.toUpperCase(),
          style: const TextStyle(
            fontSize: 11,
            letterSpacing: .8,
            color: muted,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
      ...rows,
    ],
  ),
);

Widget _row(String title, String? sub, Widget trailing) => Container(
  decoration: const BoxDecoration(
    border: Border(top: BorderSide(color: line)),
  ),
  padding: const EdgeInsets.fromLTRB(16, 9, 12, 9),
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
      trailing,
    ],
  ),
);

Widget _toggle(bool v, ValueChanged<bool> on) =>
    Switch(value: v, onChanged: on);

/// Settings home: the few choices that matter, as cards.
class _General extends StatelessWidget {
  const _General({required this.services, required this.onGo});

  final AppServices services;
  final void Function(String section) onGo;

  @override
  Widget build(BuildContext context) {
    final st = services.settings;
    return ListenableBuilder(
      listenable: st,
      builder: (context, _) {
        final summaries = _sectionCard('Summaries', [
          _row(
            'Provider',
            'Text only, after a one-time confirmation',
            InkWell(
              onTap: () => st.update(
                provider: st.provider == AiProvider.copilot
                    ? AiProvider.local
                    : AiProvider.copilot,
              ),
              child: Pill(
                st.provider == AiProvider.copilot
                    ? 'GitHub Copilot'
                    : 'Local model',
              ),
            ),
          ),
          _row(
            'Template',
            null,
            InkWell(
              onTap: () => onGo('summaries'),
              child: Pill(st.template.name),
            ),
          ),
          _row(
            'Summarize automatically after a call',
            null,
            _toggle(
              st.autoProcessMeetings,
              (v) => st.update(autoProcessMeetings: v),
            ),
          ),
        ]);
        final speech = _sectionCard('Speech', [
          _row(
            'Model',
            'Runs on this Mac',
            InkWell(onTap: () => onGo('speech'), child: const Pill('Change')),
          ),
          _row(
            'Tell speakers apart',
            'Slower on long calls',
            _toggle(
              st.tellSpeakersApart,
              (v) => st.update(tellSpeakersApart: v),
            ),
          ),
        ]);
        return LayoutBuilder(
          builder: (context, c) {
            final left = Column(children: [summaries, speech]);
            final right = Column(
              children: [
                _MeetingToggles(services: services),
                _Permissions(settings: st, compact: true),
              ],
            );
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Padding(
                  padding: EdgeInsets.only(bottom: 12),
                  child: Text(
                    'General',
                    style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700),
                  ),
                ),
                c.maxWidth > 820
                    ? Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(child: left),
                          const SizedBox(width: 18),
                          Expanded(child: right),
                        ],
                      )
                    : Column(children: [left, right]),
              ],
            );
          },
        );
      },
    );
  }
}

class _MeetingToggles extends StatelessWidget {
  const _MeetingToggles({required this.services});

  final AppServices services;

  @override
  Widget build(BuildContext context) {
    final st = services.settings;
    return ListenableBuilder(
      listenable: st,
      builder: (context, _) => _sectionCard('Meetings', [
        _row(
          'Ask when a call starts',
          'Shows "Record this meeting?" when a meeting app is in a call',
          _toggle(st.detectMeetings, (v) => st.update(detectMeetings: v)),
        ),
        _row(
          'Show the floating bar',
          'Small control at the bottom of the screen',
          _toggle(st.showFloater, (v) => st.update(showFloater: v)),
        ),
      ]),
    );
  }
}

class _Permissions extends StatefulWidget {
  const _Permissions({required this.settings, this.compact = false});

  final AiSettings settings;
  final bool compact;

  @override
  State<_Permissions> createState() => _PermissionsState();
}

class _PermissionsState extends State<_Permissions>
    with WidgetsBindingObserver {
  List<PermissionInfo> _rows = const [];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _load();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _load();
  }

  Future<void> _load() async {
    final rows = await loadPermissions(widget.settings);
    if (mounted) setState(() => _rows = rows);
  }

  @override
  Widget build(BuildContext context) {
    final need = _rows.where((r) => r.state != PermissionState.granted).length;
    final icons = {
      'Microphone': Icons.mic_none,
      'Accessibility': Icons.keyboard_outlined,
      'System audio': Icons.graphic_eq,
      'Calendar': Icons.calendar_today_outlined,
      'Notifications': Icons.notifications_none,
    };
    Widget action(PermissionInfo r) => r.state == PermissionState.granted
        ? const Pill('Allowed', color: green, fill: Color(0x1F1B7F3B))
        : FilledButton(
            onPressed: () async {
              await r.grant();
              await _load();
            },
            child: Text(
              r.state == PermissionState.missing ? 'Grant access' : 'Check',
            ),
          );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (_rows.isEmpty)
          const Padding(
            padding: EdgeInsets.all(16),
            child: Text('Checking…', style: TextStyle(color: muted)),
          )
        else
          Container(
            width: double.infinity,
            margin: const EdgeInsets.only(bottom: 14),
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
            decoration: BoxDecoration(
              color: (need == 0 ? green : amber).withValues(alpha: .09),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: (need == 0 ? green : amber).withValues(alpha: .3),
              ),
            ),
            child: Text(
              need == 0
                  ? 'Everything is ready.'
                  : '$need need${need == 1 ? 's' : ''} attention. '
                        'Everything else is ready.',
              style: TextStyle(
                fontWeight: FontWeight.w700,
                color: need == 0 ? green : amber,
              ),
            ),
          ),
        Container(
          width: double.infinity,
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: line),
          ),
          child: Column(
            children: [
              for (var i = 0; i < _rows.length; i++)
                Container(
                  decoration: BoxDecoration(
                    border: i == 0
                        ? null
                        : const Border(top: BorderSide(color: line)),
                  ),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 18,
                    vertical: 14,
                  ),
                  child: Row(
                    children: [
                      Container(
                        width: 38,
                        height: 38,
                        decoration: BoxDecoration(
                          color: _rows[i].state == PermissionState.granted
                              ? soft
                              : red.withValues(alpha: .1),
                          borderRadius: BorderRadius.circular(11),
                        ),
                        child: Icon(
                          icons[_rows[i].label] ?? Icons.lock_outline,
                          size: 20,
                          color: _rows[i].state == PermissionState.granted
                              ? accent
                              : red,
                        ),
                      ),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              _rows[i].label,
                              style: const TextStyle(
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            if (!widget.compact)
                              Text(
                                _rows[i].why,
                                style: const TextStyle(
                                  fontSize: 12.5,
                                  color: muted,
                                ),
                              ),
                          ],
                        ),
                      ),
                      action(_rows[i]),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }
}
