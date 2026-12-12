import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import '../../core_app/telemetry.dart';

/// The commitments the user chose to do today. There are no due dates, so
/// priority is the user's own pick; the rest are ordered by how long ago
/// they were promised. Stored as a small local file of item ids.
class FocusPins extends ChangeNotifier {
  FocusPins._();

  static final instance = FocusPins._();

  final Set<String> ids = {};
  File? _file;
  bool _loaded = false;

  Future<void> load() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final dir = await getApplicationSupportDirectory();
      _file = File('${dir.path}/VoiceWeave/focus_pins.json');
      if (await _file!.exists()) {
        final raw = jsonDecode(await _file!.readAsString());
        if (raw is List) ids.addAll(raw.whereType<String>());
      }
    } catch (_) {
      // A damaged file only clears today's picks.
    }
    notifyListeners();
  }

  bool isPinned(String id) => ids.contains(id);

  /// Plans a commitment for today, or takes it off. There is no limit.
  void toggle(String id) {
    final pinned = !ids.remove(id);
    if (pinned) ids.add(id);
    Telemetry.instance.event(
      'focus.pin',
      labels: {'action': pinned ? 'pin' : 'unpin', 'source': 'ui'},
      counts: {'pinned_total': ids.length},
    );
    notifyListeners();
    _save();
  }

  void drop(String id) {
    if (ids.remove(id)) {
      Telemetry.instance.event(
        'focus.pin',
        labels: {'action': 'drop', 'source': 'ui'},
        counts: {'pinned_total': ids.length},
      );
      notifyListeners();
      _save();
    }
  }

  Future<void> _save() async {
    try {
      await _file?.parent.create(recursive: true);
      await _file?.writeAsString(jsonEncode(ids.toList()));
    } catch (e) {
      // The picks stay correct in memory for this run.
      Telemetry.instance.event(
        'focus.pin',
        outcome: Telemetry.outcomeFailed,
        labels: {'action': 'save'},
        error: e,
      );
    }
  }
}
