import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../core_app/app_services.dart';
import '../core_app/commitments_board.dart';
import '../core_app/debug_hooks.dart';
import '../core_app/toaster.dart';
import '../features/commitments/focus_pins.dart';
import '../features/commitments/nudge_drafter.dart';
import '../features/intelligence/local_model_client.dart';
import '../ui_kit/ds.dart';
import 'inbox_page.dart';

/// Home: one switch between the two jobs. Mine is what you owe (do it);
/// Follow up is what others owe you (chase it). There are no due dates:
/// age is how long ago it was promised, and priority is your own Today pick.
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
  String? _selected;
  final _drafts = <String, _Draft>{};
  final _nudger = NudgeDrafter();

  AppServices get s => widget.services;

  @override
  void initState() {
    super.initState();
    FocusPins.instance.load();
    debugFocusTab.addListener(_fromHarness);
  }

  void _fromHarness() => setState(() => _mine = debugFocusTab.value == 0);

  @override
  void dispose() {
    debugFocusTab.removeListener(_fromHarness);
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
        return Padding(
          padding: const EdgeInsets.fromLTRB(26, 18, 26, 0),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _header(mine.length, waiting.length, waiting),
              const SizedBox(height: 14),
              Expanded(
                child: _mine ? _mineBody(board, mine) : _followBody(waiting),
              ),
            ],
          ),
        );
      },
    );
  }

  // ----- header -----

  Widget _header(int mine, int follow, List<BoardItem> waiting) {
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
    final longest = waiting.isEmpty ? 0 : _days(waiting.first.item.createdAt);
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
              tab('Mine', mine, _mine, () => setState(() => _mine = true)),
              tab(
                'Follow up',
                follow,
                !_mine,
                () => setState(() => _mine = false),
              ),
            ],
          ),
        ),
        const Spacer(),
        Text(
          _mine
              ? 'You pick what matters today. Nothing is scheduled for you.'
              : (longest > 0
                    ? 'Longest wait: $longest day${longest == 1 ? '' : 's'}'
                    : ''),
          style: const TextStyle(fontSize: 12.5, color: muted),
        ),
      ],
    );
  }

  // ----- mine -----

  Widget _mineBody(CommitmentsBoard board, List<BoardItem> mine) {
    if (mine.isEmpty) return _mineEmpty(board);
    final pins = FocusPins.instance;
    final today = [
      for (final i in mine)
        if (pins.isPinned(i.item.id)) i,
    ];
    final rest = [
      for (final i in mine)
        if (!pins.isPinned(i.item.id)) i,
    ];
    final picked =
        mine.where((i) => i.item.id == _selected).firstOrNull ??
        (today.isNotEmpty ? today.first : mine.first);
    final rows = <Widget>[
      _reviewBanner(board),
      _sectionLabel(
        'Today',
        '${today.length} of ${FocusPins.maxPinned} picked',
      ),
      for (final i in today) _mineRow(i, picked, true),
      if (today.length < FocusPins.maxPinned)
        Container(
          margin: const EdgeInsets.only(bottom: 8),
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: const Color(0xFFBFC8CE)),
          ),
          child: const Row(
            children: [
              Icon(Icons.wb_sunny_outlined, size: 18, color: muted),
              SizedBox(width: 10),
              Expanded(
                child: Text(
                  'Tap the sun on any commitment to plan it for today.',
                  style: TextStyle(fontSize: 13, color: muted),
                ),
              ),
            ],
          ),
        ),
      if (rest.isNotEmpty) ...[
        const SizedBox(height: 8),
        _sectionLabel('Everything else', 'longest promised first'),
        for (final i in rest) _mineRow(i, picked, false),
      ],
    ];
    return LayoutBuilder(
      builder: (context, c) {
        if (c.maxWidth < 900) {
          return ListView(
            padding: const EdgeInsets.only(bottom: 24),
            children: [
              ...rows,
              const SizedBox(height: 12),
              _detail(board, picked),
            ],
          );
        }
        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: 440,
              child: ListView(
                padding: const EdgeInsets.only(bottom: 24),
                children: rows,
              ),
            ),
            const SizedBox(width: 18),
            Expanded(child: _detail(board, picked, fill: true)),
          ],
        );
      },
    );
  }

  Widget _sectionLabel(String t, String hint) => Padding(
    padding: const EdgeInsets.only(bottom: 8),
    child: Row(
      children: [
        Text(
          t.toUpperCase(),
          style: const TextStyle(
            fontSize: 12,
            letterSpacing: .7,
            color: muted,
            fontWeight: FontWeight.w600,
          ),
        ),
        const Spacer(),
        Text(hint, style: const TextStyle(fontSize: 12, color: muted)),
      ],
    ),
  );

  Widget _reviewBanner(CommitmentsBoard board) {
    final n = board.count(Stage.review);
    if (n == 0) return const SizedBox.shrink();
    return Container(
      margin: const EdgeInsets.only(bottom: 14),
      padding: const EdgeInsets.fromLTRB(14, 8, 8, 8),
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

  Widget _mineRow(BoardItem e, BoardItem picked, bool pinned) {
    final on = e.item.id == picked.item.id;
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: on ? accent : line, width: on ? 1.6 : 1),
      ),
      child: Row(
        children: [
          Expanded(
            child: InkWell(
              borderRadius: BorderRadius.circular(12),
              onTap: () => setState(() => _selected = e.item.id),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(14, 11, 4, 11),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    railText(e.item.text, keepVerb: true, size: 14),
                    const SizedBox(height: 3),
                    Text.rich(
                      TextSpan(
                        style: const TextStyle(fontSize: 12, color: muted),
                        children: [
                          TextSpan(text: '${meetingTitle(e.meeting.title)} · '),
                          TextSpan(
                            text: _age(e.item.createdAt),
                            style: TextStyle(
                              fontWeight: FontWeight.w600,
                              color: _ageColor(e.item.createdAt),
                            ),
                          ),
                        ],
                      ),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ),
              ),
            ),
          ),
          Tooltip(
            message: pinned ? 'Remove from today' : 'Do this today',
            child: IconButton(
              icon: Icon(
                Icons.wb_sunny_outlined,
                size: 18,
                color: pinned ? accent : muted,
              ),
              style: pinned
                  ? IconButton.styleFrom(backgroundColor: soft)
                  : null,
              onPressed: () {
                if (!FocusPins.instance.toggle(e.item.id)) {
                  Toaster.instance.show(
                    'Today is full. Remove one first to pick another.',
                  );
                }
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _detail(CommitmentsBoard board, BoardItem e, {bool fill = false}) {
    final body = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(Icons.schedule, size: 15, color: _ageColor(e.item.createdAt)),
            const SizedBox(width: 5),
            Text(
              _cap(_age(e.item.createdAt)),
              style: TextStyle(
                fontWeight: FontWeight.w600,
                fontSize: 12.5,
                color: _ageColor(e.item.createdAt),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                '${meetingTitle(e.meeting.title)} · ${whenLabel(e.meeting.startedAt)}',
                style: const TextStyle(fontSize: 12.5, color: muted),
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        Text(
          e.item.text,
          style: const TextStyle(
            fontSize: 22,
            fontWeight: FontWeight.w700,
            height: 1.3,
          ),
        ),
        const SizedBox(height: 14),
        _quote(e),
        if (fill) const Spacer() else const SizedBox(height: 18),
        Row(
          children: [
            FilledButton.icon(
              icon: const Icon(Icons.play_arrow, size: 18),
              label: const Text('Start with Copilot'),
              onPressed: () async {
                board.selected
                  ..clear()
                  ..add(e.item.id);
                final problem = await board.workWithCopilot();
                if (problem != null) Toaster.instance.show(problem);
              },
            ),
            const SizedBox(width: 10),
            OutlinedButton.icon(
              icon: const Icon(Icons.check, size: 18),
              label: const Text('Done'),
              onPressed: () {
                FocusPins.instance.drop(e.item.id);
                board.setStatusUndoable([e.item], 'done', 'Marked as done');
              },
            ),
            const Spacer(),
            TextButton(
              style: TextButton.styleFrom(foregroundColor: muted),
              onPressed: () {
                FocusPins.instance.drop(e.item.id);
                board.setStatusUndoable([e.item], 'dropped', 'Removed');
              },
              child: const Text('Not mine'),
            ),
          ],
        ),
      ],
    );
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(28, 22, 28, 22),
      margin: EdgeInsets.only(bottom: fill ? 24 : 0),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: line),
      ),
      child: body,
    );
  }

  Widget _quote(BoardItem e) => FutureBuilder<String>(
    key: ValueKey(e.item.id),
    future: _quoteOf(e.item.id),
    builder: (_, snap) => (snap.data ?? '').isEmpty
        ? const SizedBox.shrink()
        : Container(
            padding: const EdgeInsets.fromLTRB(16, 6, 0, 6),
            decoration: const BoxDecoration(
              border: Border(left: BorderSide(color: accent, width: 3)),
            ),
            child: Text(
              '“${snap.data}”',
              style: const TextStyle(fontSize: 16, height: 1.5),
            ),
          ),
  );

  Future<String> _quoteOf(String itemId) async {
    try {
      final page = await s.store.listFollowUpItemSources(itemId, limit: 1);
      return page.sources.firstOrNull?.source.reference?.quote ?? '';
    } catch (_) {
      return '';
    }
  }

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
    final t = m?.group(1) ?? e.item.text;
    return t[0].toUpperCase() + t.substring(1);
  }

  Widget _followBody(List<BoardItem> waiting) {
    if (waiting.isEmpty) {
      return _centered(
        Icons.people_outline,
        'Nobody owes you anything',
        'Mark a commitment as Follow up in the Inbox and it is tracked here.',
        null,
      );
    }
    final byPerson = <String, List<BoardItem>>{};
    for (final e in waiting) {
      byPerson.putIfAbsent(_person(e), () => []).add(e);
    }
    return LayoutBuilder(
      builder: (context, c) {
        final groups = ListView(
          padding: const EdgeInsets.only(bottom: 24),
          children: [
            _sectionLabel('Longest wait first', ''),
            for (final entry in byPerson.entries)
              _personCard(entry.key, entry.value),
          ],
        );
        if (c.maxWidth < 980) return groups;
        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(child: groups),
            const SizedBox(width: 18),
            SizedBox(
              width: 280,
              child: Align(
                alignment: Alignment.topCenter,
                child: _howItWorks(),
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _howItWorks() => Container(
    padding: const EdgeInsets.all(16),
    decoration: BoxDecoration(
      color: Colors.white,
      borderRadius: BorderRadius.circular(12),
      border: Border.all(color: line),
    ),
    child: const Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('How this works', style: TextStyle(fontWeight: FontWeight.w700)),
        SizedBox(height: 10),
        Text(
          'Age is how long ago it was promised. No due dates to set.\n\n'
          'Nudge writes the message with Copilot. You copy it and send it yourself.\n\n'
          'Got it marks it done. The cross drops it.',
          style: TextStyle(color: muted, height: 1.55, fontSize: 13),
        ),
      ],
    ),
  );

  Widget _personCard(String name, List<BoardItem> items) => Container(
    margin: const EdgeInsets.only(bottom: 12),
    decoration: BoxDecoration(
      color: Colors.white,
      borderRadius: BorderRadius.circular(14),
      border: Border.all(color: line),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.all(14),
          child: Row(
            children: [
              CircleAvatar(
                radius: 17,
                backgroundColor: soft,
                child: Text(
                  name[0],
                  style: const TextStyle(
                    color: accent,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Text(
                name,
                style: const TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(width: 10),
              Text(
                'owes you ${items.length}',
                style: const TextStyle(fontSize: 12.5, color: muted),
              ),
            ],
          ),
        ),
        for (final e in items) _followRow(name, e),
      ],
    ),
  );

  Widget _followRow(String name, BoardItem e) {
    final draft = _drafts[e.item.id];
    final board = s.board;
    return Container(
      decoration: const BoxDecoration(
        border: Border(top: BorderSide(color: line)),
      ),
      padding: const EdgeInsets.fromLTRB(16, 12, 10, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: InkWell(
                  onTap: () => widget.onOpenSource(e),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        _task(e),
                        style: const TextStyle(
                          fontSize: 14.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        meetingTitle(e.meeting.title),
                        style: const TextStyle(fontSize: 12, color: muted),
                      ),
                    ],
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
              const SizedBox(width: 12),
              (draft == null ? FilledButton.icon : OutlinedButton.icon)(
                icon: const Icon(Icons.chat_bubble_outline, size: 16),
                label: const Text('Nudge'),
                onPressed: () => draft == null
                    ? _startNudge(name, e)
                    : setState(() => _drafts.remove(e.item.id)),
              ),
              const SizedBox(width: 6),
              OutlinedButton.icon(
                icon: const Icon(Icons.check, size: 16),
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
    margin: const EdgeInsets.only(top: 12, right: 6),
    padding: const EdgeInsets.all(14),
    decoration: BoxDecoration(
      color: const Color(0xFFF4F8FA),
      borderRadius: BorderRadius.circular(12),
      border: Border.all(color: line),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Row(
          children: [
            Icon(Icons.chat_bubble_outline, size: 14, color: muted),
            SizedBox(width: 8),
            Text(
              'DRAFT FROM COPILOT',
              style: TextStyle(
                fontSize: 11,
                letterSpacing: .7,
                color: muted,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        if (d.busy)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 6),
            child: SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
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
}

class _Draft {
  bool busy = false;
  String? text;
  String? error;
}
