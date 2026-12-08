import 'package:material_ui/material_ui.dart';

import 'calendar_source.dart';
import 'preparation_controller.dart';

const _mutedInk = Color(0xFF4A5560); // 7.3:1 on white
const _errorInk = Color(0xFF9B1C1C);
const _borderColor = Color(0xFFD5DADD);
const _minTarget = 44.0;

/// Renders a meeting preparation draft from [controller]. Presentation-only:
/// all storage, calendar and brief-writing access goes through the
/// controller, which the shell constructs and owns.
class PreparationView extends StatefulWidget {
  const PreparationView(this.controller, {super.key});

  final PreparationController controller;

  @override
  State<PreparationView> createState() => _PreparationViewState();
}

class _PreparationViewState extends State<PreparationView> {
  @override
  void initState() {
    super.initState();
    widget.controller.loadMeetings();
    widget.controller.loadCommitments();
    widget.controller.autoPrepare();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: widget.controller,
      builder: (context, _) {
        return ListView(
          children: [
            _BriefSection(controller: widget.controller),
            const SizedBox(height: 8),
            ExpansionTile(
              title: const Text('Adjust'),
              tilePadding: EdgeInsets.zero,
              children: [
                _DraftFields(controller: widget.controller),
                const SizedBox(height: 16),
                _MeetingPicker(controller: widget.controller),
                const SizedBox(height: 16),
                _CommitmentPicker(controller: widget.controller),
                if (widget.controller.selectionError != null) ...[
                  const SizedBox(height: 12),
                  _ErrorBanner(
                    message: widget.controller.selectionError!,
                    onDismiss: widget.controller.clearSelectionError,
                  ),
                ],
              ],
            ),
          ],
        );
      },
    );
  }

  String _calendarLabel(CalendarSourceStatus status) => switch (status) {
    CalendarSourceStatus.notConnected => 'not connected',
    CalendarSourceStatus.connected => 'connected',
  };
}

class _ErrorBanner extends StatelessWidget {
  const _ErrorBanner({required this.message, required this.onDismiss});

  final String message;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    return _Panel(
      child: Row(
        children: [
          const Icon(Icons.error_outline, color: _errorInk),
          const SizedBox(width: 8),
          Expanded(
            child: Semantics(
              liveRegion: true,
              child: Text(message, style: const TextStyle(color: _errorInk)),
            ),
          ),
          SizedBox(
            height: _minTarget,
            width: _minTarget,
            child: IconButton(
              tooltip: 'Dismiss',
              onPressed: onDismiss,
              icon: const Icon(Icons.close),
            ),
          ),
        ],
      ),
    );
  }
}

class _DraftFields extends StatefulWidget {
  const _DraftFields({required this.controller});

  final PreparationController controller;

  @override
  State<_DraftFields> createState() => _DraftFieldsState();
}

class _DraftFieldsState extends State<_DraftFields> {
  late final TextEditingController _titleController = TextEditingController(
    text: widget.controller.title,
  )..addListener(() => widget.controller.setTitle(_titleController.text));
  late final TextEditingController _attendeesController =
      TextEditingController(text: widget.controller.attendees)..addListener(
        () => widget.controller.setAttendees(_attendeesController.text),
      );
  late final TextEditingController _agendaController = TextEditingController(
    text: widget.controller.agenda,
  )..addListener(() => widget.controller.setAgenda(_agendaController.text));

  @override
  void dispose() {
    _titleController.dispose();
    _attendeesController.dispose();
    _agendaController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return _Panel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(
            header: true,
            child: Text(
              'Draft',
              style: Theme.of(context).textTheme.titleMedium,
            ),
          ),
          const SizedBox(height: 8),
          Semantics(
            textField: true,
            label: 'Meeting title',
            child: TextField(
              controller: _titleController,
              decoration: const InputDecoration(
                labelText: 'Title',
                border: OutlineInputBorder(),
              ),
            ),
          ),
          const SizedBox(height: 8),
          Semantics(
            textField: true,
            label: 'Attendees',
            child: TextField(
              controller: _attendeesController,
              decoration: const InputDecoration(
                labelText: 'Attendees',
                hintText: 'Names, comma separated',
                border: OutlineInputBorder(),
              ),
            ),
          ),
          const SizedBox(height: 8),
          Semantics(
            textField: true,
            label: 'Agenda or notes',
            child: TextField(
              controller: _agendaController,
              minLines: 2,
              maxLines: 6,
              decoration: const InputDecoration(
                labelText: 'Agenda / notes',
                border: OutlineInputBorder(),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _MeetingPicker extends StatelessWidget {
  const _MeetingPicker({required this.controller});

  final PreparationController controller;

  @override
  Widget build(BuildContext context) {
    final state = controller.meetingPicker;
    return _Panel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(
            header: true,
            child: Text(
              'Past meetings (${controller.selectedMeetings.length}/$maxSelectedMeetings selected)',
              style: Theme.of(context).textTheme.titleMedium,
            ),
          ),
          const SizedBox(height: 8),
          if (state.error != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Semantics(
                liveRegion: true,
                child: Text(
                  state.error!,
                  style: const TextStyle(color: _errorInk),
                ),
              ),
            ),
          if (state.loading)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 16),
              child: Center(
                child: CircularProgressIndicator(
                  semanticsLabel: 'Loading meetings',
                ),
              ),
            )
          else if (state.meetings.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 16),
              child: Text(
                'No past meetings recorded yet.',
                style: TextStyle(color: _mutedInk),
              ),
            )
          else
            for (final meeting in state.meetings)
              ConstrainedBox(
                constraints: const BoxConstraints(minHeight: _minTarget),
                child: CheckboxListTile(
                  controlAffinity: ListTileControlAffinity.leading,
                  contentPadding: EdgeInsets.zero,
                  value: controller.isMeetingSelected(meeting.id),
                  onChanged: (_) => controller.toggleMeetingSelection(meeting),
                  title: Text(meeting.title),
                  subtitle: Text(meeting.startedAt.toLocal().toString()),
                ),
              ),
          if (state.hasMore && !state.loading)
            Align(
              alignment: Alignment.centerLeft,
              child: SizedBox(
                height: _minTarget,
                child: OutlinedButton(
                  onPressed: state.loadingMore
                      ? null
                      : controller.loadMoreMeetings,
                  child: state.loadingMore
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Text('Load more meetings'),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _CommitmentPicker extends StatelessWidget {
  const _CommitmentPicker({required this.controller});

  final PreparationController controller;

  @override
  Widget build(BuildContext context) {
    final state = controller.commitmentPicker;
    return _Panel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(
            header: true,
            child: Text(
              'Open commitments (${controller.selectedCommitments.length}/$maxSelectedCommitments selected)',
              style: Theme.of(context).textTheme.titleMedium,
            ),
          ),
          const SizedBox(height: 8),
          if (state.error != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Semantics(
                liveRegion: true,
                child: Text(
                  state.error!,
                  style: const TextStyle(color: _errorInk),
                ),
              ),
            ),
          if (state.loading)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 16),
              child: Center(
                child: CircularProgressIndicator(
                  semanticsLabel: 'Loading commitments',
                ),
              ),
            )
          else if (state.items.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 16),
              child: Text(
                'No open commitments.',
                style: TextStyle(color: _mutedInk),
              ),
            )
          else
            for (final item in state.items)
              ConstrainedBox(
                constraints: const BoxConstraints(minHeight: _minTarget),
                child: CheckboxListTile(
                  controlAffinity: ListTileControlAffinity.leading,
                  contentPadding: EdgeInsets.zero,
                  value: controller.isCommitmentSelected(item.id),
                  onChanged: (_) => controller.toggleCommitmentSelection(item),
                  title: Text(item.text),
                  subtitle: item.owner == null ? null : Text(item.owner!),
                ),
              ),
          if (state.hasMore && !state.loading)
            Align(
              alignment: Alignment.centerLeft,
              child: SizedBox(
                height: _minTarget,
                child: OutlinedButton(
                  onPressed: state.loadingMore
                      ? null
                      : controller.loadMoreCommitments,
                  child: state.loadingMore
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Text('Load more commitments'),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _BriefSection extends StatefulWidget {
  const _BriefSection({required this.controller});

  final PreparationController controller;

  @override
  State<_BriefSection> createState() => _BriefSectionState();
}

class _BriefSectionState extends State<_BriefSection> {
  late final _briefController = TextEditingController(
    text: widget.controller.editedBrief,
  );
  String _syncedFrom = '';

  @override
  void dispose() {
    _briefController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // The text field only mirrors the controller's edited copy when that
    // copy changes from outside this field (a build or a reset); the
    // user's own keystrokes flow the other way via onChanged below.
    if (_briefController.text != widget.controller.editedBrief &&
        _syncedFrom != widget.controller.editedBrief) {
      _briefController.text = widget.controller.editedBrief;
      _syncedFrom = widget.controller.editedBrief;
    }
    return _Panel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            widget.controller.title.isEmpty
                ? 'Next meeting'
                : widget.controller.title,
            style: Theme.of(context).textTheme.titleMedium,
          ),
          const SizedBox(height: 8),
          if (widget.controller.buildError != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Semantics(
                liveRegion: true,
                child: Text(
                  widget.controller.buildError!,
                  style: const TextStyle(color: _errorInk),
                ),
              ),
            ),
          Row(
            children: [
              SizedBox(
                height: _minTarget,
                child: FilledButton(
                  onPressed: widget.controller.buildingBrief
                      ? null
                      : widget.controller.buildBrief,
                  child: widget.controller.buildingBrief
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Colors.white,
                            semanticsLabel: 'Building brief',
                          ),
                        )
                      : Text(
                          widget.controller.hasGeneratedBrief
                              ? 'Refresh'
                              : 'Prepare',
                        ),
                ),
              ),
              const SizedBox(width: 8),
              if (widget.controller.hasGeneratedBrief)
                SizedBox(
                  height: _minTarget,
                  child: TextButton(
                    onPressed: widget.controller.resetEditedBriefToGenerated,
                    child: const Text('Undo edits'),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 8),
          if (!widget.controller.hasGeneratedBrief)
            const Text(
              'Nothing prepared. With the calendar connected, the next '
              'meeting in the coming day is prepared automatically; or open '
              'Adjust, fill in a title, and tap Prepare.',
              style: TextStyle(color: _mutedInk),
            )
          else ...[
            Semantics(
              textField: true,
              label: 'Preparation brief text, editable',
              child: TextField(
                controller: _briefController,
                minLines: 8,
                maxLines: 24,
                onChanged: widget.controller.updateEditedBrief,
                decoration: const InputDecoration(border: OutlineInputBorder()),
              ),
            ),
            const SizedBox(height: 8),
            Align(
              alignment: Alignment.centerRight,
              child: SizedBox(
                height: _minTarget,
                child: OutlinedButton.icon(
                  onPressed: widget.controller.copyEditedBriefToClipboard,
                  icon: const Icon(Icons.copy_outlined),
                  label: const Text('Copy brief'),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _Panel extends StatelessWidget {
  const _Panel({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(bottom: 4),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: _borderColor),
      ),
      child: child,
    );
  }
}
