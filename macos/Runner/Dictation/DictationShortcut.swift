import Carbon.HIToolbox
import Foundation

struct DictationShortcutKey: Equatable {
  struct Modifiers: OptionSet {
    let rawValue: UInt8
    static let command = Modifiers(rawValue: 1)
    static let option = Modifiers(rawValue: 2)
    static let control = Modifiers(rawValue: 4)
    static let shift = Modifiers(rawValue: 8)
  }

  /// Carbon virtual key code, e.g. `kVK_Space`.
  let keyCode: UInt32
  let modifiers: Modifiers

  static let defaultToggle = DictationShortcutKey(keyCode: UInt32(kVK_Space), modifiers: [.control, .option])

  fileprivate var carbonModifiers: UInt32 {
    var value: UInt32 = 0
    if modifiers.contains(.command) { value |= UInt32(cmdKey) }
    if modifiers.contains(.option) { value |= UInt32(optionKey) }
    if modifiers.contains(.control) { value |= UInt32(controlKey) }
    if modifiers.contains(.shift) { value |= UInt32(shiftKey) }
    return value
  }
}

/// A system-registered global hotkey (Carbon RegisterEventHotKey). The OS delivers only this
/// combination: no keystroke monitoring and no Accessibility or Input Monitoring permission.
/// Create and use from the main thread.
final class DictationShortcut {
  private static let signature: OSType = 0x56574456 // 'VWDV'

  private var hotKeyRef: EventHotKeyRef?
  private var handlerRef: EventHandlerRef?
  private var handlerUserData: UnsafeMutableRawPointer?
  private var registrationUnconfirmed = false
  private var onPressed: (() -> Void)?
  private(set) var registered: DictationShortcutKey?

  /// Restores the previous shortcut if replacement fails and cleanup succeeds.
  func register(_ key: DictationShortcutKey, handler: @escaping () -> Void) throws {
    let allowed = DictationShortcutKey.Modifiers.command.rawValue
      | DictationShortcutKey.Modifiers.option.rawValue
      | DictationShortcutKey.Modifiers.control.rawValue
      | DictationShortcutKey.Modifiers.shift.rawValue
    guard !key.modifiers.isEmpty, key.modifiers.rawValue & ~allowed == 0 else {
      throw DictationError.shortcutInvalid
    }
    if registered == key {
      onPressed = handler
      return
    }
    let previous = registered
    let previousHandler = onPressed
    try unregister()
    do {
      try install(key, handler: handler)
    } catch {
      let failure = error
      if let previous, let previousHandler {
        guard handlerRef == nil, handlerUserData == nil else {
          throw DictationError.shortcutRestoreFailed
        }
        do {
          try install(previous, handler: previousHandler)
        } catch {
          throw DictationError.shortcutRestoreFailed
        }
      }
      throw failure
    }
  }

  private func install(_ key: DictationShortcutKey, handler: @escaping () -> Void) throws {
    var spec = EventTypeSpec(
      eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)
    )
    // Retain the callback owner until handler removal is confirmed.
    let userData = Unmanaged.passRetained(self).toOpaque()
    var handlerStatus = InstallEventHandler(
      GetApplicationEventTarget(),
      { _, event, userData in
        guard let event, let userData else { return OSStatus(eventNotHandledErr) }
        var id = EventHotKeyID()
        let status = GetEventParameter(
          event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
          nil, MemoryLayout<EventHotKeyID>.size, nil, &id
        )
        guard status == noErr, id.signature == DictationShortcut.signature, id.id == 1 else {
          return OSStatus(eventNotHandledErr)
        }
        let shortcut = Unmanaged<DictationShortcut>.fromOpaque(userData).takeUnretainedValue()
        shortcut.onPressed?()
        return noErr
      },
      1, &spec, userData, &handlerRef
    )
    guard handlerStatus == noErr else {
      if handlerRef != nil {
        handlerUserData = userData
        throw DictationError.shortcutCleanupUnconfirmed(handlerStatus)
      }
      Unmanaged<DictationShortcut>.fromOpaque(userData).release()
      throw DictationError.shortcutUnavailable(handlerStatus)
    }
    handlerUserData = userData
    guard handlerRef != nil else { throw DictationError.shortcutCleanupUnconfirmed(-1) }

    let id = EventHotKeyID(signature: Self.signature, id: 1)
    handlerStatus = RegisterEventHotKey(
      key.keyCode, key.carbonModifiers, id, GetApplicationEventTarget(), 0, &hotKeyRef
    )
    guard handlerStatus == noErr else {
      if hotKeyRef != nil {
        registrationUnconfirmed = true
        throw DictationError.shortcutCleanupUnconfirmed(handlerStatus)
      }
      try removeHandler()
      throw DictationError.shortcutUnavailable(handlerStatus)
    }
    guard hotKeyRef != nil else {
      registrationUnconfirmed = true
      throw DictationError.shortcutCleanupUnconfirmed(-1)
    }
    onPressed = handler
    registered = key
  }

  func unregister() throws {
    if let hotKeyRef {
      let status = UnregisterEventHotKey(hotKeyRef)
      guard status == noErr else { throw DictationError.shortcutCleanupUnconfirmed(status) }
      self.hotKeyRef = nil
      registrationUnconfirmed = false
    } else if registrationUnconfirmed {
      throw DictationError.shortcutCleanupUnconfirmed(-1)
    }
    onPressed = nil
    registered = nil
    try removeHandler()
  }

  private func removeHandler() throws {
    guard let handlerRef else {
      if handlerUserData != nil { throw DictationError.shortcutCleanupUnconfirmed(-1) }
      return
    }
    let status = RemoveEventHandler(handlerRef)
    guard status == noErr else { throw DictationError.shortcutCleanupUnconfirmed(status) }
    self.handlerRef = nil
    if let handlerUserData {
      self.handlerUserData = nil
      Unmanaged<DictationShortcut>.fromOpaque(handlerUserData).release()
    }
  }
}
