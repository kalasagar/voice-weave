import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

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

  final _endRequests = StreamController<int>.broadcast();

  /// Emits the pid of a recorded call whose audio has stopped, so the
  /// recording can end without a click.
  Stream<int> get endRequests => _endRequests.stream;

  bool _disposed = false;
  Timer? _expiry;

  void _expire() {
    _expiry?.cancel();
    if (_pending == null || _disposed) return;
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
    _pending = null;
    notifyListeners();
    _recordRequests.add(meeting);
  }

  /// Dismisses the pending in-app banner; native suppresses that pid until
  /// its audio stops.
  Future<void> dismiss() async {
    final meeting = _pending;
    if (meeting == null) return;
    _pending = null;
    notifyListeners();
    await _invokeRetrying('dismiss', meeting.pid);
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
      case 'meetingEnded':
        final pid = (call.arguments as Map<Object?, Object?>?)?['pid'];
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
    notifyListeners();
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
    _disposed = true;
    super.dispose();
  }
}
