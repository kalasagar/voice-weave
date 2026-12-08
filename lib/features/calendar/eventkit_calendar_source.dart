import 'package:flutter/services.dart';

import '../preparation/calendar_source.dart';

/// Default bound for [EventKitCalendarSource.listEvents] when the caller
/// does not supply one: the next 7 days.
const defaultCalendarRange = Duration(days: 7);

/// The longest range the native adapter accepts, mirroring
/// `macos/Runner/Calendar/CalendarReadAdapter.swift`'s four-year EventKit
/// limit. Requests for a longer range are clamped before the call is made.
const maxCalendarRange = Duration(days: 365 * 4 - 1);

/// The largest number of events a single [listEvents] call returns.
const maxCalendarEvents = 200;

/// EventKit's own authorization states, read from the native side. macOS has
/// no read-only grant: [fullAccess] is what EventKit calls full read/write
/// access, even though this adapter only ever reads.
enum EventKitAuthorization {
  notDetermined,
  restricted,
  denied,
  writeOnly,
  fullAccess,
  unknown,
}

EventKitAuthorization _parseAuthorization(Object? value) {
  for (final state in EventKitAuthorization.values) {
    if (state.name == value) return state;
  }
  return EventKitAuthorization.unknown;
}

/// A [CalendarSource] backed by the native EventKit adapter over the
/// `voiceweave/calendar` method channel. Read-only: it never creates,
/// modifies or deletes a calendar event, and it never requests permission
/// on its own; call [requestAccess] only in direct response to an explicit
/// user action such as a "Connect calendar" button.
class EventKitCalendarSource implements CalendarSource {
  EventKitCalendarSource({MethodChannel? channel})
    : _channel = channel ?? const MethodChannel('voiceweave/calendar');

  final MethodChannel _channel;

  EventKitAuthorization _authorization = EventKitAuthorization.notDetermined;

  /// The last-known EventKit authorization, for showing the honest
  /// permission state (including the "full access" wording disclosure) in
  /// the UI. Refresh it with [refreshStatus].
  EventKitAuthorization get authorization => _authorization;

  @override
  CalendarSourceStatus get status =>
      _authorization == EventKitAuthorization.fullAccess
      ? CalendarSourceStatus.connected
      : CalendarSourceStatus.notConnected;

  /// Reads the current authorization from the native side. This never
  /// prompts for permission.
  Future<EventKitAuthorization> refreshStatus() async {
    final result = await _channel.invokeMethod<String>('status');
    _authorization = _parseAuthorization(result);
    return _authorization;
  }

  /// Requests calendar access. Call this only from an explicit user action
  /// ("Connect calendar"): it is the sole path that can trigger the macOS
  /// permission prompt.
  Future<EventKitAuthorization> requestAccess() async {
    final result = await _channel.invokeMethod<String>('requestAccess');
    _authorization = _parseAuthorization(result);
    return _authorization;
  }

  @override
  Future<List<CalendarEvent>> listEvents({
    required DateTime start,
    required DateTime end,
  }) async {
    var boundedEnd = end;
    final maxEnd = start.add(maxCalendarRange);
    if (boundedEnd.isAfter(maxEnd)) {
      boundedEnd = maxEnd;
    }
    if (!boundedEnd.isAfter(start)) {
      return const [];
    }
    final raw = await _channel.invokeMethod<List<Object?>>('listEvents', {
      'startMs': start.toUtc().millisecondsSinceEpoch,
      'endMs': boundedEnd.toUtc().millisecondsSinceEpoch,
      'limit': maxCalendarEvents,
    });
    if (raw == null) return const [];
    return raw
        .whereType<Map<Object?, Object?>>()
        .map(_toCalendarEvent)
        .toList(growable: false);
  }

  CalendarEvent _toCalendarEvent(Map<Object?, Object?> map) {
    final notes = map['notes'] as String?;
    final truncated = map['notesTruncated'] == true;
    return CalendarEvent(
      id: map['id'] as String,
      title: (map['title'] as String?)?.trim().isNotEmpty == true
          ? map['title'] as String
          : 'Untitled event',
      start: DateTime.fromMillisecondsSinceEpoch(
        map['startMs'] as int,
        isUtc: true,
      ),
      end: DateTime.fromMillisecondsSinceEpoch(
        map['endMs'] as int,
        isUtc: true,
      ),
      notes: (notes == null || notes.isEmpty)
          ? null
          : truncated
          ? '$notes\n[Agenda truncated]'
          : notes,
    );
  }
}
