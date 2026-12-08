import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../core_app/app_services.dart';
import '../core_app/commitments_board.dart';
import '../features/automation/meeting_autopilot.dart';
import '../features/calendar/calendar_connect_card.dart';
import '../features/meeting_capture/meeting_capture_controller.dart';
import '../features/meeting_capture/meeting_capture_view.dart';
import '../features/meeting_detection/meeting_detection_banner.dart';
import '../features/preparation/preparation_view.dart';
import '../ui_kit/dictate_panel.dart';
import '../ui_kit/meeting_detail.dart';
import '../ui_kit/settings_body.dart';
import 'stack_list.dart';
import 'triage_list.dart';

const _muted = Color(0xFF6B7780);
const _accent = Color(0xFF1F5F64);

/// "Stack": the first screen is the decisions waiting for you, one card per
/// meeting. Meetings are the source behind a line and open in a drawer, or on
/// their own page.
class StackApp extends StatefulWidget {
  const StackApp({super.key, required this.services, this.page});

  final AppServices services;
  final ValueNotifier<String>? page;

  @override
  State<StackApp> createState() => _StackAppState();
}

class _StackAppState extends State<StackApp> {
  String _page = 'inbox';
  bool _drawer = false;

  AppServices get s => widget.services;

  @override
  void initState() {
    super.initState();
    final mem = widget.services.memory;
    if (!mem.meetingsLoaded && !mem.meetingsLoading) mem.loadInitialMeetings();
    widget.page?.addListener(_fromHarness);
    s.board.load();
    s.autopilot.addListener(_onAutopilot);
  }

  @override
  void dispose() {
    widget.page?.removeListener(_fromHarness);
    s.autopilot.removeListener(_onAutopilot);
    super.dispose();
  }

  void _fromHarness() {
    final name = widget.page!.value;
    setState(() {
      _page = switch (name) {
        'commitments' => 'inbox',
        'meetings' => 'meetings',
        _ => name,
      };
      _drawer = false;
    });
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
    setState(() => _drawer = true);
  }

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        _rail(),
        const VerticalDivider(),
        Expanded(
          child: Column(
            children: [
              _topStrip(),
              Expanded(
                child: Row(
                  children: [
                    Expanded(child: _content()),
                    if (_drawer) ...[
                      const VerticalDivider(),
                      SizedBox(
                        width: 560,
                        child: MeetingDetail(
                          services: s,
                          onClose: () => setState(() => _drawer = false),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _rail() => ListenableBuilder(
    listenable: s.board,
    builder: (_, _) {
      Widget item(
        String id,
        IconData icon,
        String label, {
        int? count,
        Stage? stage,
      }) {
        final on = _page == id;
        return InkWell(
          onTap: () => setState(() {
            _page = id;
            _drawer = false;
          }),
          child: Container(
            height: 36,
            padding: const EdgeInsets.symmetric(horizontal: 14),
            color: on ? const Color(0xFFE4EFEF) : null,
            child: Row(
              children: [
                Icon(icon, size: 17, color: on ? _accent : _muted),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    label,
                    style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: on ? FontWeight.w600 : FontWeight.w400,
                      color: on ? _accent : const Color(0xFF1F2933),
                    ),
                  ),
                ),
                if (count != null && count > 0)
                  Text(
                    '$count',
                    style: TextStyle(
                      fontSize: 12,
                      color: on ? _accent : _muted,
                    ),
                  ),
              ],
            ),
          ),
        );
      }

      return Container(
        width: 190,
        color: const Color(0xFFF1F3F4),
        padding: const EdgeInsets.only(top: 10),
        child: Column(
          children: [
            item(
              'inbox',
              Icons.inbox_outlined,
              'Inbox',
              count: s.board.count(Stage.review),
            ),
            item(
              'mine',
              Icons.person_outline,
              'Mine',
              count: s.board.count(Stage.mine),
            ),
            item(
              'followup',
              Icons.forward_to_inbox_outlined,
              'Follow up',
              count: s.board.count(Stage.followUp),
            ),
            item(
              'rejected',
              Icons.block,
              'Rejected',
              count: s.board.count(Stage.rejected),
            ),
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 8),
              child: Divider(),
            ),
            item('meetings', Icons.forum_outlined, 'Meetings'),
            item('dictate', Icons.mic_none, 'Dictation'),
            item('prepare', Icons.event_note_outlined, 'Prepare'),
            item('settings', Icons.tune, 'Settings'),
            const Spacer(),
            Padding(
              padding: const EdgeInsets.all(10),
              child: ListenableBuilder(
                listenable: s.capture,
                builder: (_, _) => FilledButton.icon(
                  icon: Icon(
                    s.capture.state.isActive
                        ? Icons.stop
                        : Icons.fiber_manual_record,
                    size: 14,
                  ),
                  label: Text(
                    s.capture.state.isActive ? 'Stop recording' : 'Record',
                  ),
                  onPressed: s.toggleRecording,
                ),
              ),
            ),
          ],
        ),
      );
    },
  );

  Widget _topStrip() => ListenableBuilder(
    listenable: Listenable.merge([s.autopilot, s.capture, s.detection]),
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
          if (busy || stage == AutopilotStage.error)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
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
                        color: stage == AutopilotStage.error
                            ? const Color(0xFFB3261E)
                            : _muted,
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
          if (_page == 'inbox' ||
              _page == 'mine' ||
              _page == 'followup' ||
              _page == 'rejected')
            _listHeader(),
        ],
      );
    },
  );

  Widget _listHeader() => ListenableBuilder(
    listenable: s.board,
    builder: (_, _) => Padding(
      padding: const EdgeInsets.fromLTRB(20, 10, 12, 0),
      child: Row(
        children: [
          Text(switch (_page) {
            'mine' => 'Mine',
            'followup' => 'Follow up',
            'rejected' => 'Rejected',
            _ => 'Inbox',
          }, style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w700)),
          const SizedBox(width: 12),
          const Expanded(
            child: Text(
              'J/K move · A accept · R reject · M mine · F follow up · D done · Space select · Enter source',
              style: TextStyle(fontSize: 11.5, color: _muted),
              overflow: TextOverflow.ellipsis,
            ),
          ),
          if (s.board.selected.isNotEmpty)
            FilledButton.icon(
              icon: const Icon(Icons.terminal, size: 15),
              label: Text('Work on ${s.board.selected.length} with Copilot'),
              onPressed: () async {
                final messenger = ScaffoldMessenger.of(context);
                final problem = await s.board.workWithCopilot();
                if (problem != null) {
                  messenger.showSnackBar(SnackBar(content: Text(problem)));
                }
              },
            ),
          TextButton.icon(
            icon: const Icon(Icons.manage_search, size: 16),
            label: Text(s.board.scanning ? 'Scanning…' : 'Scan older'),
            onPressed: s.board.scanning ? null : s.board.scan,
          ),
        ],
      ),
    ),
  );

  Widget _content() {
    switch (_page) {
      case 'mine':
        return TriageList(
          services: s,
          stage: Stage.mine,
          onOpenSource: _openSource,
        );
      case 'followup':
        return TriageList(
          services: s,
          stage: Stage.followUp,
          onOpenSource: _openSource,
        );
      case 'rejected':
        return TriageList(
          services: s,
          stage: Stage.rejected,
          onOpenSource: _openSource,
        );
      case 'meetings':
        return _meetings();
      case 'dictate':
        return DictatePanel(
          status: s.dictation.status,
          active: s.dictation.active,
          autopilot: s.autopilot,
          dictations: s.dictation.items,
          onCopy: s.dictation.onCopy,
          onToggle: s.dictation.onToggle,
        );
      case 'prepare':
        return ListView(
          padding: const EdgeInsets.all(16),
          children: [
            CalendarConnectCard(s.calendar),
            SizedBox(height: 700, child: PreparationView(s.preparation)),
          ],
        );
      case 'settings':
        return SettingsBody(services: s);
      default:
        return StackList(services: s, onOpenSource: _openSource);
    }
  }

  Widget _meetings() => ListenableBuilder(
    listenable: Listenable.merge([s.memory, s.board]),
    builder: (_, _) {
      final rows = s.memory.meetings;
      return Row(
        children: [
          SizedBox(
            width: 340,
            child: ListView(
              children: [
                for (final m in rows)
                  InkWell(
                    onTap: () => s.memory.openMeeting(
                      meetingId: m.id,
                      title: m.title,
                      startedAt: m.startedAt,
                    ),
                    child: Container(
                      color: s.memory.open?.id == m.id
                          ? const Color(0xFFE4EFEF)
                          : null,
                      padding: const EdgeInsets.fromLTRB(16, 9, 12, 9),
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(
                              m.title == 'Meeting'
                                  ? 'Untitled meeting'
                                  : m.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(fontSize: 13.5),
                            ),
                          ),
                          Text(
                            '${m.startedAt.toLocal().hour.toString().padLeft(2, '0')}:${m.startedAt.toLocal().minute.toString().padLeft(2, '0')}',
                            style: const TextStyle(fontSize: 11, color: _muted),
                          ),
                        ],
                      ),
                    ),
                  ),
              ],
            ),
          ),
          const VerticalDivider(),
          Expanded(child: MeetingDetail(services: s)),
        ],
      );
    },
  );
}
