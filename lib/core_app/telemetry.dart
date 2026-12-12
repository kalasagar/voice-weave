import 'dart:convert';
import 'dart:io';

/// Local, content-free activity log: one JSON line per action the app took
/// and whether it worked. It exists so an agent (through the MCP GetActivity
/// and GetHealth tools) can tell what happened without reading meetings.
/// See docs/adr/003-local-telemetry.md.
///
/// Never recorded: meeting, transcript, commitment, note or dictation text,
/// quotes, names of people, audio. Only ids, counts, choice labels (template
/// id, provider, model id, source app) and a short sanitized error. Nothing
/// leaves the Mac, and recording never throws into the caller.
class Telemetry {
  Telemetry._();

  static final instance = Telemetry._();

  static const outcomeOk = 'ok';
  static const outcomeFailed = 'failed';
  static const outcomeSkipped = 'skipped';
  static const outcomeStarted = 'started';

  /// Daily files older than this are deleted at startup.
  static const retentionDays = 60;

  static const _maxMessage = 160;
  static const _maxLabel = 80;

  /// Overridable so the reader can be exercised against a scratch folder.
  static Directory? dirOverride;

  String? appVersion;

  static Directory get dir =>
      dirOverride ??
      Directory('${Platform.environment['HOME']}/Library/Logs/VoiceWeave');

  static String _two(int n) => n.toString().padLeft(2, '0');

  static String _day(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-${_two(d.month)}-${_two(d.day)}';

  static String _iso(DateTime d) {
    final t = d.toLocal();
    final off = t.timeZoneOffset;
    final a = off.abs();
    return '${_day(t)}T${_two(t.hour)}:${_two(t.minute)}:${_two(t.second)}'
        '${off.isNegative ? '-' : '+'}${_two(a.inHours)}:${_two(a.inMinutes % 60)}';
  }

  static final _filePattern = RegExp(r'^activity-(\d{4}-\d{2}-\d{2})\.jsonl$');

  /// Call once at startup: prunes files past retention and records app.start.
  void start({String? version}) {
    appVersion = version ?? appVersion;
    try {
      final cutoff = DateTime.now().subtract(
        const Duration(days: retentionDays),
      );
      final keepFrom = _day(cutoff);
      if (dir.existsSync()) {
        for (final e in dir.listSync()) {
          final name = e.path.split('/').last;
          final m = _filePattern.firstMatch(name);
          if (m != null && m.group(1)!.compareTo(keepFrom) < 0) {
            e.deleteSync();
          }
        }
      }
    } catch (_) {
      // A failed prune leaves old files; the next launch tries again.
    }
    event('app.start');
  }

  /// Records one event. Safe to call from anywhere; it never throws.
  void event(
    String name, {
    String outcome = outcomeOk,
    int? durationMs,
    String? meetingId,
    Map<String, int>? counts,
    Map<String, Object?>? labels,
    Object? error,
    String? errorCode,
  }) {
    try {
      final now = DateTime.now();
      final cleanLabels = <String, String>{
        for (final e in (labels ?? const <String, Object?>{}).entries)
          if (e.value != null && '${e.value}'.isNotEmpty)
            e.key: _clip('${e.value}', _maxLabel),
      };
      final row = <String, Object?>{
        'ts': _iso(now),
        'event': name,
        'outcome': outcome,
        'duration_ms': ?durationMs,
        'meeting_id': ?(meetingId != null && meetingId.length <= 64
            ? meetingId
            : null),
        if (counts != null && counts.isNotEmpty) 'counts': counts,
        if (cleanLabels.isNotEmpty) 'labels': cleanLabels,
        if (error != null || errorCode != null) ...{
          'error_code': errorCode ?? _codeOf(error),
          if (error != null) 'error_message': _messageOf(error),
        },
        if (appVersion != null) 'app_version': appVersion,
      };
      final d = dir..createSync(recursive: true);
      final file = File('${d.path}/activity-${_day(now)}.jsonl');
      final fresh = !file.existsSync();
      // One append per line keeps concurrent writers from interleaving.
      file.writeAsStringSync(
        '${jsonEncode(row)}\n',
        mode: FileMode.append,
        flush: true,
      );
      if (fresh) Process.runSync('chmod', ['600', file.path]);
    } catch (_) {
      // Telemetry must never break the action it describes.
    }
  }

  /// Runs [body] and records one event with its duration: ok, or failed with
  /// the error, which is rethrown unchanged.
  Future<T> span<T>(
    String name,
    Future<T> Function() body, {
    String? meetingId,
    Map<String, Object?>? labels,
  }) async {
    final watch = Stopwatch()..start();
    try {
      final result = await body();
      event(
        name,
        durationMs: watch.elapsedMilliseconds,
        meetingId: meetingId,
        labels: labels,
      );
      return result;
    } catch (e) {
      event(
        name,
        outcome: outcomeFailed,
        durationMs: watch.elapsedMilliseconds,
        meetingId: meetingId,
        labels: labels,
        error: e,
      );
      rethrow;
    }
  }

  static String _clip(String s, int max) =>
      s.length <= max ? s : '${s.substring(0, max)}…';

  static String _codeOf(Object? e) {
    final t = '${e.runtimeType}';
    return e is String ? 'error' : t;
  }

  /// Only app-authored messages are kept. Framework exceptions such as
  /// FormatException can quote the text they choked on, so those record the
  /// type name alone.
  static String _messageOf(Object e) {
    String? text;
    if (e is String) {
      text = e;
    } else if ('${e.runtimeType}'.endsWith('Failure') ||
        '${e.runtimeType}' == 'PlatformException') {
      try {
        text = (e as dynamic).message as String?;
      } catch (_) {
        text = null;
      }
    }
    return sanitize(text ?? '${e.runtimeType}');
  }

  /// Reduces file paths to their file name and truncates.
  static String sanitize(String text) {
    final path = RegExp(
      r'''(?:~|/Users/[^/\s'"]+|/private|/var|/tmp|/Volumes|/Library|/Applications)(?:/[^\s'"]*)+''',
    );
    final cleaned = text
        .replaceAllMapped(path, (m) {
          final parts = m[0]!.split('/').where((p) => p.isNotEmpty).toList();
          return parts.isEmpty ? '' : '…/${parts.last}';
        })
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    return _clip(cleaned, _maxMessage);
  }

  /// Events newest first. [cursor] is an offset into that filtered order;
  /// [nextCursor] is null when nothing more matches.
  static ({List<Map<String, Object?>> events, int? nextCursor}) read({
    DateTime? since,
    DateTime? until,
    String? eventPrefix,
    String? outcome,
    String? meetingId,
    int limit = 50,
    int cursor = 0,
  }) {
    final out = <Map<String, Object?>>[];
    var seen = 0;
    int? next;
    try {
      final d = dir;
      if (!d.existsSync()) return (events: out, nextCursor: null);
      final from = since == null ? null : _day(since.toLocal());
      final to = until == null ? null : _day(until.toLocal());
      final files = <(String, File)>[
        for (final e in d.listSync())
          if (e is File &&
              _filePattern.firstMatch(e.path.split('/').last) != null)
            (_filePattern.firstMatch(e.path.split('/').last)!.group(1)!, e),
      ]..sort((a, b) => b.$1.compareTo(a.$1));
      outer:
      for (final (day, file) in files) {
        if (from != null && day.compareTo(from) < 0) continue;
        if (to != null && day.compareTo(to) > 0) continue;
        List<String> lines;
        try {
          lines = file.readAsLinesSync();
        } catch (_) {
          continue;
        }
        for (final line in lines.reversed) {
          Map<String, Object?> row;
          try {
            row = (jsonDecode(line) as Map).cast<String, Object?>();
          } catch (_) {
            continue; // A torn or foreign line is skipped, not fatal.
          }
          final ts = DateTime.tryParse('${row['ts']}');
          if (ts == null) continue;
          if (since != null && ts.isBefore(since)) continue;
          if (until != null && !ts.isBefore(until)) continue;
          if (eventPrefix != null &&
              eventPrefix.isNotEmpty &&
              !'${row['event']}'.startsWith(eventPrefix)) {
            continue;
          }
          if (outcome != null &&
              outcome.isNotEmpty &&
              row['outcome'] != outcome) {
            continue;
          }
          if (meetingId != null &&
              meetingId.isNotEmpty &&
              row['meeting_id'] != meetingId) {
            continue;
          }
          if (seen++ < cursor) continue;
          if (out.length >= limit) {
            next = cursor + out.length;
            break outer;
          }
          out.add(row);
        }
      }
    } catch (_) {
      // An unreadable log yields what was read so far.
    }
    return (events: out, nextCursor: next);
  }
}
