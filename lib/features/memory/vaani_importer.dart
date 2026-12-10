import 'dart:convert';
import 'dart:io';

import '../../core/meeting.dart';
import '../../storage/encrypted_meeting_store.dart';

/// What an import run did, for the Settings row to report.
class VaaniImportResult {
  const VaaniImportResult({
    required this.imported,
    required this.skipped,
    required this.failed,
  });

  final int imported;
  final int skipped;
  final int failed;
}

/// Copies meetings recorded by Vaani into this app: title, time, transcript,
/// the summary and any notes. Audio is not copied. Each meeting gets a stable
/// id from its folder name, so running it again only adds what is new.
class VaaniImporter {
  VaaniImporter(this._store);

  final EncryptedMeetingStore _store;

  /// Folders that look like one Vaani meeting under [root] (any depth).
  static List<Directory> findMeetings(Directory root) => [
    for (final e in root.listSync(recursive: true, followLinks: false))
      if (e is Directory && File('${e.path}/meeting.json').existsSync()) e,
  ];

  Future<VaaniImportResult> importFrom(
    Directory root, {
    void Function(int done, int total)? onProgress,
  }) async {
    final folders = findMeetings(root)
      ..sort((a, b) => a.path.compareTo(b.path));
    var imported = 0, skipped = 0, failed = 0;
    for (final (i, dir) in folders.indexed) {
      try {
        (await _importOne(dir)) ? imported++ : skipped++;
      } catch (_) {
        failed++;
      }
      onProgress?.call(i + 1, folders.length);
    }
    return VaaniImportResult(
      imported: imported,
      skipped: skipped,
      failed: failed,
    );
  }

  /// Returns false when this meeting was imported before.
  Future<bool> _importOne(Directory dir) async {
    final name = dir.path.split('/').last;
    final id = 'vaani-$name';
    final meta = jsonDecode(
      await File('${dir.path}/meeting.json').readAsString(),
    ) as Map<String, Object?>;
    final started =
        DateTime.tryParse('${meta['startedAt']}') ??
        dir.statSync().modified.toUtc();
    final title = ('${meta['title'] ?? ''}').trim();
    final segments = await _segments(dir, id);
    if (segments.isEmpty) return false;
    try {
      await _store.createMeeting(
        id: id,
        title: title.isEmpty ? 'Meeting' : title,
        startedAt: started,
      );
    } on StorageFailure {
      // The id already exists: imported on an earlier run.
      return false;
    }
    await _store.appendTranscriptRevision(
      meetingId: id,
      revisionId: '$id-rev1',
      modelId: 'vaani-import',
      createdAt: started,
      segments: segments,
    );
    final notes = await _notes(dir, started, '${meta['vaaniVersion'] ?? ''}');
    if (notes.isNotEmpty) {
      await _store.saveNotes(id, notes, expectedNotes: '');
    }
    return true;
  }

  Future<List<TranscriptSegment>> _segments(Directory dir, String id) async {
    final file = File('${dir.path}/transcript.jsonl');
    if (!await file.exists()) return const [];
    final rows = <Map<String, Object?>>[];
    for (final line in await file.readAsLines()) {
      if (line.trim().isEmpty) continue;
      try {
        final m = jsonDecode(line) as Map<String, Object?>;
        if (('${m['text'] ?? ''}').trim().isNotEmpty) rows.add(m);
      } catch (_) {
        // A damaged line loses only that line.
      }
    }
    rows.sort(
      (a, b) =>
          ((a['startMs'] as num?) ?? 0).compareTo((b['startMs'] as num?) ?? 0),
    );
    return [
      for (final (i, m) in rows.indexed)
        TranscriptSegment(
          id: '$id-$i',
          text: ('${m['text']}').trim(),
          start: Duration(milliseconds: ((m['startMs'] as num?) ?? 0).toInt()),
          end: Duration(
            milliseconds: [
              ((m['endMs'] as num?) ?? 0).toInt(),
              ((m['startMs'] as num?) ?? 0).toInt(),
            ].reduce((a, b) => a > b ? a : b),
          ),
          speaker: m['track'] == 'mic' ? 'You' : 'Them',
        ),
    ];
  }

  /// Vaani's summary and notes as the notes text this app already shows:
  /// your own notes first, then the summary under its usual heading.
  Future<String> _notes(Directory dir, DateTime started, String version) async {
    String body(String text) {
      final t = text.trim();
      if (!t.startsWith('---')) return t;
      final end = t.indexOf('\n---', 3);
      return end < 0 ? t : t.substring(end + 4).trim();
    }

    Future<String> read(String n) async {
      final f = File('${dir.path}/$n');
      return await f.exists() ? body(await f.readAsString()) : '';
    }

    var mine = await read('notes.md');
    mine = mine
        .split('\n')
        .where((l) => !l.startsWith('# ') && !l.contains('No notes taken'))
        .join('\n')
        .trim();
    final summary = await read('summary.md');
    final stamp =
        '${started.toLocal().toIso8601String().substring(0, 16).replaceAll('T', ' ')}';
    return [
      if (mine.isNotEmpty) mine,
      if (summary.isNotEmpty)
        'AI summary — Vaani ($stamp · ${version.isEmpty ? 'import' : version})\n$summary',
    ].join('\n\n');
  }
}
