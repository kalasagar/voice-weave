import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../core_app/app_services.dart';
import '../core_app/commitments_board.dart';
import '../features/meeting_capture/live_transcriber.dart';
import '../features/meeting_capture/meeting_capture_controller.dart';
import '../ui_kit/ds.dart';

String meetingTitle(String t) => t == 'Meeting' ? 'Untitled meeting' : t;

String whenLabel(DateTime d) {
  final l = d.toLocal();
  final now = DateTime.now();
  final today = DateTime(now.year, now.month, now.day);
  final day = DateTime(l.year, l.month, l.day);
  final diff = today.difference(day).inDays;
  final hm =
      '${l.hour.toString().padLeft(2, '0')}:${l.minute.toString().padLeft(2, '0')}';
  final name = diff == 0
      ? 'Today'
      : diff == 1
      ? 'Yesterday'
      : '${l.day}/${l.month}';
  return '$name $hm';
}

String _initials(String s) {
  final parts = s.trim().split(RegExp(r'\s+')).where((p) => p.isNotEmpty);
  final letters = parts.take(2).map((p) => p[0]).join();
  return letters.isEmpty ? '·' : letters.toUpperCase();
}

String _plural(int n, String one, [String? many]) =>
    '$n ${n == 1 ? one : (many ?? '${one}s')}';

/// The home screen: a live recording card, a receipt for what the app did on
/// its own, and one "needs a look" card per meeting with commitments that
/// still need a decision.
class InboxPage extends StatefulWidget {
  const InboxPage({
    super.key,
    required this.services,
    required this.onOpenSource,
    required this.onShowRejected,
  });

  final AppServices services;
  final void Function(BoardItem item) onOpenSource;
  final VoidCallback onShowRejected;

  @override
  State<InboxPage> createState() => _InboxPageState();
}

class _InboxPageState extends State<InboxPage> {
  final _collapsed = <String>{};
  bool _seeded = false;

  AppServices get services => widget.services;
  void Function(BoardItem item) get onOpenSource => widget.onOpenSource;
  VoidCallback get onShowRejected => widget.onShowRejected;

  @override
  Widget build(BuildContext context) {
    final s = services;
    final board = s.board;
    return ListenableBuilder(
      listenable: Listenable.merge([board, s.capture, s.autopilot]),
      builder: (context, _) {
        final groups = <String, List<BoardItem>>{};
        for (final i in board.items) {
          if (i.stage == Stage.review) {
            groups.putIfAbsent(i.meeting.id, () => []).add(i);
          }
        }
        if (!_seeded && groups.isNotEmpty) {
          _seeded = true;
          // Newest meeting starts open, older ones collapsed.
          final newest = _newestKey(groups);
          _collapsed.addAll(groups.keys.where((k) => k != newest));
        }
        final main = <Widget>[
          _actions(board, groups),
          if (!s.capture.state.isActive && _recordingStart != null)
            ..._clearStart(),
          if (s.capture.state.isActive) ...[
            _LiveCard(
              key: const ValueKey('live'),
              capture: s.capture,
              onStop: s.toggleRecording,
            ),
            const SizedBox(height: 14),
          ],
          ..._receipt(board),
          if (groups.isEmpty && !s.capture.state.isActive) _empty(board),
          for (final g in groups.values)
            _NeedsLookCard(
              key: ValueKey('needs-${g.first.meeting.id}'),
              group: g,
              services: s,
              onOpenSource: onOpenSource,
              open: !_collapsed.contains(g.first.meeting.id),
              onToggle: () => setState(() {
                final id = g.first.meeting.id;
                if (!_collapsed.remove(id)) _collapsed.add(id);
              }),
            ),
        ];
        return LayoutBuilder(
          builder: (context, c) {
            final wide = c.maxWidth >= 900;
            return ListView(
              padding: const EdgeInsets.fromLTRB(26, 14, 26, 24),
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(child: Column(children: main)),
                    if (wide) ...[
                      const SizedBox(width: 24),
                      SizedBox(width: 300, child: _weekColumn(board)),
                    ],
                  ],
                ),
              ],
            );
          },
        );
      },
    );
  }

  String? _newestKey(Map<String, List<BoardItem>> groups) {
    String? best;
    DateTime? at;
    for (final e in groups.entries) {
      final t = e.value.first.meeting.startedAt;
      if (at == null || t.isAfter(at)) {
        at = t;
        best = e.key;
      }
    }
    return best;
  }

  Widget _actions(
    CommitmentsBoard board,
    Map<String, List<BoardItem>> groups,
  ) => Padding(
    padding: const EdgeInsets.only(bottom: 8),
    child: Row(
      mainAxisAlignment: MainAxisAlignment.end,
      children: [
        if (groups.isNotEmpty)
          TextButton(
            onPressed: () => setState(() {
              if (groups.keys.every(_collapsed.contains)) {
                _collapsed.removeAll(groups.keys);
              } else {
                _collapsed.addAll(groups.keys);
              }
            }),
            child: Text(
              groups.keys.every(_collapsed.contains)
                  ? 'Expand all'
                  : 'Collapse all',
            ),
          ),
        TextButton(
          onPressed: onShowRejected,
          child: Text('Rejected · ${board.count(Stage.rejected)}'),
        ),
        TextButton.icon(
          icon: const Icon(Icons.manage_search, size: 16),
          label: Text(board.scanning ? 'Scanning…' : 'Scan older'),
          onPressed: board.scanning ? null : board.scan,
        ),
      ],
    ),
  );

  /// Newest meeting that has board items; the autopilot does not expose which
  /// meeting its last run handled, so the newest is the best real match.
  BoardItem? _newest(CommitmentsBoard board) {
    BoardItem? best;
    for (final i in board.items) {
      if (best == null || i.meeting.startedAt.isAfter(best.meeting.startedAt)) {
        best = i;
      }
    }
    return best;
  }

  List<Widget> _receipt(CommitmentsBoard board) {
    final ap = services.autopilot;
    final template = ap.lastTemplateName;
    final newest = _newest(board);
    if (template == null || newest == null || ap.isBusy) return const [];
    final count = board.items
        .where((i) => i.meeting.id == newest.meeting.id)
        .length;
    final parts = [
      '$template template ${ap.lastTemplateAutoPicked ? 'picked' : 'used'}',
      _plural(count, 'commitment'),
      if (ap.lastMergedCount > 0) '${ap.lastMergedCount} repeats merged',
    ];
    return [
      Container(
        margin: const EdgeInsets.only(bottom: 14),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        decoration: BoxDecoration(
          color: soft,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: accent.withValues(alpha: .25)),
        ),
        child: Row(
          children: [
            const Icon(Icons.bolt, size: 18, color: accent),
            const SizedBox(width: 10),
            Expanded(
              child: Text.rich(
                TextSpan(
                  children: [
                    TextSpan(
                      text:
                          '${meetingTitle(newest.meeting.title)} '
                          'handled itself. ',
                      style: const TextStyle(
                        fontWeight: FontWeight.w700,
                        color: ink,
                      ),
                    ),
                    TextSpan(
                      text: parts.join(' · '),
                      style: const TextStyle(color: accent),
                    ),
                  ],
                ),
                style: const TextStyle(fontSize: 13.5),
              ),
            ),
          ],
        ),
      ),
    ];
  }

  Widget _weekColumn(CommitmentsBoard board) {
    final since = DateTime.now().subtract(const Duration(days: 7));
    final byMeeting = <String, List<BoardItem>>{};
    for (final i in board.items) {
      if (i.meeting.startedAt.isAfter(since)) {
        byMeeting.putIfAbsent(i.meeting.id, () => []).add(i);
      }
    }
    final meetings = byMeeting.values.toList()
      ..sort(
        (a, b) =>
            b.first.meeting.startedAt.compareTo(a.first.meeting.startedAt),
      );
    final ap = services.autopilot;
    final newest = _newest(board);
    final accepted = byMeeting.values
        .expand((g) => g)
        .where((i) => i.stage != Stage.review && i.stage != Stage.rejected)
        .length;
    final handled = [
      if (meetings.isNotEmpty)
        '${_plural(meetings.length, 'meeting')} with commitments this week',
      if (accepted > 0) '${_plural(accepted, 'commitment')} in your lists now',
      if (ap.lastMergedCount > 0)
        'Merged ${_plural(ap.lastMergedCount, 'repeat')} (last run)',
    ];
    if (meetings.isEmpty) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const _Eyebrow('THIS WEEK'),
        const SizedBox(height: 8),
        for (final g in meetings.take(5))
          Container(
            margin: const EdgeInsets.only(bottom: 10),
            padding: const EdgeInsets.fromLTRB(16, 13, 16, 13),
            decoration: _cardDecoration,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        meetingTitle(g.first.meeting.title),
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    if (newest != null &&
                        g.first.meeting.id == newest.meeting.id &&
                        ap.lastTemplateName != null)
                      Pill(ap.lastTemplateName!, color: muted, fill: sideBg),
                  ],
                ),
                const SizedBox(height: 3),
                Text(
                  '${_plural(g.length, 'commitment')} · '
                  '${whenLabel(g.first.meeting.startedAt)}',
                  style: const TextStyle(fontSize: 12.5, color: muted),
                ),
              ],
            ),
          ),
        if (handled.isNotEmpty) ...[
          const SizedBox(height: 4),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 12),
            decoration: _cardDecoration,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const _Eyebrow('RIGHT NOW'),
                const SizedBox(height: 8),
                for (final h in handled)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 3),
                    child: Text(
                      h,
                      style: const TextStyle(fontSize: 13, color: muted),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ],
    );
  }

  /// Nothing to decide: say so warmly, show what was done, and offer the
  /// next useful step.
  Widget _empty(CommitmentsBoard board) {
    if (board.loading && board.items.isEmpty) {
      return const Padding(
        padding: EdgeInsets.only(top: 80),
        child: Center(child: CircularProgressIndicator()),
      );
    }
    final s = services;
    final mine = board.count(Stage.mine);
    final follow = board.count(Stage.followUp);
    final rejected = board.count(Stage.rejected);
    Widget stat(String n, String label) => Expanded(
      child: Column(
        children: [
          Text(
            n,
            style: const TextStyle(fontSize: 26, fontWeight: FontWeight.w700),
          ),
          Text(label, style: const TextStyle(fontSize: 12.5, color: muted)),
        ],
      ),
    );
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 640),
        child: Container(
          margin: const EdgeInsets.only(top: 24),
          padding: const EdgeInsets.fromLTRB(30, 30, 30, 26),
          decoration: _cardDecoration,
          child: Column(
            children: [
              Container(
                width: 84,
                height: 84,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(24),
                  color: soft,
                ),
                child: const Icon(Icons.check, size: 40, color: accent),
              ),
              const SizedBox(height: 18),
              const Text(
                'Inbox zero. Nothing to decide.',
                style: TextStyle(fontSize: 21, fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 6),
              const Text(
                'New commitments from your calls land here for a quick yes or no.',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 14, color: muted, height: 1.45),
              ),
              if (mine + follow + rejected > 0) ...[
                const SizedBox(height: 22),
                Row(
                  children: [
                    stat('$mine', 'Mine'),
                    stat('$follow', 'Follow up'),
                    stat('$rejected', 'Rejected'),
                  ],
                ),
              ],
              const SizedBox(height: 22),
              Wrap(
                spacing: 10,
                runSpacing: 8,
                alignment: WrapAlignment.center,
                children: [
                  FilledButton.icon(
                    style: _btnShape,
                    icon: const Icon(Icons.fiber_manual_record, size: 14),
                    label: const Text('Record a meeting'),
                    onPressed: s.toggleRecording,
                  ),
                  OutlinedButton.icon(
                    style: _outlineShape,
                    icon: const Icon(Icons.manage_search, size: 16),
                    label: Text(
                      board.scanning ? 'Scanning…' : 'Scan older meetings',
                    ),
                    onPressed: board.scanning ? null : board.scan,
                  ),
                  if (rejected > 0)
                    OutlinedButton(
                      style: _outlineShape,
                      onPressed: onShowRejected,
                      child: const Text('Review rejected'),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

final _cardDecoration = BoxDecoration(
  color: Colors.white,
  borderRadius: BorderRadius.circular(16),
  border: Border.all(color: line),
);

final _btnShape = FilledButton.styleFrom(
  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
);

final _outlineShape = OutlinedButton.styleFrom(
  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
);

class _Eyebrow extends StatelessWidget {
  const _Eyebrow(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Text(
    text,
    style: const TextStyle(
      fontSize: 11,
      letterSpacing: .8,
      color: muted,
      fontWeight: FontWeight.w700,
    ),
  );
}

/// One meeting's commitments awaiting a decision.
class _NeedsLookCard extends StatelessWidget {
  const _NeedsLookCard({
    super.key,
    required this.group,
    required this.services,
    required this.onOpenSource,
    required this.open,
    required this.onToggle,
  });

  final bool open;
  final VoidCallback onToggle;

  final List<BoardItem> group;
  final AppServices services;
  final void Function(BoardItem item) onOpenSource;

  @override
  Widget build(BuildContext context) {
    final s = services;
    final meeting = group.first.meeting;
    final proposed = [
      for (final e in group)
        if (e.item.status == 'proposed') e.item,
    ];
    return Container(
      margin: const EdgeInsets.only(bottom: 14),
      decoration: _cardDecoration,
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 14, 14, 14),
            child: Row(
              children: [
                InkWell(
                  borderRadius: BorderRadius.circular(8),
                  onTap: onToggle,
                  child: Padding(
                    padding: const EdgeInsets.all(2),
                    child: AnimatedRotation(
                      turns: open ? 0 : -0.25,
                      duration: const Duration(milliseconds: 150),
                      child: const Icon(
                        Icons.expand_more,
                        size: 20,
                        color: muted,
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                const Text(
                  'Needs a look',
                  style: TextStyle(fontSize: 15.5, fontWeight: FontWeight.w700),
                ),
                const SizedBox(width: 10),
                Pill(
                  '${group.length} to review',
                  color: amber,
                  fill: amberSoft,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    '${meetingTitle(meeting.title)} · '
                    '${whenLabel(meeting.startedAt)}',
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 12.5, color: muted),
                  ),
                ),
                if (proposed.isNotEmpty) ...[
                  TextButton(
                    style: TextButton.styleFrom(foregroundColor: red),
                    onPressed: () => s.board.setStatusUndoable(
                      proposed,
                      'dropped',
                      'Dropped ${proposed.length} commitments',
                    ),
                    child: Text('Drop all ${proposed.length}'),
                  ),
                  const SizedBox(width: 6),
                  OutlinedButton(
                    style: OutlinedButton.styleFrom(
                      foregroundColor: green,
                      side: const BorderSide(color: green),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10),
                      ),
                    ),
                    onPressed: () => s.board.setStatusMany(proposed, 'open'),
                    child: Text('Keep all ${proposed.length}'),
                  ),
                ],
              ],
            ),
          ),
          if (open)
            for (final e in group)
              _ReviewRow(
                key: ValueKey(e.item.id),
                services: s,
                entry: e,
                onOpen: () => onOpenSource(e),
              ),
        ],
      ),
    );
  }
}

class _ReviewRow extends StatelessWidget {
  const _ReviewRow({
    super.key,
    required this.services,
    required this.entry,
    required this.onOpen,
  });

  final AppServices services;
  final BoardItem entry;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    final board = services.board;
    final item = entry.item;
    final owner = item.owner;
    Widget btn(String label, IconData icon, Color c, VoidCallback onTap) =>
        Padding(
          padding: const EdgeInsets.only(left: 8),
          child: OutlinedButton.icon(
            style: OutlinedButton.styleFrom(
              foregroundColor: c,
              minimumSize: const Size(0, 34),
              padding: const EdgeInsets.symmetric(horizontal: 12),
              side: const BorderSide(color: line),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(10),
              ),
            ),
            icon: Icon(icon, size: 14),
            label: Text(label),
            onPressed: onTap,
          ),
        );
    return Container(
      decoration: const BoxDecoration(
        border: Border(top: BorderSide(color: line)),
      ),
      child: InkWell(
        onTap: onOpen,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(18, 11, 14, 11),
          child: Row(
            children: [
              CircleAvatar(
                radius: 15,
                backgroundColor: soft,
                child: Text(
                  owner == null || owner.trim().isEmpty
                      ? '·'
                      : _initials(owner),
                  style: const TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    color: accent,
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      item.text,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 14.5,
                        fontWeight: FontWeight.w600,
                        height: 1.3,
                      ),
                    ),
                    ItemQuote(store: services.store, itemId: item.id),
                  ],
                ),
              ),
              if (item.status == 'proposed')
                btn(
                  'Keep',
                  Icons.check,
                  green,
                  () => board.setStatus(item, 'open'),
                )
              else ...[
                btn(
                  'Mine',
                  Icons.person_outline,
                  accent,
                  () => board.setStatus(item, 'mine'),
                ),
                btn(
                  'Follow up',
                  Icons.reply,
                  accent,
                  () => board.setStatus(item, 'followup'),
                ),
              ],
              btn(
                'Drop',
                Icons.close,
                red,
                () => board.setStatusUndoable(
                  [item],
                  'dropped',
                  'Dropped 1 commitment',
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Dark card shown while a recording is running: elapsed time, source, live
/// level waveform, the latest transcript lines and a Stop button.
class _LiveCard extends StatefulWidget {
  const _LiveCard({super.key, required this.capture, required this.onStop});

  final MeetingCaptureController capture;
  final VoidCallback onStop;

  @override
  State<_LiveCard> createState() => _LiveCardState();
}

DateTime? _recordingStart;

List<Widget> _clearStart() {
  _recordingStart = null;
  return const [];
}

class _LiveCardState extends State<_LiveCard> {
  static const _bars = 36;
  // Survives leaving and re-entering the Inbox while a call is recording.
  late final DateTime _start = _recordingStart ??= DateTime.now();
  final _levels = List<double>.filled(_bars, 0, growable: true);
  Timer? _tick;

  @override
  void initState() {
    super.initState();
    _tick = Timer.periodic(const Duration(milliseconds: 120), (_) {
      final c = widget.capture;
      final v = c.sourceLevel.value > c.micLevel.value
          ? c.sourceLevel.value
          : c.micLevel.value;
      setState(() {
        _levels
          ..removeAt(0)
          ..add(v.clamp(0.0, 1.0));
      });
    });
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  String get _elapsed {
    final d = DateTime.now().difference(_start);
    final m = d.inMinutes.toString().padLeft(2, '0');
    final sec = (d.inSeconds % 60).toString().padLeft(2, '0');
    return d.inHours > 0 ? '${d.inHours}:$m:$sec' : '$m:$sec';
  }

  @override
  Widget build(BuildContext context) {
    final state = widget.capture.state;
    final pulseOn =
        DateTime.now().difference(_start).inMilliseconds % 1200 < 700;
    final label = switch (state.phase) {
      MeetingCapturePhase.starting => 'Starting',
      MeetingCapturePhase.interrupted => 'Interrupted',
      MeetingCapturePhase.stopping => 'Stopping',
      _ => 'Recording',
    };
    final source = state.selectedSource?.name;
    return Container(
      padding: const EdgeInsets.fromLTRB(20, 16, 20, 16),
      decoration: BoxDecoration(
        color: ink,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          SizedBox(
            width: 220,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    AnimatedOpacity(
                      duration: const Duration(milliseconds: 300),
                      opacity: pulseOn ? 1 : .35,
                      child: Container(
                        width: 11,
                        height: 11,
                        decoration: const BoxDecoration(
                          color: red,
                          shape: BoxShape.circle,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      '$label · $_elapsed',
                      style: const TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.w700,
                        fontSize: 14.5,
                      ),
                    ),
                  ],
                ),
                if (source != null) ...[
                  const SizedBox(height: 4),
                  Text(
                    source,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: Colors.white.withValues(alpha: .65),
                      fontSize: 12.5,
                    ),
                  ),
                ],
                const SizedBox(height: 10),
                SizedBox(
                  height: 30,
                  child: CustomPaint(
                    size: const Size(double.infinity, 30),
                    painter: _WavePainter(List.of(_levels)),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 24),
          Expanded(
            child: ValueListenableBuilder<List<LiveLine>>(
              valueListenable: widget.capture.liveLines,
              builder: (_, lines, _) {
                final recent = lines.length > 2
                    ? lines.sublist(lines.length - 2)
                    : lines;
                if (recent.isEmpty) {
                  return Text(
                    'Listening…',
                    style: TextStyle(
                      color: Colors.white.withValues(alpha: .55),
                      fontSize: 13,
                    ),
                  );
                }
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    for (final l in recent)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 2),
                        child: Text.rich(
                          TextSpan(
                            children: [
                              TextSpan(
                                text: '${l.speaker}: ',
                                style: const TextStyle(
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              TextSpan(text: l.text),
                            ],
                          ),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 13.5,
                            height: 1.35,
                          ),
                        ),
                      ),
                  ],
                );
              },
            ),
          ),
          const SizedBox(width: 16),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Colors.white.withValues(alpha: .14),
              foregroundColor: Colors.white,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(10),
              ),
            ),
            onPressed: widget.onStop,
            child: const Text('Stop'),
          ),
        ],
      ),
    );
  }
}

class _WavePainter extends CustomPainter {
  _WavePainter(this.levels);

  final List<double> levels;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = soft
      ..strokeCap = StrokeCap.round
      ..strokeWidth = 3;
    final step = size.width / levels.length;
    for (var i = 0; i < levels.length; i++) {
      final h = 3 + levels[i] * (size.height - 3);
      final x = step * i + step / 2;
      canvas.drawLine(
        Offset(x, size.height / 2 - h / 2),
        Offset(x, size.height / 2 + h / 2),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(_WavePainter old) => true;
}

/// Mine and Follow up, always visible beside the inbox and the meetings.
/// "Dev will size…" shown as a bold owner then the task.
Widget railText(String text, {bool keepVerb = false, double size = 13}) {
  final m = RegExp(
    r'^([A-Z][\w.\-]*(?: [A-Z][\w.\-]*)?) (will|to|should) (.*)$',
  ).firstMatch(text);
  final style = TextStyle(fontSize: size, height: 1.3, color: ink);
  if (m == null) {
    return Text(
      text,
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
      style: style,
    );
  }
  var rest = m.group(3)!;
  if (keepVerb) {
    rest = '${m.group(2)} $rest';
  } else {
    rest = rest[0].toUpperCase() + rest.substring(1);
  }
  return Text.rich(
    TextSpan(
      style: style,
      children: [
        TextSpan(
          text: m.group(1),
          style: const TextStyle(fontWeight: FontWeight.w700, color: accent),
        ),
        TextSpan(text: ' $rest'),
      ],
    ),
    maxLines: 2,
    overflow: TextOverflow.ellipsis,
  );
}

class CommitmentsRail extends StatelessWidget {
  const CommitmentsRail({
    super.key,
    required this.services,
    required this.onOpenSource,
    required this.onShowStage,
  });

  final AppServices services;
  final void Function(BoardItem item) onOpenSource;
  final void Function(Stage stage) onShowStage;

  @override
  Widget build(BuildContext context) {
    final board = services.board;
    return ListenableBuilder(
      listenable: board,
      builder: (context, _) {
        Widget group(String title, Stage stage) {
          final items = [
            for (final i in board.items)
              if (i.stage == stage && i.item.status != 'done') i,
          ];
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              InkWell(
                onTap: () => onShowStage(stage),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: Row(
                    children: [
                      Text(
                        title.toUpperCase(),
                        style: const TextStyle(
                          fontSize: 11,
                          letterSpacing: .8,
                          color: muted,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const Spacer(),
                      Text(
                        '${items.length}',
                        style: const TextStyle(fontSize: 12, color: muted),
                      ),
                      const Icon(Icons.chevron_right, size: 16, color: muted),
                    ],
                  ),
                ),
              ),
              if (items.isEmpty)
                const Padding(
                  padding: EdgeInsets.only(bottom: 14),
                  child: Text(
                    'Nothing here.',
                    style: TextStyle(fontSize: 12.5, color: muted),
                  ),
                ),
              for (final e in items)
                Container(
                  decoration: const BoxDecoration(
                    border: Border(top: BorderSide(color: line)),
                  ),
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: Row(
                    children: [
                      SizedBox(
                        width: 28,
                        child: Checkbox(
                          visualDensity: VisualDensity.compact,
                          value: board.selected.contains(e.item.id),
                          onChanged: (_) => board.toggle(e.item.id),
                        ),
                      ),
                      Expanded(
                        child: InkWell(
                          onTap: () => onOpenSource(e),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(vertical: 4),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                railText(e.item.text),
                                if (e.item.dueAt != null)
                                  Text(
                                    'due ${dueLabel(e.item.dueAt)}',
                                    style: const TextStyle(
                                      fontSize: 12,
                                      color: muted,
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              const SizedBox(height: 10),
            ],
          );
        }

        return Container(
          width: 300,
          color: const Color(0xFFEDEAE2),
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 12),
          child: Column(
            children: [
              Expanded(
                child: ListView(
                  children: [
                    const Padding(
                      padding: EdgeInsets.only(bottom: 12),
                      child: Text(
                        'YOUR COMMITMENTS',
                        style: TextStyle(
                          fontSize: 11,
                          letterSpacing: .8,
                          fontWeight: FontWeight.w600,
                          color: muted,
                        ),
                      ),
                    ),
                    group('Mine', Stage.mine),
                    group('Follow up', Stage.followUp),
                  ],
                ),
              ),
              SizedBox(
                width: double.infinity,
                child: Tooltip(
                  message: board.selected.isEmpty
                      ? 'Tick commitments above, then work on them together'
                      : '',
                  child: FilledButton.icon(
                    icon: const Icon(Icons.terminal, size: 15),
                    label: Text(
                      board.selected.isEmpty
                          ? 'Work with Copilot'
                          : 'Work on ${board.selected.length} with Copilot',
                    ),
                    onPressed: board.selected.isEmpty
                        ? null
                        : () async {
                            final messenger = ScaffoldMessenger.of(context);
                            final r = await board.workWithCopilot();
                            final problem = r.problem;
                            if (problem != null) {
                              messenger.showSnackBar(
                                SnackBar(content: Text(problem)),
                              );
                            }
                          },
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}
