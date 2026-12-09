/// What to do when a call starts in an app: show the prompt, record at once,
/// or stay quiet.
enum CallRule { ask, always, never }

/// A call app Voice Weave can detect. Rules are stored by [id]; native
/// detection reports bundle identifiers, which [forBundle] maps back.
class CallApp {
  const CallApp(this.id, this.name, this.initial, this.bundles, this.note);

  final String id;
  final String name;
  final String initial;
  final List<String> bundles;
  final String note;

  static const all = [
    CallApp('zoom', 'Zoom', 'Z', ['us.zoom.xos'], ''),
    CallApp('teams', 'Microsoft Teams', 'T', [
      'com.microsoft.teams2',
      'com.microsoft.teams',
    ], ''),
    CallApp('slack', 'Slack huddles', 'S', ['com.tinyspeck.slackmacgap'], ''),
    CallApp('meet', 'Google Meet', 'M', [
      'com.google.Chrome',
      'com.apple.Safari',
      'company.thebrowser.Browser',
      'com.microsoft.edgemac',
    ], 'In Chrome, Safari, Arc and Edge'),
    CallApp('facetime', 'FaceTime', 'F', ['com.apple.FaceTime'], ''),
    CallApp('webex', 'Webex', 'W', [
      'Cisco-Systems.Spark',
      'com.webex.meetingmanager',
    ], ''),
    CallApp('discord', 'Discord', 'D', ['com.hnc.Discord'], ''),
  ];

  static CallApp? forBundle(String? bundleId) {
    for (final app in all) {
      if (bundleId != null && app.bundles.contains(bundleId)) return app;
    }
    return null;
  }

  /// Short name for buttons, for example "Teams".
  String get shortName => name.split(' ').last == 'huddles'
      ? 'Slack'
      : name.replaceFirst('Microsoft ', '');
}

CallRule parseCallRule(Object? value) => CallRule.values.firstWhere(
  (r) => r.name == value,
  orElse: () => CallRule.ask,
);
