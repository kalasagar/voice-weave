import 'package:material_ui/material_ui.dart';

import '../core/follow_up.dart';
import '../core_app/app_services.dart';
import '../core_app/commitments_board.dart';
import '../ui_kit/ds.dart';
import 'inbox_page.dart';

enum _Filter { all, review, mine, followUp, done, rejected }

enum _Group { meeting, person }

extension on _Filter {
  String get label => switch (this) {
    _Filter.all => 'All',
    _Filter.review => 'To review',
    _Filter.mine => 'Mine',
    _Filter.followUp => 'Follow up',
    _Filter.done => 'Done',
    _Filter.rejected => 'Rejected',
  };

  bool matches(String status) => switch (this) {
    _Filter.all => true,
    _Filter.review => status == 'proposed' || status == 'open',
    _Filter.mine => status == 'mine',
    _Filter.followUp => status == 'followup',
    _Filter.done => status == 'done',
    _Filter.rejected => status == 'dropped',
  };
}

/// "Maya will…" gives "Maya"; falls back to the stored owner.
String _personOf(BoardItem e) {
  final m = RegExp(r'^([A-Z][\w.\-]*(?: [A-Z][\w.\-]*)?) (will|to|should) ')
      .firstMatch(e.item.text);
  final owner = e.item.owner;
  return m?.group(1) ??
      (owner != null && owner.isNotEmpty ? owner : 'Unassigned');
}

String _promised(DateTime started) {
  final l = started.toLocal();
  final now = DateTime.now();
  final days = DateTime(
    now.year,
    now.month,
    now.day,
  ).difference(DateTime(l.year, l.month, l.day)).inDays;
  return switch (days) {
    <= 0 => 'promised today',
    1 => 'promised yesterday',
    _ => 'promised $days days ago',
  };
}

String _statusLabel(String status) => switch (status) {
  'mine' => 'Mine',
  'followup' => 'Follow up',
  'done' => 'Done',
  'dropped' => 'Rejected',
  _ => 'To review',
};

/// Every commitment from every meeting in one searchable list, filtered by
/// status and grouped by meeting or person.
class AllCommitmentsPage extends StatefulWidget {
  const AllCommitmentsPage({
    super.key,
    required this.services,
    required this.onOpenSource,
  });

  final AppServices services;
  final void Function(BoardItem) onOpenSource;

  @override
  State<AllCommitmentsPage> createState() => _AllCommitmentsPageState();
}

class _AllCommitmentsPageState extends State<AllCommitmentsPage> {
  final _query = TextEditingController();
  _Filter _filter = _Filter.all;
  _Group _group = _Group.meeting;

  /// Collapsed group keys; in memory so board reloads keep them.
  final _collapsed = <String>{};

  CommitmentsBoard get _board => widget.services.board;

  @override
  void initState() {
    super.initState();
    if (_board.items.isEmpty && !_board.loading) _board.load();
  }

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  /// Search on the sentence, the person and the meeting title.
  bool _hit(BoardItem e, String q) =>
      q.isEmpty ||
      e.item.text.toLowerCase().contains(q) ||
      _personOf(e).toLowerCase().contains(q) ||
      meetingTitle(e.meeting.title).toLowerCase().contains(q);

  /// Headers and rows flattened so the list can be built lazily.
  List<Object> _entries(String q) {
    final shown = [
      for (final e in _board.items)
        if (_filter.matches(e.item.status) && _hit(e, q)) e,
    ]..sort((a, b) => b.meeting.startedAt.compareTo(a.meeting.startedAt));
    final groups = <String, List<BoardItem>>{};
    for (final e in shown) {
      final key = _group == _Group.meeting ? e.meeting.id : _personOf(e);
      groups.putIfAbsent(key, () => []).add(e);
    }
    return [
      for (final e in groups.entries) ...[
        _Header(e.value, _group, '${_group.name}|${e.key}'),
        if (!_collapsed.contains('${_group.name}|${e.key}')) ...e.value,
      ],
    ];
  }

  int _count(_Filter f) =>
      _board.items.where((e) => f.matches(e.item.status)).length;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([_board, _query]),
      builder: (_, _) {
        final entries = _entries(_query.text.trim().toLowerCase());
        final keys = [
          for (final e in entries)
            if (e is _Header) e.key,
        ];
        final allShut = keys.isNotEmpty && keys.every(_collapsed.contains);
        return Padding(
          padding: const EdgeInsets.fromLTRB(28, 18, 28, 0),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _activityCard(),
              const SizedBox(height: 14),
              Wrap(
                spacing: 12,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  _filterBar(),
                  SegmentedButton<_Group>(
                    showSelectedIcon: false,
                    segments: const [
                      ButtonSegment(
                        value: _Group.meeting,
                        label: Text('Meeting'),
                      ),
                      ButtonSegment(
                        value: _Group.person,
                        label: Text('Person'),
                      ),
                    ],
                    selected: {_group},
                    onSelectionChanged: (s) => setState(() => _group = s.first),
                  ),
                  if (keys.isNotEmpty)
                    TextButton(
                      onPressed: () => setState(() {
                        if (allShut) {
                          _collapsed.removeAll(keys);
                        } else {
                          _collapsed.addAll(keys);
                        }
                      }),
                      child: Text(allShut ? 'Expand all' : 'Collapse all'),
                    ),
                  SizedBox(
                    width: 300,
                    child: TextField(
                      controller: _query,
                      decoration: InputDecoration(
                        isDense: true,
                        filled: true,
                        fillColor: Colors.white,
                        prefixIcon: const Icon(Icons.search, size: 18),
                        hintText: 'Search commitments',
                        suffixIcon: _query.text.isEmpty
                            ? null
                            : IconButton(
                                icon: const Icon(Icons.close, size: 16),
                                onPressed: _query.clear,
                              ),
                        enabledBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(10),
                          borderSide: const BorderSide(color: line),
                        ),
                        focusedBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(10),
                          borderSide: const BorderSide(color: accent),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Expanded(
                child: entries.isEmpty
                    ? Center(
                        child: Text(
                          _board.loading
                              ? 'Loading…'
                              : _query.text.isEmpty
                              ? 'Nothing here.'
                              : 'No commitments match.',
                          style: const TextStyle(color: muted),
                        ),
                      )
                    : ListView.builder(
                        padding: const EdgeInsets.only(bottom: 24),
                        itemCount: entries.length,
                        itemBuilder: (_, i) => switch (entries[i]) {
                          final _Header h => _headerRow(h),
                          final BoardItem e => _row(e),
                          _ => const SizedBox.shrink(),
                        },
                      ),
              ),
            ],
          ),
        );
      },
    );
  }

  /// Commitments created per local day for the last seven days, oldest first.
  Widget _activityCard() {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final days = [
      for (var i = 6; i >= 0; i--) today.subtract(Duration(days: i)),
    ];
    final counts = List.filled(7, 0);
    final meetingIds = <String>{};
    for (final e in _board.items) {
      final c = e.item.createdAt.toLocal();
      final idx = DateTime(
        c.year,
        c.month,
        c.day,
      ).difference(days.first).inDays;
      if (idx < 0 || idx > 6) continue;
      counts[idx]++;
      meetingIds.add(e.meeting.id);
    }
    final total = counts.fold<int>(0, (a, b) => a + b);
    final peak = counts.fold<int>(0, (a, b) => a > b ? a : b);
    const names = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
    return Container(
      padding: const EdgeInsets.fromLTRB(20, 16, 20, 16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Text(
                'Last 7 days',
                style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700),
              ),
              const Spacer(),
              Text(
                '$total commitments across ${meetingIds.length} meetings',
                style: const TextStyle(fontSize: 12.5, color: muted),
              ),
            ],
          ),
          const SizedBox(height: 12),
          SizedBox(
            height: 84,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                for (var i = 0; i < 7; i++) ...[
                  if (i > 0) const SizedBox(width: 12),
                  Expanded(
                    child: Tooltip(
                      message: '${counts[i]} on ${names[days[i].weekday - 1]}',
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.end,
                        children: [
                          Text(
                            names[days[i].weekday - 1],
                            style: const TextStyle(fontSize: 12, color: muted),
                          ),
                          const SizedBox(height: 4),
                          Container(
                            height: counts[i] == 0
                                ? 8
                                : 14 + 40 * counts[i] / peak,
                            decoration: BoxDecoration(
                              color: counts[i] == 0
                                  ? sideBg
                                  : Color.lerp(
                                      soft,
                                      accent,
                                      .35 + .65 * counts[i] / peak,
                                    ),
                              borderRadius: BorderRadius.circular(8),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _filterBar() => Container(
    padding: const EdgeInsets.all(3),
    decoration: BoxDecoration(
      color: sideBg,
      borderRadius: BorderRadius.circular(10),
    ),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final f in _Filter.values)
          InkWell(
            borderRadius: BorderRadius.circular(8),
            onTap: () => setState(() => _filter = f),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
              decoration: BoxDecoration(
                color: _filter == f ? Colors.white : null,
                borderRadius: BorderRadius.circular(8),
                border: _filter == f ? Border.all(color: line) : null,
              ),
              child: Text(
                '${f.label} ${_count(f)}',
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w700,
                  color: _filter == f ? accent : muted,
                ),
              ),
            ),
          ),
      ],
    ),
  );

  Widget _avatar(String name) {
    final parts = name.split(' ').where((w) => w.isNotEmpty).toList();
    final initials = parts.isEmpty
        ? '?'
        : parts.take(2).map((w) => w[0].toUpperCase()).join();
    return Container(
      width: 30,
      height: 30,
      alignment: Alignment.center,
      decoration: const BoxDecoration(color: soft, shape: BoxShape.circle),
      child: Text(
        initials,
        style: const TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w700,
          color: accent,
        ),
      ),
    );
  }

  Widget _headerRow(_Header h) {
    final first = h.items.first;
    final byMeeting = h.mode == _Group.meeting;
    final open = !_collapsed.contains(h.key);
    return InkWell(
      borderRadius: BorderRadius.circular(8),
      onTap: () => setState(() {
        if (!_collapsed.remove(h.key)) _collapsed.add(h.key);
      }),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(0, 14, 0, 6),
        child: Row(
          children: [
            AnimatedRotation(
              turns: open ? 0 : -0.25,
              duration: const Duration(milliseconds: 150),
              child: const Icon(Icons.expand_more, size: 20, color: muted),
            ),
            const SizedBox(width: 4),
            Text(
              byMeeting ? meetingTitle(first.meeting.title) : _personOf(first),
              style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700),
            ),
            const SizedBox(width: 10),
            Text(
              byMeeting
                  ? '${whenLabel(first.meeting.startedAt)} · ${h.items.length}'
                  : '${h.items.length}',
              style: const TextStyle(fontSize: 12.5, color: muted),
            ),
          ],
        ),
      ),
    );
  }

  Widget _row(BoardItem e) {
    final item = e.item;
    final dim = item.status == 'done' || item.status == 'dropped';
    final waiting = item.status == 'followup'
        ? DateTime.now().difference(e.meeting.startedAt).inDays
        : null;
    return Container(
      margin: const EdgeInsets.only(bottom: 7),
      padding: const EdgeInsets.fromLTRB(16, 10, 14, 10),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: line),
      ),
      child: Row(
        children: [
          _avatar(_personOf(e)),
          const SizedBox(width: 12),
          Expanded(
            child: InkWell(
              onTap: () => widget.onOpenSource(e),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Opacity(
                    opacity: dim ? .6 : 1,
                    child: railText(item.text, keepVerb: true, size: 14.5),
                  ),
                  ItemQuote(
                    key: ValueKey(item.id),
                    store: widget.services.store,
                    itemId: item.id,
                  ),
                  const SizedBox(height: 3),
                  Wrap(
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: 6,
                    children: [
                      Text(
                        '${meetingTitle(e.meeting.title)} · '
                        '${_promised(e.meeting.startedAt)}',
                        style: const TextStyle(
                          fontSize: 12.5,
                          color: muted,
                          fontStyle: FontStyle.italic,
                        ),
                      ),
                      Pill(
                        _statusLabel(item.status),
                        color: muted,
                        fill: const Color(0xFFEDEAE2),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(width: 12),
          if (waiting != null && waiting > 0) ...[
            Pill('waiting ${waiting}d', color: amber, fill: amberSoft),
            const SizedBox(width: 10),
          ],
          _chipButton('Open meeting', () => widget.onOpenSource(e)),
          const SizedBox(width: 8),
          ..._actions(item),
        ],
      ),
    );
  }

  void _set(FollowUpItem item, String status, String message) =>
      _board.setStatusUndoable([item], status, message);

  Widget _chipButton(String label, VoidCallback onTap, {IconData? icon}) =>
      OutlinedButton.icon(
        style: OutlinedButton.styleFrom(
          foregroundColor: accent,
          minimumSize: const Size(0, 30),
          side: const BorderSide(color: line),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(10),
          ),
          padding: const EdgeInsets.symmetric(horizontal: 10),
        ),
        onPressed: onTap,
        icon: icon == null ? const SizedBox.shrink() : Icon(icon, size: 14),
        label: Text(label),
      );

  List<Widget> _actions(FollowUpItem item) {
    final reject = roundIcon(
      Icons.close,
      red,
      'Reject',
      () => _set(item, 'dropped', 'Rejected 1 commitment'),
    );
    const gap = SizedBox(width: 8);
    switch (item.status) {
      case 'proposed':
        return [
          roundIcon(
            Icons.check,
            green,
            'Accept',
            () => _set(item, 'open', 'Accepted 1 commitment'),
          ),
          gap,
          reject,
        ];
      case 'open':
        return [
          _chipButton('Mine', () => _set(item, 'mine', 'Marked as yours')),
          gap,
          _chipButton(
            'Follow up',
            () => _set(item, 'followup', 'Moved to Follow up'),
          ),
          gap,
          reject,
        ];
      case 'mine':
        return [
          _chipButton(
            'Follow up',
            () => _set(item, 'followup', 'Moved to Follow up'),
          ),
          gap,
          roundIcon(
            Icons.check,
            green,
            'Done',
            () => _set(item, 'done', 'Marked done'),
          ),
          gap,
          reject,
        ];
      case 'followup':
        return [
          _chipButton('Mine', () => _set(item, 'mine', 'Marked as yours')),
          gap,
          roundIcon(
            Icons.check,
            green,
            'Done',
            () => _set(item, 'done', 'Marked done'),
          ),
          gap,
          reject,
        ];
      case 'done':
        return [
          _chipButton(
            'Put back',
            () => _set(item, 'mine', 'Put back in Mine'),
            icon: Icons.undo,
          ),
        ];
      case 'dropped':
        return [
          _chipButton(
            'Put back',
            () => _set(item, 'proposed', 'Put back to review'),
            icon: Icons.undo,
          ),
        ];
      default:
        return const [];
    }
  }
}

class _Header {
  const _Header(this.items, this.mode, this.key);

  final String key;
  final List<BoardItem> items;
  final _Group mode;
}
