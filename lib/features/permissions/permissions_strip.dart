import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../intelligence/ai_settings.dart';

enum PermissionState { granted, missing, unknown }

/// One permission as the Settings page shows it.
class PermissionInfo {
  PermissionInfo(this.label, this.why, this.state, this.grant);

  final String label;
  final String why;
  final PermissionState state;

  /// Asks macOS, or opens the right System Settings pane.
  final Future<void> Function() grant;
}

/// Reads every permission once. Reading never prompts.
Future<List<PermissionInfo>> loadPermissions(AiSettings settings) async {
  const feasibility = MethodChannel('voiceweave/feasibility');
  const calendar = MethodChannel('voiceweave/calendar');
  const detect = MethodChannel('voiceweave/meetingdetect');

  Future<T?> call<T>(MethodChannel c, String m) async {
    for (var i = 0; i < 10; i++) {
      try {
        return await c.invokeMethod<T>(m);
      } on MissingPluginException {
        await Future<void>.delayed(const Duration(milliseconds: 300));
      } on PlatformException {
        return null;
      }
    }
    return null;
  }

  PermissionState from(bool? g) => g == null
      ? PermissionState.unknown
      : (g ? PermissionState.granted : PermissionState.missing);

  Future<void> open(String pane) async {
    final url = pane.startsWith('com.apple')
        ? 'x-apple.systempreferences:$pane'
        : 'x-apple.systempreferences:com.apple.preference.security?$pane';
    await Process.run('open', [url]);
  }

  final mic = await call<Map<Object?, Object?>>(
    feasibility,
    'micPermissionStatus',
  );
  final ax = await call<Map<Object?, Object?>>(
    feasibility,
    'hotkeyPermissionStatus',
  );
  final cal = await call<String>(calendar, 'status');
  final note = await call<String>(detect, 'notificationStatus');
  return [
    PermissionInfo(
      'Microphone',
      'Your voice in dictation and meetings',
      from(mic == null ? null : mic['status'] == 'authorized'),
      () async {
        await call(feasibility, 'requestMicPermission');
        await open('Privacy_Microphone');
      },
    ),
    PermissionInfo(
      'System audio',
      'The other side of calls. macOS shows no status until first use',
      settings.systemAudioVerified
          ? PermissionState.granted
          : PermissionState.unknown,
      () => open('Privacy_AudioCapture'),
    ),
    PermissionInfo(
      'Accessibility',
      'Needed to paste at the cursor and read Fn',
      from(ax == null ? null : ax['trusted'] == true),
      () async {
        await call(feasibility, 'requestAccessibilityPermission');
        await open('Privacy_Accessibility');
      },
    ),
    PermissionInfo(
      'Calendar',
      'Optional. Meeting titles and preparation',
      from(cal == null ? null : cal == 'fullAccess'),
      () async {
        await call(calendar, 'requestAccess');
        await open('Privacy_Calendars');
      },
    ),
    PermissionInfo(
      'Notifications',
      'The "Record this meeting?" prompt',
      from(
        note == null ? null : (note == 'authorized' || note == 'provisional'),
      ),
      () => open('com.apple.Notifications-Settings.extension'),
    ),
  ];
}

class _Row {
  _Row(this.label, this.why, this.state, {this.pane, this.request});

  final String label;
  final String why;
  final PermissionState state;
  final String? pane;

  /// Asks macOS directly when the permission has never been decided.
  final Future<void> Function()? request;
}

/// Always-visible permission status at the top of the window: green when
/// granted, red when missing, grey when macOS gives no way to check until
/// first use. Refreshes whenever the app comes back to the front, so it
/// turns green right after the user grants access in System Settings.
class PermissionsStrip extends StatefulWidget {
  const PermissionsStrip({super.key, required this.settings});

  final AiSettings settings;

  @override
  State<PermissionsStrip> createState() => _PermissionsStripState();
}

class _PermissionsStripState extends State<PermissionsStrip>
    with WidgetsBindingObserver {
  static const _feasibility = MethodChannel('voiceweave/feasibility');
  static const _calendar = MethodChannel('voiceweave/calendar');
  static const _detect = MethodChannel('voiceweave/meetingdetect');

  List<_Row> _rows = const [];
  bool _expanded = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    widget.settings.addListener(_refresh);
    unawaited(_refresh());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    widget.settings.removeListener(_refresh);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) unawaited(_refresh());
  }

  Future<T?> _call<T>(MethodChannel channel, String method) async {
    for (var attempt = 0; attempt < 10; attempt++) {
      try {
        return await channel.invokeMethod<T>(method);
      } on MissingPluginException {
        await Future<void>.delayed(const Duration(milliseconds: 300));
      } on PlatformException {
        return null;
      }
    }
    return null;
  }

  PermissionState _from(bool? granted) => granted == null
      ? PermissionState.unknown
      : (granted ? PermissionState.granted : PermissionState.missing);

  Future<void> _refresh() async {
    final mic = await _call<Map<Object?, Object?>>(
      _feasibility,
      'micPermissionStatus',
    );
    final ax = await _call<Map<Object?, Object?>>(
      _feasibility,
      'hotkeyPermissionStatus',
    );
    final cal = await _call<String>(_calendar, 'status');
    final note = await _call<String>(_detect, 'notificationStatus');
    if (!mounted) return;
    setState(() {
      _rows = [
        _Row(
          'Microphone',
          'your voice in dictation and meetings',
          _from(mic == null ? null : mic['status'] == 'authorized'),
          pane: 'Privacy_Microphone',
          request: () => _call(_feasibility, 'requestMicPermission'),
        ),
        _Row(
          'Accessibility',
          'dictation hotkey and typing into other apps',
          _from(ax == null ? null : ax['trusted'] == true),
          pane: 'Privacy_Accessibility',
          request: () => _call(_feasibility, 'requestAccessibilityPermission'),
        ),
        _Row(
          'System audio',
          'the other side of calls; macOS shows no status until first use',
          widget.settings.systemAudioVerified
              ? PermissionState.granted
              : PermissionState.unknown,
          pane: 'Privacy_AudioCapture',
        ),
        _Row(
          'Calendar',
          'meeting titles and preparation',
          _from(cal == null ? null : cal == 'fullAccess'),
          pane: 'Privacy_Calendars',
          request: () => _call(_calendar, 'requestAccess'),
        ),
        _Row(
          'Notifications',
          '"Record this meeting?" prompts',
          _from(
            note == null
                ? null
                : (note == 'authorized' || note == 'provisional'),
          ),
          pane: 'com.apple.Notifications-Settings.extension',
        ),
      ];
    });
  }

  Future<void> _grant(_Row row) async {
    if (row.request != null) {
      await row.request!();
      await _refresh();
      if (_rows.firstWhere((r) => r.label == row.label).state ==
          PermissionState.granted) {
        return;
      }
    }
    final pane = row.pane;
    if (pane == null) return;
    final url = pane.startsWith('com.apple')
        ? 'x-apple.systempreferences:$pane'
        : 'x-apple.systempreferences:com.apple.preference.security?$pane';
    await Process.run('open', [url]);
  }

  @override
  Widget build(BuildContext context) {
    if (_rows.isEmpty) return const SizedBox.shrink();
    final missing = _rows.where((r) => r.state == PermissionState.missing);
    final allGood = missing.isEmpty;
    return Material(
      color: allGood ? const Color(0xFFEAF5EE) : const Color(0xFFFBEDED),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            InkWell(
              onTap: () => setState(() => _expanded = !_expanded),
              child: Row(
                children: [
                  for (final r in _rows) ...[
                    _dot(r.state),
                    const SizedBox(width: 4),
                    Text(r.label, style: const TextStyle(fontSize: 12)),
                    const SizedBox(width: 12),
                  ],
                  const Spacer(),
                  Icon(
                    _expanded ? Icons.expand_less : Icons.expand_more,
                    size: 18,
                  ),
                ],
              ),
            ),
            if (_expanded || !allGood)
              for (final r in _rows)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Row(
                    children: [
                      _dot(r.state),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          '${r.label}: ${r.why}',
                          style: const TextStyle(fontSize: 12),
                        ),
                      ),
                      if (r.state != PermissionState.granted)
                        TextButton(
                          onPressed: () => _grant(r),
                          child: Text(
                            r.request != null ? 'Grant' : 'Open Settings',
                          ),
                        ),
                    ],
                  ),
                ),
          ],
        ),
      ),
    );
  }

  Widget _dot(PermissionState state) => Icon(
    switch (state) {
      PermissionState.granted => Icons.check_circle,
      PermissionState.missing => Icons.cancel,
      PermissionState.unknown => Icons.help,
    },
    size: 16,
    color: switch (state) {
      PermissionState.granted => const Color(0xFF1B7F3B),
      PermissionState.missing => const Color(0xFFB3261E),
      PermissionState.unknown => const Color(0xFF6B7780),
    },
  );
}
