import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../core/follow_up.dart';
import '../../storage/encrypted_meeting_store.dart';
import 'memory_controller.dart';

/// Two distinct, confirmed deletions for the meeting open in [MemoryController].
class MeetingDeletionPanel extends StatefulWidget {
  const MeetingDeletionPanel({
    super.key,
    required this.store,
    required this.memory,
  });

  final EncryptedMeetingStore store;
  final MemoryController memory;

  @override
  State<MeetingDeletionPanel> createState() => _MeetingDeletionPanelState();
}

class _MeetingDeletionPanelState extends State<MeetingDeletionPanel> {
  bool _busy = false;
  String? _message;
  bool _failed = false;

  Future<void> _run(Future<void> Function() action, String done) async {
    setState(() {
      _busy = true;
      _message = null;
    });
    try {
      await action();
      await widget.memory.refreshMeetings();
      if (mounted)
        setState(() {
          _failed = false;
          _message = done;
        });
    } on StorageFailure catch (error) {
      if (mounted)
        setState(() {
          _failed = true;
          _message = error.message;
        });
    } catch (_) {
      if (mounted)
        setState(() {
          _failed = true;
          _message = 'The deletion could not be confirmed. Reopen the meeting to check.';
        });
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _deleteAudio(String meetingId) async {
    final plan = await widget.store.planMeetingDeletion(meetingId);
    if (!mounted) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Delete audio only?'),
        content: Text(
          'This permanently removes ${plan.audioAssetCount} audio '
          'recording(s) for this meeting. The transcript, notes and '
          'commitments stay. Backups and system caches are not securely '
          'erased.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Keep audio'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Delete audio'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    await _run(
      () => widget.store.deleteMeetingAudio(meetingId),
      'Audio deleted. The transcript and notes were kept.',
    );
  }

  Future<void> _deleteMeeting(String meetingId) async {
    final plan = await widget.store.planMeetingDeletion(meetingId);
    if (!mounted) return;
    final affected = plan.affectedFollowUpItems.items;
    if (plan.affectedFollowUpItems.nextAfterId != null) {
      setState(() {
        _failed = true;
        _message =
            'Too many commitments or drafts cite this meeting to review here. '
            'Delete or edit some first.';
      });
      return;
    }
    final choices = await showDialog<Map<String, FollowUpDeletionChoice>>(
      context: context,
      builder: (context) =>
          _EntireMeetingDialog(plan: plan, affected: affected),
    );
    if (choices == null) return;
    await _run(() async {
      await widget.store.deleteMeeting(meetingId, choices: choices);
      widget.memory.closeMeeting();
    }, 'Meeting deleted.');
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.memory,
      builder: (context, _) {
        final open = widget.memory.open;
        if (open == null) return const SizedBox.shrink();
        return Card(
          margin: const EdgeInsets.symmetric(vertical: 8),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Semantics(
                  header: true,
                  child: Text(
                    'Delete',
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 12,
                  runSpacing: 8,
                  children: [
                    OutlinedButton(
                      onPressed: _busy
                          ? null
                          : () => unawaited(_deleteAudio(open.id)),
                      child: const Text('Delete audio only'),
                    ),
                    OutlinedButton(
                      onPressed: _busy
                          ? null
                          : () => unawaited(_deleteMeeting(open.id)),
                      child: const Text('Delete entire meeting'),
                    ),
                  ],
                ),
                if (_message != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Semantics(
                      liveRegion: true,
                      child: Text(
                        _message!,
                        style: TextStyle(
                          color: _failed
                              ? Theme.of(context).colorScheme.error
                              : null,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _EntireMeetingDialog extends StatefulWidget {
  const _EntireMeetingDialog({required this.plan, required this.affected});

  final MeetingDeletionPlan plan;
  final List<MeetingFollowUpImpact> affected;

  @override
  State<_EntireMeetingDialog> createState() => _EntireMeetingDialogState();
}

class _EntireMeetingDialogState extends State<_EntireMeetingDialog> {
  final _choices = <String, FollowUpDeletionChoice>{};

  @override
  Widget build(BuildContext context) {
    final complete = widget.affected.every(
      (a) => _choices.containsKey(a.item.id),
    );
    return AlertDialog(
      title: const Text('Delete entire meeting?'),
      content: SizedBox(
        width: 480,
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                'This permanently removes ${widget.plan.audioAssetCount} '
                'recording(s), ${widget.plan.transcriptRevisionCount} '
                'transcript version(s), ${widget.plan.transcriptSegmentCount} '
                'segment(s) and the notes. Backups and system caches are not '
                'securely erased.',
              ),
              if (widget.affected.isNotEmpty) ...[
                const SizedBox(height: 12),
                const Text(
                  'These commitments or drafts cite this meeting. Choose for '
                  'each one:',
                ),
              ],
              for (final impact in widget.affected) ...[
                const Divider(),
                Text(impact.item.text),
                RadioGroup<FollowUpDeletionChoice>(
                  groupValue: _choices[impact.item.id],
                  onChanged: (value) => setState(() {
                    if (value != null) _choices[impact.item.id] = value;
                  }),
                  child: const Column(
                    children: [
                      RadioListTile<FollowUpDeletionChoice>(
                        value: FollowUpDeletionChoice.keepDetached,
                        title: Text(
                          'Keep it, with citations marked unavailable',
                        ),
                      ),
                      RadioListTile<FollowUpDeletionChoice>(
                        value: FollowUpDeletionChoice.deleteItem,
                        title: Text('Delete it too'),
                      ),
                    ],
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Keep meeting'),
        ),
        FilledButton(
          onPressed: complete ? () => Navigator.pop(context, _choices) : null,
          child: const Text('Delete meeting'),
        ),
      ],
    );
  }
}
