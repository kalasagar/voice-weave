import 'package:material_ui/material_ui.dart';

import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../core_app/app_services.dart';
import '../core_app/debug_hooks.dart';
import '../core_app/telemetry.dart';
import '../core_app/toaster.dart';
import '../features/intelligence/copilot_model_client.dart';
import '../features/mcp/mcp_host.dart';
import '../features/mcp/mcp_registration.dart';
import '../features/intelligence/ai_settings_card.dart';
import '../features/intelligence/ai_settings.dart';
import '../features/intelligence/usage_ledger.dart';
import '../features/memory/vaani_import_flow.dart';
import '../features/permissions/permissions_strip.dart';
import '../features/meeting_detection/call_apps.dart';
import 'ds.dart';
import 'recording_terms.dart';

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
                  children: [
                    _heading('Privacy & data'),
                    _RecordingTerms(settings: s.settings),
                    const SizedBox(height: 16),
                    const _Privacy(),
                  ],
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
          _card('When a meeting is ready', [
            _switch(
              'Bring Voice Weave to the front',
              'Opens the Inbox as soon as a meeting is processed. If you are '
                  'recording another call, or this is off, you get a '
                  'notification instead.',
              st.focusWhenReady,
              (v) => st.update(focusWhenReady: v),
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

/// The one-time agreement that unlocks recording and dictation. Voice Weave
/// cannot verify consent, so the user takes responsibility for it here.
class _RecordingTerms extends StatelessWidget {
  const _RecordingTerms({required this.settings});

  final AiSettings settings;

  static const _months = [
    'Jan',
    'Feb',
    'Mar',
    'Apr',
    'May',
    'Jun',
    'Jul',
    'Aug',
    'Sep',
    'Oct',
    'Nov',
    'Dec',
  ];

  static String _date(String? iso) {
    final d = DateTime.tryParse(iso ?? '')?.toLocal();
    return d == null ? '' : ' on ${d.day} ${_months[d.month - 1]} ${d.year}';
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: settings,
    builder: (context, _) {
      final agreed = settings.recordingConsent;
      return Container(
        width: double.infinity,
        padding: const EdgeInsets.all(18),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: agreed ? line : amber,
            width: agreed ? 1 : 1.5,
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Expanded(
                  child: Text(
                    'Recording terms',
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
                  ),
                ),
                agreed
                    ? Pill(
                        'Agreed${_date(settings.consentAt)}',
                        color: green,
                        fill: const Color(0x1F1B7F3B),
                      )
                    : const Pill(
                        'Not agreed: recording is off',
                        color: amber,
                        fill: Color(0x1FB26A00),
                      ),
              ],
            ),
            const SizedBox(height: 8),
            const RecordingTermsText(),
            const SizedBox(height: 14),
            Row(
              children: [
                const Expanded(
                  child: Text(
                    'I agree to get consent from everyone I record',
                    style: TextStyle(fontWeight: FontWeight.w600),
                  ),
                ),
                Switch(
                  value: agreed,
                  onChanged: (v) => settings.update(recordingConsent: v),
                ),
              ],
            ),
          ],
        ),
      );
    },
  );
}

/// What has actually left this Mac so far, from the usage ledger.
class _UsageRows extends StatelessWidget {
  const _UsageRows();

  String _size(int chars) => chars < 1000
      ? '$chars characters'
      : chars < 1000000
      ? '${(chars / 1000).toStringAsFixed(1)} thousand characters'
      : '${(chars / 1000000).toStringAsFixed(2)} million characters';

  String _ago(DateTime d) {
    final m = DateTime.now().difference(d).inMinutes;
    if (m < 1) return 'just now';
    if (m < 60) return '$m min ago';
    if (m < 1440) return '${m ~/ 60} h ago';
    return '${m ~/ 1440} d ago';
  }

  @override
  Widget build(BuildContext context) {
    final ledger = UsageLedger.instance..load();
    return ListenableBuilder(
      listenable: ledger,
      builder: (context, _) {
        final none = ledger.copilotRequests == 0;
        return Container(
          decoration: const BoxDecoration(
            border: Border(top: BorderSide(color: line)),
            color: Color(0xFFF6F8F9),
          ),
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const SizedBox(
                width: 190,
                child: Text(
                  'Sent so far',
                  style: TextStyle(fontWeight: FontWeight.w600),
                ),
              ),
              Expanded(
                child: Text(
                  none
                      ? 'Nothing. No text has been sent to Copilot, and no audio ever is.'
                      : '${ledger.copilotRequests} request${ledger.copilotRequests == 1 ? '' : 's'} to Copilot, '
                            '${_size(ledger.copilotChars)} of text'
                            '${ledger.lastCopilotAt == null ? '' : ', last ${_ago(ledger.lastCopilotAt!)}'}. '
                            'Audio sent: none.',
                  style: const TextStyle(height: 1.4),
                ),
              ),
            ],
          ),
        );
      },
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
        const _UsageRows(),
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
          _McpServerRow(st),
          const _McpRegistrationRow(),
          const _ActivityLogRow(),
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
            'Warm up models at start',
            'Loads the speech model (and a local summary model) early so the first dictation is fast',
            _toggle(st.warmUpModels, (v) => st.update(warmUpModels: v)),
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
                ListenableBuilder(
                  listenable: st,
                  builder: (context, _) => _sectionCard('Recording terms', [
                    _row(
                      st.recordingConsent
                          ? 'You agreed to get consent'
                          : 'Recording is off',
                      st.recordingConsent
                          ? 'Everything stays on this Mac'
                          : 'Agree once to use dictation and meeting recording',
                      InkWell(
                        onTap: () => onGo('privacy'),
                        child: Pill(
                          st.recordingConsent ? 'Review' : 'Agree',
                          color: st.recordingConsent ? accent : amber,
                          fill: st.recordingConsent
                              ? soft
                              : const Color(0x1FB26A00),
                        ),
                      ),
                    ),
                  ]),
                ),
                _sectionCard('Meetings', [
                  _row(
                    'Ask when a call starts',
                    'Per-app rules: ask, always record or never',
                    _toggle(
                      st.detectMeetings,
                      (v) => st.update(detectMeetings: v),
                    ),
                  ),
                  _row(
                    'Call apps and login',
                    'Open at login, and a rule for each app',
                    InkWell(
                      onTap: () => onGo('meetings'),
                      child: const Pill('Change'),
                    ),
                  ),
                ]),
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

class _MeetingToggles extends StatefulWidget {
  const _MeetingToggles({required this.services});

  final AppServices services;

  @override
  State<_MeetingToggles> createState() => _MeetingTogglesState();
}

class _MeetingTogglesState extends State<_MeetingToggles> {
  static const _channel = MethodChannel('voiceweave/meetingdetect');

  /// "enabled", "requiresApproval" or "off"; null until macOS answers.
  String? _login;
  String? _loginError;
  String? _importStatus;
  bool _importing = false;

  /// Copies Vaani meetings from a folder the user picks. Running it again
  /// only adds meetings that are not here yet.
  Future<void> _importVaani() async {
    final path = await _channel.invokeMethod<String>(
      'pickFolder',
      'Choose the folder Vaani saves meetings to',
    );
    if (path == null || !mounted) return;
    setState(() {
      _importing = true;
      _importStatus = 'Reading meetings…';
    });
    try {
      final services = widget.services;
      final line = await runVaaniImport(
        store: services.store,
        memory: services.memory,
        board: services.board,
        autopilot: services.autopilot,
        settings: services.settings,
        path: path,
        onStatus: (t) {
          if (mounted) setState(() => _importStatus = t);
        },
      );
      if (mounted) setState(() => _importStatus = line);
    } catch (_) {
      if (mounted)
        setState(() => _importStatus = 'Could not read that folder.');
    } finally {
      if (mounted) setState(() => _importing = false);
    }
  }

  @override
  void initState() {
    super.initState();
    _readLogin();
  }

  Future<void> _readLogin() async {
    try {
      final status = await _channel.invokeMethod<String>('loginItemStatus');
      if (mounted) setState(() => _login = status);
    } on MissingPluginException {
      // Native side not ready; the switch stays off until the next visit.
    }
  }

  Future<void> _setLogin(bool on) async {
    try {
      final status = await _channel.invokeMethod<String>('setLoginItem', on);
      if (mounted) {
        setState(() {
          _login = status;
          _loginError = null;
        });
      }
    } on PlatformException catch (e) {
      if (mounted) setState(() => _loginError = e.message);
    }
  }

  Widget _optionRow(
    String title,
    String sub,
    Widget trailing, {
    bool top = true,
  }) => Container(
    decoration: BoxDecoration(
      border: top ? const Border(top: BorderSide(color: line)) : null,
    ),
    padding: const EdgeInsets.fromLTRB(18, 10, 14, 10),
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
        trailing,
      ],
    ),
  );

  BoxDecoration get _card => BoxDecoration(
    color: Colors.white,
    borderRadius: BorderRadius.circular(12),
    border: Border.all(color: line),
  );

  @override
  Widget build(BuildContext context) {
    final st = widget.services.settings;
    return ListenableBuilder(
      listenable: st,
      builder: (context, _) {
        final loginOn = _login == 'enabled' || _login == 'requiresApproval';
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Decide once per app. Calls then start recording on their own.',
              style: TextStyle(color: muted),
            ),
            const SizedBox(height: 12),
            Container(
              width: double.infinity,
              decoration: _card,
              child: Column(
                children: [
                  _optionRow(
                    'Open Voice Weave at login',
                    _loginError ??
                        (_login == 'requiresApproval'
                            ? 'Allow it in System Settings > General > Login Items'
                            : 'Runs quietly in the menu bar so calls are never missed'),
                    Switch(value: loginOn, onChanged: _setLogin),
                    top: false,
                  ),
                  _optionRow(
                    'Ask me when a call starts',
                    'Apps set to Ask show the prompt. Always and Never skip it',
                    Switch(
                      value: st.detectMeetings,
                      onChanged: (v) => st.update(detectMeetings: v),
                    ),
                  ),
                  _optionRow(
                    'Show the floating bar',
                    'Where the call prompt appears',
                    Switch(
                      value: st.showFloater,
                      onChanged: (v) => st.update(showFloater: v),
                    ),
                  ),
                ],
              ),
            ),
            const Padding(
              padding: EdgeInsets.only(top: 18, bottom: 8),
              child: Text(
                'CALL APPS',
                style: TextStyle(
                  fontSize: 11,
                  letterSpacing: .8,
                  color: muted,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            Container(
              width: double.infinity,
              decoration: _card,
              child: Column(
                children: [
                  for (var i = 0; i < CallApp.all.length; i++)
                    _appRow(st, CallApp.all[i], top: i > 0),
                ],
              ),
            ),
            const Padding(
              padding: EdgeInsets.only(top: 18, bottom: 8),
              child: Text(
                'BRING IN OLDER MEETINGS',
                style: TextStyle(
                  fontSize: 11,
                  letterSpacing: .8,
                  color: muted,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            Container(
              width: double.infinity,
              decoration: _card,
              child: _optionRow(
                'Import from Vaani',
                _importStatus ?? 'Choose the Meetings folder. Everything is copied; the last 7 days also get audio, a new summary and commitments',
                _importing
                    ? const SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : OutlinedButton(
                        onPressed: _importVaani,
                        child: const Text('Choose folder'),
                      ),
                top: false,
              ),
            ),
            const Padding(
              padding: EdgeInsets.only(top: 14, bottom: 24),
              child: Text(
                'Recording always shows the floating bar and the menu-bar icon. '
                'Tell people on the call as your rules require.',
                style: TextStyle(fontSize: 12.5, color: muted),
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _appRow(AiSettings st, CallApp app, {required bool top}) {
    final rule = parseCallRule(st.appRules[app.id]);
    final sub = switch (rule) {
      CallRule.always => 'Starts recording as soon as you join',
      CallRule.never => 'Never records',
      CallRule.ask => app.note.isEmpty ? 'Asks each time' : app.note,
    };
    return Container(
      decoration: BoxDecoration(
        border: top ? const Border(top: BorderSide(color: line)) : null,
      ),
      padding: const EdgeInsets.fromLTRB(18, 10, 14, 10),
      child: Row(
        children: [
          Container(
            width: 36,
            height: 36,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: _appColor(app.id),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Text(
              app.initial,
              style: const TextStyle(
                color: Colors.white,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  app.name,
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
                Text(sub, style: const TextStyle(fontSize: 12.5, color: muted)),
              ],
            ),
          ),
          SegmentedButton<CallRule>(
            showSelectedIcon: false,
            segments: const [
              ButtonSegment(value: CallRule.ask, label: Text('Ask')),
              ButtonSegment(
                value: CallRule.always,
                label: Text('Always record'),
              ),
              ButtonSegment(value: CallRule.never, label: Text('Never')),
            ],
            selected: {rule},
            onSelectionChanged: (v) =>
                st.update(appRules: {...st.appRules, app.id: v.first.name}),
          ),
        ],
      ),
    );
  }

  static Color _appColor(String id) => switch (id) {
    'zoom' => const Color(0xFF2D8CFF),
    'teams' => const Color(0xFF5B5FC7),
    'slack' => const Color(0xFF611F69),
    'meet' => const Color(0xFF34A853),
    'facetime' => const Color(0xFF1C1C1E),
    'webex' => const Color(0xFF00BCF2),
    _ => const Color(0xFF5865F2),
  };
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

/// The master switch for the app-wide MCP server (default on).
class _McpServerRow extends StatelessWidget {
  const _McpServerRow(this.settings);

  final AiSettings settings;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<McpServerState>(
    valueListenable: McpHost.instance.state,
    builder: (context, server, _) => _row(
      'Local MCP server',
      !settings.mcpEnabled
          ? 'Off. Copilot tool calls are refused until you turn it on.'
          : server.listening
          ? 'On. Any Copilot session on this Mac can read your meetings, '
                'transcripts, commitments and dictations through it, and '
                'propose or change commitments. Never audio, deletion or '
                'sending.'
          : server.problem ?? 'On, starting.',
      _toggle(settings.mcpEnabled, (v) => settings.update(mcpEnabled: v)),
    ),
  );
}

/// What Copilot's config says about the `VoiceWeave` server, and buttons to
/// add or remove it with the Copilot CLI.
class _McpRegistrationRow extends StatefulWidget {
  const _McpRegistrationRow();

  @override
  State<_McpRegistrationRow> createState() => _McpRegistrationRowState();
}

class _McpRegistrationRowState extends State<_McpRegistrationRow> {
  McpRegistration? _registered;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  Future<void> _refresh() async {
    final value = await readMcpRegistration();
    if (mounted) setState(() => _registered = value);
  }

  Future<void> _run(bool add) async {
    final copilot = CopilotModelClient.findExecutable();
    final action = add ? 'add' : 'remove';
    if (copilot == null) {
      Toaster.instance.show('The Copilot CLI is not installed.');
      Telemetry.instance.event(
        'copilot.mcp_register',
        outcome: Telemetry.outcomeFailed,
        labels: {'action': action},
        errorCode: 'copilot_cli_missing',
      );
      return;
    }
    setState(() => _busy = true);
    try {
      final reg = await McpHost.instance.registration();
      // An older or different entry has to go first; adding over it fails.
      if (add && _registered != McpRegistration.none) {
        final stale = _registered == McpRegistration.legacyName
            ? 'voiceweave'
            : reg.name;
        await Process.run(copilot, ['mcp', 'remove', stale]);
      }
      final result = await Process.run(copilot, [
        'mcp',
        if (add) ...[
          'add',
          reg.name,
          '--',
          reg.command,
          ...reg.args,
        ] else ...[
          'remove',
          reg.name,
        ],
      ]);
      final out = '${result.stderr}${result.stdout}'.trim();
      Telemetry.instance.event(
        'copilot.mcp_register',
        outcome: result.exitCode == 0
            ? Telemetry.outcomeOk
            : Telemetry.outcomeFailed,
        labels: {'action': action, 'was': _registered?.name},
        error: result.exitCode == 0 ? null : out,
        errorCode: result.exitCode == 0 ? null : 'exit_${result.exitCode}',
      );
      if (result.exitCode != 0) {
        Toaster.instance.show(
          out.isEmpty ? 'copilot mcp exited with ${result.exitCode}.' : out,
        );
      }
    } catch (e) {
      Telemetry.instance.event(
        'copilot.mcp_register',
        outcome: Telemetry.outcomeFailed,
        labels: {'action': action},
        error: e,
      );
      Toaster.instance.show('$e');
    } finally {
      if (mounted) setState(() => _busy = false);
      await _refresh();
    }
  }

  @override
  Widget build(BuildContext context) {
    final r = _registered;
    final (text, label, add) = switch (r) {
      null => ('Checking', null, true),
      McpRegistration.current => (
        'Added. New Copilot sessions can use Voice Weave anywhere, whether or '
            'not you start them from Focus.',
        'Remove',
        false,
      ),
      McpRegistration.legacySocket => (
        'Added under an older socket name. It still works; update to move to '
            'the current one.',
        'Update',
        true,
      ),
      McpRegistration.legacyName => (
        'Added under the old name "voiceweave", so its tools are out of date. '
            'Add it again to switch to "VoiceWeave".',
        'Add to Copilot',
        true,
      ),
      McpRegistration.outdated => (
        'Added, but it points at a different Voice Weave command or socket '
            'and will not connect. Update to fix it.',
        'Update',
        true,
      ),
      McpRegistration.unreadable => (
        'Copilot\'s MCP config could not be read, so the state is unknown. '
            'Adding rewrites the "VoiceWeave" entry.',
        'Add to Copilot',
        true,
      ),
      McpRegistration.none => (
        'Not added. Sessions started from Focus still get it automatically; '
            'add it to use Voice Weave in any Copilot session.',
        'Add to Copilot',
        true,
      ),
    };
    return _row(
      'Voice Weave in Copilot',
      text,
      InkWell(
        onTap: _busy || label == null ? null : () => _run(add),
        child: Pill(label ?? '…'),
      ),
    );
  }
}

/// Where the content-free activity log lives. No switch: it is local and
/// holds no meeting content (docs/adr/003-local-telemetry.md).
class _ActivityLogRow extends StatelessWidget {
  const _ActivityLogRow();

  @override
  Widget build(BuildContext context) {
    final folder = Telemetry.dir.path.replaceFirst(
      Platform.environment['HOME'] ?? '\u0000',
      '~',
    );
    return _row(
      'Activity log',
      '$folder. Stays on this Mac. No meeting content.',
      InkWell(
        onTap: () async {
          try {
            await Telemetry.dir.create(recursive: true);
            await Process.run('open', [Telemetry.dir.path]);
          } catch (_) {
            Toaster.instance.show('Could not open the folder.');
          }
        },
        child: const Pill('Show in Finder'),
      ),
    );
  }
}
