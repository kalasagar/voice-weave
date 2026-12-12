import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../core_app/app_services.dart';
import '../core_app/commitments_board.dart';
import '../core_app/debug_hooks.dart';
import '../core_app/toaster.dart';
import '../features/commitments/copilot_session_launcher.dart';
import '../features/commitments/focus_pins.dart';
import '../features/commitments/nudge_drafter.dart';
import '../features/intelligence/local_model_client.dart';
import '../ui_kit/ds.dart';
import 'inbox_page.dart';

/// Home: one switch between the two jobs. Mine is what you owe (do it);
/// Follow up is what others owe you (chase it). Commitments are grouped by
/// meeting (or by person), any number can be ticked, and the Copilot panel on
/// the right says exactly what a session will receive. There are no due
/// dates: age is how long ago it was promised, and priority is your own
/// "today" pick, which has no limit.
class FocusPage extends StatefulWidget {
  const FocusPage({
    super.key,
    required this.services,
    required this.onOpenSource,
    required this.onReview,
  });

  final AppServices services;
  final void Function(BoardItem item) onOpenSource;
  final VoidCallback onReview;

  @override
  State<FocusPage> createState() => _FocusPageState();
}

class _FocusPageState extends State<FocusPage> {
  bool _mine = true;

  /// Files chosen per meeting: 'summary', 'transcript', 'notes'. Summary is
  /// ticked by default; nothing else is attached unless you choose it.
  final _attach = <String, Set<String>>{};

  /// Meetings added by hand, beyond those the ticked commitments come from.
  final _extras = <String, ({String title, DateTime start})>{};
  String _template = 'work';
  final _prompt = TextEditingController(text: defaultCopilotPrompt);
  final _drafts = <String, _Draft>{};
  final _quotes = <String, Future<String>>{};
  final _probes = <String, Future<MeetingFiles>>{};
  int _lastBoardSize = -1;
  final _nudger = NudgeDrafter();

  AppServices get s => widget.services;

  @override
  void initState() {
    super.initState();
    FocusPins.instance.load();
    debugFocusTab.addListener(_fromHarness);
  }

  void _fromHarness() => _switchTab(debugFocusTab.value == 0);

  /// Ticks belong to one tab, so they clear when you switch.
  void _switchTab(bool mine) {
    if (mine == _mine) return;
    s.board.clearSelected();
    setState(() {
      _mine = mine;
      _template = mine ? 'work' : 'chase';
      _prompt.text = _templates(mine)[_template]!.$2;
    });
  }

  @override
  void dispose() {
    debugFocusTab.removeListener(_fromHarness);
    _prompt.dispose();
    super.dispose();
  }

  static int _days(DateTime d) => DateTime.now().difference(d).inDays;

  static String _age(DateTime d) {
    final n = _days(d);
    return n <= 0
        ? 'promised today'
        : n == 1
        ? 'promised yesterday'
        : 'promised $n days ago';
  }

  static String _cap(String t) => t[0].toUpperCase() + t.substring(1);

  static Color _ageColor(DateTime d) {
    final n = _days(d);
    return n >= 4
        ? red
        : n >= 2
        ? amber
        : muted;
  }

  Future<MeetingFiles> _probe(String meetingId) => _probes.putIfAbsent(
    meetingId,
    () => probeMeetingFiles(s.store, meetingId),
  );

  Future<String> _quoteOf(String itemId) =>
      _quotes.putIfAbsent(itemId, () async {
        try {
          final page = await s.store.listFollowUpItemSources(itemId, limit: 1);
          return page.sources.firstOrNull?.source.reference?.quote ?? '';
        } catch (_) {
          return '';
        }
      });

  @override
  Widget build(BuildContext context) {
    final board = s.board;
    return ListenableBuilder(
      listenable: Listenable.merge([board, FocusPins.instance]),
      builder: (context, _) {
        final mine = [
          for (final i in board.items)
            if (i.item.status == 'mine') i,
        ]..sort((a, b) => a.item.createdAt.compareTo(b.item.createdAt));
        final waiting = [
          for (final i in board.items)
            if (i.stage == Stage.followUp) i,
        ]..sort((a, b) => a.item.createdAt.compareTo(b.item.createdAt));
        // Files can appear after a meeting finishes processing, so re-probe
        // when the board reloads.
        if (board.items.length != _lastBoardSize) {
          _lastBoardSize = board.items.length;
          _probes.clear();
        }
        final tabItems = _mine ? mine : waiting;
        // Ticks that belong to the other tab or to finished items drop away.
        final live = {for (final i in board.items) i.item.id};
        board.selected.removeWhere((id) => !live.contains(id));
        return Padding(
          padding: const EdgeInsets.fromLTRB(26, 18, 26, 0),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _header(board, mine.length, waiting.length, tabItems),
              const SizedBox(height: 14),
              Expanded(
                child: tabItems.isEmpty
                    ? (_mine ? _mineEmpty(board) : _followEmpty())
                    : _body(board, tabItems),
              ),
            ],
          ),
        );
      },
    );
  }

  // ----- header -----

  Widget _header(
    CommitmentsBoard board,
    int mine,
    int follow,
    List<BoardItem> tabItems,
  ) {
    Widget tab(String label, int n, bool on, VoidCallback tap) => InkWell(
      borderRadius: BorderRadius.circular(8),
      onTap: tap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
        decoration: BoxDecoration(
          color: on ? Colors.white : null,
          borderRadius: BorderRadius.circular(8),
          boxShadow: on
              ? const [BoxShadow(color: Color(0x24000000), blurRadius: 2)]
              : null,
        ),
        child: Row(
          children: [
            Text(
              label,
              style: TextStyle(
                fontWeight: FontWeight.w600,
                color: on ? accent : muted,
              ),
            ),
            const SizedBox(width: 7),
            Pill('$n', color: on ? accent : muted, fill: on ? soft : line),
          ],
        ),
      ),
    );
    final ids = [for (final i in tabItems) i.item.id];
    final allOn = ids.isNotEmpty && ids.every(board.selected.contains);
    final planned = tabItems
        .where((i) => FocusPins.instance.isPinned(i.item.id))
        .length;
    return Row(
      children: [
        const Text(
          'Focus',
          style: TextStyle(fontSize: 26, fontWeight: FontWeight.w700),
        ),
        const SizedBox(width: 16),
        Container(
          padding: const EdgeInsets.all(3),
          decoration: BoxDecoration(
            color: const Color(0xFFF1F3F5),
            borderRadius: BorderRadius.circular(10),
          ),
          child: Row(
            children: [
              tab('Mine', mine, _mine, () => _switchTab(true)),
              tab('Follow up', follow, !_mine, () => _switchTab(false)),
            ],
          ),
        ),
        const Spacer(),
        if (_mine && planned > 0) ...[
          Pill('$planned planned for today', color: accent, fill: soft),
          const SizedBox(width: 10),
        ],
        if (ids.isNotEmpty)
          OutlinedButton(
            onPressed: () => board.setSelected(ids, !allOn),
            child: Text(allOn ? 'Clear all' : 'Select all ${ids.length}'),
          ),
      ],
    );
  }

  // ----- layout -----

  Widget _body(CommitmentsBoard board, List<BoardItem> tabItems) {
    final groups = _mine
        ? _mineGroups(board, tabItems)
        : _personGroups(board, tabItems);
    return LayoutBuilder(
      builder: (context, c) {
        final panel = _panel(board, tabItems);
        if (c.maxWidth >= 1050) {
          return Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: ListView(
                  padding: const EdgeInsets.only(bottom: 24),
                  children: [if (_mine) _reviewBanner(board), ...groups],
                ),
              ),
              const SizedBox(width: 18),
              SizedBox(width: 400, child: SingleChildScrollView(child: panel)),
            ],
          );
        }
        return ListView(
          padding: const EdgeInsets.only(bottom: 24),
          children: [if (_mine) _reviewBanner(board), ...groups, panel],
        );
      },
    );
  }

  Widget _reviewBanner(CommitmentsBoard board) {
    final n = board.count(Stage.review);
    if (n == 0) return const SizedBox.shrink();
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.fromLTRB(14, 6, 8, 6),
      decoration: BoxDecoration(
        color: soft,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        children: [
          const Icon(Icons.inbox_outlined, color: accent, size: 18),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              '$n new to review',
              style: const TextStyle(
                color: accent,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          TextButton(onPressed: widget.onReview, child: const Text('Review')),
        ],
      ),
    );
  }

  // ----- groups -----

  BoxDecoration get _card => BoxDecoration(
    color: Colors.white,
    borderRadius: BorderRadius.circular(14),
    border: Border.all(color: line),
  );

  Widget _check(CommitmentsBoard board, List<String> ids) {
    final n = ids.where(board.selected.contains).length;
    return Checkbox(
      visualDensity: VisualDensity.compact,
      tristate: true,
      value: n == 0 ? false : (n == ids.length ? true : null),
      onChanged: (_) => board.setSelected(ids, n != ids.length),
    );
  }

  Widget _groupCard({
    required CommitmentsBoard board,
    required List<BoardItem> items,
    required Widget title,
    required String sub,
    required Widget Function(BoardItem) row,
    Widget? trailing,
  }) {
    final ids = [for (final i in items) i.item.id];
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      decoration: _card,
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          Container(
            color: const Color(0xFFFAFBFC),
            padding: const EdgeInsets.fromLTRB(10, 4, 14, 4),
            child: Row(
              children: [
                _check(board, ids),
                const SizedBox(width: 4),
                title,
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    sub,
                    style: const TextStyle(fontSize: 12.5, color: muted),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                ?trailing,
              ],
            ),
          ),
          for (final i in items)
            Container(
              decoration: const BoxDecoration(
                border: Border(top: BorderSide(color: line)),
              ),
              child: row(i),
            ),
        ],
      ),
    );
  }

  Widget _gTitle(String t) => Text(
    t,
    style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700),
  );

  List<Widget> _mineGroups(CommitmentsBoard board, List<BoardItem> items) {
    final pins = FocusPins.instance;
    final today = [
      for (final i in items)
        if (pins.isPinned(i.item.id)) i,
    ];
    final byMeeting = <String, List<BoardItem>>{};
    for (final i in items) {
      if (pins.isPinned(i.item.id)) continue;
      byMeeting.putIfAbsent(i.meeting.id, () => []).add(i);
    }
    return [
      if (today.isNotEmpty)
        _groupCard(
          board: board,
          items: today,
          title: _gTitle('Planned for today'),
          sub: '${today.length} commitment${today.length == 1 ? '' : 's'}',
          row: (i) => _mineRow(board, i, true),
        ),
      for (final list in byMeeting.values)
        _groupCard(
          board: board,
          items: list,
          title: _gTitle(meetingTitle(list.first.meeting.title)),
          sub: '${whenLabel(list.first.meeting.startedAt)} · ${list.length}',
          row: (i) => _mineRow(board, i, false),
          trailing: TextButton.icon(
            icon: const Icon(Icons.play_arrow, size: 15),
            label: Text(
              list.length == 1
                  ? 'Work on it with Copilot'
                  : 'Work on all ${list.length} with Copilot',
            ),
            onPressed: () async {
              board.clearSelected();
              board.setSelected([for (final i in list) i.item.id], true);
              await _start(board);
            },
          ),
        ),
    ];
  }

  Widget _mineRow(CommitmentsBoard board, BoardItem e, bool pinned) {
    final picked = board.selected.contains(e.item.id);
    return Container(
      color: picked ? const Color(0x0F1F5F64) : null,
      padding: const EdgeInsets.fromLTRB(10, 6, 8, 6),
      child: Row(
        children: [
          Checkbox(
            visualDensity: VisualDensity.compact,
            value: picked,
            onChanged: (_) => board.toggle(e.item.id),
          ),
          Expanded(
            child: InkWell(
              onTap: () => widget.onOpenSource(e),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 3),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    railText(e.item.text, keepVerb: true, size: 14),
                    _quoteLine(e.item.id),
                  ],
                ),
              ),
            ),
          ),
          Text(
            _age(e.item.createdAt).replaceFirst('promised ', ''),
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: _ageColor(e.item.createdAt),
            ),
          ),
          Tooltip(
            message: pinned ? 'Remove from today' : 'Plan for today',
            child: IconButton(
              visualDensity: VisualDensity.compact,
              icon: Icon(
                Icons.wb_sunny_outlined,
                size: 18,
                color: pinned ? accent : muted,
              ),
              style: pinned
                  ? IconButton.styleFrom(backgroundColor: soft)
                  : null,
              onPressed: () => FocusPins.instance.toggle(e.item.id),
            ),
          ),
          OutlinedButton.icon(
            icon: const Icon(Icons.check, size: 15),
            label: const Text('Done'),
            onPressed: () {
              FocusPins.instance.drop(e.item.id);
              board.setStatusUndoable([e.item], 'done', 'Marked as done');
            },
          ),
        ],
      ),
    );
  }

  Widget _quoteLine(String id) => FutureBuilder<String>(
    future: _quoteOf(id),
    builder: (_, snap) => (snap.data ?? '').isEmpty
        ? const SizedBox.shrink()
        : Padding(
            padding: const EdgeInsets.only(top: 1),
            child: Text(
              '“${snap.data}”',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: 12.5,
                fontStyle: FontStyle.italic,
                color: muted,
              ),
            ),
          ),
  );

  // ----- follow up -----

  static final _who = RegExp(
    r'^([A-Z][\w.\-]*(?: [A-Z][\w.\-]*)?) (?:will|to|should) ',
  );

  static String _person(BoardItem e) =>
      _who.firstMatch(e.item.text)?.group(1) ?? e.item.owner ?? 'Someone';

  static String _task(BoardItem e) {
    final m = RegExp(
      r'^[A-Z][\w.\-]*(?: [A-Z][\w.\-]*)? (?:will|to|should) (.*)$',
    ).firstMatch(e.item.text);
    return _cap(m?.group(1) ?? e.item.text);
  }

  List<Widget> _personGroups(CommitmentsBoard board, List<BoardItem> items) {
    final by = <String, List<BoardItem>>{};
    for (final e in items) {
      by.putIfAbsent(_person(e), () => []).add(e);
    }
    return [
      for (final entry in by.entries)
        _groupCard(
          board: board,
          items: entry.value,
          title: Row(
            children: [
              CircleAvatar(
                radius: 13,
                backgroundColor: soft,
                child: Text(
                  entry.key[0],
                  style: const TextStyle(
                    color: accent,
                    fontWeight: FontWeight.w700,
                    fontSize: 12,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              _gTitle(entry.key),
            ],
          ),
          sub: 'owes you ${entry.value.length}',
          row: (e) => _followRow(board, entry.key, e),
        ),
    ];
  }

  Widget _followRow(CommitmentsBoard board, String name, BoardItem e) {
    final draft = _drafts[e.item.id];
    final picked = board.selected.contains(e.item.id);
    return Container(
      color: picked ? const Color(0x0F1F5F64) : null,
      padding: const EdgeInsets.fromLTRB(10, 6, 6, 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Checkbox(
                visualDensity: VisualDensity.compact,
                value: picked,
                onChanged: (_) => board.toggle(e.item.id),
              ),
              Expanded(
                child: InkWell(
                  onTap: () => widget.onOpenSource(e),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 3),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          _task(e),
                          style: const TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        Text(
                          meetingTitle(e.meeting.title),
                          style: const TextStyle(fontSize: 12, color: muted),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              Icon(
                Icons.schedule,
                size: 15,
                color: _ageColor(e.item.createdAt),
              ),
              const SizedBox(width: 4),
              Text(
                _cap(_age(e.item.createdAt)),
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: _ageColor(e.item.createdAt),
                ),
              ),
              const SizedBox(width: 10),
              (draft == null ? FilledButton.icon : OutlinedButton.icon)(
                icon: const Icon(Icons.chat_bubble_outline, size: 15),
                label: const Text('Nudge'),
                onPressed: () => draft == null
                    ? _startNudge(name, e)
                    : setState(() => _drafts.remove(e.item.id)),
              ),
              const SizedBox(width: 6),
              OutlinedButton.icon(
                icon: const Icon(Icons.check, size: 15),
                label: const Text('Got it'),
                onPressed: () =>
                    board.setStatusUndoable([e.item], 'done', 'Marked as done'),
              ),
              IconButton(
                tooltip: 'Drop',
                icon: const Icon(Icons.close, size: 17, color: muted),
                onPressed: () =>
                    board.setStatusUndoable([e.item], 'dropped', 'Dropped'),
              ),
            ],
          ),
          if (draft != null) _draftCard(name, e, draft),
        ],
      ),
    );
  }

  Widget _draftCard(String name, BoardItem e, _Draft d) => Container(
    width: double.infinity,
    margin: const EdgeInsets.fromLTRB(36, 8, 6, 6),
    padding: const EdgeInsets.all(14),
    decoration: BoxDecoration(
      color: const Color(0xFFF4F8FA),
      borderRadius: BorderRadius.circular(12),
      border: Border.all(color: line),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text(
          'DRAFT FROM COPILOT',
          style: TextStyle(
            fontSize: 11,
            letterSpacing: .7,
            color: muted,
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: 8),
        if (d.busy)
          const SizedBox(
            width: 18,
            height: 18,
            child: CircularProgressIndicator(strokeWidth: 2),
          )
        else
          SelectableText(
            d.text ?? d.error ?? '',
            style: TextStyle(height: 1.55, color: d.error != null ? red : ink),
          ),
        const SizedBox(height: 12),
        Row(
          children: [
            FilledButton.icon(
              icon: const Icon(Icons.copy, size: 15),
              label: const Text('Copy message'),
              onPressed: d.text == null
                  ? null
                  : () {
                      Clipboard.setData(ClipboardData(text: d.text!));
                      Toaster.instance.show('Copied. Paste it into your chat.');
                    },
            ),
            const SizedBox(width: 8),
            OutlinedButton(
              onPressed: d.busy
                  ? null
                  : () => _startNudge(name, e, shorter: true),
              child: const Text('Shorter'),
            ),
            const SizedBox(width: 8),
            TextButton(
              onPressed: () => setState(() => _drafts.remove(e.item.id)),
              child: const Text('Close'),
            ),
          ],
        ),
      ],
    ),
  );

  Future<void> _startNudge(
    String name,
    BoardItem e, {
    bool shorter = false,
  }) async {
    if (!s.settings.copilotUsable) {
      Toaster.instance.show(
        'Nudges need Copilot. Turn it on in Settings > Summaries.',
      );
      return;
    }
    final d = _Draft()..busy = true;
    setState(() => _drafts[e.item.id] = d);
    try {
      d.text = await _nudger.draft(
        person: name,
        commitment: _task(e),
        daysAgo: _days(e.item.createdAt),
        shorter: shorter,
      );
    } on LocalModelFailure catch (f) {
      d.error = f.message;
    } catch (_) {
      d.error = 'Could not write the message.';
    }
    d.busy = false;
    if (mounted) setState(() {});
  }

  // ----- Copilot panel -----

  /// The meetings a session would draw files from: those behind the ticked
  /// commitments, then any added by hand.
  List<({String id, String title, DateTime start})> _sessionMeetings(
    CommitmentsBoard board,
  ) {
    final out = <String, ({String id, String title, DateTime start})>{};
    for (final i in board.items) {
      if (board.selected.contains(i.item.id)) {
        out.putIfAbsent(
          i.meeting.id,
          () => (
            id: i.meeting.id,
            title: meetingTitle(i.meeting.title),
            start: i.meeting.startedAt,
          ),
        );
      }
    }
    for (final e in _extras.entries) {
      out.putIfAbsent(
        e.key,
        () => (id: e.key, title: e.value.title, start: e.value.start),
      );
    }
    return out.values.toList();
  }

  Future<void> _start(CommitmentsBoard board) async {
    final meetings = [
      for (final m in _sessionMeetings(board))
        CopilotMeeting(
          id: m.id,
          title: m.title,
          startedAt: m.start,
          summary: _attach[m.id]?.contains('summary') ?? false,
          transcript: _attach[m.id]?.contains('transcript') ?? false,
          notes: _attach[m.id]?.contains('notes') ?? false,
        ),
    ];
    final r = await board.workWithCopilot(
      context: CopilotContext(meetings: meetings, prompt: _prompt.text),
    );
    _probes.clear();
    if (r.problem == null) _extras.clear();
    Toaster.instance.show(
      r.problem ?? 'Copilot opened with ${r.files} meeting files available.',
    );
  }

  /// Prompt choices: label and the first message each one writes. They all
  /// work only on the commitments you ticked.
  static Map<String, (String, String)> _templates(bool mine) => mine
      ? const {
          'work': ('Work on these', defaultCopilotPrompt),
          'plan': (
            'Plan how to do these',
            'Read the attached meeting context, then '
                'propose a plan for the commitments listed there: the steps, '
                'what I need, and the order. Work only on those commitments.',
          ),
          'draft': (
            'Draft the deliverables',
            'Read the attached meeting context, then '
                'draft the first deliverable for each commitment listed there. '
                'Work only on those commitments.',
          ),
          'status': (
            'Write status updates',
            'Read the attached meeting context, then '
                'write a short status update I can send for each commitment '
                'listed there.',
          ),
        }
      : const {
          'chase': (
            'Plan the chase',
            'Read the attached meeting context, then '
                'propose how I should chase each commitment listed there.',
          ),
          'nudge': (
            'Draft nudges',
            'Read the attached meeting context, then '
                'draft a short, friendly nudge for each commitment listed '
                'there, addressed to whoever owes it.',
          ),
        };

  static String _size(int bytes) => bytes < 1024
      ? '$bytes B'
      : bytes < 1024 * 1024
      ? '${(bytes / 1024).round()} KB'
      : '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';

  /// One row per meeting, each with the files that exist for it. Nothing is
  /// attached unless ticked; the count at the bottom is the real total.
  Widget _contextRows(CommitmentsBoard board, List<BoardItem> chosen) {
    final meetings = _sessionMeetings(board);
    return FutureBuilder<List<MeetingFiles>>(
      future: Future.wait([for (final m in meetings) _probe(m.id)]),
      builder: (context, snap) {
        final files = snap.data;
        if (files != null) {
          for (final (k, m) in meetings.indexed) {
            // First sight of a meeting: attach its summary if it has one.
            _attach.putIfAbsent(
              m.id,
              () => {
                // Every meeting behind a ticked commitment brings its summary
                // and transcript; notes stay opt-in.
                if (files[k].hasSummary) 'summary',
                if (files[k].hasTranscript) 'transcript',
              },
            );
          }
        }
        var total = 1;
        if (files != null) {
          for (final (k, m) in meetings.indexed) {
            final a = _attach[m.id] ?? const <String>{};
            total +=
                (a.contains('summary') && files[k].hasSummary ? 1 : 0) +
                (a.contains('transcript') && files[k].hasTranscript ? 1 : 0) +
                (a.contains('notes') && files[k].hasNotes ? 1 : 0);
          }
        }
        Widget chip(String id, String kind, String label, bool exists) {
          final on = (_attach[id]?.contains(kind) ?? false) && exists;
          return FilterChip(
            visualDensity: VisualDensity.compact,
            label: Text(label, style: const TextStyle(fontSize: 12)),
            selected: on,
            onSelected: exists
                ? (v) => setState(() {
                    final set = _attach.putIfAbsent(id, () => <String>{});
                    v ? set.add(kind) : set.remove(kind);
                  })
                : null,
          );
        }

        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: Row(
                children: [
                  const Icon(Icons.check, size: 16, color: muted),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      '${chosen.length} commitment${chosen.length == 1 ? '' : 's'} with quotes',
                    ),
                  ),
                  const Text(
                    'always',
                    style: TextStyle(fontSize: 12, color: muted),
                  ),
                ],
              ),
            ),
            for (final (k, m) in meetings.indexed)
              Container(
                margin: const EdgeInsets.only(top: 6),
                padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
                decoration: BoxDecoration(
                  color: const Color(0xFFF7F9FA),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: line),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            m.title,
                            style: const TextStyle(
                              fontWeight: FontWeight.w600,
                              fontSize: 13.5,
                            ),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        if (_extras.containsKey(m.id))
                          IconButton(
                            tooltip: 'Remove',
                            visualDensity: VisualDensity.compact,
                            icon: const Icon(Icons.close, size: 15),
                            onPressed: () =>
                                setState(() => _extras.remove(m.id)),
                          ),
                      ],
                    ),
                    if (files == null)
                      const Padding(
                        padding: EdgeInsets.only(top: 4),
                        child: Text(
                          'checking…',
                          style: TextStyle(fontSize: 12, color: muted),
                        ),
                      )
                    else
                      Wrap(
                        spacing: 6,
                        children: [
                          chip(m.id, 'summary', 'Summary', files[k].hasSummary),
                          chip(
                            m.id,
                            'transcript',
                            files[k].hasTranscript
                                ? 'Transcript · ${_size(files[k].transcriptBytes)}'
                                : 'Transcript',
                            files[k].hasTranscript,
                          ),
                          chip(m.id, 'notes', 'Notes', files[k].hasNotes),
                        ],
                      ),
                  ],
                ),
              ),
            Align(
              alignment: Alignment.centerLeft,
              child: PopupMenuButton<String>(
                tooltip: 'Attach files from another meeting',
                onSelected: (id) {
                  final m = s.memory.meetings.firstWhere((x) => x.id == id);
                  setState(
                    () => _extras[id] = (
                      title: meetingTitle(m.title),
                      start: m.startedAt,
                    ),
                  );
                },
                itemBuilder: (_) => [
                  for (final m in s.memory.meetings)
                    if (!meetings.any((x) => x.id == m.id))
                      PopupMenuItem(
                        value: m.id,
                        child: Text(
                          '${meetingTitle(m.title)} · ${whenLabel(m.startedAt)}',
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                ],
                child: const Padding(
                  padding: EdgeInsets.symmetric(vertical: 8),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.add, size: 16, color: accent),
                      SizedBox(width: 4),
                      Text(
                        'Add another meeting',
                        style: TextStyle(
                          color: accent,
                          fontWeight: FontWeight.w600,
                          fontSize: 13,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            if (files != null)
              Text(
                '$total meeting file${total == 1 ? '' : 's'} will be available to Copilot',
                style: const TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: accent,
                ),
              ),
          ],
        );
      },
    );
  }

  Widget _panel(CommitmentsBoard board, List<BoardItem> tabItems) {
    final chosen = [
      for (final i in board.items)
        if (board.selected.contains(i.item.id)) i,
    ];
    return Container(
      decoration: _card,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 14, 14, 12),
            child: Row(
              children: [
                const Icon(Icons.terminal, size: 18),
                const SizedBox(width: 10),
                const Text(
                  'Copilot',
                  style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
                ),
                const Spacer(),
                if (chosen.isNotEmpty) ...[
                  Pill('${chosen.length} selected', color: accent, fill: soft),
                  TextButton(
                    onPressed: board.clearSelected,
                    child: const Text('Clear'),
                  ),
                ],
              ],
            ),
          ),
          const Divider(height: 1, color: line),
          if (chosen.isEmpty)
            Padding(
              padding: const EdgeInsets.all(18),
              child: Text(
                _mine
                    ? 'Tick commitments to work on. Tick a meeting to take all of its commitments. Any number works.'
                    : 'Tick what you want to chase. Tick a person to take everything they owe you.',
                style: const TextStyle(color: muted, height: 1.55),
              ),
            )
          else ...[
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 12, 12, 4),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'CONTEXT IT WILL GET',
                    style: TextStyle(
                      fontSize: 11,
                      letterSpacing: .7,
                      color: muted,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 6),
                  _contextRows(board, chosen),
                ],
              ),
            ),
            const Divider(height: 1, color: line),
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 14, 18, 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  DropdownButtonFormField<String>(
                    key: ValueKey('$_mine-$_template'),
                    initialValue: _templates(_mine).containsKey(_template)
                        ? _template
                        : _templates(_mine).keys.first,
                    decoration: const InputDecoration(
                      border: OutlineInputBorder(),
                      labelText: 'What should Copilot do',
                      isDense: true,
                    ),
                    items: [
                      for (final e in _templates(_mine).entries)
                        DropdownMenuItem(value: e.key, child: Text(e.value.$1)),
                    ],
                    onChanged: (k) => setState(() {
                      _template = k!;
                      _prompt.text = _templates(_mine)[k]!.$2;
                    }),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: _prompt,
                    minLines: 3,
                    maxLines: 6,
                    decoration: const InputDecoration(
                      border: OutlineInputBorder(),
                      labelText: 'First message (edit freely)',
                    ),
                  ),
                ],
              ),
            ),

            Padding(
              padding: const EdgeInsets.all(18),
              child: SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  icon: const Icon(Icons.play_arrow, size: 18),
                  label: const Text('Start session'),
                  onPressed: () => _start(board),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  // ----- empty states -----

  Widget _mineEmpty(CommitmentsBoard board) {
    final review = board.count(Stage.review);
    final (icon, title, text, action) = review > 0
        ? (
            Icons.inbox_outlined,
            'Nothing planned yet',
            'You have new commitments from your calls waiting for a decision.',
            true,
          )
        : board.items.isEmpty
        ? (
            Icons.mic_none,
            'No commitments yet',
            'They appear after your first recorded call. Voice Weave finds them for you.',
            false,
          )
        : (
            Icons.check,
            'All done',
            'Everything you promised is finished. New commitments appear here after your next call.',
            false,
          );
    return _centered(
      icon,
      title,
      text,
      action
          ? FilledButton.icon(
              icon: const Icon(Icons.inbox_outlined, size: 18),
              label: Text('Open Inbox ($review new)'),
              onPressed: widget.onReview,
            )
          : null,
    );
  }

  Widget _followEmpty() => _centered(
    Icons.people_outline,
    'Nobody owes you anything',
    'Mark a commitment as Follow up in the Inbox and it is tracked here.',
    null,
  );

  Widget _centered(IconData icon, String title, String text, Widget? button) =>
      Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 400),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 56,
                height: 56,
                decoration: BoxDecoration(
                  color: soft,
                  borderRadius: BorderRadius.circular(16),
                ),
                child: Icon(icon, color: accent, size: 28),
              ),
              const SizedBox(height: 14),
              Text(
                title,
                style: const TextStyle(
                  fontSize: 20,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                text,
                textAlign: TextAlign.center,
                style: const TextStyle(color: muted, height: 1.5),
              ),
              if (button != null) ...[const SizedBox(height: 16), button],
            ],
          ),
        ),
      );
}

class _Draft {
  bool busy = false;
  String? text;
  String? error;
}
