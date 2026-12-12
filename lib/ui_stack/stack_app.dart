import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../core_app/app_services.dart';
import '../core_app/dev_flags.dart';
import '../core_app/commitments_board.dart';
import '../features/automation/meeting_autopilot.dart';
import '../features/meeting_capture/meeting_capture_controller.dart';
import '../features/meeting_capture/meeting_capture_view.dart';
import '../features/meeting_detection/meeting_detection_banner.dart';
import '../core_app/debug_hooks.dart';
import '../ui_kit/ds.dart';
import '../ui_kit/recording_terms.dart';
import '../ui_kit/settings_body.dart';
import '../ui_kit/toast_host.dart';
import 'all_commitments_page.dart';
import 'command_palette.dart';
import 'dictation_page.dart';
import 'dictations_page.dart';
import 'focus_page.dart';
import 'inbox_page.dart';
import 'keyboard_page.dart';
import 'meetings_page.dart';
import 'prepare_page.dart';
import 'triage_list.dart';
import 'vocabulary_page.dart';

/// Voice Weave's window: a slim icon rail, a top bar with search, the page,
/// and (on the inbox and meetings) your commitments always in view.
class StackApp extends StatefulWidget {
  const StackApp({super.key, required this.services, this.page});

  final AppServices services;
  final ValueNotifier<String>? page;

  @override
  State<StackApp> createState() => _StackAppState();
}

class _StackAppState extends State<StackApp> {
  String _page = 'focus';
  bool _stylesLoaded = false;

  AppServices get s => widget.services;

  @override
  void initState() {
    super.initState();
    final mem = s.memory;
    if (!mem.meetingsLoaded && !mem.meetingsLoading) mem.loadInitialMeetings();
    widget.page?.addListener(_fromHarness);
    s.board.load();
    s.autopilot.addListener(_onAutopilot);
    // First thing on a fresh install: the recording terms. Skipped for the
    // development harness, which must not be blocked by a dialog.
    if (!s.settings.recordingConsent && !DevFlags.enabled) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) showRecordingTerms(context, s.settings);
      });
    }
  }

  @override
  void dispose() {
    widget.page?.removeListener(_fromHarness);
    s.autopilot.removeListener(_onAutopilot);
    super.dispose();
  }

  void _fromHarness() {
    final name = widget.page!.value;
    setState(
      () => _page = switch (name) {
        'commitments' => 'inbox',
        _ => name,
      },
    );
  }

  void _onAutopilot() {
    if (s.autopilot.status.stage == AutopilotStage.done) s.board.load();
  }

  void _openSource(BoardItem item) {
    s.memory.openMeeting(
      meetingId: item.meeting.id,
      title: item.meeting.title,
      startedAt: item.meeting.startedAt,
    );
    setState(() => _page = 'meetings');
  }

  void _showStage(Stage stage) => setState(
    () => _page = switch (stage) {
      Stage.mine => 'mine',
      Stage.followUp => 'followup',
      Stage.rejected => 'rejected',
      Stage.review => 'inbox',
    },
  );

  /// ⌘K: the command palette.
  void _focusSearch() {
    final rec = s.capture.state.isActive;
    PaletteAction go(String label, IconData icon, String id) =>
        PaletteAction(label, icon, () => setState(() => _page = id));
    final board = s.board;
    showCommandPalette(
      context,
      onSearch: _runSearch,
      actions: [
        go('Go to Inbox', Icons.inbox_outlined, 'inbox'),
        go('Go to Focus', Icons.center_focus_strong_outlined, 'focus'),
        go('Go to All commitments', Icons.checklist, 'all'),
        go('Go to Meetings', Icons.groups_outlined, 'meetings'),
        go('Go to Dictation', Icons.mic_none, 'dictate'),
        go('Go to Vocabulary', Icons.menu_book_outlined, 'vocab'),
        go('Go to Prepare', Icons.event_note_outlined, 'prepare'),
        go('Go to Settings', Icons.tune, 'settings'),
        PaletteAction(
          rec ? 'Stop recording' : 'Record this meeting',
          rec ? Icons.stop : Icons.fiber_manual_record,
          s.toggleRecording,
        ),
        PaletteAction('New note', Icons.add, _newNote),
        if (board.selected.isNotEmpty)
          PaletteAction(
            'Work with Copilot on selection (${board.selected.length})',
            Icons.auto_awesome_outlined,
            () async {
              final messenger = ScaffoldMessenger.of(context);
              final r = await board.workWithCopilot();
              final problem = r.problem;
              if (problem != null) {
                messenger.showSnackBar(SnackBar(content: Text(problem)));
              }
            },
          ),
      ],
    );
  }

  void _runSearch(String q) {
    if (q.trim().length < 2) return;
    s.memory.search(q.trim());
    setState(() => _page = 'search');
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: s.settings,
      builder: (context, _) => _shell(),
    );
  }

  Widget _shell() {
    return ToastHost(
      child: CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.keyK, meta: true):
              _focusSearch,
        },
        child: Row(
          children: [
            _rail(),
            const VerticalDivider(),
            Expanded(
              child: Column(
                children: [
                  if (s.settings.topBar != 'hidden') _topBar(),
                  _strips(),
                  Expanded(child: _body()),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ----- rail -----

  Widget _rail() => ListenableBuilder(
    listenable: Listenable.merge([s.board, s.capture]),
    builder: (_, _) {
      Widget item(String id, IconData icon, String label, {int badge = 0}) {
        final on =
            _page == id ||
            (id == 'focus' && const {'mine', 'followup'}.contains(_page)) ||
            (id == 'inbox' && _page == 'rejected') ||
            (id == 'meetings' && _page == 'search') ||
            (id == 'dictate' && (_page == 'keys' || _page == 'dictations'));
        return InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: () => setState(() => _page = id),
          child: Container(
            width: 64,
            padding: const EdgeInsets.symmetric(vertical: 7),
            margin: const EdgeInsets.only(bottom: 4),
            decoration: BoxDecoration(
              color: on ? Colors.white : null,
              borderRadius: BorderRadius.circular(12),
              border: on ? Border.all(color: line) : null,
            ),
            child: Stack(
              alignment: Alignment.topCenter,
              children: [
                Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(icon, size: 21, color: on ? accent : muted),
                    const SizedBox(height: 3),
                    Text(
                      label,
                      maxLines: 1,
                      style: TextStyle(
                        fontSize: 10.5,
                        fontWeight: on ? FontWeight.w600 : FontWeight.w500,
                        color: on ? accent : muted,
                      ),
                    ),
                  ],
                ),
                if (badge > 0)
                  Positioned(
                    top: -2,
                    right: 6,
                    child: Container(
                      constraints: const BoxConstraints(minWidth: 16),
                      height: 16,
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                      decoration: BoxDecoration(
                        color: red,
                        borderRadius: BorderRadius.circular(8),
                      ),
                      alignment: Alignment.center,
                      child: Text(
                        '$badge',
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 10,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        );
      }

      final recording = s.capture.state.isActive;
      final focusCount =
          s.board.count(Stage.mine) + s.board.count(Stage.followUp);
      return Container(
        width: 76,
        color: sideBg,
        padding: const EdgeInsets.symmetric(vertical: 12),
        child: Column(
          children: [
            Container(
              width: 38,
              height: 38,
              margin: const EdgeInsets.only(bottom: 12),
              padding: const EdgeInsets.all(5),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(11),
                border: Border.all(color: line),
              ),
              child: Image.asset('assets/brand/mark.png', fit: BoxFit.contain),
            ),
            item(
              'inbox',
              Icons.inbox_outlined,
              'Inbox',
              badge: s.board.count(Stage.review),
            ),
            item(
              'focus',
              Icons.center_focus_strong_outlined,
              'Focus',
              badge: focusCount,
            ),
            item('all', Icons.checklist, 'All'),
            Container(
              width: 36,
              height: 1,
              margin: const EdgeInsets.symmetric(vertical: 6),
              color: line,
            ),
            item('meetings', Icons.groups_outlined, 'Meetings'),
            item('dictate', Icons.mic_none, 'Dictation'),
            item('vocab', Icons.menu_book_outlined, 'Vocab'),
            item('prepare', Icons.event_note_outlined, 'Prepare'),
            item('settings', Icons.tune, 'Settings'),
            const Spacer(),
            Tooltip(
              message: recording ? 'Stop recording' : 'Record this meeting',
              child: InkWell(
                customBorder: const CircleBorder(),
                onTap: s.toggleRecording,
                child: Container(
                  width: 44,
                  height: 44,
                  decoration: const BoxDecoration(
                    color: red,
                    shape: BoxShape.circle,
                  ),
                  child: Icon(
                    recording ? Icons.stop : Icons.fiber_manual_record,
                    color: Colors.white,
                    size: recording ? 22 : 18,
                  ),
                ),
              ),
            ),
          ],
        ),
      );
    },
  );

  // ----- top bar and status strips -----

  String get _title => switch (_page) {
    'focus' => 'Focus',
    'inbox' => 'Inbox',
    'all' => 'All commitments',
    'mine' => 'Mine',
    'followup' => 'Follow up',
    'rejected' => 'Rejected',
    'meetings' || 'search' => 'Meetings',
    'dictate' || 'dictations' => 'Dictation',
    'keys' => 'Keyboard',
    'vocab' => 'Vocabulary',
    'prepare' => 'Prepare',
    _ => 'Settings',
  };

  String? get _subtitle => switch (_page) {
    'inbox' => 'Auto-triaged. Change only what is wrong.',
    'focus' => 'Act on what is yours or waiting',
    'all' => 'Every commitment, searchable',
    'meetings' => 'Recordings, notes and summaries',
    'search' => 'Results across your meetings',
    'dictate' => 'Speak anywhere, text appears',
    'vocab' => 'Words the app should know',
    'prepare' => 'Get ready for what is next',
    _ => null,
  };

  Widget _topBar() {
    final compact = s.settings.topBar == 'compact';
    final sub = _subtitle;
    return Container(
      height: compact ? 48 : 76,
      padding: const EdgeInsets.symmetric(horizontal: 26),
      decoration: const BoxDecoration(
        border: Border(bottom: BorderSide(color: line)),
      ),
      child: Row(
        children: [
          Flexible(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  _title,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: compact ? 18 : 27,
                    fontWeight: FontWeight.w700,
                    color: ink,
                    height: 1.1,
                  ),
                ),
                if (!compact && sub != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 3),
                    child: Text(
                      sub,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 13, color: muted),
                    ),
                  ),
              ],
            ),
          ),
          const Spacer(),
          if (compact)
            IconButton(
              tooltip: 'Search (⌘K)',
              icon: const Icon(Icons.search, size: 19),
              onPressed: _focusSearch,
            )
          else
            InkWell(
              borderRadius: BorderRadius.circular(22),
              onTap: _focusSearch,
              child: Container(
                width: 300,
                height: 40,
                padding: const EdgeInsets.symmetric(horizontal: 14),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(22),
                  border: Border.all(color: line),
                ),
                child: Row(
                  children: [
                    const Icon(Icons.search, size: 18, color: muted),
                    const SizedBox(width: 8),
                    const Expanded(
                      child: Text(
                        'Search or jump to…',
                        style: TextStyle(fontSize: 13.5, color: muted),
                      ),
                    ),
                    kbdChip('⌘K'),
                  ],
                ),
              ),
            ),
          const SizedBox(width: 12),
          FilledButton.icon(
            icon: const Icon(Icons.add, size: 16),
            label: const Text('New note'),
            onPressed: _newNote,
          ),
        ],
      ),
    );
  }

  /// An empty note you type into: a meeting with no recording, opened on
  /// its Notes tab.
  Future<void> _newNote() async {
    final id = 'note-${DateTime.now().microsecondsSinceEpoch}';
    final now = DateTime.now();
    await s.store.createMeeting(id: id, title: 'New note', startedAt: now);
    await s.memory.refreshMeetings();
    await s.memory.openMeeting(
      meetingId: id,
      title: 'New note',
      startedAt: now,
    );
    debugMeetingTab.value = 2;
    if (mounted) setState(() => _page = 'meetings');
  }

  /// One line for the queue: what is waiting and why, or what failed.
  Widget _queueStrip() {
    final q = s.queue;
    final waiting = q.waiting.length;
    final failed = q.failedJobs.length;
    final text = [
      if (waiting > 0)
        '$waiting waiting in line'
            '${q.holdReason == null ? '' : ': ${q.holdReason}. Retrying automatically'}',
      if (failed > 0) '$failed could not be finished',
    ].join(' · ');
    return Padding(
      padding: const EdgeInsets.fromLTRB(26, 8, 26, 0),
      child: Row(
        children: [
          Icon(
            failed > 0 && waiting == 0
                ? Icons.error_outline
                : Icons.hourglass_top,
            size: 14,
            color: failed > 0 && waiting == 0 ? red : muted,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              text,
              style: TextStyle(
                fontSize: 12.5,
                color: failed > 0 && waiting == 0 ? red : muted,
              ),
            ),
          ),
          if (failed > 0)
            TextButton(onPressed: q.retryAllFailed, child: const Text('Retry')),
        ],
      ),
    );
  }

  Widget _strips() => ListenableBuilder(
    listenable: Listenable.merge([
      s.autopilot,
      s.capture,
      s.detection,
      s.queue,
    ]),
    builder: (_, _) {
      final stage = s.autopilot.status.stage;
      final busy =
          stage == AutopilotStage.transcribing ||
          stage == AutopilotStage.summarizing;
      return Column(
        children: [
          MeetingDetectionBanner(
            controller: s.detection,
            onRecord: s.detection.accept,
            onDismiss: () => s.detection.dismiss(),
          ),
          if (s.capture.state.isActive ||
              s.capture.state.phase == MeetingCapturePhase.error)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 6, 12, 0),
              child: MeetingCaptureView(s.capture),
            ),
          if (_page != 'dictate' &&
              _page != 'dictations' &&
              (s.queue.waiting.isNotEmpty || s.queue.failedJobs.isNotEmpty))
            _queueStrip(),
          if (busy || stage == AutopilotStage.error)
            Padding(
              padding: const EdgeInsets.fromLTRB(26, 8, 26, 0),
              child: Row(
                children: [
                  if (busy)
                    const SizedBox(
                      width: 12,
                      height: 12,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      s.autopilot.status.message ?? '',
                      style: TextStyle(
                        fontSize: 12.5,
                        color: stage == AutopilotStage.error ? red : muted,
                      ),
                    ),
                  ),
                  if (stage == AutopilotStage.error)
                    TextButton(
                      onPressed: s.autopilot.retryLast,
                      child: const Text('Retry'),
                    ),
                ],
              ),
            ),
        ],
      );
    },
  );

  // ----- body -----

  Widget _withRail(Widget child) => LayoutBuilder(
    builder: (context, c) => Row(
      children: [
        Expanded(child: child),
        if (s.settings.commitmentsRail && c.maxWidth >= 1100) ...[
          const VerticalDivider(),
          CommitmentsRail(
            services: s,
            onOpenSource: _openSource,
            onShowStage: _showStage,
          ),
        ],
      ],
    ),
  );

  Widget _body() {
    switch (_page) {
      case 'focus':
        return FocusPage(
          services: s,
          onOpenSource: _openSource,
          onReview: () => setState(() => _page = 'inbox'),
        );
      case 'all':
        return AllCommitmentsPage(services: s, onOpenSource: _openSource);
      case 'mine':
        return _listPage(Stage.mine);
      case 'followup':
        return _listPage(Stage.followUp);
      case 'rejected':
        return _listPage(Stage.rejected);
      case 'meetings':
        return _withRail(MeetingsPage(services: s));
      case 'search':
        return _searchResults();
      case 'dictate':
        if (!_stylesLoaded) {
          _stylesLoaded = true;
          s.personalization.loadAppStylesFirstPage();
        }
        return DictationPage(
          services: s,
          onShowKeyboard: () => setState(() => _page = 'keys'),
          onShowAll: () => setState(() => _page = 'dictations'),
        );
      case 'dictations':
        return DictationsPage(
          services: s,
          onBack: () => setState(() => _page = 'dictate'),
        );
      case 'keys':
        return KeyboardPage(onBack: () => setState(() => _page = 'dictate'));
      case 'vocab':
        return VocabularyPage(services: s);
      case 'prepare':
        return PreparePage(
          services: s,
          onOpenMeetings: () => setState(() => _page = 'meetings'),
          onRecord: s.toggleRecording,
        );
      case 'settings':
        return SettingsBody(services: s);
      default:
        // The inbox carries its own "This week" column, so the shared
        // commitments rail would only repeat it.
        return InboxPage(
          services: s,
          onOpenSource: _openSource,
          onShowRejected: () => setState(() => _page = 'rejected'),
        );
    }
  }

  Widget _listPage(Stage stage) => Column(
    children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(20, 10, 12, 0),
        child: Row(
          children: [
            IconButton(
              icon: const Icon(Icons.arrow_back, size: 18),
              onPressed: () => setState(
                () => _page = stage == Stage.rejected ? 'inbox' : 'focus',
              ),
            ),
            Text(
              switch (stage) {
                Stage.mine => 'Mine',
                Stage.followUp => 'Follow up',
                Stage.rejected => 'Rejected',
                Stage.review => 'Inbox',
              },
              style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w700),
            ),
          ],
        ),
      ),
      Expanded(
        child: TriageList(services: s, stage: stage, onOpenSource: _openSource),
      ),
    ],
  );

  Widget _searchResults() => ListenableBuilder(
    listenable: s.memory,
    builder: (_, _) {
      final r = s.memory.searchResults;
      return ListView(
        padding: const EdgeInsets.fromLTRB(26, 18, 26, 24),
        children: [
          Text(
            s.memory.searching
                ? 'Searching…'
                : '${r.length} result${r.length == 1 ? '' : 's'} for “${s.memory.lastSearchQuery}”',
            style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 12),
          for (final x in r)
            InkWell(
              onTap: () {
                s.memory.openSearchResult(x);
                setState(() => _page = 'meetings');
              },
              child: Container(
                margin: const EdgeInsets.only(bottom: 8),
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: line),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '${meetingTitle(x.meetingTitle)} · ${whenLabel(x.startedAt)}',
                      style: const TextStyle(
                        fontSize: 12.5,
                        color: accent,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      '“${x.source.quote}”',
                      style: const TextStyle(fontSize: 14, height: 1.4),
                    ),
                  ],
                ),
              ),
            ),
        ],
      );
    },
  );
}
