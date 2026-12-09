import 'dart:async';

import 'package:flutter/foundation.dart';

/// One short message with an optional action (usually Undo).
class ToastMessage {
  ToastMessage(
    this.text, {
    this.actionLabel,
    this.onAction,
    required this.duration,
  });

  final String text;
  final String? actionLabel;
  final VoidCallback? onAction;
  final Duration duration;
}

/// App-wide toast, so any screen can confirm something or offer Undo without
/// a dialog. Only the newest message shows.
class Toaster extends ChangeNotifier {
  Toaster._();

  static final instance = Toaster._();

  ToastMessage? current;
  Timer? _timer;

  void show(
    String text, {
    String? actionLabel,
    VoidCallback? onAction,
    Duration duration = const Duration(seconds: 8),
  }) {
    _timer?.cancel();
    current = ToastMessage(
      text,
      actionLabel: actionLabel,
      onAction: onAction,
      duration: duration,
    );
    _timer = Timer(duration, dismiss);
    notifyListeners();
  }

  void dismiss() {
    _timer?.cancel();
    if (current == null) return;
    current = null;
    notifyListeners();
  }

  /// Runs the toast's action once, then hides it.
  void act() {
    final action = current?.onAction;
    dismiss();
    action?.call();
  }
}
