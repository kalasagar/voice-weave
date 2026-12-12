import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../../core_app/telemetry.dart';
import 'call_apps.dart';

/// One running app native observed with meeting-shaped audio (CoreAudio
/// input or output running on a known meeting app or a browser's input).
@immutable
class DetectedMeeting {
  const DetectedMeeting({required this.pid, required this.name, this.bundleId});

  final int pid;
  final String name;
  final String? bundleId;
}

/// Bridges `voiceweave/meetingdetect`: native polls for meeting-shaped audio
/// and offers to record, both in-app (`pending`) and via a system
/// notification; either path reaches [recordRequests]. Detection is off by
/// default until [enable] is called, and [setCaptureActive] mutes it while a
/// capture is already in progress so it never fires mid-recording.
class MeetingDetectionController extends ChangeNotifier {
  MeetingDetectionController() {
    _channel.setMethodCallHandler(_onNativeCall);
  }

  static const _channel = MethodChannel('voiceweave/meetingdetect');
  static const _retryDelay = Duration(milliseconds: 300);
  static const _maxRetries = 10;

  bool _enabled = false;
  bool get enabled => _enabled;

  DetectedMeeting? _pending;
  DetectedMeeting? get pending => _pending;

  final _recordRequests = StreamController<DetectedMeeting>.broadcast();
  Stream<DetectedMeeting> get recordRequests => _recordRequests.stream;

  final _autoRequests = StreamController<DetectedMeeting>.broadcast();

  /// Recordings started by an Always rule, so the UI can say so.
  Stream<DetectedMeeting> get autoStarted => _autoRequests.stream;

  final _alwaysRequests = StreamController<DetectedMeeting>.broadcast();

  /// The user chose "Always" on the notification.
  Stream<DetectedMeeting> get alwaysChosen => _alwaysRequests.stream;

  final _endRequests = StreamController<int>.broadcast();

  final _reviewRequests = StreamController<void>.broadcast();

  /// Emits when the user taps Review on a "Summary ready" notification.
  Stream<void> get reviewRequests => _reviewRequests.stream;

  /// Brings the app window to the front. Best effort.
  Future<bool> bringToFront() async {
    try {
      await _channel.invokeMethod<void>('bringToFront');
      return true;
    } on PlatformException {
      return false;
    }
  }

  /// Shows a macOS notification with a Review button. Best effort: when
  /// notifications are off nothing is shown.
  Future<void> postSummaryNotification(
    String title,
    String body, {
    String? meetingId,
  }) async {
    try {
      await _channel.invokeMethod<void>('postSummaryNotification', {
        'title': title,
        'body': body,
        'meetingId': ?meetingId,
      });
    } on PlatformException catch (e) {
      // The in-app message still shows. Native records what it can; this
      // covers the call itself failing.
      Telemetry.instance.event(
        'notification.request',
        outcome: Telemetry.outcomeFailed,
        meetingId: meetingId,
        labels: {'category': 'summaryReady'},
        error: e,
        errorCode: 'channel_error',
      );
    } on MissingPluginException {
      // Native side not ready.
      Telemetry.instance.event(
        'notification.request',
        outcome: Telemetry.outcomeFailed,
        meetingId: meetingId,
        labels: {'category': 'summaryReady'},
        errorCode: 'native_not_ready',
      );
    }
  }

  /// Records the notification permission and display settings (no content),
  /// for the activity log. Call at app start.
  Future<void> recordNotificationAuthorization() async {
    try {
      final raw = await _channel.invokeMapMethod<String, String>(
        'notificationSettings',
      );
      Telemetry.instance.event(
        'notification.authorization',
        labels: {...?raw, 'context': 'app_start'},
      );
    } catch (e) {
      Telemetry.instance.event(
        'notification.authorization',
        outcome: Telemetry.outcomeFailed,
        labels: {'context': 'app_start'},
        error: e,
      );
    }
  }

  /// Writes one event native sent about a notification. Native never sends
  /// the title or body.
  void _recordNativeNotification(Map<Object?, Object?>? m) {
    if (m == null) return;
    final labels = <String, Object?>{
      for (final e in ((m['labels'] as Map?) ?? const {}).entries)
        '${e.key}': e.value,
    };
    final seconds = m['seconds'];
    final message = m['errorMessage'];
    Telemetry.instance.event(
      'notification.${m['event']}',
      outcome: '${m['outcome'] ?? Telemetry.outcomeOk}',
      meetingId: m['meetingId'] as String?,
      labels: labels,
      counts: seconds is int ? {'seconds_since_post': seconds} : null,
      error: message is String ? message : null,
      errorCode: m['errorCode'] as String?,
    );
  }

  /// Emits the pid of a recorded call whose audio has stopped, so the
  /// recording can end without a click.
  Stream<int> get endRequests => _endRequests.stream;

  bool _disposed = false;
  Timer? _expiry;

  void _expire() {
    _expiry?.cancel();
    if (_pending == null || _disposed) return;
    Telemetry.instance.event(
      'detect.expired',
      outcome: Telemetry.outcomeSkipped,
      labels: {'source_app': _pending!.name},
    );
    _pending = null;
    notifyListeners();
  }

  Future<void> enable() async {
    if (_enabled) return;
    _enabled = true;
    notifyListeners();
    await _invokeRetrying('setEnabled', true);
  }

  Future<void> disable() async {
    if (!_enabled) return;
    _enabled = false;
    _pending = null;
    notifyListeners();
    await _invokeRetrying('setEnabled', false);
  }

  /// Accepts the pending in-app banner, moving it onto [recordRequests].
  void accept() {
    final meeting = _pending;
    if (meeting == null) return;
    Telemetry.instance.event(
      'detect.accepted',
      labels: {'source_app': meeting.name, 'via': 'banner'},
    );
    _pending = null;
    notifyListeners();
    _recordRequests.add(meeting);
  }

  /// Dismisses the pending in-app banner; native suppresses that pid until
  /// its audio stops.
  Future<void> dismiss() async {
    final meeting = _pending;
    if (meeting == null) return;
    Telemetry.instance.event(
      'detect.dismissed',
      outcome: Telemetry.outcomeSkipped,
      labels: {'source_app': meeting.name},
    );
    _pending = null;
    notifyListeners();
    await _invokeRetrying('dismiss', meeting.pid);
  }

  /// Tells native which apps are set to Always or Never, by bundle id, so it
  /// can skip the prompt and the notification for them.
  Future<void> setRules(Map<String, String> byApp) {
    final byBundle = <String, String>{};
    for (final app in CallApp.all) {
      final rule = byApp[app.id];
      if (rule == null || rule == 'ask') continue;
      for (final b in app.bundles) {
        byBundle[b] = rule;
      }
    }
    return _invokeRetrying('setRules', byBundle);
  }

  /// Mutes detection entirely while a capture is active, so nothing fires
  /// mid-recording.
  Future<void> setCaptureActive(bool active) =>
      _invokeRetrying('suppressWhile', active);

  /// Starts (or, with null, stops) watching [meeting]'s audio for the end of
  /// the call.
  Future<void> watch(DetectedMeeting? meeting) => _invokeRetrying(
    'watch',
    meeting == null ? null : {'pid': meeting.pid, 'bundleId': meeting.bundleId},
  );

  Future<void> _invokeRetrying(String method, Object? arguments) async {
    for (var attempt = 0; ; attempt++) {
      try {
        await _channel.invokeMethod<void>(method, arguments);
        return;
      } on MissingPluginException {
        if (attempt >= _maxRetries) return;
        await Future<void>.delayed(_retryDelay);
      }
    }
  }

  Future<Object?> _onNativeCall(MethodCall call) async {
    switch (call.method) {
      case 'meetingDetected':
        _handleDetected(call.arguments as Map<Object?, Object?>?);
        return null;
      case 'meetingRecordRequested':
        _handleRecordRequested(call.arguments as Map<Object?, Object?>?);
        return null;
      case 'meetingDetectionCleared':
        final cleared = (call.arguments as Map<Object?, Object?>?)?['pid'];
        if (cleared is int && _pending?.pid == cleared) _expire();
        return null;
      case 'notificationEvent':
        _recordNativeNotification(call.arguments as Map<Object?, Object?>?);
        return null;
      case 'reviewRequested':
        if (!_disposed) _reviewRequests.add(null);
        return null;
      case 'meetingEnded':
        final args = call.arguments as Map<Object?, Object?>?;
        final pid = args?['pid'];
        final silence = args?['silenceSeconds'];
        Telemetry.instance.event(
          'detect.end_of_call',
          labels: {'trigger': args?['reason']},
          counts: {if (silence is int) 'silence_s': silence},
        );
        if (pid is int && !_disposed) _endRequests.add(pid);
        return null;
      default:
        throw MissingPluginException();
    }
  }

  /// Debug harness only: shows the "Record this meeting?" prompt as if a call
  /// in [name] had been detected.
  void debugSimulateDetected(String name) =>
      _handleDetected({'pid': 1, 'name': name, 'bundleId': 'debug'});

  void _handleDetected(Map<Object?, Object?>? arguments) {
    final meeting = _parse(arguments);
    if (meeting == null || _disposed) return;
    Telemetry.instance.event(
      'detect.found',
      labels: {
        'source_app': meeting.name,
        'mode': arguments?['auto'] == true ? 'auto' : 'ask',
      },
    );
    if (arguments?['auto'] == true) {
      // The app is set to Always: record without asking.
      _autoRequests.add(meeting);
      _recordRequests.add(meeting);
      return;
    }
    _pending = meeting;
    // A prompt nobody answered should not outlive the moment it was about.
    _expiry?.cancel();
    _expiry = Timer(const Duration(seconds: 90), _expire);
    notifyListeners();
  }

  void _handleRecordRequested(Map<Object?, Object?>? arguments) {
    final meeting = _parse(arguments);
    if (meeting == null || _disposed) return;
    if (_pending?.pid == meeting.pid) _pending = null;
    Telemetry.instance.event(
      'detect.accepted',
      labels: {
        'source_app': meeting.name,
        'via': 'notification',
        'always': arguments?['always'] == true,
      },
    );
    notifyListeners();
    if (arguments?['always'] == true) _alwaysRequests.add(meeting);
    _recordRequests.add(meeting);
  }

  DetectedMeeting? _parse(Map<Object?, Object?>? arguments) {
    final pid = arguments?['pid'];
    final name = arguments?['name'];
    if (pid is! int || name is! String) return null;
    return DetectedMeeting(
      pid: pid,
      name: name,
      bundleId: arguments?['bundleId'] as String?,
    );
  }

  @override
  void dispose() {
    _channel.setMethodCallHandler(null);
    unawaited(_recordRequests.close());
    unawaited(_endRequests.close());
    unawaited(_reviewRequests.close());
    unawaited(_autoRequests.close());
    unawaited(_alwaysRequests.close());
    _disposed = true;
    super.dispose();
  }
}
