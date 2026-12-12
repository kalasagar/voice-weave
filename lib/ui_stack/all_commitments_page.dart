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
      for (final g in groups.values) ...[_Header(g, _group), ...g],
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
        final meetings = {for (final e in _board.items) e.meeting.id}.length;
        return Padding(
          padding: const EdgeInsets.fromLTRB(28, 18, 28, 0),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Text(
                    'All commitments',
                    style: TextStyle(fontSize: 24, fontWeight: FontWeight.w700),
                  ),
                  const SizedBox(width: 12),
                  Text(
                    '${_board.items.length} across $meetings meetings',
                    style: const TextStyle(fontSize: 12.5, color: muted),
                  ),
                  const Spacer(),
                  SizedBox(
                    width: 320,
                    child: TextField(
                      controller: _query,
                      decoration: InputDecoration(
                        isDense: true,
                        prefixIcon: const Icon(Icons.search, size: 18),
                        hintText: 'Search text, person or meeting',
                        suffixIcon: _query.text.isEmpty
                            ? null
                            : IconButton(
                                icon: const Icon(Icons.close, size: 16),
                                onPressed: _query.clear,
                              ),
                        border: const OutlineInputBorder(),
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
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
                ],
              ),
              const SizedBox(height: 14),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final f in _Filter.values)
                    ChoiceChip(
                      selected: _filter == f,
                      label: Text('${f.label}  ${_count(f)}'),
                      showCheckmark: false,
                      onSelected: (_) => setState(() => _filter = f),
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

  Widget _headerRow(_Header h) {
    final first = h.items.first;
    final byMeeting = h.mode == _Group.meeting;
    return Padding(
      padding: const EdgeInsets.fromLTRB(0, 14, 0, 6),
      child: Row(
        children: [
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
    );
  }

  Widget _row(BoardItem e) {
    final item = e.item;
    final dim = item.status == 'done' || item.status == 'dropped';
    return Container(
      margin: const EdgeInsets.only(bottom: 7),
      padding: const EdgeInsets.fromLTRB(16, 10, 14, 10),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: line),
      ),
      child: Row(
        children: [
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
                        style: const TextStyle(fontSize: 12.5, color: muted),
                      ),
                      Pill(
                        _statusLabel(item.status),
                        color: muted,
                        fill: const Color(0xFFF1F3F4),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(width: 12),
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
  const _Header(this.items, this.mode);

  final List<BoardItem> items;
  final _Group mode;
}
