import Cocoa
import FlutterMacOS

@main
class AppDelegate: FlutterAppDelegate {
  private let feasibilityBridge = FeasibilityBridge()
  private let dictationBridge = DictationBridge()
  private let meetingBridge = MeetingBridge()
  private let calendarBridge = CalendarBridge()
  private let meetingDetectionBridge = MeetingDetectionBridge()
  private let menuBarBridge = MenuBarBridge()

  override func applicationDidFinishLaunching(_ notification: Notification) {
    // One window, no tabs: this removes View > Show Tab Bar and Show All Tabs.
    NSWindow.allowsAutomaticWindowTabbing = false
    mainFlutterWindow?.tabbingMode = .disallowed
    // The window property is not guaranteed to be set yet, so fall back to the open windows.
    let controller =
      (mainFlutterWindow?.contentViewController as? FlutterViewController)
      ?? NSApp.windows.compactMap { $0.contentViewController as? FlutterViewController }.first
    guard let controller else {
      NSLog("Voice Weave: no Flutter view controller at launch; native bridges are not registered.")
      return
    }
    feasibilityBridge.register(with: controller.engine.binaryMessenger)
    dictationBridge.register(with: controller.engine.binaryMessenger)
    meetingBridge.register(with: controller.engine.binaryMessenger)
    calendarBridge.register(with: controller.engine.binaryMessenger)
    meetingDetectionBridge.register(with: controller.engine.binaryMessenger)
    menuBarBridge.register(with: controller.engine.binaryMessenger)
    #if DEBUG
    // Documentation screenshots need a visible window at the requested size.
    if FileManager.default.fileExists(atPath: "/tmp/vw-window.txt") {
      mainFlutterWindow?.makeKeyAndOrderFront(nil)
    }
    #endif
  }

  // Stays running in the menu bar so meetings can still be detected.
  override func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    return false
  }

  override func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
    if !flag { mainFlutterWindow?.makeKeyAndOrderFront(nil) }
    return true
  }

  override func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    guard dictationBridge.blocksTermination || meetingBridge.blocksTermination else {
      return super.applicationShouldTerminate(sender)
    }
    let alert = NSAlert()
    if dictationBridge.blocksTermination {
      alert.messageText = "Dictation is not finished"
      alert.informativeText = "Finish or recover the recording, or retry saving the transcript before quitting."
    } else {
      alert.messageText = "Meeting capture is not finished"
      alert.informativeText = "Finish or recover the meeting capture before quitting."
    }
    alert.addButton(withTitle: "Keep Voice Weave Open")
    alert.runModal()
    mainFlutterWindow?.makeKeyAndOrderFront(nil)
    return .terminateCancel
  }

  override func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
    return true
  }
}
