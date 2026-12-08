import 'dart:async';

import 'package:flutter/services.dart';

/// Bridges `voiceweave/menubar`: tells the native menu-bar item and floating
/// pill what to show, and reports clicks on them as [actions].
class MenuBarController {
  MenuBarController() {
    _channel.setMethodCallHandler(_onCall);
  }

  static const _channel = MethodChannel('voiceweave/menubar');

  final _actions = StreamController<String>.broadcast();
  final _fn = StreamController<String>.broadcast();

  /// "down" or "up" for the Fn (Globe) key.
  Stream<String> get fnEvents => _fn.stream;

  /// "start" or "stop".
  Stream<String> get actions => _actions.stream;

  /// [floater] is "idle", "ready" (a call was detected), "recording",
  /// "dictating" or "working" (with [label] saying what).
  Future<void> setState({
    required bool recording,
    required String floater,
    String label = '',
  }) async {
    for (var attempt = 0; attempt < 10; attempt++) {
      try {
        await _channel.invokeMethod<void>('setState', {
          'recording': recording,
          'floater': floater,
          'label': label,
        });
        return;
      } on MissingPluginException {
        await Future<void>.delayed(const Duration(milliseconds: 300));
      }
    }
  }

  /// Copies [text] and presses Command-V in the app that has focus. Returns
  /// false if macOS Accessibility is missing; the text is on the clipboard
  /// either way.
  Future<bool> pasteText(String text) async {
    try {
      return await _channel.invokeMethod<bool>('pasteText', text) ?? false;
    } catch (_) {
      return false;
    }
  }

  /// Shows or hides the floating pill.
  void setVisible(bool visible) {
    _channel.invokeMethod<void>('setVisible', visible).catchError((_) {});
  }

  /// A short message above the floating pill; it fades after a few seconds.
  void toast(String text) {
    _channel.invokeMethod<void>('toast', text).catchError((_) {});
  }

  /// Peak levels (0 to 1) of the call audio and the microphone for the mixer.
  void setLevels(double source, double mic) {
    _channel.invokeMethod<void>('setLevels', [source, mic]).catchError((_) {});
  }

  Future<Object?> _onCall(MethodCall call) async {
    if (call.method == 'fnKey' && call.arguments is String) {
      _fn.add(call.arguments as String);
      return null;
    }
    if (call.method == 'menuAction' && call.arguments is String) {
      _actions.add(call.arguments as String);
      return null;
    }
    throw MissingPluginException();
  }

  void dispose() {
    _channel.setMethodCallHandler(null);
    unawaited(_actions.close());
    unawaited(_fn.close());
  }
}
