import 'dart:async';

import 'package:flutter/foundation.dart';

import 'telemetry.dart';
import 'toaster.dart';

import '../core/follow_up.dart';
import '../features/commitments/copilot_session_launcher.dart';
import '../features/mcp/mcp_host.dart';
import '../storage/encrypted_meeting_store.dart';

/// What the user has decided about a commitment.
///
/// Stored in the item's status: `proposed` (model found it), `open` (accepted,
/// not yet assigned), `mine`, `followup`, `done` and `dropped` (rejected).
enum Stage { review, mine, followUp, rejected }

/// One allowed status change. [key] is the keyboard shortcut ('' for none);
/// [message] is the toast text that carries the Undo.
class StatusMove {
  const StatusMove(this.label, this.status, this.message, {this.key = ''});

  final String label;
  final String status;
  final String message;
  final String key;
}

const _moveAccept = StatusMove(
  'Accept',
  'open',
  'Accepted 1 commitment',
  key: 'A',
);
const _moveReject = StatusMove(
  'Reject',
  'dropped',
  'Rejected 1 commitment',
  key: 'R',
);
const _moveMine = StatusMove('Mine', 'mine', 'Marked as yours', key: 'M');
const _moveFollowUp = StatusMove(
  'Follow up',
  'followup',
  'Moved to Follow up',
  key: 'F',
);
const _moveDone = StatusMove('Done', 'done', 'Marked done', key: 'D');
const _moveRestore = StatusMove('Restore', 'proposed', 'Put back to review');

/// The single source of truth for status changes, so every screen offers the
/// same moves. Any decision can be reversed: done and rejected items can
/// return to Mine, Follow up or review, and a rejection can be repeated.
List<StatusMove> movesFor(String status) => switch (status) {
  'proposed' => [_moveAccept, _moveReject],
  'open' => [_moveMine, _moveFollowUp, _moveReject],
  'mine' => [_moveFollowUp, _moveDone, _moveReject],
  'followup' => [_moveMine, _moveDone, _moveReject],
  'done' => [_moveMine, _moveFollowUp, _moveReject],
  'dropped' => [_moveRestore, _moveMine, _moveFollowUp],
  _ => const [],
};

class BoardItem {
  const BoardItem(this.item, this.meeting);

  final FollowUpItem item;
  final MeetingOverview meeting;

  Stage get stage => switch (item.status) {
    'mine' => Stage.mine,
    'followup' => Stage.followUp,
    'dropped' => Stage.rejected,
    'done' => Stage.mine,
    _ => Stage.review,
  };
}

/// Every commitment across meetings, grouped by meeting, with the few
/// actions that matter: accept or reject, then "Me" or "Follow up".
class CommitmentsBoard extends ChangeNotifier {
  CommitmentsBoard(this._store);

  final EncryptedMeetingStore _store;

  /// Finds commitments (and titles) in meetings processed before this existed.
  Future<void> Function()? backfill;
  bool scanning = false;
  List<BoardItem> items = const [];
  bool loading = false;
  String? error;
  final Set<String> selected = {};
  Stage filter = Stage.review;

  Future<void> load() async {
    if (loading) return;
    loading = true;
    notifyListeners();
    try {
      final all = <BoardItem>[];
      String? before;
      // Every meeting and every commitment, a page at a time.
      do {
        final page = await _store.listMeetings(limit: 25, beforeId: before);
        for (final meeting in page.meetings) {
          String? after;
          do {
            final impact = await _store.meetingFollowUpImpact(
              meeting.id,
              limit: 25,
              afterId: after,
            );
            for (final entry in impact.items) {
              if (entry.item.kind == FollowUpKind.commitment) {
                all.add(BoardItem(entry.item, meeting));
              }
            }
            after = impact.nextAfterId;
          } while (after != null);
        }
        before = page.nextBeforeId;
      } while (before != null);
      items = all;
      error = null;
      if (!items.any((i) => i.stage == filter) && filter == Stage.review) {
        filter = items.any((i) => i.stage == Stage.mine) ? Stage.mine : filter;
      }
    } catch (_) {
      error = 'Could not load commitments.';
    } finally {
      loading = false;
      notifyListeners();
    }
  }

  Future<void> scan() async {
    final run = backfill;
    if (run == null || scanning) return;
    scanning = true;
    notifyListeners();
    try {
      await run();
    } finally {
      scanning = false;
      loading = false;
      await load();
    }
  }

  int count(Stage stage) => items.where((i) => i.stage == stage).length;

  Future<void> setStatus(FollowUpItem item, String status) async {
    Object? failure;
    try {
      await _store.updateFollowUpItem(
        id: item.id,
        expectedVersion: item.version,
        text: item.text,
        status: status,
        owner: item.owner,
        dueAt: item.dueAt,
        updatedAt: DateTime.now().toUtc(),
      );
    } catch (e) {
      failure = e;
      error = 'Could not update. Reloaded.';
    }
    _recordStatus(status, 1, failure == null ? 0 : 1, failure);
    loading = false;
    await load();
  }

  /// Done is a Focus action not yet proven in use, so it is logged either
  /// way; other status changes (Inbox keep and drop are verified) only when
  /// they fail.
  void _recordStatus(String status, int items, int failed, Object? error) {
    if (failed == 0 && status != 'done') return;
    Telemetry.instance.event(
      'focus.done',
      outcome: failed == 0 ? Telemetry.outcomeOk : Telemetry.outcomeFailed,
      counts: {'items': items, 'failed': failed},
      labels: {'to': status, 'source': 'ui'},
      error: error,
      errorCode: failed > 0 && error == null ? 'update_failed' : null,
    );
  }

  /// Sets [status] and offers Undo, which puts each item back to the status
  /// it had. Used for reversible choices so no confirmation is needed.
  Future<void> setStatusUndoable(
    List<FollowUpItem> targets,
    String status,
    String message,
  ) async {
    final before = {for (final t in targets) t.id: t.status};
    if (targets.length == 1) {
      await setStatus(targets.single, status);
    } else {
      await setStatusMany(targets, status);
    }
    Toaster.instance.show(
      message,
      actionLabel: 'Undo',
      onAction: () => _restore(before),
    );
  }

  Future<void> _restore(Map<String, String> before) async {
    final byStatus = <String, List<FollowUpItem>>{};
    for (final e in items) {
      final prev = before[e.item.id];
      if (prev != null) byStatus.putIfAbsent(prev, () => []).add(e.item);
    }
    for (final entry in byStatus.entries) {
      await setStatusMany(entry.value, entry.key);
    }
  }

  /// Sets the same status on several items and reloads once, so "Accept all"
  /// costs one refresh instead of one per line.
  Future<void> setStatusMany(List<FollowUpItem> targets, String status) async {
    var failed = 0;
    for (final item in targets) {
      try {
        await _store.updateFollowUpItem(
          id: item.id,
          expectedVersion: item.version,
          text: item.text,
          status: status,
          owner: item.owner,
          dueAt: item.dueAt,
          updatedAt: DateTime.now().toUtc(),
        );
      } catch (_) {
        failed++;
        error = 'Some items could not be updated. Reloaded.';
      }
    }
    _recordStatus(status, targets.length, failed, null);
    loading = false;
    await load();
  }

  void toggle(String id) {
    if (!selected.remove(id)) selected.add(id);
    notifyListeners();
  }

  /// Ticks or unticks many commitments at once (a whole meeting or person).
  void setSelected(Iterable<String> ids, bool on) {
    on ? selected.addAll(ids) : selected.removeAll(ids);
    notifyListeners();
  }

  void clearSelected() {
    selected.clear();
    notifyListeners();
  }

  void setFilter(Stage stage) {
    filter = stage;
    notifyListeners();
  }

  /// Opens a Copilot session for the selected commitments. The session reads
  /// the meetings through the MCP server; the ticked material is published as
  /// its GetSelection context. Returns a readable problem, or null.
  Future<({String? problem, int files})> workWithCopilot({
    CopilotContext context = const CopilotContext(),
  }) async {
    final chosen = <CopilotTarget>[
      for (final i in items)
        if (selected.contains(i.item.id))
          (
            item: i.item,
            meetingId: i.meeting.id,
            meetingTitle: i.meeting.title,
            meetingStart: i.meeting.startedAt,
          ),
    ];
    final watch = Stopwatch()..start();
    final counts = {
      'commitments': chosen.length,
      'meetings': {
        for (final c in chosen) c.meetingId,
        for (final m in context.meetings) m.id,
      }.length,
    };
    try {
      final files = await openCopilotSession(_store, chosen, context: context);
      selected.clear();
      notifyListeners();
      Telemetry.instance.event(
        'copilot.launch',
        durationMs: watch.elapsedMilliseconds,
        counts: counts,
        labels: {'selection_id': McpHost.instance.selectionId},
      );
      return (problem: null, files: files);
    } on CopilotLaunchFailure catch (e) {
      Telemetry.instance.event(
        'copilot.launch',
        outcome: Telemetry.outcomeFailed,
        durationMs: watch.elapsedMilliseconds,
        counts: counts,
        labels: {'selection_id': McpHost.instance.selectionId},
        error: e,
      );
      return (problem: e.message, files: 0);
    } catch (e) {
      Telemetry.instance.event(
        'copilot.launch',
        outcome: Telemetry.outcomeFailed,
        durationMs: watch.elapsedMilliseconds,
        counts: counts,
        error: e,
      );
      return (problem: 'The Copilot session could not be started.', files: 0);
    }
  }
}
