import EventKit
import Foundation

enum CalendarReadAccess: String {
  case notDetermined, restricted, denied, writeOnly, fullAccess, unknown
}

enum CalendarReadFailure: Error, LocalizedError {
  case accessRequired
  case invalidRange
  case rangeTooLarge
  case missingCalendars
  case incompleteEvent

  var errorDescription: String? {
    switch self {
    case .accessRequired:
      return "Full calendar access is required. Review permission in System Settings."
    case .invalidRange:
      return "Choose an end time after the start time."
    case .rangeTooLarge:
      return "Choose a range of at most four years; macOS truncates longer calendar queries."
    case .missingCalendars:
      return "A selected calendar is no longer available. Choose calendars again."
    case .incompleteEvent:
      return "A calendar event is missing required timing or calendar information. Refresh and try again."
    }
  }
}

struct AvailableCalendar: Sendable {
  let identifier: String
  let title: String?
  let source: String?
}

/// A read-only snapshot. EventKit identifiers may change after calendar sync.
struct CalendarEventSnapshot: Sendable {
  let identifier: String?
  let calendarIdentifier: String
  let title: String?
  let start: Date
  let end: Date
  let notes: String?
  let isAllDay: Bool
}

actor CalendarReadAdapter {
  private let store = EKEventStore()

  static func accessStatus() -> CalendarReadAccess {
    switch EKEventStore.authorizationStatus(for: .event) {
    case .notDetermined: return .notDetermined
    case .restricted: return .restricted
    case .denied: return .denied
    case .writeOnly: return .writeOnly
    case .fullAccess: return .fullAccess
    @unknown default: return .unknown
    }
  }

  /// macOS grants full read/write access, but this adapter only reads.
  func requestFullAccess() async throws -> CalendarReadAccess {
    switch Self.accessStatus() {
    case .fullAccess, .denied, .restricted, .unknown:
      return Self.accessStatus()
    case .notDetermined, .writeOnly:
      _ = try await store.requestFullAccessToEvents()
      return Self.accessStatus()
    }
  }

  func availableCalendars() throws -> [AvailableCalendar] {
    guard Self.accessStatus() == .fullAccess else {
      throw CalendarReadFailure.accessRequired
    }
    return store.calendars(for: .event).map {
      AvailableCalendar(
        identifier: $0.calendarIdentifier,
        title: $0.title,
        source: $0.source?.title
      )
    }
  }

  func events(
    from start: Date,
    to end: Date,
    calendarIdentifiers: [String]
  ) throws -> [CalendarEventSnapshot] {
    guard Self.accessStatus() == .fullAccess else {
      throw CalendarReadFailure.accessRequired
    }
    guard end > start else { throw CalendarReadFailure.invalidRange }
    guard let limit = Calendar(identifier: .gregorian).date(byAdding: .year, value: 4, to: start),
          end <= limit else {
      throw CalendarReadFailure.rangeTooLarge
    }
    guard !calendarIdentifiers.isEmpty else { return [] }

    let selected = Set(calendarIdentifiers)
    let calendars = store.calendars(for: .event).filter {
      selected.contains($0.calendarIdentifier)
    }
    guard Set(calendars.map(\.calendarIdentifier)) == selected else {
      throw CalendarReadFailure.missingCalendars
    }
    let predicate = store.predicateForEvents(withStart: start, end: end, calendars: calendars)
    return try store.events(matching: predicate).map { event in
      guard let startDate = event.startDate, let endDate = event.endDate,
            let calendar = event.calendar else {
        throw CalendarReadFailure.incompleteEvent
      }
      return CalendarEventSnapshot(
        identifier: event.eventIdentifier,
        calendarIdentifier: calendar.calendarIdentifier,
        title: event.title,
        start: startDate,
        end: endDate,
        notes: event.notes,
        isAllDay: event.isAllDay
      )
    }
  }
}
