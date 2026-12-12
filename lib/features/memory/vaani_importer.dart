import 'dart:convert';
import 'dart:io';

import '../../core/audio.dart';
import '../../core_app/telemetry.dart';
import '../../core/meeting.dart';
import '../../storage/encrypted_meeting_store.dart';

/// What an import run did, for the Settings row to report.
class VaaniImportResult {
  const VaaniImportResult({
    required this.imported,
    required this.skipped,
    required this.failed,
    this.recent = const [],
    this.audioAdded = 0,
  });

  /// Meetings inside the audio window that have a transcript, for the next
  /// steps (summary, title, commitments).
  final List<ImportedMeeting> recent;
  final int audioAdded;

  final int imported;
  final int skipped;
  final int failed;
}

class ImportedMeeting {
  const ImportedMeeting(this.id, this.title, this.startedAt);

  final String id;
  final String title;
  final DateTime startedAt;
}

/// Copies meetings recorded by Vaani into this app: title, time, transcript,
/// the summary and any notes. Audio is not copied. Each meeting gets a stable
/// id from its folder name, so running it again only adds what is new.
class VaaniImporter {
  VaaniImporter(this._store);

  final EncryptedMeetingStore _store;

  /// How far the current meeting got, for the activity log if it fails.
  String _stage = 'read';

  /// Folders that look like one Vaani meeting under [root] (any depth).
  static List<Directory> findMeetings(Directory root) => [
    for (final e in root.listSync(recursive: true, followLinks: false))
      if (e is Directory && File('${e.path}/meeting.json').existsSync()) e,
  ];

  /// Only meetings that started after [since] are brought in, with audio.
  Future<VaaniImportResult> importFrom(
    Directory root, {
    required DateTime since,
    void Function(int done, int total)? onProgress,
  }) async {
    final folders = findMeetings(root)
      ..sort((a, b) => a.path.compareTo(b.path));
    var imported = 0, skipped = 0, failed = 0, audioAdded = 0;
    final recent = <ImportedMeeting>[];
    for (final (i, dir) in folders.indexed) {
      try {
        final r = await _importOne(dir, since);
        r.created ? imported++ : skipped++;
        if (r.audioAdded) audioAdded++;
        if (r.recent != null) recent.add(r.recent!);
      } catch (e) {
        failed++;
        // Which meeting failed and how far it got; never its content.
        Telemetry.instance.event(
          'vaani.import_item',
          outcome: Telemetry.outcomeFailed,
          meetingId: 'vaani-${dir.path.split('/').last}',
          labels: {'stage': _stage},
          error: e,
        );
      }
      onProgress?.call(i + 1, folders.length);
    }
    return VaaniImportResult(
      imported: imported,
      skipped: skipped,
      failed: failed,
      recent: recent,
      audioAdded: audioAdded,
    );
  }

  Future<({bool created, bool audioAdded, ImportedMeeting? recent})> _importOne(
    Directory dir,
    DateTime since,
  ) async {
    _stage = 'read';
    final name = dir.path.split('/').last;
    final id = 'vaani-$name';
    final meta = jsonDecode(
      await File('${dir.path}/meeting.json').readAsString(),
    ) as Map<String, Object?>;
    final started =
        DateTime.tryParse('${meta['startedAt']}') ??
        dir.statSync().modified.toUtc();
    final title = ('${meta['title'] ?? ''}').trim();
    if (!started.isAfter(since)) {
      return (created: false, audioAdded: false, recent: null);
    }
    const isRecent = true;
    final segments = await _segments(dir, id);
    if (segments.isEmpty) {
      return (created: false, audioAdded: false, recent: null);
    }
    var created = true;
    _stage = 'create_meeting';
    try {
      await _store.createMeeting(
        id: id,
        title: title.isEmpty ? 'Meeting' : title,
        startedAt: started,
      );
    } on StorageFailure {
      // The id already exists: imported on an earlier run.
      created = false;
    }
    if (created) {
      _stage = 'transcript';
      await _store.appendTranscriptRevision(
        meetingId: id,
        revisionId: '$id-rev1',
        modelId: 'vaani-import',
        createdAt: started,
        segments: segments,
      );
      _stage = 'notes';
      final notes = await _notes(dir, started, '${meta['vaaniVersion'] ?? ''}');
      if (notes.isNotEmpty) {
        await _store.saveNotes(id, notes, expectedNotes: '');
      }
    }
    var audioAdded = false;
    _stage = 'audio';
    if (isRecent && !await _hasAudio(id)) {
      audioAdded = await _importAudio(dir, id, started);
    }
    return (
      created: created,
      audioAdded: audioAdded,
      recent: isRecent
          ? ImportedMeeting(id, title.isEmpty ? 'Meeting' : title, started)
          : null,
    );
  }

  Future<bool> _hasAudio(String meetingId) async {
    final page = await _store.listAudioAssets(meetingId, limit: 1);
    return page.assets.isNotEmpty;
  }

  /// Copies mic.wav and system.wav (16-bit mono PCM) as audio assets.
  Future<bool> _importAudio(Directory dir, String id, DateTime started) async {
    var any = false;
    for (final (file, kind, label) in [
      ('system.wav', AudioSourceKind.selectedProcessOutput, 'Vaani import'),
      ('mic.wav', AudioSourceKind.microphone, null),
    ]) {
      final f = File('${dir.path}/audio/$file');
      if (!await f.exists()) continue;
      if (await _copyWav(f, id, kind, label, started)) any = true;
    }
    return any;
  }

  Future<bool> _copyWav(
    File file,
    String meetingId,
    String kind,
    String? label,
    DateTime started,
  ) async {
    final raf = await file.open();
    try {
      final head = await raf.read(4096);
      final info = _readWavHeader(head);
      if (info == null) return false;
      final (dataStart, declared, rate, channels) = info;
      if (channels < 1 || rate < 1) return false;
      // Trust the file over a header that was never finalised.
      final available = await file.length() - dataStart;
      final dataLength = declared == 0 || declared > available
          ? available
          : declared;
      final format = AudioFormat(
        encoding: AudioEncoding.signed16LittleEndian,
        sampleRateHz: rate,
        channels: channels,
        interleaved: true,
      );
      final asset = await _store.createAudioAsset(
        meetingId: meetingId,
        sourceKind: kind,
        format: format,
        registeredAt: started,
        sourceLabel: label,
      );
      final frameBytes = 2 * channels;
      // A whole number of frames, never above the per-chunk bound.
      final chunkBytes = (maxPcmChunkBytes ~/ frameBytes) * frameBytes;
      await raf.setPosition(dataStart);
      var remaining = dataLength;
      var sequence = 0, frame = 0;
      while (remaining >= frameBytes) {
        final want = remaining < chunkBytes
            ? (remaining ~/ frameBytes) * frameBytes
            : chunkBytes;
        final bytes = await raf.read(want);
        if (bytes.length < frameBytes) break;
        final usable = (bytes.length ~/ frameBytes) * frameBytes;
        final frames = usable ~/ frameBytes;
        await _store.appendAudioChunks(
          id: asset.id,
          expectedNextSequence: sequence,
          chunks: [
            AudioChunk(
              sequence: sequence,
              startFrame: frame,
              frames: frames,
              bytes: usable == bytes.length ? bytes : bytes.sublist(0, usable),
            ),
          ],
        );
        sequence++;
        frame += frames;
        remaining -= usable;
      }
      await _store.sealAudioAsset(
        id: asset.id,
        expectedNextSequence: sequence,
        state: AudioAssetState.complete,
      );
      return frame > 0;
    } finally {
      await raf.close();
    }
  }

  /// (data offset, data length, sample rate, channels) of a 16-bit PCM WAV.
  static (int, int, int, int)? _readWavHeader(List<int> b) {
    int u32(int o) => b[o] | b[o + 1] << 8 | b[o + 2] << 16 | b[o + 3] << 24;
    int u16(int o) => b[o] | b[o + 1] << 8;
    if (b.length < 44 || String.fromCharCodes(b.sublist(0, 4)) != 'RIFF') {
      return null;
    }
    var o = 12;
    int? rate, channels, bits;
    while (o + 8 <= b.length) {
      final tag = String.fromCharCodes(b.sublist(o, o + 4));
      final size = u32(o + 4);
      if (tag == 'fmt ') {
        channels = u16(o + 10);
        rate = u32(o + 12);
        bits = u16(o + 22);
      } else if (tag == 'data') {
        if (rate == null || channels == null || bits != 16) return null;
        return (o + 8, size, rate, channels);
      }
      o += 8 + size + (size & 1);
    }
    return null;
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
