import 'package:material_ui/material_ui.dart';

import '../core_app/app_services.dart';
import '../features/calendar/eventkit_calendar_source.dart';
import '../features/preparation/calendar_source.dart';
import '../features/preparation/preparation_view.dart';
import '../ui_kit/ds.dart';

/// Prepare: connect the calendar once, then each meeting gets a short brief
/// written from your past conversations and open commitments.
class PreparePage extends StatefulWidget {
  const PreparePage({
    super.key,
    required this.services,
    required this.onOpenMeetings,
    required this.onRecord,
  });

  final AppServices services;
  final VoidCallback onOpenMeetings;
  final VoidCallback onRecord;

  @override
  State<PreparePage> createState() => _PreparePageState();
}

class _PreparePageState extends State<PreparePage> {
  List<CalendarEvent> _events = const [];
  bool _loading = false;
  bool _busy = false;
  bool _later = false;
  String? _error;
  bool _adjust = false;

  EventKitCalendarSource get _cal => widget.services.calendar;

  @override
  void initState() {
    super.initState();
    _cal.refreshStatus().then((_) {
      if (!mounted) return;
      setState(() {});
      _load();
    });
  }

  bool get _connected => _cal.authorization == EventKitAuthorization.fullAccess;

  Future<void> _load() async {
    if (!_connected || _loading) return;
    setState(() => _loading = true);
    try {
      final now = DateTime.now();
      final events = await _cal.listEvents(
        start: now.subtract(const Duration(hours: 1)),
        end: now.add(const Duration(days: 7)),
      );
      events.sort((a, b) => a.start.compareTo(b.start));
      _events = events;
      _error = null;
    } catch (_) {
      _error = 'Could not read your calendar. Try Refresh.';
    }
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _connect() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await _cal.requestAccess();
      await _cal.refreshStatus();
    } catch (_) {
      _error = 'Could not reach the calendar. Try again.';
    }
    if (mounted) setState(() => _busy = false);
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    final prep = widget.services.preparation;
    return ListenableBuilder(
      listenable: prep,
      builder: (context, _) {
        return ListView(
          padding: const EdgeInsets.fromLTRB(26, 18, 26, 24),
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.baseline,
              textBaseline: TextBaseline.alphabetic,
              children: [
                const Text(
                  'Prepare',
                  style: TextStyle(fontSize: 22, fontWeight: FontWeight.w700),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Text(
                    _connected
                        ? 'Your next seven days, from your calendar.'
                        : 'Walk into every meeting already caught up.',
                    style: const TextStyle(fontSize: 12.5, color: muted),
                  ),
                ),
                if (_connected) const Pill('Calendar connected', color: green),
              ],
            ),
            const SizedBox(height: 14),
            if (!_connected)
              _connect_()
            else if (_events.isEmpty)
              _empty()
            else
              ..._eventCards(prep),
            if (_connected) ...[
              const SizedBox(height: 8),
              TextButton.icon(
                icon: const Icon(Icons.tune, size: 16),
                label: Text(
                  _adjust ? 'Hide manual brief' : 'Write a brief by hand',
                ),
                onPressed: () => setState(() => _adjust = !_adjust),
              ),
              if (_adjust) SizedBox(height: 760, child: PreparationView(prep)),
            ],
          ],
        );
      },
    );
  }

  Widget _card(Widget child, {EdgeInsets? pad}) => Container(
    width: double.infinity,
    padding: pad ?? const EdgeInsets.all(18),
    margin: const EdgeInsets.only(bottom: 14),
    decoration: BoxDecoration(
      color: Colors.white,
      borderRadius: BorderRadius.circular(12),
      border: Border.all(color: line),
    ),
    child: child,
  );

  Widget _art(IconData icon, {double size = 92}) => Container(
    width: size,
    height: size,
    decoration: BoxDecoration(
      borderRadius: BorderRadius.circular(size * .28),
      gradient: const LinearGradient(
        colors: [Color(0xFFE0EEEE), Color(0xFFDCE8FB)],
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
      ),
    ),
    child: Icon(icon, size: size * .44, color: accent),
  );

  Widget _connect_() {
    final cal = _cal.authorization;
    final blocked =
        cal == EventKitAuthorization.denied ||
        cal == EventKitAuthorization.restricted;
    Widget step(String t, String d) => Expanded(
      child: Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: const Color(0xFFF1F3F5),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              t,
              style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14),
            ),
            const SizedBox(height: 4),
            Text(d, style: const TextStyle(fontSize: 13.5, height: 1.4)),
          ],
        ),
      ),
    );
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 860),
        child: _card(
          Column(
            children: [
              const SizedBox(height: 14),
              _art(Icons.event_outlined),
              const SizedBox(height: 18),
              const Text(
                'See your day, then brief yourself',
                style: TextStyle(fontSize: 24, fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 8),
              const SizedBox(
                width: 520,
                child: Text(
                  'Connect your calendar and Voice Weave writes a short brief '
                  'for each meeting from your past conversations and open '
                  'commitments.',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 14.5, color: muted, height: 1.5),
                ),
              ),
              const SizedBox(height: 20),
              if (blocked)
                const SizedBox(
                  width: 520,
                  child: Text(
                    'Calendar access is blocked. Open System Settings > '
                    'Privacy & Security > Calendars and allow Voice Weave.',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: red, fontSize: 13.5),
                  ),
                )
              else
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    FilledButton.icon(
                      icon: _busy
                          ? const SizedBox(
                              width: 14,
                              height: 14,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: Colors.white,
                              ),
                            )
                          : const Icon(Icons.event_outlined, size: 16),
                      label: const Text('Connect calendar'),
                      style: FilledButton.styleFrom(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 20,
                          vertical: 14,
                        ),
                      ),
                      onPressed: _busy ? null : _connect,
                    ),
                    const SizedBox(width: 10),
                    OutlinedButton(
                      style: OutlinedButton.styleFrom(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 18,
                          vertical: 14,
                        ),
                      ),
                      onPressed: () => setState(() => _later = !_later),
                      child: Text(_later ? 'Okay, later' : 'Maybe later'),
                    ),
                  ],
                ),
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 10),
                  child: Text(
                    _error!,
                    style: const TextStyle(color: red, fontSize: 13),
                  ),
                ),
              const SizedBox(height: 14),
              const Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.lock_outline, size: 14, color: muted),
                  SizedBox(width: 8),
                  Text(
                    'Read only. Voice Weave never creates, changes or deletes '
                    'events. Nothing leaves this Mac.',
                    style: TextStyle(fontSize: 12.5, color: muted),
                  ),
                ],
              ),
              const SizedBox(height: 22),
              Row(
                children: [
                  step(
                    'Before the call',
                    'A short brief: what you decided last time and what is '
                        'still open.',
                  ),
                  const SizedBox(width: 14),
                  step(
                    'Who is in it',
                    'Names from the invite, with what you owe them and what '
                        'they owe you.',
                  ),
                  const SizedBox(width: 14),
                  step(
                    'After the call',
                    'Notes and commitments land in the inbox without you '
                        'doing anything.',
                  ),
                ],
              ),
            ],
          ),
          pad: const EdgeInsets.all(30),
        ),
      ),
    );
  }

  String _dayTime(DateTime t) {
    final l = t.toLocal();
    final now = DateTime.now();
    final d = DateTime(
      l.year,
      l.month,
      l.day,
    ).difference(DateTime(now.year, now.month, now.day)).inDays;
    const names = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
    final hm =
        '${l.hour.toString().padLeft(2, '0')}:${l.minute.toString().padLeft(2, '0')}';
    final day = d == 0
        ? 'Today'
        : d == 1
        ? 'Tomorrow'
        : names[l.weekday - 1];
    return '$day $hm';
  }

  Widget _empty() => Column(
    children: [
      _card(
        Column(
          children: [
            const SizedBox(height: 8),
            _art(Icons.check, size: 72),
            const SizedBox(height: 16),
            const Text(
              'Nothing on your calendar. You are clear.',
              style: TextStyle(fontSize: 19, fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 6),
            const Text(
              'When a meeting is added, its brief appears here.',
              style: TextStyle(fontSize: 14, color: muted),
            ),
            const SizedBox(height: 18),
            Wrap(
              spacing: 10,
              runSpacing: 8,
              alignment: WrapAlignment.center,
              children: [
                FilledButton.icon(
                  icon: const Icon(Icons.mic_none, size: 16),
                  label: const Text('Record a quick note'),
                  onPressed: widget.onRecord,
                ),
                OutlinedButton(
                  onPressed: widget.onOpenMeetings,
                  child: const Text('Open meetings'),
                ),
                OutlinedButton.icon(
                  icon: _loading
                      ? const SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.refresh, size: 16),
                  label: const Text('Refresh calendar'),
                  onPressed: _loading ? null : _load,
                ),
              ],
            ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.only(top: 10),
                child: Text(
                  _error!,
                  style: const TextStyle(color: red, fontSize: 13),
                ),
              ),
            const SizedBox(height: 8),
          ],
        ),
        pad: const EdgeInsets.all(26),
      ),
    ],
  );

  List<Widget> _eventCards(prep) {
    final now = DateTime.now();
    return [
      for (final e in _events)
        _card(
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  SizedBox(
                    width: 120,
                    child: Text(
                      _dayTime(e.start),
                      style: const TextStyle(
                        fontWeight: FontWeight.w700,
                        fontSize: 14,
                      ),
                    ),
                  ),
                  Expanded(
                    child: Text(
                      e.title,
                      style: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  if (!e.start.isBefore(now) &&
                      e.start.difference(now).inMinutes <= 30)
                    Pill(
                      'Starts in ${e.start.difference(now).inMinutes} min',
                      color: amber,
                      fill: const Color(0x1FB26A00),
                    ),
                ],
              ),
              const SizedBox(height: 10),
              _briefBody(prep, e),
            ],
          ),
        ),
    ];
  }

  Widget _briefBody(prep, CalendarEvent e) {
    final mine = prep.briefEventId == e.id;
    if (mine && prep.buildingBrief) {
      return const Row(
        children: [
          SizedBox(
            width: 14,
            height: 14,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
          SizedBox(width: 10),
          Text(
            'Writing the brief from your past meetings…',
            style: TextStyle(color: muted, fontSize: 13.5),
          ),
        ],
      );
    }
    if (mine && prep.hasGeneratedBrief) {
      final lines = [
        for (final l in (prep.editedBrief as String).split('\n'))
          if (l.trim().isNotEmpty) l.trim(),
      ];
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final l in lines.take(14))
            Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: Text(
                l.startsWith('-') ? '•  ${l.substring(1).trim()}' : l,
                style: const TextStyle(fontSize: 14, height: 1.45),
              ),
            ),
          const SizedBox(height: 8),
          Row(
            children: [
              OutlinedButton.icon(
                icon: const Icon(Icons.copy, size: 14),
                label: const Text('Copy brief'),
                onPressed: prep.copyEditedBriefToClipboard,
              ),
              const SizedBox(width: 8),
              OutlinedButton(
                onPressed: widget.onOpenMeetings,
                child: const Text('Open past meetings'),
              ),
              const Spacer(),
              TextButton(
                onPressed: () => prep.prepareFor(e),
                child: const Text('Rewrite'),
              ),
            ],
          ),
        ],
      );
    }
    if (mine && prep.buildError != null) {
      return Text(
        prep.buildError!,
        style: const TextStyle(color: red, fontSize: 13.5),
      );
    }
    return Row(
      children: [
        const Expanded(
          child: Text(
            'No brief yet.',
            style: TextStyle(color: muted, fontSize: 13.5),
          ),
        ),
        FilledButton.icon(
          icon: const Icon(Icons.auto_awesome, size: 15),
          label: const Text('Write brief'),
          onPressed: () => prep.prepareFor(e),
        ),
      ],
    );
  }
}
