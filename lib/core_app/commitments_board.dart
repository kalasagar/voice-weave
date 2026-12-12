import 'dart:async';

import 'package:flutter/foundation.dart';

import 'toaster.dart';

import '../core/follow_up.dart';
import '../features/commitments/copilot_session_launcher.dart';
import '../storage/encrypted_meeting_store.dart';

/// What the user has decided about a commitment.
///
/// Stored in the item's status: `proposed` (model found it), `open` (accepted,
/// not yet assigned), `mine`, `followup`, `done` and `dropped` (rejected).
enum Stage { review, mine, followUp, rejected }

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
      error = 'Could not update. Reloaded.';
    }
    loading = false;
    await load();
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
        error = 'Some items could not be updated. Reloaded.';
      }
    }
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
  /// its VoiceWeaveGetSelection context. Returns a readable problem, or null.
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
    try {
      final files = await openCopilotSession(
        _store,
        chosen,
        context: context,
      );
      selected.clear();
      notifyListeners();
      return (problem: null, files: files);
    } on CopilotLaunchFailure catch (e) {
      return (problem: e.message, files: 0);
    } catch (_) {
      return (problem: 'The Copilot session could not be started.', files: 0);
    }
  }
}
