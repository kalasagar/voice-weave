/// A single read-only calendar event, shaped to match what a platform
/// calendar adapter (for example macos/Runner/Calendar/CalendarReadAdapter.swift)
/// can report. This module never reads a real calendar itself.
class CalendarEvent {
  const CalendarEvent({
    required this.id,
    required this.title,
    required this.start,
    required this.end,
    this.notes,
  });

  final String id;
  final String title;
  final DateTime start;
  final DateTime end;
  final String? notes;
}

/// Whether a [CalendarSource] can currently be read from.
enum CalendarSourceStatus { notConnected, connected }

/// Read-only access to a bounded range of calendar events.
///
/// This is an injection point for a later step: a coordinator may supply an
/// implementation backed by a native adapter. Nothing in this feature
/// requests calendar permission or performs native work; [NoCalendarSource]
/// is the default until one is wired in.
abstract class CalendarSource {
  CalendarSourceStatus get status;

  /// Lists events starting in `[start, end)`. Implementations must bound the
  /// range themselves; callers should not assume an unbounded result.
  Future<List<CalendarEvent>> listEvents({
    required DateTime start,
    required DateTime end,
  });
}

/// Default [CalendarSource] used until a real adapter is wired in. Always
/// reports [CalendarSourceStatus.notConnected] and returns no events.
class NoCalendarSource implements CalendarSource {
  const NoCalendarSource();

  @override
  CalendarSourceStatus get status => CalendarSourceStatus.notConnected;

  @override
  Future<List<CalendarEvent>> listEvents({
    required DateTime start,
    required DateTime end,
  }) async => const [];
}
