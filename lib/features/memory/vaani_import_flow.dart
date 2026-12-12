import 'dart:io';

import '../../core_app/commitments_board.dart';
import '../../core_app/telemetry.dart';
import '../../storage/encrypted_meeting_store.dart';
import '../automation/meeting_autopilot.dart';
import '../intelligence/ai_settings.dart';
import 'memory_controller.dart';
import 'vaani_importer.dart';

/// The Vaani import: copy the meetings from the last seven days with their
/// audio, then give them a summary, title and commitments one
/// at a time. Returns a one-line result; [onStatus] reports progress.
Future<String> runVaaniImport({
  required EncryptedMeetingStore store,
  required MemoryController memory,
  required CommitmentsBoard board,
  required MeetingAutopilot autopilot,
  required AiSettings settings,
  required String path,
  required void Function(String) onStatus,
}) async {
  final watch = Stopwatch()..start();
  final VaaniImportResult result;
  try {
    result = await VaaniImporter(store).importFrom(
      Directory(path),
      since: DateTime.now().subtract(const Duration(days: 7)),
      onProgress: (done, total) => onStatus('Importing $done of $total…'),
    );
  } catch (e) {
    Telemetry.instance.event(
      'vaani.import',
      outcome: Telemetry.outcomeFailed,
      durationMs: watch.elapsedMilliseconds,
      error: e,
    );
    rethrow;
  }
  await memory.refreshMeetings();
  final recent = [...result.recent]
    ..sort((a, b) => b.startedAt.compareTo(a.startedAt));
  var processed = 0;
  for (final m in recent) {
    onStatus('Summarizing ${processed + 1} of ${recent.length}…');
    await autopilot.rerun(
      meetingId: m.id,
      title: m.title,
      startedAt: m.startedAt,
      template: settings.template,
    );
    processed++;
  }
  await memory.refreshMeetings();
  await board.load();
  Telemetry.instance.event(
    'vaani.import',
    outcome: result.failed > 0 && result.imported == 0
        ? Telemetry.outcomeFailed
        : Telemetry.outcomeOk,
    durationMs: watch.elapsedMilliseconds,
    counts: {
      'imported': result.imported,
      'skipped': result.skipped,
      'failed': result.failed,
      'with_audio': result.audioAdded,
      'summarized': processed,
    },
  );
  if (result.imported + result.skipped + result.failed == 0) {
    return 'No Vaani meetings found in that folder.';
  }
  return '${result.imported} imported, ${result.skipped} already here, '
      '${result.audioAdded} with audio, $processed summarized'
      '${result.failed > 0 ? ', ${result.failed} could not be read' : ''}.';
}

/// Removes meetings that started before [cutoff] from this app: transcript,
/// audio, notes and their commitments. Returns how many were removed.
Future<int> removeMeetingsOlderThan(
  EncryptedMeetingStore store,
  DateTime cutoff,
) async {
  final old = <String>[];
  String? before;
  while (true) {
    final page = await store.listMeetings(limit: 25, beforeId: before);
    for (final m in page.meetings) {
      if (m.startedAt.isBefore(cutoff)) old.add(m.id);
    }
    before = page.nextBeforeId;
    if (before == null) break;
  }
  var removed = 0;
  var failed = 0;
  final watch = Stopwatch()..start();
  for (final id in old) {
    // Only meetings brought in from Vaani; recordings made here are kept.
    if (!id.startsWith('vaani-')) continue;
    try {
      // Every affected commitment, a page at a time. Commitments that also
      // cite a newer meeting are kept (detached from this one).
      final choices = <String, FollowUpDeletionChoice>{};
      String? after;
      do {
        final page = await store.meetingFollowUpImpact(
          id,
          limit: 25,
          afterId: after,
        );
        for (final a in page.items) {
          final shared = await _citesOtherMeeting(store, a.item.id, id);
          choices[a.item.id] = shared
              ? FollowUpDeletionChoice.keepDetached
              : FollowUpDeletionChoice.deleteItem;
        }
        after = page.nextAfterId;
      } while (after != null);
      await store.deleteMeeting(id, choices: choices);
      removed++;
    } catch (_) {
      // One stubborn meeting should not stop the rest.
      failed++;
    }
  }
  Telemetry.instance.event(
    'vaani.cleanup',
    outcome: failed > 0 && removed == 0
        ? Telemetry.outcomeFailed
        : Telemetry.outcomeOk,
    durationMs: watch.elapsedMilliseconds,
    counts: {'removed': removed, 'failed': failed, 'candidates': old.length},
  );
  return removed;
}

Future<bool> _citesOtherMeeting(
  EncryptedMeetingStore store,
  String itemId,
  String meetingId,
) async {
  try {
    final page = await store.listFollowUpItemSources(itemId, limit: 25);
    return page.sources.any(
      (e) =>
          e.source.reference != null &&
          e.source.reference!.meetingId != meetingId,
    );
  } catch (_) {
    return true; // When unsure, keep the commitment.
  }
}
