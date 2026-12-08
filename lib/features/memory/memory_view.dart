import 'package:material_ui/material_ui.dart';

import '../../core/evidence.dart';
import '../../core/meeting.dart';
import '../../storage/encrypted_meeting_store.dart';
import 'memory_controller.dart';
import 'transcript_page.dart';

// Matches lib/presentation/voiceweave_shell.dart's palette so Meetings &
// Memory looks like the rest of the shell. Contrast ratios are against white,
// as noted there.
const _ink = Color(0xFF1F2933);
const _mutedInk = Color(0xFF4A5560); // 7.3:1 on white
const _errorInk = Color(0xFF9B1C1C);
const _borderColor = Color(0xFFD5DADD);

const _minTapTarget = 44.0;
const _transcriptRowHeight = 92.0;

Widget _panel({required Widget child}) => Container(
  width: double.infinity,
  padding: const EdgeInsets.all(16),
  decoration: BoxDecoration(
    color: Colors.white,
    borderRadius: BorderRadius.circular(12),
    border: Border.all(color: _borderColor),
  ),
  child: child,
);

String _formatTimestamp(DateTime value) {
  final local = value.toLocal();
  String two(int n) => n.toString().padLeft(2, '0');
  return '${local.year}-${two(local.month)}-${two(local.day)} '
      '${two(local.hour)}:${two(local.minute)}';
}

String _formatDuration(Duration value) {
  String two(int n) => n.toString().padLeft(2, '0');
  final hours = value.inHours;
  final minutes = value.inMinutes.remainder(60);
  final seconds = value.inSeconds.remainder(60);
  return hours > 0
      ? '$hours:${two(minutes)}:${two(seconds)}'
      : '${two(minutes)}:${two(seconds)}';
}

/// Browses stored meetings: a bounded, paged list and, once a meeting is
/// opened, its notes and transcript. Holds no recording/capture controls and
/// no AI summaries; both are out of scope here.
class MeetingsView extends StatefulWidget {
  const MeetingsView({
    super.key,
    required this.controller,
    this.transcriptHeight = _transcriptRowHeight * 6,
    this.summaryBuilder,
  });

  final MemoryController controller;

  /// Builds the Summary tab for a meeting; without it only Notes and
  /// Transcript are shown.
  final Widget Function(BuildContext context, String meetingId)? summaryBuilder;

  /// Fixed viewport height for the lazily built transcript list.
  final double transcriptHeight;

  @override
  State<MeetingsView> createState() => _MeetingsViewState();
}

class _MeetingsViewState extends State<MeetingsView> {
  @override
  void initState() {
    super.initState();
    if (!widget.controller.meetingsLoaded &&
        !widget.controller.meetingsLoading) {
      widget.controller.loadInitialMeetings();
    }
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: widget.controller,
      builder: (context, _) {
        final controller = widget.controller;
        if (controller.open != null) {
          return _MeetingDetail(
            controller: controller,
            transcriptHeight: widget.transcriptHeight,
            summaryBuilder: widget.summaryBuilder,
          );
        }
        return _MeetingList(controller: controller);
      },
    );
  }
}

class _MeetingList extends StatelessWidget {
  const _MeetingList({required this.controller});

  final MemoryController controller;

  @override
  Widget build(BuildContext context) {
    return _panel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Semantics(
            header: true,
            child: Text(
              'Meetings',
              style: Theme.of(context).textTheme.titleMedium
                  ?.copyWith(color: _ink, fontWeight: FontWeight.w600),
            ),
          ),
          const SizedBox(height: 8),
          if (controller.meetingsError != null)
            Semantics(
              liveRegion: true,
              child: Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Icon(Icons.error_outline, size: 18, color: _errorInk),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        controller.meetingsError!,
                        style: const TextStyle(color: _errorInk),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          if (controller.meetingsLoading && controller.meetings.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 8),
              child: CircularProgressIndicator(
                semanticsLabel: 'Loading meetings',
              ),
            )
          else if (controller.meetings.isEmpty && controller.meetingsLoaded)
            const Text(
              'No stored meetings yet.',
              style: TextStyle(color: _mutedInk),
            )
          else
            for (final meeting in controller.meetings)
              _MeetingTile(
                meeting: meeting,
                onTap: controller.meetingLoading
                    ? null
                    : () => controller.openMeeting(
                        meetingId: meeting.id,
                        title: meeting.title,
                        startedAt: meeting.startedAt,
                      ),
              ),
          const SizedBox(height: 8),
          Row(
            children: [
              if (controller.hasMoreMeetings)
                OutlinedButton(
                  onPressed: controller.meetingsLoading
                      ? null
                      : controller.loadMoreMeetings,
                  child: const Text('More meetings'),
                ),
              const SizedBox(width: 8),
              OutlinedButton(
                onPressed: controller.meetingsLoading
                    ? null
                    : controller.refreshMeetings,
                child: const Text('Refresh meetings'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _MeetingTile extends StatelessWidget {
  const _MeetingTile({required this.meeting, required this.onTap});

  final MeetingOverview meeting;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final enabled = onTap != null;
    return Semantics(
      button: true,
      enabled: enabled,
      label: meeting.title,
      hint: _formatTimestamp(meeting.startedAt),
      onTap: onTap,
      child: ExcludeSemantics(
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(8),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: _minTapTarget),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 4),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    meeting.title,
                    style: TextStyle(
                      color: enabled ? _ink : _mutedInk,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  Text(
                    _formatTimestamp(meeting.startedAt),
                    style: const TextStyle(color: _mutedInk),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _MeetingDetail extends StatefulWidget {
  const _MeetingDetail({
    required this.controller,
    required this.transcriptHeight,
    this.summaryBuilder,
  });

  final MemoryController controller;
  final double transcriptHeight;
  final Widget Function(BuildContext context, String meetingId)? summaryBuilder;

  @override
  State<_MeetingDetail> createState() => _MeetingDetailState();
}

class _MeetingDetailState extends State<_MeetingDetail> {
  late final TextEditingController _notesField;
  final ScrollController _transcriptScroll = ScrollController();
  int _tab = 0; // 0 Summary, 1 Notes, 2 Transcript

  @override
  void initState() {
    super.initState();
    _notesField = TextEditingController(text: widget.controller.draftNotes);
  }

  @override
  void dispose() {
    _notesField.dispose();
    _transcriptScroll.dispose();
    super.dispose();
  }

  /// Pushes a controller-driven change (meeting switch, discard-and-reload)
  /// into the text field without disturbing text the user is mid-typing;
  /// a field edit always updates the controller first, so any remaining
  /// difference came from outside this field.
  void _syncNotesField() {
    final draft = widget.controller.draftNotes;
    if (draft != _notesField.text) {
      _notesField.value = TextEditingValue(text: draft);
    }
  }

  void _maybeScrollToFocusSegment(List<TranscriptSegment> segments) {
    final focusId = widget.controller.focusSegmentId;
    if (focusId == null) return;
    final index = segments.indexWhere((segment) => segment.id == focusId);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (index >= 0 && _transcriptScroll.hasClients) {
        _transcriptScroll.jumpTo(
          (index * _transcriptRowHeight).clamp(
            0.0,
            _transcriptScroll.position.maxScrollExtent,
          ),
        );
      }
      widget.controller.consumeFocusSegment();
    });
  }

  @override
  Widget build(BuildContext context) {
    _syncNotesField();
    final controller = widget.controller;
    final meeting = controller.open!;
    final segments = controller.segments;
    _maybeScrollToFocusSegment(segments);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _panel(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Semantics(
                    button: true,
                    label: 'Back to meetings',
                    onTap: controller.closeMeeting,
                    child: ExcludeSemantics(
                      child: SizedBox(
                        width: _minTapTarget,
                        height: _minTapTarget,
                        child: IconButton(
                          tooltip: 'Back to meetings',
                          icon: const Icon(Icons.arrow_back),
                          onPressed: controller.closeMeeting,
                        ),
                      ),
                    ),
                  ),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Semantics(
                          header: true,
                          child: Text(
                            meeting.title,
                            style: Theme.of(context).textTheme.titleMedium
                                ?.copyWith(fontWeight: FontWeight.w600),
                          ),
                        ),
                        Text(
                          _formatTimestamp(meeting.startedAt),
                          style: const TextStyle(color: _mutedInk),
                        ),
                      ],
                    ),
                  ),
                  Semantics(
                    label: 'Delete meeting',
                    hint: controller.canDeleteMeeting
                        ? null
                        : 'Deleting a meeting is not available yet.',
                    enabled: controller.canDeleteMeeting,
                    button: true,
                    child: ExcludeSemantics(
                      child: SizedBox(
                        width: _minTapTarget,
                        height: _minTapTarget,
                        child: IconButton(
                          tooltip: controller.canDeleteMeeting
                              ? 'Delete meeting'
                              : 'Deleting a meeting is not available yet.',
                          icon: const Icon(Icons.delete_outline),
                          onPressed: controller.canDeleteMeeting ? () {} : null,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
              if (controller.meetingLoading)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 8),
                  child: CircularProgressIndicator(
                    semanticsLabel: 'Loading meeting',
                  ),
                ),
              if (controller.meetingError != null)
                Semantics(
                  liveRegion: true,
                  child: Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Icon(
                          Icons.error_outline,
                          size: 18,
                          color: _errorInk,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                controller.meetingError!,
                                style: const TextStyle(color: _errorInk),
                              ),
                              OutlinedButton(
                                onPressed: controller.retryOpenMeeting,
                                child: const Text('Retry'),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        SegmentedButton<int>(
          segments: [
            if (widget.summaryBuilder != null)
              const ButtonSegment(value: 0, label: Text('Summary')),
            const ButtonSegment(value: 1, label: Text('Notes')),
            const ButtonSegment(value: 2, label: Text('Transcript')),
          ],
          selected: {widget.summaryBuilder == null && _tab == 0 ? 1 : _tab},
          onSelectionChanged: (v) => setState(() => _tab = v.first),
        ),
        const SizedBox(height: 12),
        if (widget.summaryBuilder != null && _tab == 0)
          _panel(child: widget.summaryBuilder!(context, meeting.id)),
        if ((widget.summaryBuilder == null && _tab == 0) || _tab == 1)
          _panel(
            child: _NotesEditor(controller: controller, field: _notesField),
          ),
        if (_tab == 2)
          _panel(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (segments.isEmpty && !controller.meetingLoading)
                  const Text(
                    'No transcript yet. It appears here as soon as the '
                    'recording is transcribed.',
                    style: TextStyle(color: _mutedInk),
                  )
                else ...[
                  for (final segment in segments.take(8))
                    TranscriptLine(segment),
                  if (segments.length > 8)
                    Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: Text(
                        '+ ${segments.length - 8} more lines',
                        style: const TextStyle(color: _mutedInk),
                      ),
                    ),
                  const SizedBox(height: 8),
                  FilledButton.icon(
                    icon: const Icon(Icons.open_in_new, size: 16),
                    label: const Text('Open full transcript'),
                    onPressed: () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => TranscriptPage(
                          title: meeting.title,
                          segments: segments,
                        ),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
      ],
    );
  }
}

class _NotesEditor extends StatelessWidget {
  const _NotesEditor({required this.controller, required this.field});

  final MemoryController controller;
  final TextEditingController field;

  @override
  Widget build(BuildContext context) {
    final conflict = controller.notesConflict;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Semantics(
          header: true,
          child: Text(
            'Notes',
            style: Theme.of(context).textTheme.titleMedium
                ?.copyWith(fontWeight: FontWeight.w600),
          ),
        ),
        const SizedBox(height: 8),
        TextField(
          controller: field,
          maxLines: 8,
          minLines: 3,
          decoration: const InputDecoration(
            border: OutlineInputBorder(),
            hintText: 'Add notes for this meeting.',
          ),
          onChanged: controller.updateDraftNotes,
        ),
        const SizedBox(height: 8),
        if (conflict != null)
          Semantics(
            liveRegion: true,
            child: Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Icon(
                        Icons.warning_amber_outlined,
                        size: 18,
                        color: _errorInk,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          conflict.message,
                          style: const TextStyle(color: _errorInk),
                        ),
                      ),
                    ],
                  ),
                  if (conflict.latestServerNotes != null) ...[
                    const SizedBox(height: 4),
                    const Text(
                      'Latest stored notes:',
                      style: TextStyle(color: _mutedInk),
                    ),
                    Text(
                      conflict.latestServerNotes!.isEmpty
                          ? '(empty)'
                          : conflict.latestServerNotes!,
                      style: const TextStyle(color: _mutedInk),
                    ),
                  ],
                  const SizedBox(height: 4),
                  Wrap(
                    spacing: 8,
                    children: [
                      OutlinedButton(
                        onPressed: controller.notesSaving
                            ? null
                            : controller.discardDraftAndReloadNotes,
                        child: const Text('Discard my edits, reload latest'),
                      ),
                      OutlinedButton(
                        onPressed: controller.notesSaving
                            ? null
                            : controller.overwriteNotesWithDraft,
                        child: const Text('Save anyway (overwrite)'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        if (controller.notesError != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text(
              controller.notesError!,
              style: const TextStyle(color: _errorInk),
            ),
          ),
        Row(
          children: [
            OutlinedButton(
              onPressed: controller.notesDirty && !controller.notesSaving
                  ? controller.saveNotes
                  : null,
              child: const Text('Save notes'),
            ),
            const SizedBox(width: 8),
            if (controller.notesSaving)
              const SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  semanticsLabel: 'Saving notes',
                ),
              )
            else if (!controller.notesDirty)
              const Text('Saved', style: TextStyle(color: _mutedInk)),
          ],
        ),
      ],
    );
  }
}

/// Bounded transcript search across stored meetings. Tapping a result opens
/// that meeting at the matching segment via [controller].
class MemorySearchView extends StatefulWidget {
  const MemorySearchView({super.key, required this.controller});

  final MemoryController controller;

  @override
  State<MemorySearchView> createState() => _MemorySearchViewState();
}

class _MemorySearchViewState extends State<MemorySearchView> {
  final TextEditingController _queryField = TextEditingController();

  @override
  void initState() {
    super.initState();
    _queryField.text = widget.controller.lastSearchQuery;
  }

  @override
  void dispose() {
    _queryField.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: widget.controller,
      builder: (context, _) {
        final controller = widget.controller;
        return _panel(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Semantics(
                header: true,
                child: Text(
                  'Search transcripts',
                  style: Theme.of(context).textTheme.titleMedium
                      ?.copyWith(fontWeight: FontWeight.w600),
                ),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _queryField,
                decoration: const InputDecoration(
                  border: OutlineInputBorder(),
                  hintText: 'Search what was said in stored meetings',
                  prefixIcon: Icon(Icons.search),
                ),
                onSubmitted: controller.search,
                textInputAction: TextInputAction.search,
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  OutlinedButton(
                    onPressed: () => controller.search(_queryField.text),
                    child: const Text('Search'),
                  ),
                  const SizedBox(width: 8),
                  if (controller.searching)
                    const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        semanticsLabel: 'Searching',
                      ),
                    ),
                ],
              ),
              if (controller.searchError != null)
                Semantics(
                  liveRegion: true,
                  child: Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text(
                      controller.searchError!,
                      style: const TextStyle(color: _errorInk),
                    ),
                  ),
                ),
              if (!controller.searching &&
                  controller.searchError == null &&
                  controller.lastSearchQuery.trim().isNotEmpty &&
                  controller.searchResults.isEmpty)
                const Padding(
                  padding: EdgeInsets.only(top: 8),
                  child: Text(
                    'No matching transcript text was found.',
                    style: TextStyle(color: _mutedInk),
                  ),
                ),
              if (controller.searchResults.isNotEmpty)
                ListView.builder(
                  shrinkWrap: true,
                  physics: const NeverScrollableScrollPhysics(),
                  itemCount: controller.searchResults.length,
                  itemBuilder: (context, index) => _SearchResultTile(
                    result: controller.searchResults[index],
                    controller: controller,
                  ),
                ),
            ],
          ),
        );
      },
    );
  }
}

class _SearchResultTile extends StatelessWidget {
  const _SearchResultTile({required this.result, required this.controller});

  final TranscriptSearchResult result;
  final MemoryController controller;

  @override
  Widget build(BuildContext context) {
    final speaker = result.speaker ?? 'Unlabeled speaker';
    return Semantics(
      button: true,
      label:
          '${result.meetingTitle}, $speaker, ${_formatTimestamp(result.startedAt)}',
      onTap: () => controller.openSearchResult(result),
      child: ExcludeSemantics(
        child: InkWell(
          onTap: () => controller.openSearchResult(result),
          borderRadius: BorderRadius.circular(8),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: _minTapTarget),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 4),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    result.meetingTitle,
                    style: const TextStyle(
                      color: _ink,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  Text(
                    '$speaker - ${_formatTimestamp(result.startedAt)} - '
                    '${_formatDuration(result.segmentStart)}',
                    style: const TextStyle(color: _mutedInk, fontSize: 12),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    '"${result.source.quote}"',
                    style: const TextStyle(color: _ink),
                  ),
                  const SizedBox(height: 2),
                  _CitationBadge(
                    future: controller.checkCitation(result.source),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _CitationBadge extends StatelessWidget {
  const _CitationBadge({required this.future});

  final Future<SourceMatch> future;

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<SourceMatch>(
      future: future,
      builder: (context, snapshot) {
        if (!snapshot.hasData && !snapshot.hasError) {
          return const Text(
            'Checking source...',
            style: TextStyle(color: _mutedInk, fontSize: 12),
          );
        }
        final (icon, label, color) = snapshot.hasError
            ? (Icons.error_outline, 'Could not verify source', _errorInk)
            : switch (snapshot.data!) {
                SourceMatch.matching => (
                  Icons.check_circle_outline,
                  'Matches current transcript',
                  _mutedInk,
                ),
                SourceMatch.staleRevision => (
                  Icons.history,
                  'Transcript changed since this match',
                  _errorInk,
                ),
                SourceMatch.unavailable => (
                  Icons.remove_circle_outline,
                  'Source is unavailable',
                  _errorInk,
                ),
                SourceMatch.invalidRange => (
                  Icons.error_outline,
                  'Source span is no longer valid',
                  _errorInk,
                ),
                SourceMatch.quotationChanged => (
                  Icons.error_outline,
                  'Quoted text no longer matches',
                  _errorInk,
                ),
              };
        return Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 14, color: color),
            const SizedBox(width: 4),
            Text(label, style: TextStyle(color: color, fontSize: 12)),
          ],
        );
      },
    );
  }
}
