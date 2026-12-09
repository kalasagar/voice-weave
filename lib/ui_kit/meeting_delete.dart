import 'package:material_ui/material_ui.dart';

import '../core/follow_up.dart';
import '../core_app/app_services.dart';
import '../core_app/toaster.dart';
import '../storage/encrypted_meeting_store.dart';
import 'ds.dart';

String _plural(int n, String one, [String? many]) =>
    '$n ${n == 1 ? one : (many ?? '${one}s')}';

/// Deletes the open meeting in one dialog: what goes, audio only or the whole
/// meeting, and what happens to its commitments. Closes itself, confirms with
/// a toast, and opens the next meeting so the page is never left empty.
Future<void> showMeetingDelete(
  BuildContext context,
  AppServices s,
  String meetingId,
  String meetingName,
) async {
  final done = await showDialog<_Outcome>(
    context: context,
    builder: (_) => _MeetingDeleteDialog(
      services: s,
      meetingId: meetingId,
      name: meetingName,
    ),
  );
  if (done == null) return;
  await afterMeetingDeleted(s, meetingId, meetingName, done.wholeMeeting);
}

/// Refreshes the list, opens the neighbouring meeting so the page is never
/// empty, and confirms with a toast.
Future<void> afterMeetingDeleted(
  AppServices s,
  String meetingId,
  String meetingName,
  bool wholeMeeting,
) async {
  if (wholeMeeting) {
    final index = s.memory.meetings.indexWhere((m) => m.id == meetingId);
    await s.memory.refreshMeetings();
    s.memory.closeMeeting();
    final after = s.memory.meetings;
    if (after.isNotEmpty) {
      final next = after[index.clamp(0, after.length - 1)];
      await s.memory.openMeeting(
        meetingId: next.id,
        title: next.title,
        startedAt: next.startedAt,
      );
    }
    await s.board.load();
  }
  Toaster.instance.show(
    wholeMeeting
        ? 'Meeting deleted. ${_name(meetingName)} is gone from this Mac.'
        : 'Audio deleted. The transcript, notes and commitments were kept.',
    duration: const Duration(seconds: 6),
  );
}

/// "Meeting" is the placeholder title of an unnamed recording.
String _name(String title) => title == 'Meeting' ? 'Untitled meeting' : title;

class _Outcome {
  const _Outcome(this.wholeMeeting);

  final bool wholeMeeting;
}

class _MeetingDeleteDialog extends StatefulWidget {
  const _MeetingDeleteDialog({
    required this.services,
    required this.meetingId,
    required this.name,
  });

  final AppServices services;
  final String meetingId;
  final String name;

  @override
  State<_MeetingDeleteDialog> createState() => _MeetingDeleteDialogState();
}

class _MeetingDeleteDialogState extends State<_MeetingDeleteDialog> {
  MeetingDeletionPlan? _plan;
  bool _whole = true;
  bool _alsoCommitments = false;
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    widget.services.store
        .planMeetingDeletion(widget.meetingId)
        .then((plan) {
          if (!mounted) return;
          setState(() {
            _plan = plan;
            // With no transcript or notes to lose, whole-meeting is the
            // sensible default; otherwise start on the safer audio option.
            _whole = plan.transcriptSegmentCount == 0;
          });
        })
        .catchError((_) {
          if (mounted) setState(() => _error = 'Could not read this meeting.');
        });
  }

  Future<void> _delete() async {
    final plan = _plan;
    if (plan == null) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final store = widget.services.store;
      if (_whole) {
        final affected = plan.affectedFollowUpItems.items;
        await store.deleteMeeting(
          widget.meetingId,
          choices: {
            for (final a in affected)
              a.item.id: _alsoCommitments
                  ? FollowUpDeletionChoice.deleteItem
                  : FollowUpDeletionChoice.keepDetached,
          },
        );
      } else {
        await store.deleteMeetingAudio(widget.meetingId);
      }
      if (mounted) Navigator.pop(context, _Outcome(_whole));
    } on StorageFailure catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = e.message;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = 'The deletion could not be confirmed. Reopen the meeting to check.';
        });
      }
    }
  }

  Widget _chip(String text) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
    decoration: BoxDecoration(
      color: const Color(0xFFF1F3F5),
      borderRadius: BorderRadius.circular(999),
    ),
    child: Text(
      text,
      style: const TextStyle(
        fontSize: 11.5,
        fontWeight: FontWeight.w600,
        color: muted,
      ),
    ),
  );

  Widget _option({
    required bool on,
    required Color color,
    required String title,
    required String text,
    Widget? extra,
    required VoidCallback onTap,
  }) => InkWell(
    borderRadius: BorderRadius.circular(12),
    onTap: _busy ? null : onTap,
    child: Container(
      margin: const EdgeInsets.only(top: 10),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: on ? color.withValues(alpha: .06) : null,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: on ? color : line, width: 1.5),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            on ? Icons.radio_button_checked : Icons.radio_button_off,
            size: 20,
            color: on ? color : muted,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 2),
                Text(
                  text,
                  style: const TextStyle(
                    fontSize: 12.5,
                    color: muted,
                    height: 1.4,
                  ),
                ),
                ?extra,
              ],
            ),
          ),
        ],
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final plan = _plan;
    final tooMany = plan?.affectedFollowUpItems.nextAfterId != null;
    final commitments = plan?.affectedFollowUpItems.items.length ?? 0;
    final title = _name(widget.name);
    return AlertDialog(
      title: const Text('Delete this meeting?'),
      content: SizedBox(
        width: 480,
        child: plan == null
            ? Padding(
                padding: const EdgeInsets.symmetric(vertical: 24),
                child: Center(
                  child: _error == null
                      ? const CircularProgressIndicator(strokeWidth: 2)
                      : Text(_error!, style: const TextStyle(color: red)),
                ),
              )
            : SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title, style: const TextStyle(color: muted)),
                    const SizedBox(height: 10),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        _chip(
                          plan.audioAssetCount == 0
                              ? 'No recording'
                              : _plural(plan.audioAssetCount, 'recording'),
                        ),
                        _chip(
                          plan.transcriptSegmentCount == 0
                              ? 'No transcript'
                              : 'Transcript, ${_plural(plan.transcriptSegmentCount, 'line')}',
                        ),
                        _chip(_plural(commitments, 'commitment')),
                      ],
                    ),
                    if (plan.audioAssetCount > 0)
                      _option(
                        on: !_whole,
                        color: accent,
                        title: 'Delete the audio only',
                        text: 'Keeps the transcript, notes and commitments.',
                        onTap: () => setState(() => _whole = false),
                      ),
                    _option(
                      on: _whole,
                      color: red,
                      title: 'Delete the whole meeting',
                      text: commitments == 0
                          ? 'Removes the audio, transcript, notes and the meeting.'
                          : 'Removes the audio, transcript, notes and the meeting. '
                                'Its commitments stay, with the source marked as removed.',
                      extra: _whole && commitments > 0
                          ? Padding(
                              padding: const EdgeInsets.only(top: 6),
                              child: InkWell(
                                onTap: () => setState(
                                  () => _alsoCommitments = !_alsoCommitments,
                                ),
                                child: Row(
                                  children: [
                                    Icon(
                                      _alsoCommitments
                                          ? Icons.check_box
                                          : Icons.check_box_outline_blank,
                                      size: 20,
                                      color: _alsoCommitments ? red : muted,
                                    ),
                                    const SizedBox(width: 6),
                                    Text(
                                      'Also delete its ${_plural(commitments, 'commitment')}',
                                      style: const TextStyle(fontSize: 12.5),
                                    ),
                                  ],
                                ),
                              ),
                            )
                          : null,
                      onTap: () => setState(() => _whole = true),
                    ),
                    if (tooMany && _whole)
                      const Padding(
                        padding: EdgeInsets.only(top: 10),
                        child: Text(
                          'Many commitments cite this meeting. They will stay, '
                          'with the source marked as removed.',
                          style: TextStyle(fontSize: 12.5, color: amber),
                        ),
                      ),
                    const SizedBox(height: 12),
                    const Text(
                      'This cannot be undone. Backups and system caches are '
                      'not securely erased.',
                      style: TextStyle(fontSize: 12, color: muted),
                    ),
                    if (_error != null)
                      Padding(
                        padding: const EdgeInsets.only(top: 8),
                        child: Text(
                          _error!,
                          style: const TextStyle(fontSize: 12.5, color: red),
                        ),
                      ),
                  ],
                ),
              ),
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.pop(context),
          child: const Text('Keep meeting'),
        ),
        FilledButton(
          style: FilledButton.styleFrom(backgroundColor: red),
          onPressed: plan == null || _busy ? null : _delete,
          child: Text(
            _busy
                ? 'Deleting\u2026'
                : (_whole ? 'Delete meeting' : 'Delete audio'),
          ),
        ),
      ],
    );
  }
}
