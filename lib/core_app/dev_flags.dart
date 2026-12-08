import 'package:flutter/foundation.dart';

/// Developer tooling (trace logs in /tmp and the remote test commands) is
/// available only in debug builds and only when the user switches it on in
/// Settings, or a build defines `VW_DEV=true`. A release build never runs it.
class DevFlags {
  DevFlags._();

  static const _build = bool.fromEnvironment('VW_DEV');
  static bool _setting = false;

  static bool get enabled => kDebugMode && (_build || _setting);

  static set setting(bool value) => _setting = value;
}
