import AppKit
import ApplicationServices
import Carbon.HIToolbox
import Foundation

/// Identity of the focused text element, captured before recording starts.
struct DictationTarget {
  let processIdentifier: pid_t
  let applicationName: String?
  let bundleIdentifier: String?
  let role: String
  let capturedAt: Date
  fileprivate let element: AXUIElement
  fileprivate let selection: CFRange
}

struct DictationInsertionResult {
  /// True when the caret moved by the inserted length; false when the app accepted the call
  /// but the selection could not be read back, so placement is unconfirmed.
  let confirmed: Bool
}

/// Inserts text into the element that was focused when `captureFocusedTarget()` ran, through
/// the Accessibility API. It never touches the pasteboard, never synthesizes keystrokes and
/// never reads field content. Call from the main thread.
enum DictationTargetInserter {
  static func accessibilityTrusted(prompt: Bool = false) -> Bool {
    let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
    return AXIsProcessTrustedWithOptions([key: prompt] as CFDictionary)
  }

  /// Captures the focused element of the frontmost app. Throws rather than guessing when the
  /// target is missing, secure, not editable or does not belong to the frontmost app.
  static func captureFocusedTarget() throws -> DictationTarget {
    guard accessibilityTrusted() else { throw DictationError.accessibilityPermissionMissing }
    guard let app = NSWorkspace.shared.frontmostApplication else { throw DictationError.targetUnavailable }
    let element = try focusedElement()
    var pid: pid_t = 0
    guard AXUIElementGetPid(element, &pid) == .success, pid == app.processIdentifier else {
      throw DictationError.targetUnavailable
    }
    let role = try verifiedRole(of: element)
    guard let selection = selectedRange(of: element),
          selection.location >= 0, selection.length >= 0,
          selection.location <= CFIndex.max - selection.length else {
      throw DictationError.targetSelectionUnavailable
    }
    return DictationTarget(
      processIdentifier: pid, applicationName: app.localizedName, bundleIdentifier: app.bundleIdentifier,
      role: role, capturedAt: Date(), element: element, selection: selection
    )
  }

  /// Re-checks focus and inserts `text` at the target's selection. Refuses if the focused
  /// element differs from the captured one, the app is no longer frontmost, or the field
  /// became secure.
  @discardableResult
  static func insert(_ text: String, into target: DictationTarget) throws -> DictationInsertionResult {
    guard accessibilityTrusted() else { throw DictationError.accessibilityPermissionMissing }
    guard !text.isEmpty else { return DictationInsertionResult(confirmed: true) }
    guard NSWorkspace.shared.frontmostApplication?.processIdentifier == target.processIdentifier else {
      throw DictationError.targetChanged
    }
    let current = try focusedElement()
    guard CFEqual(current, target.element) else { throw DictationError.targetChanged }
    _ = try verifiedRole(of: target.element)

    guard let before = selectedRange(of: target.element) else {
      throw DictationError.targetSelectionUnavailable
    }
    guard before.location == target.selection.location, before.length == target.selection.length else {
      throw DictationError.targetChanged
    }
    let textLength = (text as NSString).length
    guard before.location <= CFIndex.max - textLength else {
      throw DictationError.targetSelectionUnavailable
    }
    let status = AXUIElementSetAttributeValue(target.element, kAXSelectedTextAttribute as CFString, text as CFString)
    guard status == .success else { throw DictationError.insertionFailed(status.rawValue) }

    if let after = selectedRange(of: target.element) {
      let expected = before.location + textLength
      return DictationInsertionResult(confirmed: after.location == expected && after.length == 0)
    }
    return DictationInsertionResult(confirmed: false)
  }

  private static func focusedElement() throws -> AXUIElement {
    var value: CFTypeRef?
    let status = AXUIElementCopyAttributeValue(
      AXUIElementCreateSystemWide(), kAXFocusedUIElementAttribute as CFString, &value
    )
    guard status == .success, let value, CFGetTypeID(value) == AXUIElementGetTypeID() else {
      throw DictationError.targetUnavailable
    }
    return value as! AXUIElement
  }

  private static func verifiedRole(of element: AXUIElement) throws -> String {
    let role = stringAttribute(kAXRoleAttribute, of: element) ?? ""
    let subrole = stringAttribute(kAXSubroleAttribute, of: element)
    if subrole == (kAXSecureTextFieldSubrole as String) { throw DictationError.targetSecure }
    if IsSecureEventInputEnabled() { throw DictationError.targetSecure }
    var settable: DarwinBoolean = false
    guard AXUIElementIsAttributeSettable(element, kAXSelectedTextAttribute as CFString, &settable) == .success,
          settable.boolValue else {
      throw DictationError.targetNotEditable
    }
    return role
  }

  private static func stringAttribute(_ name: String, of element: AXUIElement) -> String? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
    return value as? String
  }

  private static func selectedRange(of element: AXUIElement) -> CFRange? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &value) == .success,
          let value, CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
    var range = CFRange()
    return AXValueGetValue(value as! AXValue, .cfRange, &range) ? range : nil
  }
}
