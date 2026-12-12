import 'package:material_ui/material_ui.dart';

import '../core_app/app_services.dart';
import '../core_app/toaster.dart';
import '../features/queue/processing_queue.dart';
import '../ui_kit/ds.dart';

/// Every saved dictation, cleaned up, newest first, with search, a Failed
/// tab for recordings that did not finish, and the original text on demand.
class DictationsPage extends StatefulWidget {
  const DictationsPage({
    super.key,
    required this.services,
    required this.onBack,
  });

  final AppServices services;
  final VoidCallback onBack;

  @override
  State<DictationsPage> createState() => _DictationsPageState();
}

class _DictationsPageState extends State<DictationsPage> {
  final _search = TextEditingController();
  String _tab = 'all';
  final _open = <String>{};

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  static bool _sameDay(DateTime a, DateTime b) =>
      a.year == b.year && a.month == b.month && a.day == b.day;

  static String _day(DateTime t) {
    final now = DateTime.now();
    if (_sameDay(t, now)) return 'Today';
    if (_sameDay(t, now.subtract(const Duration(days: 1)))) return 'Yesterday';
    const months = [
      'Jan',
      'Feb',
      'Mar',
      'Apr',
      'May',
      'Jun',
      'Jul',
      'Aug',
      'Sep',
      'Oct',
      'Nov',
      'Dec',
    ];
    return '${t.day} ${months[t.month - 1]} ${t.year}';
  }

  static String _clock(DateTime t) =>
      '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';

  @override
  Widget build(BuildContext context) {
    final d = widget.services.dictation;
    final q = widget.services.queue;
    return ListenableBuilder(
      listenable: Listenable.merge([q, _search]),
      builder: (context, _) {
        final needle = _search.text.trim().toLowerCase();
        final now = DateTime.now();
        var items = [
          for (final e in d.items)
            if (needle.isEmpty ||
                e.text.toLowerCase().contains(needle) ||
                e.original.toLowerCase().contains(needle))
              e,
        ];
        if (_tab == 'today') {
          items = [
            for (final e in items)
              if (_sameDay(e.at, now)) e,
          ];
        }
        final failed = q.failedJobs;
        final today = d.items.where((e) => _sameDay(e.at, now)).length;
        return ListView(
          padding: const EdgeInsets.fromLTRB(26, 18, 26, 24),
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.baseline,
              textBaseline: TextBaseline.alphabetic,
              children: [
                TextButton.icon(
                  onPressed: widget.onBack,
                  icon: const Icon(Icons.arrow_back, size: 16),
                  label: const Text('Dictation'),
                ),
                const SizedBox(width: 8),
                const Text(
                  'All dictations',
                  style: TextStyle(fontSize: 22, fontWeight: FontWeight.w700),
                ),
                const SizedBox(width: 12),
                Text(
                  '${d.items.length}${d.hasMore ? '+' : ''} saved on this Mac',
                  style: const TextStyle(fontSize: 12.5, color: muted),
                ),
              ],
            ),
            const SizedBox(height: 14),
            Row(
              children: [
                SizedBox(
                  width: 360,
                  child: TextField(
                    controller: _search,
                    decoration: InputDecoration(
                      isDense: true,
                      hintText: 'Search your dictations',
                      prefixIcon: const Icon(Icons.search, size: 18),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(10),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 14),
                SegmentedButton<String>(
                  showSelectedIcon: false,
                  segments: [
                    ButtonSegment(
                      value: 'all',
                      label: Text('All ${d.items.length}'),
                    ),
                    ButtonSegment(
                      value: 'failed',
                      label: Text('Failed ${failed.length}'),
                    ),
                    ButtonSegment(value: 'today', label: Text('Today $today')),
                  ],
                  selected: {_tab},
                  onSelectionChanged: (v) => setState(() => _tab = v.first),
                ),
              ],
            ),
            const SizedBox(height: 14),
            if (_tab == 'failed') _failedList(q, failed) else _list(d, items),
          ],
        );
      },
    );
  }

  Future<void> _confirmDelete(DictationEntry e) async {
    final shown = e.text.length > 120
        ? '${e.text.substring(0, 120)}\u2026'
        : e.text;
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Delete this dictation?'),
        content: SizedBox(
          width: 440,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('\u201c$shown\u201d', style: const TextStyle(height: 1.4)),
              const SizedBox(height: 10),
              const Text(
                'This removes the text and its audio from this Mac. It cannot '
                'be undone. Backups and system caches are not securely erased.',
                style: TextStyle(fontSize: 12.5, color: muted),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Keep it'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: red),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Delete dictation'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    final gone = await widget.services.dictation.onDelete!(e.id);
    if (gone) Toaster.instance.show('Dictation deleted.');
  }

  Widget _box(List<Widget> children) => Container(
    width: double.infinity,
    padding: const EdgeInsets.fromLTRB(18, 6, 18, 12),
    decoration: BoxDecoration(
      color: Colors.white,
      borderRadius: BorderRadius.circular(12),
      border: Border.all(color: line),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: children,
    ),
  );

  Widget _failedList(ProcessingQueue q, List<QueueJob> failed) => _box([
    if (failed.isEmpty)
      const Padding(
        padding: EdgeInsets.symmetric(vertical: 14),
        child: Text(
          'Nothing failed. Every recording was transcribed.',
          style: TextStyle(color: muted),
        ),
      ),
    for (final j in failed)
      Container(
        decoration: const BoxDecoration(
          border: Border(top: BorderSide(color: line)),
        ),
        padding: const EdgeInsets.symmetric(vertical: 10),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '${j.kind == JobKind.dictation ? 'Dictation' : (j.title.isEmpty ? 'Meeting' : j.title)}'
                    '  \u00b7  ${_day(j.addedAt)} ${_clock(j.addedAt)}',
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                  Text(
                    j.message ?? 'Could not be finished.',
                    style: const TextStyle(fontSize: 12, color: muted),
                  ),
                ],
              ),
            ),
            TextButton(
              onPressed: () async {
                await q.dismiss(j.kind, j.id);
                Toaster.instance.show(
                  'Dismissed. The audio is kept.',
                  actionLabel: 'Undo',
                  onAction: () => q.undismiss(j.kind, j.id),
                );
              },
              child: const Text('Dismiss'),
            ),
            const SizedBox(width: 6),
            OutlinedButton(
              onPressed: () => q.retry(j.kind, j.id),
              child: const Text('Retry from here'),
            ),
          ],
        ),
      ),
  ]);

  Widget _list(DictationInfo d, List<DictationEntry> items) {
    final rows = <Widget>[];
    String? lastDay;
    for (final e in items) {
      final day = _day(e.at);
      if (day != lastDay) {
        lastDay = day;
        rows.add(
          Padding(
            padding: const EdgeInsets.only(top: 14, bottom: 4),
            child: Text(
              day.toUpperCase(),
              style: const TextStyle(
                fontSize: 11,
                letterSpacing: .8,
                color: muted,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        );
      }
      final changed = e.original.trim() != e.text.trim();
      final showOriginal = _open.contains(e.id);
      rows.add(
        Container(
          decoration: const BoxDecoration(
            border: Border(top: BorderSide(color: line)),
          ),
          padding: const EdgeInsets.symmetric(vertical: 10),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SelectableText(
                      e.text,
                      style: const TextStyle(fontSize: 14, height: 1.45),
                    ),
                    const SizedBox(height: 3),
                    Row(
                      children: [
                        Text(
                          _clock(e.at),
                          style: const TextStyle(fontSize: 12, color: muted),
                        ),
                        if (changed) ...[
                          const SizedBox(width: 10),
                          InkWell(
                            onTap: () => setState(() {
                              showOriginal
                                  ? _open.remove(e.id)
                                  : _open.add(e.id);
                            }),
                            child: Text(
                              showOriginal ? 'Hide original' : 'Show original',
                              style: const TextStyle(
                                fontSize: 12,
                                color: accent,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                    if (showOriginal)
                      Container(
                        margin: const EdgeInsets.only(top: 6),
                        padding: const EdgeInsets.all(8),
                        decoration: BoxDecoration(
                          color: const Color(0xFFEDEAE2),
                          borderRadius: BorderRadius.circular(7),
                        ),
                        child: SelectableText(
                          e.original,
                          style: const TextStyle(fontSize: 12.5, color: muted),
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(width: 10),
              OutlinedButton.icon(
                icon: const Icon(Icons.copy, size: 14),
                label: const Text('Copy'),
                onPressed: () => d.onCopy(e.id),
              ),
              if (d.onDelete != null)
                IconButton(
                  tooltip: 'Delete this dictation',
                  icon: const Icon(Icons.delete_outline, size: 18),
                  onPressed: () => _confirmDelete(e),
                ),
            ],
          ),
        ),
      );
    }
    return _box([
      if (rows.isEmpty)
        const Padding(
          padding: EdgeInsets.symmetric(vertical: 14),
          child: Text('No dictations match.', style: TextStyle(color: muted)),
        ),
      ...rows,
      if (d.hasMore)
        Center(
          child: TextButton(
            onPressed: d.loadingMore ? null : d.onLoadMore,
            child: Text(d.loadingMore ? 'Loading\u2026' : 'Load more'),
          ),
        ),
    ]);
  }
}
