import 'package:material_ui/material_ui.dart';

import 'eventkit_calendar_source.dart';

const _ink = Color(0xFF1F2933);
const _mutedInk = Color(0xFF4A5560); // 7.3:1 on white
const _errorInk = Color(0xFF9B1C1C);
const _borderColor = Color(0xFFD5DADD);
const _minTarget = 44.0;

/// Presentation-only card offering calendar connect/status for meeting
/// preparation. It reads [source]'s cached authorization and only ever
/// triggers the macOS permission prompt when the user presses "Connect
/// calendar"; opening this card never does.
///
/// Callers are responsible for constructing [source] and, once connected,
/// injecting it into [PreparationController] themselves: this widget only
/// manages the connect/status presentation, not the picker.
class CalendarConnectCard extends StatefulWidget {
  const CalendarConnectCard(this.source, {super.key});

  final EventKitCalendarSource source;

  @override
  State<CalendarConnectCard> createState() => _CalendarConnectCardState();
}

class _CalendarConnectCardState extends State<CalendarConnectCard> {
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    // Reading status never prompts; safe to do as soon as this card builds.
    widget.source.refreshStatus().then((_) {
      if (mounted) setState(() {});
    });
  }

  Future<void> _connect() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.source.requestAccess();
    } catch (_) {
      _error = 'Could not reach the calendar. Try again.';
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final authorization = widget.source.authorization;
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(bottom: 4),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: _borderColor),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(
            header: true,
            child: Text(
              'Calendar',
              style: Theme.of(context).textTheme.titleMedium
                  ?.copyWith(color: _ink),
            ),
          ),
          const SizedBox(height: 4),
          const Text(
            'Voice Weave only reads calendar events for meeting preparation. '
            'It never creates, changes or deletes anything on your '
            'calendar. macOS describes this permission as full access '
            '(read and write) because it has no read-only grant.',
            style: TextStyle(color: _mutedInk),
          ),
          const SizedBox(height: 12),
          Text(
            _statusLabel(authorization),
            style: const TextStyle(color: _ink),
          ),
          if (_fixHint(authorization) != null) ...[
            const SizedBox(height: 4),
            Text(
              _fixHint(authorization)!,
              style: const TextStyle(color: _mutedInk),
            ),
          ],
          if (_error != null) ...[
            const SizedBox(height: 8),
            Text(_error!, style: const TextStyle(color: _errorInk)),
          ],
          const SizedBox(height: 12),
          if (authorization == EventKitAuthorization.notDetermined ||
              authorization == EventKitAuthorization.writeOnly)
            SizedBox(
              height: _minTarget,
              child: FilledButton(
                onPressed: _busy ? null : _connect,
                child: _busy
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Colors.white,
                          semanticsLabel: 'Connecting calendar',
                        ),
                      )
                    : const Text('Connect calendar'),
              ),
            ),
        ],
      ),
    );
  }

  String _statusLabel(EventKitAuthorization authorization) =>
      switch (authorization) {
        EventKitAuthorization.notDetermined => 'Not connected.',
        EventKitAuthorization.writeOnly => 'Not connected.',
        EventKitAuthorization.fullAccess => 'Connected.',
        EventKitAuthorization.denied => 'Access denied.',
        EventKitAuthorization.restricted => 'Access restricted.',
        EventKitAuthorization.unknown => 'Calendar status unavailable.',
      };

  String? _fixHint(EventKitAuthorization authorization) =>
      switch (authorization) {
        EventKitAuthorization.denied =>
          'Open System Settings > Privacy & Security > Calendars and allow '
              'Voice Weave to fix this.',
        EventKitAuthorization.restricted =>
          'This device restricts calendar access (for example, by '
              'management policy or parental controls); Voice Weave cannot '
              'request it here.',
        _ => null,
      };
}
