import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

/// The commitments the user chose to do today. There are no due dates, so
/// priority is the user's own pick; the rest are ordered by how long ago
/// they were promised. Stored as a small local file of item ids.
class FocusPins extends ChangeNotifier {
  FocusPins._();

  static final instance = FocusPins._();
  static const maxPinned = 3;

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

  /// Pins or unpins; returns false when the day is already full.
  bool toggle(String id) {
    if (!ids.remove(id)) {
      if (ids.length >= maxPinned) return false;
      ids.add(id);
    }
    notifyListeners();
    _save();
    return true;
  }

  void drop(String id) {
    if (ids.remove(id)) {
      notifyListeners();
      _save();
    }
  }

  Future<void> _save() async {
    try {
      await _file?.parent.create(recursive: true);
      await _file?.writeAsString(jsonEncode(ids.toList()));
    } catch (_) {
      // The picks stay correct in memory for this run.
    }
  }
}
