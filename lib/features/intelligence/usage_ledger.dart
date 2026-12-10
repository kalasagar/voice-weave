import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

/// Counts what has left this Mac, so Settings can show it instead of
/// only claiming it. Only totals are kept, never the text that was sent.
class UsageLedger extends ChangeNotifier {
  UsageLedger._();

  static final instance = UsageLedger._();

  int copilotRequests = 0;
  int copilotChars = 0;
  DateTime? lastCopilotAt;
  File? _file;
  bool _loaded = false;

  Future<void> load() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final dir = await getApplicationSupportDirectory();
      _file = File('${dir.path}/VoiceWeave/usage_ledger.json');
      if (await _file!.exists()) {
        final raw = jsonDecode(await _file!.readAsString());
        if (raw is Map<String, Object?>) {
          copilotRequests = (raw['copilotRequests'] as num?)?.toInt() ?? 0;
          copilotChars = (raw['copilotChars'] as num?)?.toInt() ?? 0;
          final at = raw['lastCopilotAt'];
          if (at is String) lastCopilotAt = DateTime.tryParse(at);
        }
      }
    } catch (_) {
      // A missing or damaged ledger only resets the counters.
    }
    notifyListeners();
  }

  /// Called when prompt text is handed to Copilot.
  Future<void> recordCopilot(int chars) async {
    await load();
    copilotRequests += 1;
    copilotChars += chars;
    lastCopilotAt = DateTime.now();
    notifyListeners();
    try {
      await _file?.parent.create(recursive: true);
      await _file?.writeAsString(
        jsonEncode({
          'copilotRequests': copilotRequests,
          'copilotChars': copilotChars,
          'lastCopilotAt': lastCopilotAt!.toIso8601String(),
        }),
      );
    } catch (_) {
      // The counters stay correct in memory for this run.
    }
  }
}
