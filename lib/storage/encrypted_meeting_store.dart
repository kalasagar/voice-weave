import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path_provider/path_provider.dart';
import 'package:sqlite3/sqlite3.dart';

import '../core/audio.dart';
import '../core/evidence.dart';
import '../core/follow_up.dart';
import '../core/meeting.dart';

class StorageFailure implements Exception {
  const StorageFailure(this.message);

  final String message;

  @override
  String toString() => message;
}

class AudioAssetFailure extends StorageFailure {
  const AudioAssetFailure(this.assetId, super.message);

  final String assetId;
}

class MeetingOverview {
  const MeetingOverview({
    required this.id,
    required this.title,
    required this.startedAt,
  });

  final String id;
  final String title;
  final DateTime startedAt;
}

class MeetingOverviewPage {
  const MeetingOverviewPage({
    required this.meetings,
    required this.nextBeforeId,
  });

  final List<MeetingOverview> meetings;
  final String? nextBeforeId;
}

class TranscriptSearchResult {
  const TranscriptSearchResult({
    required this.meetingTitle,
    required this.startedAt,
    required this.segmentStart,
    required this.segmentEnd,
    required this.speaker,
    required this.source,
  });

  final String meetingTitle;
  final DateTime startedAt;
  final Duration segmentStart;
  final Duration segmentEnd;
  final String? speaker;
  final SourceReference source;
}

class TranscriptRevisionSummary {
  const TranscriptRevisionSummary({
    required this.id,
    required this.modelId,
    required this.createdAt,
    required this.isCurrent,
  });

  final String id;
  final String modelId;
  final DateTime createdAt;
  final bool isCurrent;
}

class TranscriptRevisionPage {
  const TranscriptRevisionPage({
    required this.revisions,
    required this.nextBeforeRevisionId,
  });

  final List<TranscriptRevisionSummary> revisions;
  final String? nextBeforeRevisionId;
}

class DictationTranscript {
  const DictationTranscript({
    required this.id,
    required this.assetId,
    required this.modelId,
    required this.text,
    required this.createdAt,
    required this.isPartial,
  });

  final String id;
  final String assetId;
  final String modelId;
  final String text;
  final DateTime createdAt;
  final bool isPartial;
}

class DictationTranscriptSummary {
  const DictationTranscriptSummary({
    required this.id,
    required this.modelId,
    required this.createdAt,
    required this.isPartial,
    required this.preview,
  });

  final String id;
  final String modelId;
  final DateTime createdAt;
  final bool isPartial;
  final String preview;
}

class DictationTranscriptPage {
  const DictationTranscriptPage({
    required this.transcripts,
    required this.nextBeforeId,
  });

  final List<DictationTranscriptSummary> transcripts;
  final String? nextBeforeId;
}

/// A personal vocabulary entry. [spokenForm] is an optional hint for how the
/// term is spoken aloud; it never replaces [term] as the written form.
class VocabularyTerm {
  const VocabularyTerm({
    required this.id,
    required this.term,
    required this.version,
    required this.createdAt,
    required this.updatedAt,
    this.spokenForm,
  });

  final String id;
  final String term;
  final String? spokenForm;
  final int version;
  final DateTime createdAt;
  final DateTime updatedAt;
}

class VocabularyTermPage {
  const VocabularyTermPage({required this.terms, required this.nextAfterId});

  final List<VocabularyTerm> terms;
  final String? nextAfterId;
}

/// A per-app style preference, keyed by a bundle ID or app name chosen by
/// the caller. [style] is a caller-defined label such as verbatim,
/// clean-up, or rewrite; this store does not interpret it.
class AppStyle {
  const AppStyle({
    required this.id,
    required this.appKey,
    required this.style,
    required this.version,
    required this.createdAt,
    required this.updatedAt,
    this.note,
  });

  final String id;
  final String appKey;
  final String style;
  final String? note;
  final int version;
  final DateTime createdAt;
  final DateTime updatedAt;
}

class AppStylePage {
  const AppStylePage({required this.styles, required this.nextAfterId});

  final List<AppStyle> styles;
  final String? nextAfterId;
}

/// A read-only preview of what [EncryptedMeetingStore.deleteMeeting] or
/// [EncryptedMeetingStore.deleteMeetingAudio] would remove.
///
/// This is not authorization; the delete transaction rechecks references
/// itself. [affectedFollowUpItems] is bounded (first page only); use
/// [EncryptedMeetingStore.meetingFollowUpImpact] directly to page through
/// the rest before collecting deletion choices.
class MeetingDeletionPlan {
  const MeetingDeletionPlan({
    required this.meetingId,
    required this.audioAssetCount,
    required this.transcriptRevisionCount,
    required this.transcriptSegmentCount,
    required this.affectedFollowUpItems,
  });

  final String meetingId;
  final int audioAssetCount;
  final int transcriptRevisionCount;
  final int transcriptSegmentCount;
  final MeetingFollowUpImpactPage affectedFollowUpItems;
}

/// How to resolve a follow-up item whose sources cite a meeting being
/// deleted. There is no default; a choice is required for every affected
/// item.
enum FollowUpDeletionChoice {
  /// Remove the follow-up item entirely, including its suggestions.
  deleteItem,

  /// Keep the item and its other sources, but detach the sources that cite
  /// the deleted meeting: their quotation and identifiers are discarded, not
  /// just hidden.
  keepDetached,
}

/// Per-device encrypted meeting metadata and immutable transcript revisions.
///
/// Private data must not be stored until the application's privacy gate passes.
class EncryptedMeetingStore {
  EncryptedMeetingStore._(this._path, this._key);

  /// Debug builds made with `--dart-define=VW_MOCK=true` use a separate
  /// database and key, so documentation screenshots never touch real data.
  static const _mock = bool.fromEnvironment('VW_MOCK');
  static const _keyName = _mock
      ? 'voiceweave.database.key.mock'
      : 'voiceweave.database.key.v1';
  static const _secureStorage = FlutterSecureStorage(
    iOptions: IOSOptions(
      accountName: 'com.voiceweave.store',
      accessibility: KeychainAccessibility.unlocked_this_device,
      synchronizable: false,
    ),
    mOptions: MacOsOptions(
      accountName: 'com.voiceweave.store',
      accessibility: KeychainAccessibility.unlocked,
      synchronizable: false,
      usesDataProtectionKeychain: false,
    ),
  );

  final String _path;
  final String _key;

  static Future<EncryptedMeetingStore> open() async {
    await Isolate.run(_verifyCipher);
    final support = await getApplicationSupportDirectory();
    final directory = Directory(
      '${support.path}/${_mock ? 'VoiceWeave-mock' : 'VoiceWeave'}',
    );
    await directory.create(recursive: true);
    final databasePath = '${directory.path}/meetings.sqlite';
    final lock = await File('${directory.path}/database.lock')
        .open(mode: FileMode.append);
    try {
      await lock.lock(FileLock.exclusive);
      final exists = await File(databasePath).exists();
      String? key;
      if (_mock) {
        // Mock-data builds hold only invented content, so the key is a fixed
        // value and never touches the Keychain (no password prompts).
        key = '6d6f636b2d64617461'.padRight(64, '0');
        await Isolate.run(
          () => _initializeDatabase(databasePath, key!, isNew: !exists),
        );
        return EncryptedMeetingStore._(databasePath, key);
      }
      try {
        key = await _secureStorage.read(key: _keyName);
      } catch (_) {
        throw const StorageFailure(
          'The device key store is unavailable. Unlock it and try again.',
        );
      }

      if (exists && key == null) {
        throw const StorageFailure(
          'The database key is missing. Restore the key; existing data was not changed.',
        );
      }
      if (!exists && key != null) {
        throw const StorageFailure(
          'The database is missing but its key exists. Restore the database or choose recovery.',
        );
      }
      if (key == null) {
        final random = Random.secure();
        key = List<int>.generate(
          32,
          (_) => random.nextInt(256),
        ).map((byte) => byte.toRadixString(16).padLeft(2, '0')).join();
        try {
          await _secureStorage.write(key: _keyName, value: key);
          if (await _secureStorage.read(key: _keyName) != key) {
            throw const StorageFailure(
              'The database key could not be verified in the device key store.',
            );
          }
        } on StorageFailure {
          rethrow;
        } catch (_) {
          throw const StorageFailure(
            'The database key could not be saved. Check key-store access.',
          );
        }
      }
      final verifiedKey = key;
      // A failed first run retains any database file and key it created; they
      // are never deleted automatically, so the next open reports a recovery
      // error rather than regenerating the key or discarding data.
      await Isolate.run(
        () => _initializeDatabase(databasePath, verifiedKey, isNew: !exists),
      );
      return EncryptedMeetingStore._(databasePath, verifiedKey);
    } finally {
      await lock.close();
    }
  }

  Future<void> createMeeting({
    required String id,
    required String title,
    required DateTime startedAt,
  }) async {
    final path = _path;
    final key = _key;
    final started = startedAt.toUtc().toIso8601String();
    await Isolate.run(() {
      final db = _openDatabase(path, key);
      try {
        db.execute(
          'INSERT INTO meetings (id, title, started_at, notes) VALUES (?, ?, ?, ?)',
          [id, title, started, ''],
        );
      } catch (_) {
        throw const StorageFailure('Could not create the meeting. Try again.');
      } finally {
        _closeDatabase(db);
      }
    });
  }

  /// Renames a meeting; used for the automatic title written after a summary.
  Future<void> renameMeeting(String id, String title) async {
    final trimmed = title.trim();
    if (trimmed.isEmpty || trimmed.length > 200) {
      throw const StorageFailure(
        'Choose a title between 1 and 200 characters.',
      );
    }
    final path = _path;
    final key = _key;
    await Isolate.run(() {
      final db = _openDatabase(path, key);
      try {
        db.execute('UPDATE meetings SET title = ? WHERE id = ?', [trimmed, id]);
      } catch (_) {
        throw const StorageFailure('Could not rename the meeting. Try again.');
      } finally {
        _closeDatabase(db);
      }
    });
  }

  /// Registers a separate encrypted audio asset before creating its file.
  ///
  /// Failed initialization keeps the registration and any file for recovery.
  Future<AudioAsset> createAudioAsset({
    required String? meetingId,
    required String sourceKind,
    required AudioFormat format,
    required DateTime registeredAt,
    String? sourceLabel,
  }) async {
    _validateAudioFormat(format);
    _validateAudioSource(sourceKind, sourceLabel);
    final random = Random.secure();
    final id = List<int>.generate(
      16,
      (_) => random.nextInt(256),
    ).map((byte) => byte.toRadixString(16).padLeft(2, '0')).join();
    final path = _path;
    final key = _key;
    final timestamp = registeredAt.toUtc().toIso8601String();
    try {
      await Isolate.run(() {
        final db = _openDatabase(path, key);
        try {
          db.execute('PRAGMA synchronous = FULL');
          if (db.select('PRAGMA synchronous').single.values.first != 2) {
            throw const StorageFailure(
              'Audio registration safeguards are unavailable.',
            );
          }
          db.execute(
            '''
          INSERT INTO audio_assets
            (id, meeting_id, source_kind, source_label, encoding,
             sample_rate_hz, channels, interleaved, registered_at, initialization_state)
          VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        ''',
            [
              id,
              meetingId,
              sourceKind,
              sourceLabel,
              format.encoding.name,
              format.sampleRateHz,
              format.channels,
              format.interleaved ? 1 : 0,
              timestamp,
              AudioRegistrationState.pending.name,
            ],
          );
        } finally {
          _closeDatabase(db);
        }
      });
    } catch (_) {
      throw AudioAssetFailure(
        id,
        'Audio registration could not be confirmed. Check the asset list and keep the database and key before retrying.',
      );
    }

    try {
      final file = File(_audioPath(path, id));
      await file.parent.create(recursive: true);
      await file.create(exclusive: true);
      await Isolate.run(
        () => _initializeAudioDatabase(
          file.path,
          key,
          id,
          meetingId,
          sourceKind,
          sourceLabel,
          format,
        ),
      );
      final initialized = await _verifyAudioAssetContents(id);
      if (initialized.state != AudioAssetState.recording ||
          initialized.nextSequence != 0 ||
          initialized.frameCount != 0) {
        throw AudioAssetFailure(
          id,
          'The new audio asset contains unexpected data. Keep it for recovery.',
        );
      }
      await Isolate.run(() => _markAudioRegistrationReady(path, key, id));
      return await inspectAudioAsset(id);
    } on AudioAssetFailure {
      rethrow;
    } catch (_) {
      throw AudioAssetFailure(
        id,
        'Could not initialize the audio asset. Keep its registration, file and key for recovery.',
      );
    }
  }

  /// Lists registrations even if an asset file is missing or incomplete.
  /// A null meeting ID selects standalone audio.
  Future<AudioAssetRegistrationPage> listAudioAssets(
    String? meetingId, {
    required int limit,
    String? afterId,
  }) async {
    if (limit < 1 || limit > 25) {
      throw const StorageFailure('Choose between 1 and 25 assets per page.');
    }
    final path = _path;
    final key = _key;
    final rows = await Isolate.run(() {
      final db = _openDatabase(path, key);
      var inTransaction = false;
      try {
        db.execute('BEGIN');
        inTransaction = true;
        if (meetingId != null &&
            db.select('SELECT 1 FROM meetings WHERE id = ?', [
              meetingId,
            ]).isEmpty) {
          throw const StorageFailure(
            'The meeting was removed. Refresh and try again.',
          );
        }
        if (afterId != null &&
            db.select(
              'SELECT 1 FROM audio_assets WHERE meeting_id IS ? AND id = ?',
              [meetingId, afterId],
            ).isEmpty) {
          throw const StorageFailure(
            'The audio asset list changed. Refresh and try again.',
          );
        }
        final result = db
            .select(
              '''
          SELECT id, meeting_id, source_kind, source_label, encoding,
                 sample_rate_hz, channels, interleaved, registered_at, initialization_state
          FROM audio_assets
          WHERE meeting_id IS ? AND (? IS NULL OR id > ?)
          ORDER BY id LIMIT ?
        ''',
              [meetingId, afterId, afterId, limit + 1],
            )
            .map((row) => row.values.toList())
            .toList();
        db.execute('COMMIT');
        inTransaction = false;
        return result;
      } on StorageFailure {
        if (inTransaction && !_rollback(db)) {
          throw const StorageFailure(_rollbackFailed);
        }
        rethrow;
      } catch (_) {
        throw StorageFailure(
          !inTransaction || _rollback(db)
              ? 'Could not read the audio registrations. Try again.'
              : _rollbackFailed,
        );
      } finally {
        _closeDatabase(db);
      }
    });
    try {
      final assets = rows.take(limit).map(_audioRegistrationFromRow).toList();
      return AudioAssetRegistrationPage(
        assets: List.unmodifiable(assets),
        nextAfterId: rows.length > limit ? assets.last.id : null,
      );
    } catch (_) {
      throw const StorageFailure(
        'Stored audio registration is unreadable. Data was not changed.',
      );
    }
  }

  /// Inspects the encrypted asset without opening or deleting other assets.
  Future<AudioAsset> inspectAudioAsset(String id) async {
    final path = _path;
    final key = _key;
    return Isolate.run(() {
      final registration = _readAudioRegistration(path, key, id);
      final db = _openAudioDatabase(_audioPath(path, id), key);
      try {
        return _readAudioHeader(db, registration);
      } on StorageFailure {
        rethrow;
      } catch (_) {
        throw AudioAssetFailure(
          id,
          'The audio asset is unreadable. Keep its registration, file and key for recovery.',
        );
      } finally {
        _closeDatabase(db);
      }
    });
  }

  /// Saves an immutable transcript; retrying the same record is safe.
  Future<void> saveDictationTranscript(DictationTranscript transcript) async {
    final asset = await inspectAudioAsset(transcript.assetId);
    if (asset.meetingId != null ||
        asset.sourceKind != AudioSourceKind.microphone ||
        asset.registrationState != AudioRegistrationState.ready ||
        asset.state == AudioAssetState.recording ||
        asset.frameCount == 0 ||
        transcript.isPartial != (asset.state == AudioAssetState.interrupted)) {
      throw const StorageFailure(
        'The saved audio is not ready for this transcript. Keep the audio and retry.',
      );
    }
    final path = _path;
    final key = _key;
    await Isolate.run(() {
      final db = _openDatabase(path, key);
      var inTransaction = false;
      try {
        db.execute('PRAGMA synchronous = FULL');
        if (db.select('PRAGMA synchronous').single.values.first != 2) {
          throw const StorageFailure(
            'Transcript storage safeguards are unavailable.',
          );
        }
        db.execute('BEGIN IMMEDIATE');
        inTransaction = true;
        final existing = db.select(
          'SELECT asset_id, model_id, text, created_us, is_partial '
          'FROM dictation_transcripts WHERE id = ?',
          [transcript.id],
        );
        if (existing.isEmpty) {
          db.execute(
            'INSERT INTO dictation_transcripts '
            '(id, asset_id, model_id, text, created_us, is_partial) '
            'VALUES (?, ?, ?, ?, ?, ?)',
            [
              transcript.id,
              transcript.assetId,
              transcript.modelId,
              transcript.text,
              transcript.createdAt.microsecondsSinceEpoch,
              transcript.isPartial ? 1 : 0,
            ],
          );
        } else {
          final row = existing.single;
          if (row['asset_id'] != transcript.assetId ||
              row['model_id'] != transcript.modelId ||
              row['text'] != transcript.text ||
              row['created_us'] !=
                  transcript.createdAt.microsecondsSinceEpoch ||
              row['is_partial'] != (transcript.isPartial ? 1 : 0)) {
            throw const StorageFailure(
              'The transcript identity conflicts with saved data. Keep both and seek recovery.',
            );
          }
        }
        db.execute('COMMIT');
        inTransaction = false;
      } on StorageFailure {
        if (inTransaction && !_rollback(db)) {
          throw const StorageFailure(_rollbackFailed);
        }
        rethrow;
      } catch (_) {
        throw StorageFailure(
          !inTransaction || _rollback(db)
              ? 'The transcript could not be saved or confirmed. Retry without discarding it.'
              : _rollbackFailed,
        );
      } finally {
        _closeDatabase(db);
      }
    });
  }

  /// Reads a bounded page of previews, newest first.
  Future<DictationTranscriptPage> listDictationTranscripts({
    required int limit,
    String? beforeId,
  }) async {
    if (limit < 1 || limit > 25) {
      throw const StorageFailure(
        'Choose between 1 and 25 transcripts per page.',
      );
    }
    final path = _path;
    final key = _key;
    final rows = await Isolate.run(() {
      final db = _openDatabase(path, key);
      var inTransaction = false;
      try {
        db.execute('BEGIN');
        inTransaction = true;
        int? beforeTime;
        if (beforeId != null) {
          final anchor = db.select(
            'SELECT created_us FROM dictation_transcripts WHERE id = ?',
            [beforeId],
          );
          if (anchor.isEmpty) {
            throw const StorageFailure(
              'Transcript history changed. Refresh and retry.',
            );
          }
          beforeTime = anchor.single['created_us'] as int;
        }
        final result = db
            .select(
              'SELECT id, model_id, created_us, is_partial, substr(text, 1, 160) '
              'FROM dictation_transcripts WHERE ? IS NULL OR created_us < ? '
              'OR (created_us = ? AND id < ?) '
              'ORDER BY created_us DESC, id DESC LIMIT ?',
              [beforeTime, beforeTime, beforeTime, beforeId, limit + 1],
            )
            .map((row) => row.values.toList())
            .toList();
        db.execute('COMMIT');
        inTransaction = false;
        return result;
      } on StorageFailure {
        if (inTransaction && !_rollback(db)) {
          throw const StorageFailure(_rollbackFailed);
        }
        rethrow;
      } catch (_) {
        throw StorageFailure(
          !inTransaction || _rollback(db)
              ? 'Could not read transcript history. Retry.'
              : _rollbackFailed,
        );
      } finally {
        _closeDatabase(db);
      }
    });
    try {
      final transcripts = rows.take(limit).map((row) {
        final partial = row[3] as int;
        if (partial != 0 && partial != 1) throw const FormatException();
        return DictationTranscriptSummary(
          id: row[0] as String,
          modelId: row[1] as String,
          createdAt: DateTime.fromMicrosecondsSinceEpoch(
            row[2] as int,
            isUtc: true,
          ),
          isPartial: partial == 1,
          preview: row[4] as String,
        );
      }).toList();
      return DictationTranscriptPage(
        transcripts: List.unmodifiable(transcripts),
        nextBeforeId: rows.length > limit ? transcripts.last.id : null,
      );
    } catch (_) {
      throw const StorageFailure(
        'Transcript history is unreadable. Data was not changed.',
      );
    }
  }

  Future<DictationTranscript> readDictationTranscript(String id) async {
    final path = _path;
    final key = _key;
    final rows = await Isolate.run(() {
      final db = _openDatabase(path, key);
      try {
        return db
            .select(
              'SELECT id, asset_id, model_id, text, created_us, is_partial '
              'FROM dictation_transcripts WHERE id = ?',
              [id],
            )
            .map((row) => row.values.toList())
            .toList();
      } catch (_) {
        throw const StorageFailure('Could not read the transcript. Retry.');
      } finally {
        _closeDatabase(db);
      }
    });
    if (rows.isEmpty) {
      throw const StorageFailure(
        'The transcript is unavailable. Refresh history.',
      );
    }
    try {
      final row = rows.single;
      final partial = row[5] as int;
      if (partial != 0 && partial != 1) throw const FormatException();
      return DictationTranscript(
        id: row[0] as String,
        assetId: row[1] as String,
        modelId: row[2] as String,
        text: row[3] as String,
        createdAt: DateTime.fromMicrosecondsSinceEpoch(
          row[4] as int,
          isUtc: true,
        ),
        isPartial: partial == 1,
      );
    } catch (_) {
      throw const StorageFailure(
        'The transcript is unreadable. Data was not changed.',
      );
    }
  }

  /// Recovers a valid existing asset without creating or replacing a missing file.
  Future<AudioAsset> recoverAudioAssetInitialization(String id) async {
    final path = _path;
    final key = _key;
    final asset = await _verifyAudioAssetContents(id);
    if (asset.registrationState == AudioRegistrationState.ready) return asset;
    try {
      await Isolate.run(() => _markAudioRegistrationReady(path, key, id));
      return await inspectAudioAsset(id);
    } catch (_) {
      throw AudioAssetFailure(
        id,
        'Audio initialization could not be confirmed. Keep the registration, file and key for recovery.',
      );
    }
  }

  Future<AudioAsset> _verifyAudioAssetContents(String id) async {
    final path = _path;
    final key = _key;
    return Isolate.run(() {
      final registration = _readAudioRegistration(path, key, id);
      final db = _openAudioDatabase(_audioPath(path, id), key);
      var inTransaction = false;
      try {
        db.execute('BEGIN');
        inTransaction = true;
        final asset = _readAudioHeader(db, registration);
        _validateAudioContents(db, asset);
        db.execute('COMMIT');
        inTransaction = false;
        return asset;
      } on StorageFailure {
        if (inTransaction && !_rollback(db)) {
          throw const StorageFailure(_rollbackFailed);
        }
        rethrow;
      } catch (_) {
        throw StorageFailure(
          !inTransaction || _rollback(db)
              ? 'Could not verify the audio asset. Keep the file and key for recovery.'
              : _rollbackFailed,
        );
      } finally {
        _closeDatabase(db);
      }
    });
  }

  /// Appends a bounded, contiguous batch; existing chunks are never overwritten.
  Future<AudioAsset> appendAudioChunks({
    required String id,
    required int expectedNextSequence,
    required List<AudioChunk> chunks,
  }) => _writeAudioChunks(
    id: id,
    expectedNextSequence: expectedNextSequence,
    chunks: chunks,
    reconcile: false,
  );

  /// Confirms an exact previously committed batch or writes it once if absent.
  ///
  /// Call only with retained chunks from an unconfirmed write. A different
  /// stored batch or an advanced asset is never overwritten.
  Future<AudioAsset> reconcileAudioChunks({
    required String id,
    required int expectedNextSequence,
    required List<AudioChunk> chunks,
  }) => _writeAudioChunks(
    id: id,
    expectedNextSequence: expectedNextSequence,
    chunks: chunks,
    reconcile: true,
  );

  Future<AudioAsset> _writeAudioChunks({
    required String id,
    required int expectedNextSequence,
    required List<AudioChunk> chunks,
    required bool reconcile,
  }) async {
    if (expectedNextSequence < 0 ||
        chunks.isEmpty ||
        chunks.length > _maxAudioBatchChunks ||
        expectedNextSequence > 0x7fffffffffffffff - chunks.length) {
      throw const StorageFailure(
        'The audio chunk sequence or batch is invalid.',
      );
    }
    var totalBytes = 0;
    for (var index = 0; index < chunks.length; index++) {
      final chunk = chunks[index];
      if (chunk.sequence != expectedNextSequence + index ||
          chunk.startFrame < 0 ||
          chunk.frames <= 0 ||
          chunk.startFrame > 0x7fffffffffffffff - chunk.frames ||
          chunk.bytes.isEmpty ||
          chunk.bytes.length > maxPcmChunkBytes) {
        throw const StorageFailure('An audio chunk is invalid or too large.');
      }
      totalBytes += chunk.bytes.length;
      if (totalBytes > _maxAudioBatchBytes) {
        throw const StorageFailure('The audio batch exceeds one MiB.');
      }
    }
    final snapshot = chunks
        .map(
          (chunk) => AudioChunk(
            sequence: chunk.sequence,
            startFrame: chunk.startFrame,
            frames: chunk.frames,
            bytes: Uint8List.fromList(chunk.bytes),
          ),
        )
        .toList();
    final path = _path;
    final key = _key;
    return Isolate.run(() {
      final registration = _readAudioRegistration(path, key, id);
      if (registration.state != AudioRegistrationState.ready) {
        throw AudioAssetFailure(
          id,
          'Audio initialization is incomplete. Recover the asset before writing.',
        );
      }
      final db = _openAudioDatabase(_audioPath(path, id), key);
      var inTransaction = false;
      try {
        db.execute('BEGIN IMMEDIATE');
        inTransaction = true;
        final asset = _readAudioHeader(db, registration);
        if (asset.state != AudioAssetState.recording) {
          throw const StorageFailure(
            'The audio asset changed or is no longer recording. Refresh before writing.',
          );
        }
        if (asset.nextSequence != expectedNextSequence) {
          if (reconcile &&
              asset.nextSequence == expectedNextSequence + snapshot.length &&
              _audioBatchMatches(db, asset, snapshot)) {
            db.execute('COMMIT');
            inTransaction = false;
            return asset;
          }
          throw const StorageFailure(
            'The audio asset changed. Inspect it before retrying.',
          );
        }
        final bytesPerFrame =
            asset.format.channels * asset.format.encoding.bytesPerSample;
        var frames = 0;
        for (final chunk in snapshot) {
          if (chunk.bytes.length % bytesPerFrame != 0 ||
              chunk.frames != chunk.bytes.length ~/ bytesPerFrame ||
              frames > 0x7fffffffffffffff - chunk.frames ||
              asset.frameCount > 0x7fffffffffffffff - frames ||
              chunk.startFrame != asset.frameCount + frames) {
            throw const StorageFailure(
              'Audio chunk frames or offsets do not match the recorded format.',
            );
          }
          frames += chunk.frames;
          db.execute(
            'INSERT INTO audio_chunks (sequence, start_frame, frames, bytes) VALUES (?, ?, ?, ?)',
            [chunk.sequence, chunk.startFrame, chunk.frames, chunk.bytes],
          );
        }
        if (asset.frameCount > 0x7fffffffffffffff - frames) {
          throw const StorageFailure('The audio frame count is too large.');
        }
        db.execute(
          'UPDATE audio_header SET next_sequence = ?, frame_count = ? '
          'WHERE asset_id = ? AND state = ? AND next_sequence = ?',
          [
            expectedNextSequence + snapshot.length,
            asset.frameCount + frames,
            id,
            AudioAssetState.recording.name,
            expectedNextSequence,
          ],
        );
        if (db.updatedRows != 1) {
          throw const StorageFailure(
            'The audio asset changed. Refresh before writing.',
          );
        }
        db.execute('COMMIT');
        inTransaction = false;
        return AudioAsset(
          id: asset.id,
          meetingId: asset.meetingId,
          sourceKind: asset.sourceKind,
          sourceLabel: asset.sourceLabel,
          format: asset.format,
          registeredAt: asset.registeredAt,
          registrationState: asset.registrationState,
          state: asset.state,
          nextSequence: expectedNextSequence + snapshot.length,
          frameCount: asset.frameCount + frames,
          interruptionReason: asset.interruptionReason,
        );
      } on StorageFailure {
        if (inTransaction && !_rollback(db)) {
          throw const StorageFailure(_rollbackFailed);
        }
        rethrow;
      } catch (_) {
        throw StorageFailure(
          !inTransaction || _rollback(db)
              ? 'Could not save audio chunks. Existing data was preserved.'
              : _rollbackFailed,
        );
      } finally {
        _closeDatabase(db);
      }
    });
  }

  /// Finalizes capture without deleting audio, including interrupted captures.
  Future<AudioAsset> sealAudioAsset({
    required String id,
    required int expectedNextSequence,
    required AudioAssetState state,
    String? interruptionReason,
  }) async {
    if (state == AudioAssetState.recording ||
        expectedNextSequence < 0 ||
        (state == AudioAssetState.complete && interruptionReason != null) ||
        (interruptionReason != null && interruptionReason.trim().isEmpty)) {
      throw const StorageFailure('Choose a valid final audio state.');
    }
    final path = _path;
    final key = _key;
    return Isolate.run(() {
      final registration = _readAudioRegistration(path, key, id);
      if (registration.state != AudioRegistrationState.ready) {
        throw AudioAssetFailure(
          id,
          'Audio initialization is incomplete. Recover the asset before finalizing.',
        );
      }
      final db = _openAudioDatabase(_audioPath(path, id), key);
      var inTransaction = false;
      try {
        db.execute('BEGIN IMMEDIATE');
        inTransaction = true;
        final asset = _readAudioHeader(db, registration);
        if (asset.state != AudioAssetState.recording ||
            asset.nextSequence != expectedNextSequence) {
          throw const StorageFailure(
            'The audio asset changed or is already finalized. Refresh and try again.',
          );
        }
        if (state == AudioAssetState.complete && asset.frameCount == 0) {
          throw const StorageFailure(
            'No audio frames were saved. Mark the capture interrupted instead.',
          );
        }
        _validateAudioContents(db, asset);
        db.execute(
          'UPDATE audio_header SET state = ?, interruption_reason = ? '
          'WHERE asset_id = ? AND state = ? AND next_sequence = ?',
          [
            state.name,
            interruptionReason,
            id,
            AudioAssetState.recording.name,
            expectedNextSequence,
          ],
        );
        if (db.updatedRows != 1) {
          throw const StorageFailure(
            'The audio asset changed. Refresh before finalizing.',
          );
        }
        db.execute('COMMIT');
        inTransaction = false;
        return AudioAsset(
          id: asset.id,
          meetingId: asset.meetingId,
          sourceKind: asset.sourceKind,
          sourceLabel: asset.sourceLabel,
          format: asset.format,
          registeredAt: asset.registeredAt,
          registrationState: asset.registrationState,
          state: state,
          nextSequence: asset.nextSequence,
          frameCount: asset.frameCount,
          interruptionReason: interruptionReason,
        );
      } on StorageFailure {
        if (inTransaction && !_rollback(db)) {
          throw const StorageFailure(_rollbackFailed);
        }
        rethrow;
      } catch (_) {
        throw StorageFailure(
          !inTransaction || _rollback(db)
              ? 'Could not finalize the audio asset. Existing data was preserved.'
              : _rollbackFailed,
        );
      } finally {
        _closeDatabase(db);
      }
    });
  }

  /// Reads a bounded page of chunks from one consistent audio snapshot.
  Future<AudioChunkPage> readAudioChunks(
    String id, {
    required int limit,
    int afterSequence = -1,
  }) async {
    if (limit < 1 || limit > _maxAudioReadChunks || afterSequence < -1) {
      throw const StorageFailure('Choose 1 to 64 chunks and a valid cursor.');
    }
    final path = _path;
    final key = _key;
    return Isolate.run(() {
      final registration = _readAudioRegistration(path, key, id);
      final db = _openAudioDatabase(_audioPath(path, id), key);
      var inTransaction = false;
      try {
        db.execute('BEGIN');
        inTransaction = true;
        final asset = _readAudioHeader(db, registration);
        if (afterSequence >= asset.nextSequence) {
          throw const StorageFailure(
            'The audio cursor is unavailable. Refresh before reading.',
          );
        }
        var expectedFrame = 0;
        final bytesPerFrame =
            asset.format.channels * asset.format.encoding.bytesPerSample;
        if (afterSequence >= 0) {
          final anchor = db.select(
            'SELECT start_frame, frames, length(bytes) AS byte_count '
            'FROM audio_chunks WHERE sequence = ?',
            [afterSequence],
          );
          if (anchor.isEmpty) {
            throw const StorageFailure(
              'The audio cursor is unavailable. Refresh before reading.',
            );
          }
          final start = anchor.single['start_frame'] as int;
          final frames = anchor.single['frames'] as int;
          final byteCount = anchor.single['byte_count'] as int;
          if (start < 0 ||
              frames <= 0 ||
              byteCount <= 0 ||
              byteCount > maxPcmChunkBytes ||
              byteCount % bytesPerFrame != 0 ||
              frames != byteCount ~/ bytesPerFrame ||
              start > 0x7fffffffffffffff - frames) {
            throw AudioAssetFailure(
              id,
              'The audio cursor is invalid. Keep the file and key for recovery.',
            );
          }
          expectedFrame = start + frames;
        }
        final rows = db.select(
          'SELECT sequence, start_frame, frames, length(bytes) AS byte_count, '
          'CASE WHEN length(bytes) <= ? THEN bytes ELSE NULL END AS bytes '
          'FROM audio_chunks '
          'WHERE sequence > ? ORDER BY sequence LIMIT ?',
          [maxPcmChunkBytes, afterSequence, limit + 1],
        );
        var expected = afterSequence + 1;
        final chunks = <AudioChunk>[];
        for (final row in rows) {
          final sequence = row['sequence'] as int;
          final startFrame = row['start_frame'] as int;
          final frames = row['frames'] as int;
          final byteCount = row['byte_count'] as int;
          final bytes = row['bytes'] as Uint8List?;
          if (sequence != expected ||
              startFrame != expectedFrame ||
              frames <= 0 ||
              byteCount <= 0 ||
              byteCount > maxPcmChunkBytes ||
              bytes == null ||
              bytes.length != byteCount ||
              bytes.length % bytesPerFrame != 0 ||
              frames != bytes.length ~/ bytesPerFrame ||
              expectedFrame > 0x7fffffffffffffff - frames) {
            throw AudioAssetFailure(
              id,
              'Audio chunks are incomplete or invalid. Keep the file and key for recovery.',
            );
          }
          expected++;
          expectedFrame += frames;
          chunks.add(
            AudioChunk(
              sequence: sequence,
              startFrame: startFrame,
              frames: frames,
              bytes: Uint8List.fromList(bytes),
            ),
          );
        }
        if (expected > asset.nextSequence ||
            expectedFrame > asset.frameCount ||
            (chunks.length <= limit &&
                (expected != asset.nextSequence ||
                    expectedFrame != asset.frameCount))) {
          throw AudioAssetFailure(
            id,
            'Audio chunks are incomplete. Keep the file and key for recovery.',
          );
        }
        db.execute('COMMIT');
        inTransaction = false;
        final page = chunks.take(limit).toList();
        return AudioChunkPage(
          asset: asset,
          chunks: List.unmodifiable(page),
          nextAfterSequence: chunks.length > limit ? page.last.sequence : null,
        );
      } on StorageFailure {
        if (inTransaction && !_rollback(db)) {
          throw const StorageFailure(_rollbackFailed);
        }
        rethrow;
      } catch (_) {
        throw StorageFailure(
          !inTransaction || _rollback(db)
              ? 'Could not read the audio asset. Keep the file and key for recovery.'
              : _rollbackFailed,
        );
      } finally {
        _closeDatabase(db);
      }
    });
  }

  /// Lists meeting metadata without loading all notes into memory.
  Future<MeetingOverviewPage> listMeetings({
    required int limit,
    String? beforeId,
  }) async {
    if (limit < 1 || limit > 25) {
      throw const StorageFailure('Choose between 1 and 25 meetings per page.');
    }
    final path = _path;
    final key = _key;
    final rows = await Isolate.run(() {
      final db = _openDatabase(path, key);
      var inTransaction = false;
      try {
        db.execute('BEGIN');
        inTransaction = true;
        const timeKey =
            "substr(replace(m.started_at, 'Z', '') || '000000', "
            "1, instr(m.started_at, '.') + 6)";
        var predicate = '';
        final arguments = <Object?>[];
        if (beforeId != null) {
          final anchor = db.select(
            'SELECT $timeKey AS time_key FROM meetings AS m WHERE m.id = ?',
            [beforeId],
          );
          if (anchor.isEmpty) {
            throw const StorageFailure(
              'The meeting list changed. Refresh and try again.',
            );
          }
          predicate = 'WHERE ($timeKey < ? OR ($timeKey = ? AND m.id < ?))';
          arguments.addAll([
            anchor.single['time_key'],
            anchor.single['time_key'],
            beforeId,
          ]);
        }
        arguments.add(limit + 1);
        final result = db
            .select(
              'SELECT m.id, m.title, m.started_at FROM meetings AS m '
              '$predicate ORDER BY $timeKey DESC, m.id DESC LIMIT ?',
              arguments,
            )
            .map((row) => row.values.toList())
            .toList();
        db.execute('COMMIT');
        inTransaction = false;
        return result;
      } on StorageFailure {
        if (inTransaction && !_rollback(db)) {
          throw const StorageFailure(_rollbackFailed);
        }
        rethrow;
      } catch (_) {
        throw StorageFailure(
          !inTransaction || _rollback(db)
              ? 'Could not read meetings. Try again.'
              : _rollbackFailed,
        );
      } finally {
        _closeDatabase(db);
      }
    });
    try {
      final meetings = rows
          .take(limit)
          .map(
            (row) => MeetingOverview(
              id: row[0] as String,
              title: row[1] as String,
              startedAt: DateTime.parse(row[2] as String),
            ),
          )
          .toList();
      return MeetingOverviewPage(
        meetings: List.unmodifiable(meetings),
        nextBeforeId: rows.length > limit ? meetings.last.id : null,
      );
    } catch (_) {
      throw const StorageFailure(
        'Stored meeting data is unreadable. Restore a backup; data was not changed.',
      );
    }
  }

  Future<String> readMeetingNotes(String meetingId) async {
    final path = _path;
    final key = _key;
    return Isolate.run(() {
      final db = _openDatabase(path, key);
      try {
        final rows = db.select('SELECT notes FROM meetings WHERE id = ?', [
          meetingId,
        ]);
        if (rows.isEmpty) {
          throw const StorageFailure(
            'The meeting was removed. Refresh and try again.',
          );
        }
        return rows.single['notes'] as String;
      } on StorageFailure {
        rethrow;
      } catch (_) {
        throw const StorageFailure('Could not read notes. Try again.');
      } finally {
        _closeDatabase(db);
      }
    });
  }

  /// Refuses to overwrite notes that changed since the caller read them.
  Future<void> saveNotes(
    String meetingId,
    String notes, {
    required String expectedNotes,
  }) async {
    final path = _path;
    final key = _key;
    await Isolate.run(() {
      final db = _openDatabase(path, key);
      try {
        db.execute('UPDATE meetings SET notes = ? WHERE id = ? AND notes = ?', [
          notes,
          meetingId,
          expectedNotes,
        ]);
        if (db.updatedRows == 0) {
          throw const StorageFailure(
            'The meeting or its notes changed. Refresh before saving again.',
          );
        }
      } on StorageFailure {
        rethrow;
      } catch (_) {
        throw const StorageFailure('Could not save notes. Try again.');
      } finally {
        _closeDatabase(db);
      }
    });
  }

  Future<void> createFollowUpItem(FollowUpItem item) async {
    if (item.version != 0) {
      throw const StorageFailure('A new item must start at version zero.');
    }
    final path = _path;
    final key = _key;
    await Isolate.run(() {
      final db = _openDatabase(path, key);
      try {
        db.execute(
          '''
          INSERT INTO follow_up_items
            (id, kind, text, status, owner, due_at, version, created_at, updated_at)
          VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
        ''',
          [
            item.id,
            item.kind.name,
            item.text,
            item.status,
            item.owner,
            item.dueAt?.toUtc().toIso8601String(),
            item.version,
            item.createdAt.toUtc().toIso8601String(),
            item.updatedAt.toUtc().toIso8601String(),
          ],
        );
      } catch (_) {
        throw const StorageFailure('Could not create the item. Try again.');
      } finally {
        _closeDatabase(db);
      }
    });
  }

  /// Updates user-owned text only if no other edit has changed the item.
  Future<void> updateFollowUpItem({
    required String id,
    required int expectedVersion,
    required String text,
    required String status,
    required String? owner,
    required DateTime? dueAt,
    required DateTime updatedAt,
  }) async {
    final path = _path;
    final key = _key;
    await Isolate.run(() {
      final db = _openDatabase(path, key);
      try {
        db.execute(
          '''
          UPDATE follow_up_items
          SET text = ?, status = ?, owner = ?, due_at = ?,
              updated_at = ?, version = version + 1
          WHERE id = ? AND version = ?
        ''',
          [
            text,
            status,
            owner,
            dueAt?.toUtc().toIso8601String(),
            updatedAt.toUtc().toIso8601String(),
            id,
            expectedVersion,
          ],
        );
        if (db.updatedRows != 1) {
          throw const StorageFailure(
            'The item changed or was removed. Refresh before saving again.',
          );
        }
      } on StorageFailure {
        rethrow;
      } catch (_) {
        throw const StorageFailure('Could not save the item. Try again.');
      } finally {
        _closeDatabase(db);
      }
    });
  }

  /// Lists items in stable ID order without loading an unbounded history.
  Future<FollowUpItemPage> listFollowUpItems(
    FollowUpKind kind, {
    required int limit,
    String? afterId,
  }) async {
    if (limit < 1 || limit > 25) {
      throw const StorageFailure('Choose between 1 and 25 items per page.');
    }
    final path = _path;
    final key = _key;
    final rows = await Isolate.run(() {
      final db = _openDatabase(path, key);
      var inTransaction = false;
      try {
        db.execute('BEGIN');
        inTransaction = true;
        if (afterId != null &&
            db.select(
              'SELECT 1 FROM follow_up_items WHERE kind = ? AND id = ?',
              [kind.name, afterId],
            ).isEmpty) {
          throw const StorageFailure(
            'The item list changed. Refresh and try again.',
          );
        }
        final result = db
            .select(
              '''
          SELECT id, kind, text, status, owner, due_at, version, created_at, updated_at
          FROM follow_up_items
          WHERE kind = ? AND (? IS NULL OR id > ?)
          ORDER BY id LIMIT ?
        ''',
              [kind.name, afterId, afterId, limit + 1],
            )
            .map((row) => row.values.toList())
            .toList();
        db.execute('COMMIT');
        inTransaction = false;
        return result;
      } on StorageFailure {
        if (inTransaction && !_rollback(db)) {
          throw const StorageFailure(_rollbackFailed);
        }
        rethrow;
      } catch (_) {
        throw StorageFailure(
          !inTransaction || _rollback(db)
              ? 'Could not read the items. Try again.'
              : _rollbackFailed,
        );
      } finally {
        _closeDatabase(db);
      }
    });
    try {
      final items = rows.take(limit).map(_followUpItemFromRow).toList();
      return FollowUpItemPage(
        items: List.unmodifiable(items),
        nextAfterId: rows.length > limit ? items.last.id : null,
      );
    } catch (_) {
      throw const StorageFailure(
        'Stored item data is unreadable. Data was not changed.',
      );
    }
  }

  /// Links a user-owned item to a current source without generating a suggestion.
  ///
  /// Returns the current version; attaching an identical source is a no-op.
  Future<int> addFollowUpItemSource({
    required String itemId,
    required int expectedVersion,
    required SourceReference reference,
    required DateTime updatedAt,
  }) async {
    if (reference.quote.length > 4096) {
      throw const StorageFailure('Choose a shorter source quotation.');
    }
    final path = _path;
    final key = _key;
    return Isolate.run(() {
      final db = _openDatabase(path, key);
      var inTransaction = false;
      try {
        db.execute('BEGIN IMMEDIATE');
        inTransaction = true;
        final item = db.select(
          'SELECT version FROM follow_up_items WHERE id = ?',
          [itemId],
        );
        if (item.isEmpty || item.single['version'] != expectedVersion) {
          throw const StorageFailure(
            'The item changed or was removed. Refresh before linking a source.',
          );
        }
        if (_checkStoredSource(db, reference) != SourceMatch.matching) {
          throw const StorageFailure(
            'The source changed or is unavailable. Refresh before linking it.',
          );
        }
        final duplicate = db.select(
          '''
          SELECT 1 FROM follow_up_item_sources
          WHERE item_id = ? AND meeting_id = ? AND revision_id = ?
            AND segment_id = ? AND start_offset = ? AND end_offset = ?
            AND quote = ? AND detached = 0
          LIMIT 1
        ''',
          [
            itemId,
            reference.meetingId,
            reference.revisionId,
            reference.segmentId,
            reference.startOffset,
            reference.endOffset,
            reference.quote,
          ],
        );
        if (duplicate.isNotEmpty) {
          db.execute('COMMIT');
          inTransaction = false;
          return expectedVersion;
        }
        final positions = db.select(
          'SELECT COUNT(*) AS count, COALESCE(MAX(position), -1) + 1 AS next '
          'FROM follow_up_item_sources WHERE item_id = ?',
          [itemId],
        ).single;
        if ((positions['count'] as int) >= 64) {
          throw const StorageFailure('Use at most 64 sources per item.');
        }
        db.execute(
          '''
          INSERT INTO follow_up_item_sources
            (item_id, position, meeting_id, revision_id, segment_id,
             start_offset, end_offset, quote, detached)
          VALUES (?, ?, ?, ?, ?, ?, ?, ?, 0)
        ''',
          [
            itemId,
            positions['next'],
            reference.meetingId,
            reference.revisionId,
            reference.segmentId,
            reference.startOffset,
            reference.endOffset,
            reference.quote,
          ],
        );
        db.execute(
          'UPDATE follow_up_items SET version = version + 1, updated_at = ? '
          'WHERE id = ? AND version = ?',
          [updatedAt.toUtc().toIso8601String(), itemId, expectedVersion],
        );
        if (db.updatedRows != 1) {
          throw const StorageFailure(
            'The item changed. Refresh before linking a source.',
          );
        }
        db.execute('COMMIT');
        inTransaction = false;
        return expectedVersion + 1;
      } on StorageFailure {
        if (inTransaction && !_rollback(db)) {
          throw const StorageFailure(_rollbackFailed);
        }
        rethrow;
      } catch (_) {
        throw StorageFailure(
          !inTransaction || _rollback(db)
              ? 'Could not link the source. Existing data was preserved.'
              : _rollbackFailed,
        );
      } finally {
        _closeDatabase(db);
      }
    });
  }

  /// Lists direct item sources; callers must check currentness before display.
  Future<FollowUpSourcePage> listFollowUpItemSources(
    String itemId, {
    required int limit,
    int? afterPosition,
  }) async {
    if (limit < 1 || limit > 25) {
      throw const StorageFailure('Choose between 1 and 25 sources per page.');
    }
    if (afterPosition != null && afterPosition < 0) {
      throw const StorageFailure('The source cursor is invalid. Refresh.');
    }
    final path = _path;
    final key = _key;
    final rows = await Isolate.run(() {
      final db = _openDatabase(path, key);
      var inTransaction = false;
      try {
        db.execute('BEGIN');
        inTransaction = true;
        if (db.select('SELECT 1 FROM follow_up_items WHERE id = ?', [
          itemId,
        ]).isEmpty) {
          throw const StorageFailure(
            'The item was removed. Refresh and try again.',
          );
        }
        if (afterPosition != null &&
            db.select(
              'SELECT 1 FROM follow_up_item_sources WHERE item_id = ? AND position = ?',
              [itemId, afterPosition],
            ).isEmpty) {
          throw const StorageFailure(
            'The source list changed. Refresh and try again.',
          );
        }
        final result = db
            .select(
              '''
          SELECT meeting_id, revision_id, segment_id, start_offset, end_offset,
                 quote, detached, position
          FROM follow_up_item_sources
          WHERE item_id = ? AND (? IS NULL OR position > ?)
          ORDER BY position LIMIT ?
        ''',
              [itemId, afterPosition, afterPosition, limit + 1],
            )
            .map((row) => row.values.toList())
            .toList();
        db.execute('COMMIT');
        inTransaction = false;
        return result;
      } on StorageFailure {
        if (inTransaction && !_rollback(db)) {
          throw const StorageFailure(_rollbackFailed);
        }
        rethrow;
      } catch (_) {
        throw StorageFailure(
          !inTransaction || _rollback(db)
              ? 'Could not read the sources. Try again.'
              : _rollbackFailed,
        );
      } finally {
        _closeDatabase(db);
      }
    });
    try {
      final sources = rows.take(limit).map((row) {
        return FollowUpSourceEntry(
          position: row[7] as int,
          source: _followUpSourceFromRow(row),
        );
      }).toList();
      return FollowUpSourcePage(
        sources: List.unmodifiable(sources),
        nextAfterPosition: rows.length > limit ? sources.last.position : null,
      );
    } catch (_) {
      throw const StorageFailure(
        'Stored source data is unreadable. Data was not changed.',
      );
    }
  }

  /// Saves a suggestion and its source correspondence without changing user edits.
  Future<void> appendFollowUpSuggestion(FollowUpSuggestion suggestion) async {
    if (suggestion.modelId.isEmpty) {
      throw const StorageFailure('A generated suggestion needs a model ID.');
    }
    if (suggestion.sources.length > 64) {
      throw const StorageFailure('Use at most 64 sources per suggestion.');
    }
    final references = <SourceReference>[];
    for (final source in suggestion.sources) {
      final reference = source.reference;
      if (source.detached || reference == null) {
        throw const StorageFailure(
          'A new suggestion cannot start with a detached source.',
        );
      }
      if (reference.quote.length > 4096) {
        throw const StorageFailure('Choose a shorter source quotation.');
      }
      references.add(reference);
    }
    final path = _path;
    final key = _key;
    await Isolate.run(() {
      final db = _openDatabase(path, key);
      var inTransaction = false;
      try {
        db.execute('BEGIN IMMEDIATE');
        inTransaction = true;
        if (db.select('SELECT 1 FROM follow_up_items WHERE id = ?', [
          suggestion.itemId,
        ]).isEmpty) {
          throw const StorageFailure(
            'The item was removed. Refresh and try again.',
          );
        }
        for (final reference in references) {
          if (_checkStoredSource(db, reference) != SourceMatch.matching) {
            throw const StorageFailure(
              'A source changed or is unavailable. Refresh before saving the suggestion.',
            );
          }
        }
        db.execute(
          '''
          INSERT INTO follow_up_suggestions
            (id, item_id, text, model_id, owner, due_at, created_at)
          VALUES (?, ?, ?, ?, ?, ?, ?)
        ''',
          [
            suggestion.id,
            suggestion.itemId,
            suggestion.text,
            suggestion.modelId,
            suggestion.owner,
            suggestion.dueAt?.toUtc().toIso8601String(),
            suggestion.createdAt.toUtc().toIso8601String(),
          ],
        );
        for (var index = 0; index < references.length; index++) {
          final reference = references[index];
          db.execute(
            '''
            INSERT INTO follow_up_sources
              (suggestion_id, position, meeting_id, revision_id, segment_id,
               start_offset, end_offset, quote, detached)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, 0)
          ''',
            [
              suggestion.id,
              index,
              reference.meetingId,
              reference.revisionId,
              reference.segmentId,
              reference.startOffset,
              reference.endOffset,
              reference.quote,
            ],
          );
        }
        db.execute('COMMIT');
        inTransaction = false;
      } on StorageFailure {
        if (inTransaction && !_rollback(db)) {
          throw const StorageFailure(_rollbackFailed);
        }
        rethrow;
      } catch (_) {
        throw StorageFailure(
          !inTransaction || _rollback(db)
              ? 'Could not save the suggestion. Existing data was preserved.'
              : _rollbackFailed,
        );
      } finally {
        _closeDatabase(db);
      }
    });
  }

  /// Lists immutable suggestions separately from user-owned content.
  Future<FollowUpSuggestionPage> listFollowUpSuggestions(
    String itemId, {
    required int limit,
    String? afterId,
  }) async {
    if (limit < 1 || limit > 25) {
      throw const StorageFailure(
        'Choose between 1 and 25 suggestions per page.',
      );
    }
    final path = _path;
    final key = _key;
    final records = await Isolate.run(() {
      final db = _openDatabase(path, key);
      var inTransaction = false;
      try {
        db.execute('BEGIN');
        inTransaction = true;
        if (db.select('SELECT 1 FROM follow_up_items WHERE id = ?', [
          itemId,
        ]).isEmpty) {
          throw const StorageFailure(
            'The item was removed. Refresh and try again.',
          );
        }
        if (afterId != null &&
            db.select(
              'SELECT 1 FROM follow_up_suggestions WHERE item_id = ? AND id = ?',
              [itemId, afterId],
            ).isEmpty) {
          throw const StorageFailure(
            'The suggestion list changed. Refresh and try again.',
          );
        }
        final suggestions = db.select(
          '''
          SELECT id, item_id, text, model_id, owner, due_at, created_at
          FROM follow_up_suggestions
          WHERE item_id = ? AND (? IS NULL OR id > ?)
          ORDER BY id LIMIT ?
        ''',
          [itemId, afterId, afterId, limit + 1],
        );
        final result = suggestions.map((row) {
          final fields = row.values.toList();
          final sources = db
              .select(
                '''
            SELECT meeting_id, revision_id, segment_id, start_offset, end_offset, quote, detached
            FROM follow_up_sources WHERE suggestion_id = ? ORDER BY position
          ''',
                [row['id']],
              )
              .map((source) => source.values.toList())
              .toList();
          return [fields, sources];
        }).toList();
        db.execute('COMMIT');
        inTransaction = false;
        return result;
      } on StorageFailure {
        if (inTransaction && !_rollback(db)) {
          throw const StorageFailure(_rollbackFailed);
        }
        rethrow;
      } catch (_) {
        throw StorageFailure(
          !inTransaction || _rollback(db)
              ? 'Could not read the suggestions. Try again.'
              : _rollbackFailed,
        );
      } finally {
        _closeDatabase(db);
      }
    });
    try {
      final suggestions = records.take(limit).map((record) {
        final row = record[0];
        final sources = (record[1] as List<List<Object?>>)
            .map(_followUpSourceFromRow)
            .toList();
        final due = row[5] as String?;
        return FollowUpSuggestion(
          id: row[0] as String,
          itemId: row[1] as String,
          text: row[2] as String,
          modelId: row[3] as String,
          owner: row[4] as String?,
          dueAt: due == null ? null : DateTime.parse(due),
          createdAt: DateTime.parse(row[6] as String),
          sources: List.unmodifiable(sources),
        );
      }).toList();
      return FollowUpSuggestionPage(
        suggestions: List.unmodifiable(suggestions),
        nextAfterId: records.length > limit ? suggestions.last.id : null,
      );
    } catch (_) {
      throw const StorageFailure(
        'Stored suggestion data is unreadable. Data was not changed.',
      );
    }
  }

  /// Shows affected user items before a meeting deletion is considered.
  ///
  /// This is a preview, not authorization; deletion must recheck references
  /// within its own transaction after the user chooses how to handle them.
  Future<MeetingFollowUpImpactPage> meetingFollowUpImpact(
    String meetingId, {
    required int limit,
    String? afterId,
  }) async {
    if (limit < 1 || limit > 25) {
      throw const StorageFailure('Choose between 1 and 25 items per page.');
    }
    final path = _path;
    final key = _key;
    final rows = await Isolate.run(() {
      final db = _openDatabase(path, key);
      var inTransaction = false;
      try {
        db.execute('BEGIN');
        inTransaction = true;
        if (db.select('SELECT 1 FROM meetings WHERE id = ?', [
          meetingId,
        ]).isEmpty) {
          throw const StorageFailure(
            'The meeting was removed. Refresh and try again.',
          );
        }
        if (afterId != null &&
            db
                .select(
                  '''
              SELECT 1 FROM follow_up_items AS item
                  WHERE item.id = ? AND (
                    EXISTS (
                      SELECT 1 FROM follow_up_item_sources AS source
                      WHERE source.item_id = item.id AND source.meeting_id = ?
                    ) OR EXISTS (
                      SELECT 1 FROM follow_up_suggestions AS suggestion
                      JOIN follow_up_sources AS source ON source.suggestion_id = suggestion.id
                      WHERE suggestion.item_id = item.id AND source.meeting_id = ?
                    )
                  )
            ''',
                  [afterId, meetingId, meetingId],
                )
                .isEmpty) {
          throw const StorageFailure(
            'The affected-item list changed. Refresh and try again.',
          );
        }
        final result = db
            .select(
              '''
              WITH affected(item_id) AS (
                SELECT item_id FROM follow_up_item_sources WHERE meeting_id = ?
                UNION ALL
                SELECT suggestion.item_id FROM follow_up_sources AS source
                JOIN follow_up_suggestions AS suggestion ON suggestion.id = source.suggestion_id
                WHERE source.meeting_id = ?
              )
              SELECT item.id, item.kind, item.text, item.status, item.owner,
                     item.due_at, item.version, item.created_at, item.updated_at,
                     COUNT(*) AS source_count
              FROM affected
              JOIN follow_up_items AS item ON item.id = affected.item_id
              WHERE (? IS NULL OR item.id > ?)
              GROUP BY item.id
              ORDER BY item.id LIMIT ?
            ''',
              [meetingId, meetingId, afterId, afterId, limit + 1],
            )
            .map((row) => row.values.toList())
            .toList();
        db.execute('COMMIT');
        inTransaction = false;
        return result;
      } on StorageFailure {
        if (inTransaction && !_rollback(db)) {
          throw const StorageFailure(_rollbackFailed);
        }
        rethrow;
      } catch (_) {
        throw StorageFailure(
          !inTransaction || _rollback(db)
              ? 'Could not inspect affected items. Try again.'
              : _rollbackFailed,
        );
      } finally {
        _closeDatabase(db);
      }
    });
    try {
      final items = rows.take(limit).map((row) {
        return MeetingFollowUpImpact(
          item: _followUpItemFromRow(row),
          sourceCount: row[9] as int,
        );
      }).toList();
      return MeetingFollowUpImpactPage(
        items: List.unmodifiable(items),
        nextAfterId: rows.length > limit ? items.last.item.id : null,
      );
    } catch (_) {
      throw const StorageFailure(
        'Stored item data is unreadable. Data was not changed.',
      );
    }
  }

  /// Read-only counts for [deleteMeetingAudio] and [deleteMeeting]; not
  /// authorization, since rows can change before the caller acts on it.
  Future<MeetingDeletionPlan> planMeetingDeletion(String meetingId) async {
    final path = _path;
    final key = _key;
    final counts = await Isolate.run(() {
      final db = _openDatabase(path, key);
      var inTransaction = false;
      try {
        db.execute('BEGIN');
        inTransaction = true;
        if (db.select('SELECT 1 FROM meetings WHERE id = ?', [
          meetingId,
        ]).isEmpty) {
          throw const StorageFailure(
            'The meeting was removed. Refresh and try again.',
          );
        }
        final audioAssetCount =
            db
                    .select(
                      'SELECT COUNT(*) FROM audio_assets WHERE meeting_id = ?',
                      [meetingId],
                    )
                    .single
                    .values
                    .single
                as int;
        final transcriptRevisionCount =
            db
                    .select(
                      'SELECT COUNT(*) FROM transcript_revisions WHERE meeting_id = ?',
                      [meetingId],
                    )
                    .single
                    .values
                    .single
                as int;
        final transcriptSegmentCount =
            db
                    .select(
                      '''
              SELECT COUNT(*) FROM transcript_segments AS segment
              JOIN transcript_revisions AS revision
                ON revision.id = segment.revision_id
              WHERE revision.meeting_id = ?
            ''',
                      [meetingId],
                    )
                    .single
                    .values
                    .single
                as int;
        db.execute('COMMIT');
        inTransaction = false;
        return (
          audioAssetCount: audioAssetCount,
          transcriptRevisionCount: transcriptRevisionCount,
          transcriptSegmentCount: transcriptSegmentCount,
        );
      } on StorageFailure {
        if (inTransaction && !_rollback(db)) {
          throw const StorageFailure(_rollbackFailed);
        }
        rethrow;
      } catch (_) {
        throw StorageFailure(
          !inTransaction || _rollback(db)
              ? 'Could not plan the deletion. Try again.'
              : _rollbackFailed,
        );
      } finally {
        _closeDatabase(db);
      }
    });
    final affected = await meetingFollowUpImpact(meetingId, limit: 25);
    return MeetingDeletionPlan(
      meetingId: meetingId,
      audioAssetCount: counts.audioAssetCount,
      transcriptRevisionCount: counts.transcriptRevisionCount,
      transcriptSegmentCount: counts.transcriptSegmentCount,
      affectedFollowUpItems: affected,
    );
  }

  /// Removes a meeting's audio only: registrations and their separate
  /// per-asset encrypted files. Transcripts, notes, labels and commitments
  /// are kept untouched.
  ///
  /// Registrations are removed in one transaction; files are deleted only
  /// after that transaction commits, so a crash before commit leaves both
  /// the registration and file intact for retry, and a crash after commit
  /// leaves at most an orphaned file, never a registration pointing at a
  /// missing one. An already-missing file is treated as already deleted.
  /// This does not erase WAL frames, OS-level caches, or any backup or
  /// snapshot that already captured the file; those are not securely
  /// erased by this method.
  Future<void> deleteMeetingAudio(String meetingId) async {
    final path = _path;
    final key = _key;
    final assetIds = await Isolate.run(() {
      final db = _openDatabase(path, key);
      var inTransaction = false;
      try {
        db.execute('BEGIN IMMEDIATE');
        inTransaction = true;
        if (db.select('SELECT 1 FROM meetings WHERE id = ?', [
          meetingId,
        ]).isEmpty) {
          throw const StorageFailure(
            'The meeting was removed. Refresh and try again.',
          );
        }
        final ids = db
            .select('SELECT id FROM audio_assets WHERE meeting_id = ?', [
              meetingId,
            ])
            .map((row) => row.values.single as String)
            .toList();
        if (ids.isNotEmpty) {
          final placeholders = List.filled(ids.length, '?').join(',');
          db.execute(
            'DELETE FROM dictation_transcripts WHERE asset_id IN ($placeholders)',
            ids,
          );
          db.execute('DELETE FROM audio_assets WHERE meeting_id = ?', [
            meetingId,
          ]);
        }
        db.execute('COMMIT');
        inTransaction = false;
        return ids;
      } on StorageFailure {
        if (inTransaction && !_rollback(db)) {
          throw const StorageFailure(_rollbackFailed);
        }
        rethrow;
      } catch (_) {
        throw StorageFailure(
          !inTransaction || _rollback(db)
              ? 'Could not remove the audio registrations. Try again.'
              : _rollbackFailed,
        );
      } finally {
        _closeDatabase(db);
      }
    });
    await _deleteAudioAssetFiles(assetIds);
  }

  /// Deletes one standalone dictation: its transcript text and its audio.
  /// Only microphone audio that belongs to no meeting qualifies. As with
  /// [deleteMeetingAudio], files go only after the database commits and
  /// backups or caches are not securely erased.
  Future<void> deleteDictationAsset(String assetId) async {
    final path = _path;
    final key = _key;
    await Isolate.run(() {
      final db = _openDatabase(path, key);
      var inTransaction = false;
      try {
        db.execute('BEGIN IMMEDIATE');
        inTransaction = true;
        final rows = db.select(
          'SELECT 1 FROM audio_assets WHERE id = ? AND meeting_id IS NULL '
          'AND source_kind = ?',
          [assetId, AudioSourceKind.microphone],
        );
        if (rows.isEmpty) {
          throw const StorageFailure(
            'This dictation was already removed. Refresh and try again.',
          );
        }
        db.execute('DELETE FROM dictation_transcripts WHERE asset_id = ?', [
          assetId,
        ]);
        db.execute('DELETE FROM audio_assets WHERE id = ?', [assetId]);
        db.execute('COMMIT');
        inTransaction = false;
      } on StorageFailure {
        if (inTransaction && !_rollback(db)) {
          throw const StorageFailure(_rollbackFailed);
        }
        rethrow;
      } catch (_) {
        throw StorageFailure(
          !inTransaction || _rollback(db)
              ? 'Could not delete the dictation. Try again.'
              : _rollbackFailed,
        );
      } finally {
        _closeDatabase(db);
      }
    });
    await _deleteAudioAssetFiles([assetId]);
  }

  /// Removes a meeting entirely: its audio, transcripts (revisions,
  /// segments, and their FTS index rows via the existing triggers), notes,
  /// and the meeting row.
  ///
  /// [choices] must name a [FollowUpDeletionChoice] for every follow-up
  /// item currently affected by this meeting (see [meetingFollowUpImpact]);
  /// a missing choice throws rather than defaulting, because deleting or
  /// detaching a user's item is never implicit. The affected set is
  /// recomputed inside this transaction, since the preview from
  /// [planMeetingDeletion] is not authorization and rows can change before
  /// the caller acts. For `keepDetached`, only the sources that cite this
  /// meeting are detached (marked `detached = 1` with their identifiers and
  /// quotation set to null, matching how detached sources are read
  /// elsewhere); the item's other sources are untouched. For `deleteItem`,
  /// the follow-up item and its suggestions are removed outright via
  /// existing cascades.
  ///
  /// As with [deleteMeetingAudio], audio files are deleted only after the
  /// database transaction commits, missing files are tolerated, and this
  /// does not securely erase WAL frames, OS caches, or backups/snapshots
  /// that already captured the data.
  Future<void> deleteMeeting(
    String meetingId, {
    required Map<String, FollowUpDeletionChoice> choices,
  }) async {
    final path = _path;
    final key = _key;
    final assetIds = await Isolate.run(() {
      final db = _openDatabase(path, key);
      var inTransaction = false;
      try {
        db.execute('BEGIN IMMEDIATE');
        inTransaction = true;
        if (db.select('SELECT 1 FROM meetings WHERE id = ?', [
          meetingId,
        ]).isEmpty) {
          throw const StorageFailure(
            'The meeting was removed. Refresh and try again.',
          );
        }
        final affected = db
            .select(
              '''
              SELECT DISTINCT item_id FROM (
                SELECT item_id FROM follow_up_item_sources WHERE meeting_id = ?
                UNION ALL
                SELECT suggestion.item_id FROM follow_up_sources AS source
                JOIN follow_up_suggestions AS suggestion
                  ON suggestion.id = source.suggestion_id
                WHERE source.meeting_id = ?
              )
            ''',
              [meetingId, meetingId],
            )
            .map((row) => row.values.single as String)
            .toSet();
        final missing = affected.difference(choices.keys.toSet());
        if (missing.isNotEmpty) {
          throw StorageFailure(
            'Choose how to handle every affected follow-up item before '
            'deleting this meeting: ${missing.join(', ')}.',
          );
        }
        for (final itemId in affected) {
          if (choices[itemId]! == FollowUpDeletionChoice.deleteItem) {
            db.execute('DELETE FROM follow_up_items WHERE id = ?', [itemId]);
            continue;
          }
          db.execute(
            '''
            UPDATE follow_up_item_sources
            SET detached = 1, meeting_id = NULL, revision_id = NULL,
                segment_id = NULL, start_offset = NULL, end_offset = NULL,
                quote = NULL
            WHERE item_id = ? AND meeting_id = ?
          ''',
            [itemId, meetingId],
          );
          db.execute(
            '''
            UPDATE follow_up_sources
            SET detached = 1, meeting_id = NULL, revision_id = NULL,
                segment_id = NULL, start_offset = NULL, end_offset = NULL,
                quote = NULL
            WHERE meeting_id = ? AND suggestion_id IN (
              SELECT id FROM follow_up_suggestions WHERE item_id = ?
            )
          ''',
            [meetingId, itemId],
          );
        }
        final ids = db
            .select('SELECT id FROM audio_assets WHERE meeting_id = ?', [
              meetingId,
            ])
            .map((row) => row.values.single as String)
            .toList();
        if (ids.isNotEmpty) {
          final placeholders = List.filled(ids.length, '?').join(',');
          db.execute(
            'DELETE FROM dictation_transcripts WHERE asset_id IN ($placeholders)',
            ids,
          );
          db.execute('DELETE FROM audio_assets WHERE meeting_id = ?', [
            meetingId,
          ]);
        }
        db.execute('DELETE FROM meetings WHERE id = ?', [meetingId]);
        db.execute('COMMIT');
        inTransaction = false;
        return ids;
      } on StorageFailure {
        if (inTransaction && !_rollback(db)) {
          throw const StorageFailure(_rollbackFailed);
        }
        rethrow;
      } catch (_) {
        throw StorageFailure(
          !inTransaction || _rollback(db)
              ? 'Could not delete the meeting. Try again.'
              : _rollbackFailed,
        );
      } finally {
        _closeDatabase(db);
      }
    });
    await _deleteAudioAssetFiles(assetIds);
  }

  /// Deletes each asset's encrypted file and any WAL/journal/shared-memory
  /// sidecar left beside it, tolerating files that are already missing.
  /// Call only after the owning database transaction has committed.
  ///
  /// This does not securely erase WAL frames that SQLCipher already
  /// checkpointed elsewhere, OS-level filesystem caches, or any backup or
  /// snapshot that already copied the file.
  Future<void> _deleteAudioAssetFiles(List<String> assetIds) async {
    if (assetIds.isEmpty) return;
    final path = _path;
    final unconfirmed = <String>[];
    for (final id in assetIds) {
      final base = _audioPath(path, id);
      var confirmed = true;
      for (final suffix in const ['', '-wal', '-journal', '-shm']) {
        final file = File('$base$suffix');
        try {
          if (await file.exists()) {
            await file.delete();
          }
        } catch (_) {
          confirmed = false;
        }
      }
      if (!confirmed) unconfirmed.add(id);
    }
    if (unconfirmed.isNotEmpty) {
      throw StorageFailure(
        'The database was updated, but these audio files could not be '
        'confirmed deleted and may remain on disk: '
        '${unconfirmed.join(', ')}. Retry deletion or remove them manually.',
      );
    }
  }

  /// New transcriptions cannot replace an existing revision without review.
  Future<TranscriptRevisionDisposition> appendTranscriptRevision({
    required String meetingId,
    required String revisionId,
    required String modelId,
    required DateTime createdAt,
    required List<TranscriptSegment> segments,
  }) async {
    if (segments.any((segment) => !segment.hasValidRange)) {
      throw const StorageFailure(
        'The transcript contains invalid timestamps. Review the recording and try again.',
      );
    }
    if (segments.map((segment) => segment.id).toSet().length !=
        segments.length) {
      throw const StorageFailure(
        'The transcript contains duplicate segment IDs. Review the transcript and try again.',
      );
    }
    final path = _path;
    final key = _key;
    final created = createdAt.toUtc().toIso8601String();
    final values = segments.map((segment) => segment.toJson()).toList();
    return Isolate.run(() {
      final db = _openDatabase(path, key);
      var inTransaction = false;
      try {
        db.execute('BEGIN IMMEDIATE');
        inTransaction = true;
        db.execute(
          'INSERT INTO transcript_revisions (id, meeting_id, model_id, created_at) VALUES (?, ?, ?, ?)',
          [revisionId, meetingId, modelId, created],
        );
        for (final segment in values) {
          db.execute(
            'INSERT INTO transcript_segments (revision_id, id, start_ms, end_ms, text, speaker) VALUES (?, ?, ?, ?, ?, ?)',
            [
              revisionId,
              segment['id'],
              segment['start_ms'],
              segment['end_ms'],
              segment['text'],
              segment['speaker'],
            ],
          );
        }
        db.execute(
          '''
          INSERT INTO current_transcript_revisions (meeting_id, revision_id)
          VALUES (?, ?)
          ON CONFLICT(meeting_id) DO NOTHING
        ''',
          [meetingId, revisionId],
        );
        final selected = db.updatedRows == 1;
        db.execute('COMMIT');
        inTransaction = false;
        return selected
            ? TranscriptRevisionDisposition.current
            : TranscriptRevisionDisposition.pendingReview;
      } catch (_) {
        throw StorageFailure(
          !inTransaction || _rollback(db)
              ? 'Could not save the transcript revision. Existing data was preserved.'
              : _rollbackFailed,
        );
      } finally {
        _closeDatabase(db);
      }
    });
  }

  /// Promotes a reviewed revision only if the current revision is unchanged.
  Future<void> acceptTranscriptRevision({
    required String meetingId,
    required String expectedRevisionId,
    required String revisionId,
  }) async {
    final path = _path;
    final key = _key;
    await Isolate.run(() {
      final db = _openDatabase(path, key);
      var inTransaction = false;
      try {
        db.execute('BEGIN IMMEDIATE');
        inTransaction = true;
        final target = db.select(
          'SELECT 1 FROM transcript_revisions WHERE meeting_id = ? AND id = ?',
          [meetingId, revisionId],
        );
        if (target.isEmpty) {
          throw const StorageFailure(
            'The selected transcript revision is unavailable. Refresh and try again.',
          );
        }
        db.execute(
          'UPDATE current_transcript_revisions SET revision_id = ? '
          'WHERE meeting_id = ? AND revision_id = ?',
          [revisionId, meetingId, expectedRevisionId],
        );
        if (db.updatedRows != 1) {
          throw const StorageFailure(
            'The transcript changed. Refresh it before accepting a revision.',
          );
        }
        db.execute('COMMIT');
        inTransaction = false;
      } on StorageFailure {
        if (inTransaction && !_rollback(db)) {
          throw const StorageFailure(_rollbackFailed);
        }
        rethrow;
      } catch (_) {
        throw StorageFailure(
          !inTransaction || _rollback(db)
              ? 'Could not accept the transcript revision. Existing data was preserved.'
              : _rollbackFailed,
        );
      } finally {
        _closeDatabase(db);
      }
    });
  }

  /// Returns the most recently saved transcript revision, including an empty one.
  Future<TranscriptRevision?> readCurrentTranscript(String meetingId) =>
      _readTranscript(meetingId);

  /// Reads a particular immutable revision belonging to the specified meeting.
  Future<TranscriptRevision?> readTranscriptRevision(
    String meetingId,
    String revisionId,
  ) => _readTranscript(meetingId, revisionId: revisionId);

  /// Lists revision history by UTC timestamp and ID, with an explicit continuation.
  Future<TranscriptRevisionPage> listTranscriptRevisions(
    String meetingId, {
    required int limit,
    String? beforeRevisionId,
  }) async {
    if (limit < 1 || limit > 100) {
      throw const StorageFailure(
        'Choose between 1 and 100 revisions per page.',
      );
    }
    final path = _path;
    final key = _key;
    final rows = await Isolate.run(() {
      final db = _openDatabase(path, key);
      try {
        // Dart omits trailing microseconds when zero; pad them for lexical ordering.
        const timeKey =
            "substr(replace(r.created_at, 'Z', '') || '000000', "
            "1, instr(r.created_at, '.') + 6)";
        var predicate = '';
        final arguments = <Object?>[meetingId];
        if (beforeRevisionId != null) {
          final anchor = db.select(
            'SELECT $timeKey AS time_key FROM transcript_revisions AS r '
            'WHERE r.meeting_id = ? AND r.id = ?',
            [meetingId, beforeRevisionId],
          );
          if (anchor.isEmpty) {
            throw const StorageFailure(
              'The revision history changed. Refresh and try again.',
            );
          }
          predicate = 'AND ($timeKey < ? OR ($timeKey = ? AND r.id < ?))';
          arguments.addAll([
            anchor.single['time_key'],
            anchor.single['time_key'],
            beforeRevisionId,
          ]);
        }
        arguments.add(limit + 1);
        return db
            .select('''
          SELECT r.id, r.model_id, r.created_at,
                 CASE WHEN current.revision_id = r.id THEN 1 ELSE 0 END
          FROM transcript_revisions AS r
          LEFT JOIN current_transcript_revisions AS current
            ON current.meeting_id = r.meeting_id
          WHERE r.meeting_id = ? $predicate
          ORDER BY $timeKey DESC, r.id DESC
          LIMIT ?
        ''', arguments)
            .map((row) => row.values.toList())
            .toList();
      } on StorageFailure {
        rethrow;
      } catch (_) {
        throw const StorageFailure(
          'Could not read transcript history. Try again.',
        );
      } finally {
        _closeDatabase(db);
      }
    });
    try {
      final revisions = rows.take(limit).map((row) {
        return TranscriptRevisionSummary(
          id: row[0] as String,
          modelId: row[1] as String,
          createdAt: DateTime.parse(row[2] as String),
          isCurrent: (row[3] as int) == 1,
        );
      }).toList();
      return TranscriptRevisionPage(
        revisions: List.unmodifiable(revisions),
        nextBeforeRevisionId: rows.length > limit ? revisions.last.id : null,
      );
    } catch (_) {
      throw const StorageFailure(
        'Stored transcript history is unreadable. Data was not changed.',
      );
    }
  }

  Future<TranscriptRevision?> _readTranscript(
    String meetingId, {
    String? revisionId,
  }) async {
    final path = _path;
    final key = _key;
    final predicate = revisionId == null
        ? 'r.id = (SELECT revision_id FROM current_transcript_revisions '
              'WHERE meeting_id = ?)'
        : 'r.meeting_id = ? AND r.id = ?';
    final arguments = revisionId == null
        ? [meetingId]
        : [meetingId, revisionId];
    final rows = await Isolate.run(() {
      final db = _openDatabase(path, key);
      try {
        return db
            .select('''
          SELECT r.id AS revision_id, r.meeting_id, r.model_id, r.created_at,
                 s.id AS segment_id, s.text, s.start_ms, s.end_ms, s.speaker
          FROM transcript_revisions AS r
          LEFT JOIN transcript_segments AS s ON s.revision_id = r.id
          WHERE $predicate
          ORDER BY s.start_ms, s.id
        ''', arguments)
            .map((row) => row.values.toList())
            .toList();
      } catch (_) {
        throw const StorageFailure('Could not read the transcript. Try again.');
      } finally {
        _closeDatabase(db);
      }
    });
    if (rows.isEmpty) return null;
    try {
      final first = rows.first;
      final segments = rows.where((row) => row[4] != null).map((row) {
        final segment = TranscriptSegment(
          id: row[4] as String,
          text: row[5] as String,
          start: Duration(milliseconds: row[6] as int),
          end: Duration(milliseconds: row[7] as int),
          speaker: row[8] as String?,
        );
        if (!segment.hasValidRange) {
          throw const FormatException('Invalid transcript timestamps.');
        }
        return segment;
      }).toList();
      return TranscriptRevision(
        id: first[0] as String,
        meetingId: first[1] as String,
        modelId: first[2] as String,
        createdAt: DateTime.parse(first[3] as String),
        segments: List.unmodifiable(segments),
      );
    } catch (_) {
      throw const StorageFailure(
        'Stored transcript data is unreadable. Data was not changed.',
      );
    }
  }

  /// Saves a label change as a new revision without overwriting source text.
  ///
  /// Returns false without creating a revision if the label is unchanged.
  Future<bool> saveSpeakerLabel({
    required String meetingId,
    required String expectedRevisionId,
    required String newRevisionId,
    required DateTime createdAt,
    required String segmentId,
    required String? speaker,
  }) async {
    final path = _path;
    final key = _key;
    final created = createdAt.toUtc().toIso8601String();
    return Isolate.run(() {
      final db = _openDatabase(path, key);
      var inTransaction = false;
      try {
        db.execute('BEGIN IMMEDIATE');
        inTransaction = true;
        final revisions = db.select(
          'SELECT r.id, r.model_id FROM current_transcript_revisions AS current '
          'JOIN transcript_revisions AS r ON r.id = current.revision_id '
          'WHERE current.meeting_id = ?',
          [meetingId],
        );
        if (revisions.isEmpty || revisions.single['id'] != expectedRevisionId) {
          throw const StorageFailure(
            'The transcript changed. Refresh it before changing the speaker.',
          );
        }
        final segments = db.select(
          'SELECT speaker FROM transcript_segments WHERE revision_id = ? AND id = ?',
          [expectedRevisionId, segmentId],
        );
        if (segments.isEmpty) {
          throw const StorageFailure(
            'The transcript segment is unavailable. Refresh and try again.',
          );
        }
        if (segments.single['speaker'] == speaker) {
          db.execute('COMMIT');
          inTransaction = false;
          return false;
        }
        db.execute(
          'INSERT INTO transcript_revisions (id, meeting_id, model_id, created_at) '
          'VALUES (?, ?, ?, ?)',
          [newRevisionId, meetingId, revisions.single['model_id'], created],
        );
        db.execute(
          '''
          INSERT INTO transcript_segments (revision_id, id, start_ms, end_ms, text, speaker)
          SELECT ?, id, start_ms, end_ms, text,
                 CASE WHEN id = ? THEN ? ELSE speaker END
          FROM transcript_segments WHERE revision_id = ?
        ''',
          [newRevisionId, segmentId, speaker, expectedRevisionId],
        );
        db.execute(
          'UPDATE current_transcript_revisions SET revision_id = ? WHERE meeting_id = ?',
          [newRevisionId, meetingId],
        );
        db.execute('COMMIT');
        inTransaction = false;
        return true;
      } on StorageFailure {
        if (inTransaction && !_rollback(db)) {
          throw const StorageFailure(_rollbackFailed);
        }
        rethrow;
      } catch (_) {
        throw StorageFailure(
          !inTransaction || _rollback(db)
              ? 'Could not save the speaker label. Existing data was preserved.'
              : _rollbackFailed,
        );
      } finally {
        _closeDatabase(db);
      }
    });
  }

  /// Searches only each meeting's most recently saved transcript revision.
  ///
  /// References cover complete segments and establish source correspondence,
  /// not whether a claim is supported by the text.
  Future<List<TranscriptSearchResult>> searchTranscripts(
    String query, {
    required int limit,
  }) async {
    if (limit < 1 || limit > 100) {
      throw const StorageFailure('Choose between 1 and 100 search results.');
    }
    final trimmed = query.trim();
    if (trimmed.isEmpty) return [];
    final terms = trimmed.split(RegExp(r'\s+'));
    if (terms.length > 64) {
      throw const StorageFailure('Use at most 64 search terms.');
    }
    // Quote each term so user text cannot become FTS query syntax.
    final expression = terms
        .map((term) => '"${term.replaceAll('"', '""')}"')
        .join(' OR ');
    final path = _path;
    final key = _key;
    final rows = await Isolate.run(() {
      final db = _openDatabase(path, key);
      try {
        return db
            .select(
              '''
          SELECT m.id, m.title, m.started_at, r.id AS revision_id,
                 s.id AS segment_id, s.text, s.start_ms, s.end_ms, s.speaker
          FROM transcript_search
          JOIN transcript_segments AS s ON s.rowid = transcript_search.rowid
          JOIN transcript_revisions AS r ON r.id = s.revision_id
          JOIN current_transcript_revisions AS current
            ON current.meeting_id = r.meeting_id AND current.revision_id = r.id
          JOIN meetings AS m ON m.id = r.meeting_id
          WHERE transcript_search MATCH ?
          ORDER BY bm25(transcript_search), m.id, s.start_ms, s.id
          LIMIT ?
        ''',
              [expression, limit],
            )
            .map((row) => row.values.toList())
            .toList();
      } catch (_) {
        throw const StorageFailure('Could not search transcripts. Try again.');
      } finally {
        _closeDatabase(db);
      }
    });
    try {
      return rows.map((row) {
        final text = row[5] as String;
        return TranscriptSearchResult(
          meetingTitle: row[1] as String,
          startedAt: DateTime.parse(row[2] as String),
          segmentStart: Duration(milliseconds: row[6] as int),
          segmentEnd: Duration(milliseconds: row[7] as int),
          speaker: row[8] as String?,
          source: SourceReference(
            meetingId: row[0] as String,
            revisionId: row[3] as String,
            segmentId: row[4] as String,
            startOffset: 0,
            endOffset: text.length,
            quote: text,
          ),
        );
      }).toList();
    } catch (_) {
      throw const StorageFailure(
        'Stored transcript data is unreadable. Data was not changed.',
      );
    }
  }

  /// Checks whether a reference still points to an exact current source span.
  Future<SourceMatch> checkCurrentSource(SourceReference reference) async {
    final path = _path;
    final key = _key;
    return Isolate.run(() {
      final db = _openDatabase(path, key);
      try {
        return _checkStoredSource(db, reference);
      } catch (_) {
        throw const StorageFailure(
          'Could not verify the source reference. Try again.',
        );
      } finally {
        _closeDatabase(db);
      }
    });
  }

  /// Adds a personal vocabulary term. The term text must be unique; this
  /// never alters or removes source dictation text.
  Future<void> createVocabularyTerm(VocabularyTerm term) async {
    if (term.version != 0) {
      throw const StorageFailure('A new term must start at version zero.');
    }
    if (term.term.trim().isEmpty) {
      throw const StorageFailure('Enter a term to add.');
    }
    final path = _path;
    final key = _key;
    await Isolate.run(() {
      final db = _openDatabase(path, key);
      try {
        db.execute(
          '''
          INSERT INTO vocabulary_terms
            (id, term, spoken_form, version, created_at, updated_at)
          VALUES (?, ?, ?, ?, ?, ?)
        ''',
          [
            term.id,
            term.term,
            term.spokenForm,
            term.version,
            term.createdAt.toUtc().toIso8601String(),
            term.updatedAt.toUtc().toIso8601String(),
          ],
        );
      } on SqliteException catch (e) {
        if (e.resultCode == 19) {
          throw const StorageFailure(
            'That term is already in your vocabulary.',
          );
        }
        throw const StorageFailure('Could not add the term. Try again.');
      } catch (_) {
        throw const StorageFailure('Could not add the term. Try again.');
      } finally {
        _closeDatabase(db);
      }
    });
  }

  /// Updates a vocabulary term only if no other edit has changed it.
  Future<void> updateVocabularyTerm({
    required String id,
    required int expectedVersion,
    required String term,
    required String? spokenForm,
    required DateTime updatedAt,
  }) async {
    if (term.trim().isEmpty) {
      throw const StorageFailure('Enter a term to save.');
    }
    final path = _path;
    final key = _key;
    await Isolate.run(() {
      final db = _openDatabase(path, key);
      try {
        db.execute(
          '''
          UPDATE vocabulary_terms
          SET term = ?, spoken_form = ?, updated_at = ?, version = version + 1
          WHERE id = ? AND version = ?
        ''',
          [
            term,
            spokenForm,
            updatedAt.toUtc().toIso8601String(),
            id,
            expectedVersion,
          ],
        );
        if (db.updatedRows != 1) {
          throw const StorageFailure(
            'The term changed or was removed. Refresh before saving again.',
          );
        }
      } on StorageFailure {
        rethrow;
      } on SqliteException catch (e) {
        if (e.resultCode == 19) {
          throw const StorageFailure(
            'That term is already in your vocabulary.',
          );
        }
        throw const StorageFailure('Could not save the term. Try again.');
      } catch (_) {
        throw const StorageFailure('Could not save the term. Try again.');
      } finally {
        _closeDatabase(db);
      }
    });
  }

  /// Removes a vocabulary term only if no other edit has changed it.
  Future<void> removeVocabularyTerm({
    required String id,
    required int expectedVersion,
  }) async {
    final path = _path;
    final key = _key;
    await Isolate.run(() {
      final db = _openDatabase(path, key);
      try {
        db.execute(
          'DELETE FROM vocabulary_terms WHERE id = ? AND version = ?',
          [id, expectedVersion],
        );
        if (db.updatedRows != 1) {
          throw const StorageFailure(
            'The term changed or was removed. Refresh and try again.',
          );
        }
      } on StorageFailure {
        rethrow;
      } catch (_) {
        throw const StorageFailure('Could not remove the term. Try again.');
      } finally {
        _closeDatabase(db);
      }
    });
  }

  /// Lists vocabulary terms in stable ID order without loading an unbounded
  /// history.
  Future<VocabularyTermPage> listVocabularyTerms({
    required int limit,
    String? afterId,
  }) async {
    if (limit < 1 || limit > 25) {
      throw const StorageFailure('Choose between 1 and 25 terms per page.');
    }
    final path = _path;
    final key = _key;
    final rows = await Isolate.run(() {
      final db = _openDatabase(path, key);
      var inTransaction = false;
      try {
        db.execute('BEGIN');
        inTransaction = true;
        if (afterId != null &&
            db.select('SELECT 1 FROM vocabulary_terms WHERE id = ?', [
              afterId,
            ]).isEmpty) {
          throw const StorageFailure(
            'The term list changed. Refresh and try again.',
          );
        }
        final result = db
            .select(
              '''
          SELECT id, term, spoken_form, version, created_at, updated_at
          FROM vocabulary_terms
          WHERE ? IS NULL OR id > ?
          ORDER BY id LIMIT ?
        ''',
              [afterId, afterId, limit + 1],
            )
            .map((row) => row.values.toList())
            .toList();
        db.execute('COMMIT');
        inTransaction = false;
        return result;
      } on StorageFailure {
        if (inTransaction && !_rollback(db)) {
          throw const StorageFailure(_rollbackFailed);
        }
        rethrow;
      } catch (_) {
        throw StorageFailure(
          !inTransaction || _rollback(db)
              ? 'Could not read the terms. Try again.'
              : _rollbackFailed,
        );
      } finally {
        _closeDatabase(db);
      }
    });
    try {
      final terms = rows.take(limit).map(_vocabularyTermFromRow).toList();
      return VocabularyTermPage(
        terms: List.unmodifiable(terms),
        nextAfterId: rows.length > limit ? terms.last.id : null,
      );
    } catch (_) {
      throw const StorageFailure(
        'Stored vocabulary data is unreadable. Data was not changed.',
      );
    }
  }

  /// Adds a per-app style preference. The app key must be unique.
  Future<void> createAppStyle(AppStyle style) async {
    if (style.version != 0) {
      throw const StorageFailure('A new style must start at version zero.');
    }
    if (style.appKey.trim().isEmpty) {
      throw const StorageFailure('Name the app to set a style for.');
    }
    final path = _path;
    final key = _key;
    await Isolate.run(() {
      final db = _openDatabase(path, key);
      try {
        db.execute(
          '''
          INSERT INTO app_styles
            (id, app_key, style, note, version, created_at, updated_at)
          VALUES (?, ?, ?, ?, ?, ?, ?)
        ''',
          [
            style.id,
            style.appKey,
            style.style,
            style.note,
            style.version,
            style.createdAt.toUtc().toIso8601String(),
            style.updatedAt.toUtc().toIso8601String(),
          ],
        );
      } on SqliteException catch (e) {
        if (e.resultCode == 19) {
          throw const StorageFailure(
            'That app already has a style preference.',
          );
        }
        throw const StorageFailure('Could not add the app style. Try again.');
      } catch (_) {
        throw const StorageFailure('Could not add the app style. Try again.');
      } finally {
        _closeDatabase(db);
      }
    });
  }

  /// Updates an app style preference only if no other edit has changed it.
  Future<void> updateAppStyle({
    required String id,
    required int expectedVersion,
    required String style,
    required String? note,
    required DateTime updatedAt,
  }) async {
    if (style.trim().isEmpty) {
      throw const StorageFailure('Choose a style to save.');
    }
    final path = _path;
    final key = _key;
    await Isolate.run(() {
      final db = _openDatabase(path, key);
      try {
        db.execute(
          '''
          UPDATE app_styles
          SET style = ?, note = ?, updated_at = ?, version = version + 1
          WHERE id = ? AND version = ?
        ''',
          [
            style,
            note,
            updatedAt.toUtc().toIso8601String(),
            id,
            expectedVersion,
          ],
        );
        if (db.updatedRows != 1) {
          throw const StorageFailure(
            'The style changed or was removed. Refresh before saving again.',
          );
        }
      } on StorageFailure {
        rethrow;
      } catch (_) {
        throw const StorageFailure('Could not save the app style. Try again.');
      } finally {
        _closeDatabase(db);
      }
    });
  }

  /// Removes an app style preference only if no other edit has changed it.
  Future<void> removeAppStyle({
    required String id,
    required int expectedVersion,
  }) async {
    final path = _path;
    final key = _key;
    await Isolate.run(() {
      final db = _openDatabase(path, key);
      try {
        db.execute('DELETE FROM app_styles WHERE id = ? AND version = ?', [
          id,
          expectedVersion,
        ]);
        if (db.updatedRows != 1) {
          throw const StorageFailure(
            'The style changed or was removed. Refresh and try again.',
          );
        }
      } on StorageFailure {
        rethrow;
      } catch (_) {
        throw const StorageFailure(
          'Could not remove the app style. Try again.',
        );
      } finally {
        _closeDatabase(db);
      }
    });
  }

  /// Lists app styles in stable ID order without loading an unbounded
  /// history.
  Future<AppStylePage> listAppStyles({
    required int limit,
    String? afterId,
  }) async {
    if (limit < 1 || limit > 25) {
      throw const StorageFailure('Choose between 1 and 25 styles per page.');
    }
    final path = _path;
    final key = _key;
    final rows = await Isolate.run(() {
      final db = _openDatabase(path, key);
      var inTransaction = false;
      try {
        db.execute('BEGIN');
        inTransaction = true;
        if (afterId != null &&
            db.select('SELECT 1 FROM app_styles WHERE id = ?', [
              afterId,
            ]).isEmpty) {
          throw const StorageFailure(
            'The style list changed. Refresh and try again.',
          );
        }
        final result = db
            .select(
              '''
          SELECT id, app_key, style, note, version, created_at, updated_at
          FROM app_styles
          WHERE ? IS NULL OR id > ?
          ORDER BY id LIMIT ?
        ''',
              [afterId, afterId, limit + 1],
            )
            .map((row) => row.values.toList())
            .toList();
        db.execute('COMMIT');
        inTransaction = false;
        return result;
      } on StorageFailure {
        if (inTransaction && !_rollback(db)) {
          throw const StorageFailure(_rollbackFailed);
        }
        rethrow;
      } catch (_) {
        throw StorageFailure(
          !inTransaction || _rollback(db)
              ? 'Could not read the app styles. Try again.'
              : _rollbackFailed,
        );
      } finally {
        _closeDatabase(db);
      }
    });
    try {
      final styles = rows.take(limit).map(_appStyleFromRow).toList();
      return AppStylePage(
        styles: List.unmodifiable(styles),
        nextAfterId: rows.length > limit ? styles.last.id : null,
      );
    } catch (_) {
      throw const StorageFailure(
        'Stored app style data is unreadable. Data was not changed.',
      );
    }
  }
}

VocabularyTerm _vocabularyTermFromRow(List<Object?> row) {
  return VocabularyTerm(
    id: row[0] as String,
    term: row[1] as String,
    spokenForm: row[2] as String?,
    version: row[3] as int,
    createdAt: DateTime.parse(row[4] as String),
    updatedAt: DateTime.parse(row[5] as String),
  );
}

AppStyle _appStyleFromRow(List<Object?> row) {
  return AppStyle(
    id: row[0] as String,
    appKey: row[1] as String,
    style: row[2] as String,
    note: row[3] as String?,
    version: row[4] as int,
    createdAt: DateTime.parse(row[5] as String),
    updatedAt: DateTime.parse(row[6] as String),
  );
}

FollowUpItem _followUpItemFromRow(List<Object?> row) {
  final due = row[5] as String?;
  return FollowUpItem(
    id: row[0] as String,
    kind: FollowUpKind.values.byName(row[1] as String),
    text: row[2] as String,
    status: row[3] as String,
    owner: row[4] as String?,
    dueAt: due == null ? null : DateTime.parse(due),
    version: row[6] as int,
    createdAt: DateTime.parse(row[7] as String),
    updatedAt: DateTime.parse(row[8] as String),
  );
}

void _validateAudioFormat(AudioFormat format) {
  if (format.sampleRateHz <= 0 ||
      format.channels < 1 ||
      format.channels > _maxAudioChannels) {
    throw const StorageFailure(
      'Audio format needs a positive sample rate and 1 to 32 channels.',
    );
  }
}

void _validateAudioSource(String sourceKind, String? sourceLabel) {
  if (sourceKind.trim().isEmpty || sourceKind.trim() != sourceKind) {
    throw const StorageFailure('Choose an audio source.');
  }
  if (sourceKind == AudioSourceKind.selectedProcessOutput &&
      (sourceLabel == null || sourceLabel.trim().isEmpty)) {
    throw const StorageFailure('Name the selected process audio source.');
  }
}

String _audioPath(String databasePath, String id) {
  if (!RegExp(r'^[0-9a-f]{32}$').hasMatch(id)) {
    throw const StorageFailure('The audio asset ID is invalid.');
  }
  final root = File(databasePath).parent.path;
  final separator = Platform.pathSeparator;
  return '$root${separator}audio$separator$id.sqlite';
}

AudioAssetRegistration _audioRegistrationFromRow(List<Object?> row) {
  final id = row[0] as String;
  if (!RegExp(r'^[0-9a-f]{32}$').hasMatch(id)) {
    throw const FormatException('Invalid audio asset ID.');
  }
  final sourceKind = row[2] as String;
  final sourceLabel = row[3] as String?;
  try {
    _validateAudioSource(sourceKind, sourceLabel);
  } on StorageFailure {
    throw const FormatException('Invalid stored audio source.');
  }
  final interleaved = row[7] as int;
  if (interleaved != 0 && interleaved != 1) {
    throw const FormatException('Invalid audio layout.');
  }
  final format = AudioFormat(
    encoding: AudioEncoding.values.byName(row[4] as String),
    sampleRateHz: row[5] as int,
    channels: row[6] as int,
    interleaved: interleaved == 1,
  );
  try {
    _validateAudioFormat(format);
  } on StorageFailure {
    throw const FormatException('Invalid stored audio format.');
  }
  return AudioAssetRegistration(
    id: id,
    meetingId: row[1] as String?,
    sourceKind: sourceKind,
    sourceLabel: sourceLabel,
    format: format,
    registeredAt: DateTime.parse(row[8] as String),
    state: AudioRegistrationState.values.byName(row[9] as String),
  );
}

AudioAssetRegistration _readAudioRegistration(
  String databasePath,
  String key,
  String id,
) {
  _audioPath(databasePath, id);
  final db = _openDatabase(databasePath, key);
  try {
    final rows = db.select(
      'SELECT id, meeting_id, source_kind, source_label, encoding, '
      'sample_rate_hz, channels, interleaved, '
      'registered_at, initialization_state FROM audio_assets WHERE id = ?',
      [id],
    );
    if (rows.isEmpty) {
      throw AudioAssetFailure(id, 'The audio registration is unavailable.');
    }
    return _audioRegistrationFromRow(rows.single.values.toList());
  } on StorageFailure {
    rethrow;
  } catch (_) {
    throw AudioAssetFailure(
      id,
      'The audio registration is unreadable. Keep the database and key for recovery.',
    );
  } finally {
    _closeDatabase(db);
  }
}

AudioAsset _readAudioHeader(Database db, AudioAssetRegistration registration) {
  final version = db.select('PRAGMA user_version').single.values.first as int;
  if (version != 1 && version != 2) {
    throw AudioAssetFailure(
      registration.id,
      'The audio asset version is unsupported or incomplete. Data was not changed.',
    );
  }
  final rows = db.select(
    'SELECT asset_id, meeting_id, source_kind, source_label, encoding, sample_rate_hz, channels, '
    'interleaved, state, next_sequence, frame_count, interruption_reason '
    'FROM audio_header',
  );
  if (rows.length != 1) {
    throw AudioAssetFailure(
      registration.id,
      'The audio asset header is incomplete. Keep its file and key for recovery.',
    );
  }
  final row = rows.single;
  final format = registration.format;
  final nextSequence = row['next_sequence'] as int;
  final frameCount = row['frame_count'] as int;
  if (row['asset_id'] != registration.id ||
      row['meeting_id'] != registration.meetingId ||
      row['source_kind'] != registration.sourceKind ||
      row['source_label'] != registration.sourceLabel ||
      row['encoding'] != format.encoding.name ||
      row['sample_rate_hz'] != format.sampleRateHz ||
      row['channels'] != format.channels ||
      row['interleaved'] != (format.interleaved ? 1 : 0) ||
      nextSequence < 0 ||
      frameCount < 0) {
    throw AudioAssetFailure(
      registration.id,
      'The audio asset does not match its registration. Data was not changed.',
    );
  }
  final state = AudioAssetState.values.byName(row['state'] as String);
  final reason = row['interruption_reason'] as String?;
  if ((state != AudioAssetState.interrupted && reason != null) ||
      (reason != null && reason.trim().isEmpty)) {
    throw AudioAssetFailure(
      registration.id,
      'The audio interruption state is invalid. Data was not changed.',
    );
  }
  return AudioAsset(
    id: registration.id,
    meetingId: registration.meetingId,
    sourceKind: registration.sourceKind,
    sourceLabel: registration.sourceLabel,
    format: format,
    registeredAt: registration.registeredAt,
    registrationState: registration.state,
    state: state,
    nextSequence: nextSequence,
    frameCount: frameCount,
    interruptionReason: reason,
  );
}

bool _audioBatchMatches(
  Database db,
  AudioAsset asset,
  List<AudioChunk> chunks,
) {
  final last = chunks.last;
  if (asset.frameCount != last.startFrame + last.frames) return false;
  for (final chunk in chunks) {
    final rows = db.select(
      'SELECT start_frame, frames, '
      'CASE WHEN length(bytes) <= ? THEN bytes ELSE NULL END AS bytes '
      'FROM audio_chunks WHERE sequence = ?',
      [maxPcmChunkBytes, chunk.sequence],
    );
    if (rows.length != 1) return false;
    final row = rows.single;
    final saved = row['bytes'] as Uint8List?;
    if (row['start_frame'] != chunk.startFrame ||
        row['frames'] != chunk.frames ||
        saved == null ||
        saved.length != chunk.bytes.length) {
      return false;
    }
    for (var index = 0; index < saved.length; index++) {
      if (saved[index] != chunk.bytes[index]) return false;
    }
  }
  return true;
}

void _validateAudioContents(Database db, AudioAsset asset) {
  if (asset.state == AudioAssetState.complete && asset.frameCount == 0) {
    throw AudioAssetFailure(
      asset.id,
      'A completed audio asset has no frames. Keep the file and key for recovery.',
    );
  }
  final bytesPerFrame =
      asset.format.channels * asset.format.encoding.bytesPerSample;
  final totals = db.select(
    'SELECT COUNT(*) AS chunk_count, COALESCE(SUM(frames), 0) AS frames, '
    'MIN(sequence) AS first_sequence, MAX(sequence) AS last_sequence, '
    'COALESCE(SUM(CASE WHEN frames <= 0 OR length(bytes) <= 0 '
    'OR length(bytes) > ? OR length(bytes) != frames * ? '
    'OR start_frame < 0 OR start_frame > 9223372036854775807 - frames '
    'THEN 1 ELSE 0 END), 0) AS invalid_chunks '
    'FROM audio_chunks',
    [maxPcmChunkBytes, bytesPerFrame],
  ).single;
  if (totals['chunk_count'] != asset.nextSequence ||
      totals['frames'] != asset.frameCount ||
      totals['invalid_chunks'] != 0 ||
      (asset.nextSequence > 0 &&
          (totals['first_sequence'] != 0 ||
              totals['last_sequence'] != asset.nextSequence - 1))) {
    throw AudioAssetFailure(
      asset.id,
      'Audio chunks are incomplete. Keep the file and key for recovery.',
    );
  }
  final discontinuities = db.select('''
    SELECT COUNT(*) AS count
    FROM audio_chunks AS current
    LEFT JOIN audio_chunks AS previous
      ON previous.sequence = current.sequence - 1
    WHERE (current.sequence = 0 AND current.start_frame != 0)
       OR (current.sequence > 0 AND (
         previous.sequence IS NULL OR
         current.start_frame != previous.start_frame + previous.frames
       ))
  ''').single;
  if (discontinuities['count'] != 0) {
    throw AudioAssetFailure(
      asset.id,
      'Audio frame offsets are incomplete. Keep the file and key for recovery.',
    );
  }
}

void _markAudioRegistrationReady(String databasePath, String key, String id) {
  _audioPath(databasePath, id);
  final db = _openDatabase(databasePath, key);
  try {
    db.execute('PRAGMA synchronous = FULL');
    if (db.select('PRAGMA synchronous').single.values.first != 2) {
      throw const StorageFailure(
        'Audio registration safeguards are unavailable.',
      );
    }
    db.execute(
      'UPDATE audio_assets SET initialization_state = ? '
      'WHERE id = ? AND initialization_state = ?',
      [
        AudioRegistrationState.ready.name,
        id,
        AudioRegistrationState.pending.name,
      ],
    );
    if (db.updatedRows == 0) {
      final rows = db.select(
        'SELECT initialization_state FROM audio_assets WHERE id = ?',
        [id],
      );
      if (rows.isEmpty ||
          rows.single['initialization_state'] !=
              AudioRegistrationState.ready.name) {
        throw AudioAssetFailure(
          id,
          'Audio registration changed. Refresh and keep existing data.',
        );
      }
    }
  } on StorageFailure {
    rethrow;
  } catch (_) {
    throw AudioAssetFailure(
      id,
      'Audio registration could not be confirmed. Keep the database and key for recovery.',
    );
  } finally {
    _closeDatabase(db);
  }
}

void _configureAudioConnection(Database db, {required bool initializing}) {
  final journal = db.select(
    initializing ? 'PRAGMA journal_mode = DELETE' : 'PRAGMA journal_mode',
  );
  if (journal.length != 1 || journal.single.values.first != 'delete') {
    throw const StorageFailure(
      'Audio journaling is unavailable. Keep the asset for recovery.',
    );
  }
  db.execute('PRAGMA synchronous = FULL');
  if (db.select('PRAGMA synchronous').single.values.first != 2 ||
      db.select('PRAGMA temp_store').single.values.first != 2) {
    throw const StorageFailure(
      'Audio storage safeguards are unavailable. Data was not changed.',
    );
  }
}

Database _openAudioDatabase(String path, String key) {
  final db = _openDatabase(path, key);
  try {
    _configureAudioConnection(db, initializing: false);
    return db;
  } catch (_) {
    _closeDatabase(db);
    rethrow;
  }
}

void _initializeAudioDatabase(
  String path,
  String key,
  String id,
  String? meetingId,
  String sourceKind,
  String? sourceLabel,
  AudioFormat format,
) {
  final db = _openDatabase(path, key);
  var inTransaction = false;
  try {
    if (db.select('PRAGMA user_version').single.values.first != 0 ||
        db.select('SELECT name FROM sqlite_master LIMIT 1').isNotEmpty) {
      throw AudioAssetFailure(
        id,
        'The audio file is not empty. Keep it for recovery.',
      );
    }
    _configureAudioConnection(db, initializing: true);
    db.execute('BEGIN IMMEDIATE');
    inTransaction = true;
    db.execute('''
      CREATE TABLE audio_header (
        asset_id TEXT PRIMARY KEY NOT NULL,
        meeting_id TEXT,
        source_kind TEXT NOT NULL,
        source_label TEXT,
        encoding TEXT NOT NULL,
        sample_rate_hz INTEGER NOT NULL,
        channels INTEGER NOT NULL,
        interleaved INTEGER NOT NULL,
        state TEXT NOT NULL,
        next_sequence INTEGER NOT NULL,
        frame_count INTEGER NOT NULL,
        interruption_reason TEXT
      )
    ''');
    db.execute('''
      CREATE TABLE audio_chunks (
        sequence INTEGER PRIMARY KEY NOT NULL,
        start_frame INTEGER NOT NULL,
        frames INTEGER NOT NULL,
        bytes BLOB NOT NULL
      )
    ''');
    db.execute(
      '''
      INSERT INTO audio_header
        (asset_id, meeting_id, source_kind, source_label, encoding, sample_rate_hz,
         channels, interleaved, state, next_sequence, frame_count)
      VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, 0, 0)
    ''',
      [
        id,
        meetingId,
        sourceKind,
        sourceLabel,
        format.encoding.name,
        format.sampleRateHz,
        format.channels,
        format.interleaved ? 1 : 0,
        AudioAssetState.recording.name,
      ],
    );
    db.execute('PRAGMA user_version = 2');
    db.execute('COMMIT');
    inTransaction = false;
  } on StorageFailure {
    if (inTransaction && !_rollback(db)) {
      throw const StorageFailure(_rollbackFailed);
    }
    rethrow;
  } catch (_) {
    throw StorageFailure(
      !inTransaction || _rollback(db)
          ? 'Could not initialize the audio asset. Keep the file and key for recovery.'
          : _rollbackFailed,
    );
  } finally {
    _closeDatabase(db);
  }
}

FollowUpSource _followUpSourceFromRow(List<Object?> source) {
  final detached = source[6] as int;
  if (detached == 1) {
    if (source.take(6).any((field) => field != null)) {
      throw const FormatException('Detached source contains data.');
    }
    return const FollowUpSource.detached();
  }
  if (detached != 0) throw const FormatException('Invalid source state.');
  return FollowUpSource.attached(
    SourceReference(
      meetingId: source[0] as String,
      revisionId: source[1] as String,
      segmentId: source[2] as String,
      startOffset: source[3] as int,
      endOffset: source[4] as int,
      quote: source[5] as String,
    ),
  );
}

SourceMatch _checkStoredSource(Database db, SourceReference reference) {
  final rows = db.select(
    '''
    SELECT r.id, s.text
    FROM transcript_revisions AS r
    LEFT JOIN transcript_segments AS s
      ON s.revision_id = r.id AND s.id = ?
    WHERE r.id = (
      SELECT revision_id FROM current_transcript_revisions WHERE meeting_id = ?
    )
  ''',
    [reference.segmentId, reference.meetingId],
  );
  if (rows.isEmpty) return SourceMatch.unavailable;
  final revisionId = rows.single['id'] as String;
  if (revisionId != reference.revisionId) return SourceMatch.staleRevision;
  final text = rows.single['text'] as String?;
  if (text == null) return SourceMatch.unavailable;
  return checkSourceReference(
    reference,
    SourceSnapshot(
      meetingId: reference.meetingId,
      revisionId: revisionId,
      segmentId: reference.segmentId,
      text: text,
    ),
  );
}

const _rollbackFailed =
    'The change could not be rolled back. Close and reopen the app to let the '
    'database recover, and keep the database file and key; do not delete either.';
const _maxAudioChannels = 32;
const _maxAudioBatchBytes = 1024 * 1024;
const _maxAudioBatchChunks = 128;
const _maxAudioReadChunks = 64;

/// Returns whether ROLLBACK succeeded; callers must not claim data was
/// preserved when it did not.
bool _rollback(Database db) {
  try {
    db.execute('ROLLBACK');
    return true;
  } catch (_) {
    return false;
  }
}

/// A close failure is surfaced because pending state cannot be confirmed.
void _closeDatabase(Database db) {
  try {
    db.close();
  } catch (_) {
    throw const StorageFailure(
      'The database could not be closed cleanly. Close and reopen the app, and keep the database file and key.',
    );
  }
}

bool _hasCipher(Database db) {
  final version = db.select('PRAGMA cipher_version');
  return version.isNotEmpty && version.first.values.first != null;
}

void _verifyCipher() {
  Database? db;
  try {
    db = sqlite3.openInMemory();
    if (!_hasCipher(db)) {
      throw const StorageFailure(
        'Encrypted database support is unavailable; no database was opened.',
      );
    }
  } on StorageFailure {
    rethrow;
  } catch (_) {
    throw const StorageFailure(
      'Encrypted database support could not be verified; no database was opened.',
    );
  } finally {
    db?.close();
  }
}

Database _openDatabase(String path, String key, {bool create = false}) {
  _verifyCipher();
  if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(key)) {
    throw const StorageFailure('The database key is invalid. Restore the key.');
  }
  Database? db;
  try {
    db = sqlite3.open(
      path,
      mode: create ? OpenMode.readWriteCreate : OpenMode.readWrite,
    );
    db.execute('PRAGMA key = "x\'$key\'"');
    // Fail closed if this connection is not SQLCipher-backed.
    if (!_hasCipher(db)) throw const StorageFailure('Cipher unavailable.');
    db.select('SELECT count(*) FROM sqlite_master');
    db.execute('PRAGMA busy_timeout = 5000');
    db.execute('PRAGMA foreign_keys = ON');
    db.execute('PRAGMA temp_store = MEMORY');
    return db;
  } catch (e) {
    if (db != null) _closeDatabase(db);
    // The cause (an SQLite code or a failed cipher check) never holds meeting
    // content, and without it a locked database looks like a bad key.
    final cause = e is StorageFailure ? e.message : '${e.runtimeType}: $e';
    throw StorageFailure(
      'The encrypted database could not be opened ($cause). Check the key and restore a backup if needed.',
    );
  }
}

void _initializeDatabase(String path, String key, {required bool isNew}) {
  final db = _openDatabase(path, key, create: isNew);
  var inTransaction = false;
  try {
    final version = db.select('PRAGMA user_version').single.values.first as int;
    if (version == 9 && !isNew) return;
    if ((isNew && version != 0) ||
        (!isNew &&
            version != 1 &&
            version != 2 &&
            version != 3 &&
            version != 4 &&
            version != 5 &&
            version != 6 &&
            version != 7 &&
            version != 8)) {
      throw const StorageFailure(
        'The database version is unsupported or incomplete. Data was not changed.',
      );
    }
    db.execute('BEGIN IMMEDIATE');
    inTransaction = true;
    if (isNew) {
      db.execute('''
      CREATE TABLE meetings (
        id TEXT PRIMARY KEY NOT NULL,
        title TEXT NOT NULL,
        started_at TEXT NOT NULL,
        notes TEXT NOT NULL
      )
    ''');
      db.execute('''
      CREATE TABLE transcript_revisions (
        id TEXT PRIMARY KEY NOT NULL,
        meeting_id TEXT NOT NULL REFERENCES meetings(id) ON DELETE CASCADE,
        model_id TEXT NOT NULL,
        created_at TEXT NOT NULL
      )
    ''');
      db.execute('''
      CREATE TABLE transcript_segments (
        revision_id TEXT NOT NULL REFERENCES transcript_revisions(id) ON DELETE CASCADE,
        id TEXT NOT NULL,
        start_ms INTEGER NOT NULL,
        end_ms INTEGER NOT NULL,
        text TEXT NOT NULL,
        speaker TEXT,
        PRIMARY KEY (revision_id, id)
      )
    ''');
    }
    if (isNew || version == 1) {
      db.execute(
        'CREATE INDEX transcript_revisions_meeting ON transcript_revisions(meeting_id)',
      );
      db.execute('''
      CREATE VIRTUAL TABLE transcript_search USING fts5(
        text, content='transcript_segments', content_rowid='rowid'
      )
    ''');
      db.execute('''
      CREATE TRIGGER transcript_search_insert AFTER INSERT ON transcript_segments BEGIN
        INSERT INTO transcript_search(rowid, text) VALUES (new.rowid, new.text);
      END
    ''');
      db.execute('''
      CREATE TRIGGER transcript_search_delete AFTER DELETE ON transcript_segments BEGIN
        INSERT INTO transcript_search(transcript_search, rowid, text)
        VALUES ('delete', old.rowid, old.text);
      END
    ''');
      db.execute('''
      CREATE TRIGGER transcript_search_update AFTER UPDATE ON transcript_segments BEGIN
        INSERT INTO transcript_search(transcript_search, rowid, text)
        VALUES ('delete', old.rowid, old.text);
        INSERT INTO transcript_search(rowid, text) VALUES (new.rowid, new.text);
      END
    ''');
      db.execute(
        "INSERT INTO transcript_search(transcript_search) VALUES('rebuild')",
      );
    }
    if (isNew || version <= 2) {
      db.execute(
        'CREATE UNIQUE INDEX transcript_revision_identity '
        'ON transcript_revisions(meeting_id, id)',
      );
      db.execute('''
      CREATE TABLE current_transcript_revisions (
        meeting_id TEXT PRIMARY KEY NOT NULL REFERENCES meetings(id) ON DELETE CASCADE,
        revision_id TEXT NOT NULL,
        FOREIGN KEY (meeting_id, revision_id)
          REFERENCES transcript_revisions(meeting_id, id) ON DELETE CASCADE
      )
    ''');
      // Preserve the v1/v2 definition of "current" during the one-time migration.
      db.execute('''
      INSERT INTO current_transcript_revisions (meeting_id, revision_id)
      SELECT r.meeting_id, r.id FROM transcript_revisions AS r
      WHERE r.rowid = (
        SELECT MAX(previous.rowid) FROM transcript_revisions AS previous
        WHERE previous.meeting_id = r.meeting_id
      )
    ''');
    }
    if (isNew || version <= 3) {
      db.execute('''
      CREATE TABLE follow_up_items (
        id TEXT PRIMARY KEY NOT NULL,
        kind TEXT NOT NULL,
        text TEXT NOT NULL,
        status TEXT NOT NULL,
        owner TEXT,
        due_at TEXT,
        version INTEGER NOT NULL,
        created_at TEXT NOT NULL,
        updated_at TEXT NOT NULL
      )
    ''');
      db.execute('''
      CREATE TABLE follow_up_suggestions (
        id TEXT PRIMARY KEY NOT NULL,
        item_id TEXT NOT NULL REFERENCES follow_up_items(id) ON DELETE CASCADE,
        text TEXT NOT NULL,
        model_id TEXT NOT NULL,
        owner TEXT,
        due_at TEXT,
        created_at TEXT NOT NULL
      )
    ''');
      db.execute('''
      CREATE TABLE follow_up_sources (
        suggestion_id TEXT NOT NULL REFERENCES follow_up_suggestions(id) ON DELETE CASCADE,
        position INTEGER NOT NULL,
        meeting_id TEXT,
        revision_id TEXT,
        segment_id TEXT,
        start_offset INTEGER,
        end_offset INTEGER,
        quote TEXT,
        detached INTEGER NOT NULL,
        PRIMARY KEY (suggestion_id, position),
        FOREIGN KEY (meeting_id, revision_id)
          REFERENCES transcript_revisions(meeting_id, id) ON DELETE RESTRICT,
        FOREIGN KEY (revision_id, segment_id)
          REFERENCES transcript_segments(revision_id, id) ON DELETE RESTRICT
      )
    ''');
      db.execute(
        'CREATE INDEX follow_up_sources_meeting ON follow_up_sources(meeting_id)',
      );
      db.execute(
        'CREATE INDEX follow_up_suggestions_item ON follow_up_suggestions(item_id, id)',
      );
      db.execute(
        'CREATE INDEX follow_up_items_kind ON follow_up_items(kind, id)',
      );
    }
    if (isNew || version <= 4) {
      db.execute('''
      CREATE TABLE follow_up_item_sources (
        item_id TEXT NOT NULL REFERENCES follow_up_items(id) ON DELETE CASCADE,
        position INTEGER NOT NULL,
        meeting_id TEXT,
        revision_id TEXT,
        segment_id TEXT,
        start_offset INTEGER,
        end_offset INTEGER,
        quote TEXT,
        detached INTEGER NOT NULL,
        PRIMARY KEY (item_id, position),
        FOREIGN KEY (meeting_id, revision_id)
          REFERENCES transcript_revisions(meeting_id, id) ON DELETE RESTRICT,
        FOREIGN KEY (revision_id, segment_id)
          REFERENCES transcript_segments(revision_id, id) ON DELETE RESTRICT
      )
    ''');
      db.execute(
        'CREATE INDEX follow_up_item_sources_meeting ON follow_up_item_sources(meeting_id)',
      );
    }
    if (isNew || version <= 6) {
      if (!isNew && version == 6) {
        db.execute('ALTER TABLE audio_assets RENAME TO audio_assets_v6');
        db.execute('DROP INDEX audio_assets_meeting');
      }
      db.execute('''
      CREATE TABLE audio_assets (
        id TEXT PRIMARY KEY NOT NULL,
        meeting_id TEXT REFERENCES meetings(id) ON DELETE RESTRICT,
        source_kind TEXT NOT NULL,
        source_label TEXT,
        encoding TEXT NOT NULL,
        sample_rate_hz INTEGER NOT NULL,
        channels INTEGER NOT NULL,
        interleaved INTEGER NOT NULL,
        registered_at TEXT NOT NULL,
        initialization_state TEXT NOT NULL
      )
    ''');
      if (!isNew && version == 6) {
        db.execute('INSERT INTO audio_assets SELECT * FROM audio_assets_v6');
        db.execute('DROP TABLE audio_assets_v6');
      }
      db.execute(
        'CREATE INDEX audio_assets_meeting ON audio_assets(meeting_id)',
      );
    }
    if (isNew || version <= 7) {
      db.execute('''
      CREATE TABLE dictation_transcripts (
        id TEXT PRIMARY KEY NOT NULL,
        asset_id TEXT NOT NULL REFERENCES audio_assets(id) ON DELETE RESTRICT,
        model_id TEXT NOT NULL,
        text TEXT NOT NULL,
        created_us INTEGER NOT NULL,
        is_partial INTEGER NOT NULL
      )
    ''');
      db.execute(
        'CREATE INDEX dictation_transcripts_history '
        'ON dictation_transcripts(created_us DESC, id DESC)',
      );
    }
    if (isNew || version <= 8) {
      db.execute('''
      CREATE TABLE vocabulary_terms (
        id TEXT PRIMARY KEY NOT NULL,
        term TEXT NOT NULL,
        spoken_form TEXT,
        version INTEGER NOT NULL,
        created_at TEXT NOT NULL,
        updated_at TEXT NOT NULL
      )
    ''');
      db.execute(
        'CREATE UNIQUE INDEX vocabulary_terms_term '
        'ON vocabulary_terms(term COLLATE NOCASE)',
      );
      db.execute('''
      CREATE TABLE app_styles (
        id TEXT PRIMARY KEY NOT NULL,
        app_key TEXT NOT NULL,
        style TEXT NOT NULL,
        note TEXT,
        version INTEGER NOT NULL,
        created_at TEXT NOT NULL,
        updated_at TEXT NOT NULL
      )
    ''');
      db.execute(
        'CREATE UNIQUE INDEX app_styles_app_key ON app_styles(app_key)',
      );
    }
    db.execute('PRAGMA user_version = 9');
    db.execute('COMMIT');
    inTransaction = false;
  } on StorageFailure {
    if (inTransaction && !_rollback(db)) {
      throw const StorageFailure(_rollbackFailed);
    }
    rethrow;
  } catch (_) {
    throw StorageFailure(
      !inTransaction || _rollback(db)
          ? 'The encrypted database could not be initialized. Keep the database file and key, then close and reopen the app to retry or restore a backup.'
          : _rollbackFailed,
    );
  } finally {
    _closeDatabase(db);
  }
}
