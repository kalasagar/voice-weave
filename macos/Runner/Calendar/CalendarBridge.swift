import FlutterMacOS
import Foundation

/// Read-only calendar access for meeting preparation, bridging
/// `CalendarReadAdapter` to Dart over the `voiceweave/calendar` channel.
///
/// Every method here only reads calendar data: nothing creates, modifies or
/// deletes events. `status` never prompts EventKit; only `requestAccess`
/// does, and Dart must call it only in direct response to an explicit user
/// action (a "Connect calendar" button), never at launch or screen open.
final class CalendarBridge: NSObject {
  /// Notes longer than this are cut for the UI; `notesTruncated` discloses it.
  private static let maxNotesLength = 4000

  private let adapter = CalendarReadAdapter()

  func register(with messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: "voiceweave/calendar", binaryMessenger: messenger)
    channel.setMethodCallHandler { [weak self] call, reply in
      guard let self else {
        reply(FlutterError(code: "calendar_unavailable", message: "Calendar access is unavailable.", details: nil))
        return
      }
      self.handle(call, reply: reply)
    }
  }

  private func handle(_ call: FlutterMethodCall, reply: @escaping FlutterResult) {
    switch call.method {
    case "status":
      // Reads the cached authorization status only; never prompts.
      reply(CalendarReadAdapter.accessStatus().rawValue)
    case "requestAccess":
      Task {
        do {
          let status = try await adapter.requestFullAccess()
          reply(status.rawValue)
        } catch {
          reply(Self.failure(error))
        }
      }
    case "listEvents":
      guard let arguments = call.arguments as? [String: Any],
            let startMs = Self.integer(arguments["startMs"]),
            let endMs = Self.integer(arguments["endMs"]),
            let limit = Self.integer(arguments["limit"]), limit > 0 else {
        reply(FlutterError(code: "invalid_range", message: "Choose a valid start, end and limit.", details: nil))
        return
      }
      let start = Date(timeIntervalSince1970: TimeInterval(startMs) / 1000)
      let end = Date(timeIntervalSince1970: TimeInterval(endMs) / 1000)
      Task {
        do {
          let calendars = try await adapter.availableCalendars().map(\.identifier)
          let events = try await adapter.events(from: start, to: end, calendarIdentifiers: calendars)
          reply(events.prefix(limit).compactMap(Self.describe))
        } catch {
          reply(Self.failure(error))
        }
      }
    default:
      reply(FlutterMethodNotImplemented)
    }
  }

  /// Drops an event with no identifier rather than invent one; everything
  /// else here is read-only mapping, never a mutation.
  private static func describe(_ event: CalendarEventSnapshot) -> [String: Any]? {
    guard let identifier = event.identifier else { return nil }
    let notes = event.notes ?? ""
    let truncated = notes.count > maxNotesLength
    return [
      "id": identifier,
      "title": event.title ?? "",
      "startMs": Int(event.start.timeIntervalSince1970 * 1000),
      "endMs": Int(event.end.timeIntervalSince1970 * 1000),
      "notes": truncated ? String(notes.prefix(maxNotesLength)) : notes,
      "notesTruncated": truncated,
      "isAllDay": event.isAllDay,
    ]
  }

  private static func integer(_ value: Any?) -> Int? {
    guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else {
      return nil
    }
    let type = String(cString: number.objCType)
    guard type != "f", type != "d" else { return nil }
    return number as? Int
  }

  private static func failure(_ error: Error) -> FlutterError {
    let code: String
    switch error as? CalendarReadFailure {
    case .accessRequired: code = "access_required"
    case .invalidRange: code = "invalid_range"
    case .rangeTooLarge: code = "range_too_large"
    case .missingCalendars: code = "missing_calendars"
    case .incompleteEvent: code = "incomplete_event"
    case .none: code = "calendar_failed"
    }
    return FlutterError(code: code, message: error.localizedDescription, details: nil)
  }
}
