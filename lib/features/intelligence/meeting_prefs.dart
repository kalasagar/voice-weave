import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

/// Per-meeting choices that survive restarts: which summary template the
/// meeting uses, and the instructions the user has given to refine its
/// summary. The instruction list is the meeting's "session": every redo
/// replays it, so a later refinement builds on the earlier ones.
class MeetingPrefs {
  const MeetingPrefs._();

  static Future<File> _file() async {
    final dir = await getApplicationSupportDirectory();
    final folder = Directory('${dir.path}/VoiceWeave');
    await folder.create(recursive: true);
    return File('${folder.path}/meeting_prefs.json');
  }

  static Future<Map<String, Object?>> _read() async {
    try {
      final file = await _file();
      if (!await file.exists()) return {};
      final raw = jsonDecode(await file.readAsString());
      return raw is Map<String, Object?> ? raw : {};
    } catch (_) {
      return {};
    }
  }

  static Future<void> _write(Map<String, Object?> data) async {
    try {
      await (await _file()).writeAsString(jsonEncode(data));
    } catch (_) {
      // Preferences are a convenience; losing a write is not worth failing for.
    }
  }

  static Future<String?> templateFor(String meetingId) async {
    final data = await _read();
    final entry = data[meetingId];
    return entry is Map ? entry['template'] as String? : null;
  }

  static Future<List<String>> instructionsFor(String meetingId) async {
    final data = await _read();
    final entry = data[meetingId];
    final list = entry is Map ? entry['instructions'] : null;
    return list is List ? [for (final i in list) i.toString()] : const [];
  }

  static Future<void> setTemplate(String meetingId, String templateId) async {
    final data = await _read();
    final entry = Map<String, Object?>.from(
      data[meetingId] is Map ? data[meetingId] as Map : {},
    );
    entry['template'] = templateId;
    data[meetingId] = entry;
    await _write(data);
  }

  static Future<void> addInstruction(String meetingId, String text) async {
    final data = await _read();
    final entry = Map<String, Object?>.from(
      data[meetingId] is Map ? data[meetingId] as Map : {},
    );
    final list = [...await instructionsFor(meetingId), text];
    entry['instructions'] = list;
    data[meetingId] = entry;
    await _write(data);
  }
}
