import ServiceManagement
import AppKit
import AVFoundation
import CoreAudio
import FlutterMacOS
import Foundation
import Intents
import UserNotifications

/// Detects "you look like you're in a call" moments for known meeting apps and
/// offers to record, without ever touching audio content.
///
/// While enabled, a lightweight timer polls the running known meeting apps
/// (and, for browsers, only when they have audio input running) for CoreAudio's
/// own `IsRunningInput`/`IsRunningOutput` process flags. Nothing here taps,
/// reads or stores any audio; it only reads two booleans per candidate process.
/// One `meetingDetected` event fires per detection episode: the pid is not
/// re-announced until its audio stops for `rearmGap` seconds or it quits.
final class MeetingDetectionBridge: NSObject {
  private static let pollInterval: TimeInterval = 3
  private static let rearmGap: TimeInterval = 10
  /// Silence from the recorded call app before the call counts as over. Three
  /// minutes: long enough to ride out quiet moments (it was 30 s, which split
  /// calls), short enough to end a finished call. Rejoining within 15 minutes
  /// continues the same meeting. Quitting the app or pressing Stop ends it at
  /// once.
  private static let endGap: TimeInterval = 180
  private static let browserEndGap: TimeInterval = 180

  /// Bundle identifiers of apps whose running audio (input or output) counts
  /// as a meeting, independent of what kind of audio it is.
  private static let meetingAppBundleIds: Set<String> = [
    "us.zoom.xos", // Zoom
    "com.microsoft.teams2", // Microsoft Teams (new)
    "com.microsoft.teams", // Microsoft Teams (classic)
    "Cisco-Systems.Spark", // Webex
    "com.webex.meetingmanager", // Webex Meetings
    "com.tinyspeck.slackmacgap", // Slack
    "com.apple.FaceTime", // FaceTime
    "com.hnc.Discord", // Discord
  ]

  /// Browsers only count as a meeting candidate (possible Google Meet) while
  /// their audio *input* is running; a browser merely playing back audio is
  /// not treated as a call.
  private static let browserBundleIds: Set<String> = [
    "com.google.Chrome",
    "com.apple.Safari",
    "company.thebrowser.Browser", // Arc
    "com.microsoft.edgemac",
  ]

  private static let notificationCategoryId = "voiceweave.meetingDetected"
  private static let recordActionId = "voiceweave.meetingDetected.record"
  private static let summaryCategoryId = "voiceweave.summaryReady"
  private static let reviewActionId = "voiceweave.summaryReady.review"
  private static let alwaysActionId = "voiceweave.meetingDetected.always"
  private static let notNowActionId = "voiceweave.meetingDetected.notNow"

  private var channel: FlutterMethodChannel?
  private var timer: Timer?
  private var enabled = false
  private var suppressed = false
  private var notificationAuthorizationRequested = false

  /// "always" or "never" per bundle id; anything else asks.
  private var rules: [String: String] = [:]

  /// The pid being recorded; when its audio stays stopped for `endGap` (or
  /// it quits) one `meetingEnded` event asks Dart to stop the capture.
  private var watchedPID: pid_t?
  private var watchedBundleId: String?
  private var watchedLastRunning = Date()

  /// Pids already announced (or dismissed) this episode, with the last poll
  /// at which their audio was observed running; used to re-arm after a gap.
  private var lastRunningAt: [pid_t: Date] = [:]
  private var announcedPIDs: Set<pid_t> = []
  private var dismissedPIDs: Set<pid_t> = []

  func register(with messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: "voiceweave/meetingdetect", binaryMessenger: messenger)
    self.channel = channel
    channel.setMethodCallHandler { [weak self] call, reply in
      guard let self else {
        reply(FlutterError(code: "meetingdetect_unavailable", message: "Meeting detection is unavailable.", details: nil))
        return
      }
      self.handle(call, reply: reply)
    }
    configureNotificationCategory()
  }

  deinit {
    timer?.invalidate()
  }

  private func handle(_ call: FlutterMethodCall, reply: @escaping FlutterResult) {
    switch call.method {
    case "setEnabled":
      guard let value = call.arguments as? Bool else {
        reply(FlutterError(code: "invalid_meetingdetect", message: "Choose true or false.", details: nil))
        return
      }
      setEnabled(value)
      reply(nil)
    case "dismiss":
      guard let pidValue = Self.integer(call.arguments), pidValue >= 0, pidValue <= Int(Int32.max) else {
        reply(FlutterError(code: "invalid_meetingdetect", message: "Choose a valid process id.", details: nil))
        return
      }
      // Suppressed until this pid's audio stops: the next poll's re-arm check
      // (gap or quit) clears both the dismissal and the announcement.
      dismissedPIDs.insert(pid_t(pidValue))
      reply(nil)
    case "setRules":
      rules = (call.arguments as? [String: String]) ?? [:]
      reply(nil)
    case "pickFolder":
      // The sandbox only lets the app read a folder the user chose here.
      DispatchQueue.main.async {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose"
        panel.message = (call.arguments as? String) ?? "Choose a folder"
        reply(panel.runModal() == .OK ? panel.url?.path : nil)
      }
    case "loginItemStatus":
      reply(Self.loginItemStatus())
    case "setLoginItem":
      guard let on = call.arguments as? Bool else {
        reply(FlutterError(code: "invalid_meetingdetect", message: "Choose true or false.", details: nil))
        return
      }
      do {
        if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        reply(Self.loginItemStatus())
      } catch {
        reply(FlutterError(code: "login_item_failed", message: error.localizedDescription, details: nil))
      }
    case "postSummaryNotification":
      // "Summary ready" after a meeting, with a Review button that opens the Inbox.
      let args = call.arguments as? [String: String] ?? [:]
      postSummaryNotification(
        title: args["title"] ?? "Summary ready", body: args["body"] ?? "", meetingId: args["meetingId"])
      reply(nil)
    case "notificationSettings":
      // Content-free snapshot for the activity log; never prompts.
      UNUserNotificationCenter.current().getNotificationSettings { settings in
        let snapshot = Self.describe(settings)
        DispatchQueue.main.async { reply(snapshot) }
      }
    case "notificationStatus":
      UNUserNotificationCenter.current().getNotificationSettings { settings in
        let name: String
        switch settings.authorizationStatus {
        case .authorized: name = "authorized"
        case .provisional: name = "provisional"
        case .denied: name = "denied"
        default: name = "notDetermined"
        }
        DispatchQueue.main.async { reply(name) }
      }
    case "watch":
      if let map = call.arguments as? [String: Any],
         let pidValue = Self.integer(map["pid"]), pidValue >= 0, pidValue <= Int(Int32.max) {
        watchedPID = pid_t(pidValue)
        watchedBundleId = map["bundleId"] as? String
        watchedLastRunning = Date()
      } else {
        watchedPID = nil
        watchedBundleId = nil
      }
      reply(nil)
    case "suppressWhile":
      guard let value = call.arguments as? Bool else {
        reply(FlutterError(code: "invalid_meetingdetect", message: "Choose true or false.", details: nil))
        return
      }
      suppressed = value
      reply(nil)
    default:
      reply(FlutterMethodNotImplemented)
    }
  }

  // MARK: - Enable/disable

  private func setEnabled(_ value: Bool) {
    guard value != enabled else { return }
    enabled = value
    if value {
      requestNotificationAuthorizationIfNeeded()
      startTimer()
    } else {
      stopTimer()
      lastRunningAt.removeAll()
      announcedPIDs.removeAll()
      dismissedPIDs.removeAll()
    }
  }

  private func startTimer() {
    stopTimer()
    let timer = Timer(timeInterval: Self.pollInterval, repeats: true) { [weak self] _ in
      self?.poll()
    }
    RunLoop.main.add(timer, forMode: .common)
    self.timer = timer
    poll()
  }

  private func stopTimer() {
    timer?.invalidate()
    timer = nil
  }

  // MARK: - Polling

  private func checkWatched() {
    guard let pid = watchedPID else { return }
    let now = Date()
    let app = NSRunningApplication(processIdentifier: pid)
    var running = false
    if let app, !app.isTerminated, let bundleId = app.bundleIdentifier ?? watchedBundleId {
      running = CaptureSafety.audioProcessObjects(forAppPID: pid).contains {
        Self.isMeetingAudioRunning($0, bundleId: bundleId)
      }
    }
    if running {
      watchedLastRunning = now
      return
    }
    let isBrowser = watchedBundleId.map { Self.browserBundleIds.contains($0) } ?? false
    let gap = isBrowser ? Self.browserEndGap : Self.endGap
    let quit = app == nil || app?.isTerminated == true
    guard quit || now.timeIntervalSince(watchedLastRunning) >= gap else { return }
    let watchedLastRunningBeforeClear = watchedLastRunning
    watchedPID = nil
    watchedBundleId = nil
    channel?.invokeMethod(
      "meetingEnded",
      arguments: [
        "pid": Int(pid),
        "reason": quit ? "app_quit" : "silence",
        "silenceSeconds": Int(now.timeIntervalSince(watchedLastRunningBeforeClear)),
      ])
  }

  private func poll() {
    checkWatched()
    guard enabled, !suppressed, CaptureSafety.memoryPressureIsNormal() else { return }
    let now = Date()
    let ownPID = ProcessInfo.processInfo.processIdentifier
    var stillRunning: Set<pid_t> = []
    for app in NSWorkspace.shared.runningApplications {
      guard app.processIdentifier != ownPID, !app.isTerminated,
            let bundleId = app.bundleIdentifier, Self.isCandidate(bundleId: bundleId) else { continue }
      let pid = app.processIdentifier
      guard CaptureSafety.audioProcessObjects(forAppPID: pid).contains(where: {
        Self.isMeetingAudioRunning($0, bundleId: bundleId)
      }) else { continue }
      stillRunning.insert(pid)
      lastRunningAt[pid] = now
      guard !announcedPIDs.contains(pid), !dismissedPIDs.contains(pid) else { continue }
      announcedPIDs.insert(pid)
      announce(pid: pid, name: app.localizedName ?? bundleId, bundleId: bundleId)
    }
    rearmStoppedPIDs(stillRunning: stillRunning, now: now)
  }

  /// Re-arms a pid (clears both its announcement and any dismissal) once its
  /// audio has stopped for `rearmGap` seconds or the process is gone.
  private func rearmStoppedPIDs(stillRunning: Set<pid_t>, now: Date) {
    let tracked = announcedPIDs.union(dismissedPIDs)
    for pid in tracked where !stillRunning.contains(pid) {
      let quit = NSRunningApplication(processIdentifier: pid) == nil
      let gapElapsed = now.timeIntervalSince(lastRunningAt[pid] ?? .distantPast) >= Self.rearmGap
      guard quit || gapElapsed else { continue }
      if announcedPIDs.contains(pid) {
        channel?.invokeMethod("meetingDetectionCleared", arguments: ["pid": Int(pid)])
      }
      announcedPIDs.remove(pid)
      dismissedPIDs.remove(pid)
      lastRunningAt.removeValue(forKey: pid)
    }
  }

  private func announce(pid: pid_t, name: String, bundleId: String) {
    switch rules[bundleId] {
    case "never":
      return
    case "always":
      channel?.invokeMethod(
        "meetingDetected", arguments: ["pid": Int(pid), "name": name, "bundleId": bundleId, "auto": true])
    default:
      channel?.invokeMethod("meetingDetected", arguments: ["pid": Int(pid), "name": name, "bundleId": bundleId])
      postNotification(pid: pid, name: name, bundleId: bundleId)
    }
  }

  private static func loginItemStatus() -> String {
    switch SMAppService.mainApp.status {
    case .enabled: return "enabled"
    case .requiresApproval: return "requiresApproval"
    default: return "off"
    }
  }

  private static func isCandidate(bundleId: String) -> Bool {
    meetingAppBundleIds.contains(bundleId) || browserBundleIds.contains(bundleId)
  }

  private static func isMeetingAudioRunning(_ object: AudioObjectID, bundleId: String) -> Bool {
    if browserBundleIds.contains(bundleId) {
      return boolProperty(object, kAudioProcessPropertyIsRunningInput)
    }
    return boolProperty(object, kAudioProcessPropertyIsRunningInput)
      || boolProperty(object, kAudioProcessPropertyIsRunningOutput)
  }

  // MARK: - CoreAudio

  private static func audioObject(forPID pid: pid_t) -> AudioObjectID? {
    var address = AudioObjectPropertyAddress(
      mSelector: kAudioHardwarePropertyTranslatePIDToProcessObject,
      mScope: kAudioObjectPropertyScopeGlobal,
      mElement: kAudioObjectPropertyElementMain
    )
    var inputPID = pid
    var object = AudioObjectID(kAudioObjectUnknown)
    var size = UInt32(MemoryLayout<AudioObjectID>.size)
    let status = AudioObjectGetPropertyData(
      AudioObjectID(kAudioObjectSystemObject), &address,
      UInt32(MemoryLayout<pid_t>.size), &inputPID, &size, &object
    )
    return status == noErr && object != kAudioObjectUnknown ? object : nil
  }

  private static func boolProperty(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> Bool {
    var address = AudioObjectPropertyAddress(
      mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain
    )
    guard AudioObjectHasProperty(object, &address) else { return false }
    var value: UInt32 = 0
    var size = UInt32(MemoryLayout<UInt32>.size)
    let status = AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value)
    return status == noErr && value != 0
  }

  // MARK: - Notifications

  private func configureNotificationCategory() {
    let record = UNNotificationAction(
      identifier: Self.recordActionId, title: "Record", options: [.foreground]
    )
    let always = UNNotificationAction(identifier: Self.alwaysActionId, title: "Always", options: [.foreground])
    let notNow = UNNotificationAction(identifier: Self.notNowActionId, title: "Not now", options: [])
    let category = UNNotificationCategory(
      identifier: Self.notificationCategoryId, actions: [record, always, notNow], intentIdentifiers: [], options: [.customDismissAction]
    )
    let review = UNNotificationAction(identifier: Self.reviewActionId, title: "Review", options: [.foreground])
    let summary = UNNotificationCategory(
      identifier: Self.summaryCategoryId, actions: [review], intentIdentifiers: [], options: [.customDismissAction]
    )
    UNUserNotificationCenter.current().setNotificationCategories([category, summary])
    UNUserNotificationCenter.current().delegate = self
  }

  private func requestNotificationAuthorizationIfNeeded() {
    guard !notificationAuthorizationRequested else { return }
    notificationAuthorizationRequested = true
    UNUserNotificationCenter.current().requestAuthorization(options: [.alert]) { _, _ in
      // Denied or unavailable: the in-app "meetingDetected" event still fires.
    }
  }

  private func postSummaryNotification(title: String, body: String, meetingId: String?) {
    let content = UNMutableNotificationContent()
    content.title = title
    content.body = body
    content.categoryIdentifier = Self.summaryCategoryId
    if let meetingId { content.userInfo = ["meetingId": meetingId] }
    deliver(content, identifier: "voiceweave.summaryReady.\(UUID().uuidString)", meetingId: meetingId)
  }

  private func postNotification(pid: pid_t, name: String, bundleId: String) {
    let content = UNMutableNotificationContent()
    content.title = "Record this meeting?"
    content.body = "\(name) is in a call."
    content.categoryIdentifier = Self.notificationCategoryId
    content.userInfo = ["pid": Int(pid), "name": name, "bundleId": bundleId]
    deliver(content, identifier: "voiceweave.meetingdetect.\(pid)", meetingId: nil)
  }

  /// Posts [content] and records, without its text, whether it was
  /// authorised, accepted by the system and later found in Notification
  /// Center. macOS never says whether a banner was seen or held back by a
  /// Focus, so "delivered" means only that it reached Notification Center.
  private func deliver(_ content: UNMutableNotificationContent, identifier: String, meetingId: String?) {
    let center = UNUserNotificationCenter.current()
    let category = content.categoryIdentifier
    center.getNotificationSettings { [weak self] settings in
      var auth = Self.describe(settings)
      auth["context"] = "before_post"
      self?.emitNotification("authorization", outcome: "ok", labels: auth, category: category)
      guard settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional else {
        self?.emitNotification(
          "request", outcome: "skipped", labels: ["reason": "not_authorized"], category: category,
          meetingId: meetingId)
        return
      }
      let request = UNNotificationRequest(identifier: identifier, content: content, trigger: nil)
      center.add(request) { error in
        if let error = error as NSError? {
          self?.emitNotification(
            "request", outcome: "failed", category: category, meetingId: meetingId,
            errorCode: "\(error.domain)#\(error.code)", errorMessage: error.localizedDescription)
          return
        }
        self?.emitNotification("request", outcome: "ok", category: category, meetingId: meetingId)
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
          center.getDeliveredNotifications { delivered in
            let present = delivered.contains { $0.request.identifier == identifier }
            self?.emitNotification(
              "delivered", outcome: present ? "ok" : "skipped",
              labels: present ? [:] : ["reason": "not in delivered list"],
              category: category, meetingId: meetingId)
          }
        }
      }
    }
  }

  // MARK: - Notification telemetry

  private static func settingName(_ value: UNNotificationSetting) -> String {
    switch value {
    case .enabled: return "enabled"
    case .disabled: return "disabled"
    default: return "notSupported"
    }
  }

  private static func describe(_ settings: UNNotificationSettings) -> [String: String] {
    let status: String
    switch settings.authorizationStatus {
    case .authorized: status = "authorized"
    case .provisional: status = "provisional"
    case .denied: status = "denied"
    default: status = "notDetermined"
    }
    let style: String
    switch settings.alertStyle {
    case .banner: style = "banner"
    case .alert: style = "alert"
    default: style = "none"
    }
    return [
      "status": status,
      "alertSetting": settingName(settings.alertSetting),
      "notificationCenterSetting": settingName(settings.notificationCenterSetting),
      "lockScreenSetting": settingName(settings.lockScreenSetting),
      "soundSetting": settingName(settings.soundSetting),
      "alertStyle": style,
      "focus_state": focusState(),
    ]
  }

  /// Reads the Focus state only when the user already granted that access;
  /// it never asks. Otherwise it is "unknown".
  private static func focusState() -> String {
    let center = INFocusStatusCenter.default
    guard center.authorizationStatus == .authorized else { return focusFromAssertions() }
    switch center.focusStatus.isFocused {
    case .some(true): return "on"
    case .some(false): return "off"
    case .none: return "unknown"
    }
  }

  /// Reads the active Focus mode from the system's Do Not Disturb store, which
  /// needs no permission prompt. Returns "unknown" when the file cannot be read.
  private static func focusFromAssertions() -> String {
    let path = NSHomeDirectory() + "/Library/DoNotDisturb/DB/Assertions.json"
    guard let data = FileManager.default.contents(atPath: path),
      let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
      let blocks = json["data"] as? [[String: Any]]
    else { return "unknown" }
    for block in blocks {
      guard let records = block["storeAssertionRecords"] as? [[String: Any]] else { continue }
      for record in records {
        if let details = record["assertionDetails"] as? [String: Any],
          let mode = details["assertionDetailsModeIdentifier"] as? String
        {
          return "on:" + mode
        }
      }
    }
    return "off"
  }

  /// Sends one content-free notification event to Dart, which writes it to
  /// the activity log. Never carries the title or body.
  private func emitNotification(
    _ event: String, outcome: String, labels: [String: String] = [:], category: String? = nil,
    meetingId: String? = nil, seconds: Int? = nil, errorCode: String? = nil, errorMessage: String? = nil
  ) {
    var all = labels
    if let category { all["category"] = category.replacingOccurrences(of: "voiceweave.", with: "") }
    var payload: [String: Any] = ["event": event, "outcome": outcome, "labels": all]
    if let meetingId { payload["meetingId"] = meetingId }
    if let seconds { payload["seconds"] = seconds }
    if let errorCode { payload["errorCode"] = errorCode }
    if let errorMessage { payload["errorMessage"] = errorMessage }
    DispatchQueue.main.async { [weak self] in
      self?.channel?.invokeMethod("notificationEvent", arguments: payload)
    }
  }

  // MARK: - Helpers

  private static func integer(_ value: Any?) -> Int? {
    guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else {
      return nil
    }
    let type = String(cString: number.objCType)
    guard type != "f", type != "d" else { return nil }
    return number as? Int
  }
}

extension MeetingDetectionBridge: UNUserNotificationCenterDelegate {
  func userNotificationCenter(
    _ center: UNUserNotificationCenter,
    willPresent notification: UNNotification,
    withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
  ) {
    let content = notification.request.content
    emitNotification(
      "presented", outcome: "ok", category: content.categoryIdentifier,
      meetingId: content.userInfo["meetingId"] as? String)
    completionHandler([.banner, .sound])
  }

  func userNotificationCenter(
    _ center: UNUserNotificationCenter,
    didReceive response: UNNotificationResponse,
    withCompletionHandler completionHandler: @escaping () -> Void
  ) {
    defer { completionHandler() }
    let content = response.notification.request.content
    let action: String
    switch response.actionIdentifier {
    case UNNotificationDefaultActionIdentifier: action = "default"
    case UNNotificationDismissActionIdentifier: action = "dismiss"
    case Self.reviewActionId: action = "review"
    case Self.recordActionId: action = "record"
    case Self.alwaysActionId: action = "always"
    case Self.notNowActionId: action = "not_now"
    default: action = "other"
    }
    emitNotification(
      "response", outcome: "ok", labels: ["action": action], category: content.categoryIdentifier,
      meetingId: content.userInfo["meetingId"] as? String,
      seconds: Int(Date().timeIntervalSince(response.notification.date)))
    if content.categoryIdentifier == Self.summaryCategoryId {
      guard response.actionIdentifier != UNNotificationDismissActionIdentifier else { return }
      DispatchQueue.main.async { [weak self] in self?.channel?.invokeMethod("reviewRequested", arguments: nil) }
      return
    }
    let always = response.actionIdentifier == Self.alwaysActionId
    guard response.actionIdentifier == Self.recordActionId || always
      || response.actionIdentifier == UNNotificationDefaultActionIdentifier else { return }
    guard let pid = response.notification.request.content.userInfo["pid"] as? Int,
          let name = response.notification.request.content.userInfo["name"] as? String else { return }
    let bundleId = response.notification.request.content.userInfo["bundleId"] as? String
    DispatchQueue.main.async { [weak self] in
      self?.channel?.invokeMethod(
        "meetingRecordRequested",
        arguments: ["pid": pid, "name": name, "bundleId": bundleId as Any, "always": always])
    }
  }
}

/// Menu-bar item and a small floating pill above the Dock.
///
/// The pill appears only while a call is detected ("Record") or a recording
/// is running ("Stop"), so nothing sits on screen the rest of the time.
/// Both entry points send `menuAction` ("start" or "stop") to Dart, which
/// owns the capture; this class only draws state it is told about.
final class MenuBarBridge: NSObject {
  private var channel: FlutterMethodChannel?
  private var statusItem: NSStatusItem?
  private var panel: NSPanel?
  private var toggleItem: NSMenuItem?
  private var recording = false
  private var floater = "idle"
  private var floaterLabel = ""
  private var tickTimer: Timer?

  func register(with messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: "voiceweave/menubar", binaryMessenger: messenger)
    self.channel = channel
    channel.setMethodCallHandler { [weak self] call, reply in
      guard let self else { reply(nil); return }
      switch call.method {
      case "setLevels":
        if let levels = call.arguments as? [Double], levels.count == 2 {
          self.floaterView?.push(source: CGFloat(levels[0]), mic: CGFloat(levels[1]))
        }
        reply(nil)
      case "pasteText":
        if let text = call.arguments as? String { reply(self.paste(text)) } else { reply(false) }
      case "setVisible":
        self.floaterEnabled = (call.arguments as? Bool) ?? true
        self.refresh()
        reply(nil)
      case "debugSnapshot":
        #if DEBUG
        // Review harness: renders the floater alone, with a transparent
        // background, so documentation images never include the screen.
        if let args = call.arguments as? [String: Any], let path = args["path"] as? String,
           let mode = args["mode"] as? String, let view = self.floaterView {
          let saved = (view.mode, view.expanded, view.readyExpanded, view.label)
          view.mode = mode
          view.label = (args["label"] as? String) ?? ""
          view.readyExpanded = mode == "ready"
          let size = view.preferredSize()
          view.frame = NSRect(origin: .zero, size: size)
          if let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
            view.cacheDisplay(in: view.bounds, to: rep)
            if let png = rep.representation(using: .png, properties: [:]) {
              try? png.write(to: URL(fileURLWithPath: path))
            }
          }
          (view.mode, view.expanded, view.readyExpanded, view.label) = saved
        }
        #endif
        reply(nil)
      case "toast":
        if let text = call.arguments as? String { self.showToast(text) }
        reply(nil)
      case "setState":
        if let map = call.arguments as? [String: Any] {
          self.recording = map["recording"] as? Bool ?? false
          self.floater = map["floater"] as? String ?? "idle"
          self.floaterLabel = map["label"] as? String ?? ""
          self.refresh()
        }
        reply(nil)
      default:
        reply(FlutterMethodNotImplemented)
      }
    }
    buildStatusItem()
    buildPanel()
    refresh()
    startFnMonitor()
  }

  private var fnDown = false
  private var fnMonitors: [Any] = []

  /// Reports presses of the Fn (Globe) key on their own. Needs the
  /// Accessibility permission, which dictation already asks for.
  private func startFnMonitor() {
    let handler: (NSEvent) -> Void = { [weak self] event in
      guard let self else { return }
      let down = event.modifierFlags.contains(.function)
      // Fn alone only: arrow and function keys also set .function but arrive as key events.
      guard event.keyCode == 63, down != self.fnDown else { return }
      self.fnDown = down
      self.channel?.invokeMethod("fnKey", arguments: down ? "down" : "up")
    }
    if let global = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged, handler: handler) {
      fnMonitors.append(global)
    }
    if let local = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged, handler: { event in
      handler(event)
      return event
    }) {
      fnMonitors.append(local)
    }
  }

  private func buildStatusItem() {
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    let menu = NSMenu()
    let toggle = NSMenuItem(title: "Record meeting", action: #selector(toggleRecording), keyEquivalent: "")
    toggle.target = self
    let open = NSMenuItem(title: "Open Voice Weave", action: #selector(openApp), keyEquivalent: "")
    open.target = self
    let quit = NSMenuItem(title: "Quit Voice Weave", action: #selector(quitApp), keyEquivalent: "q")
    quit.target = self
    menu.addItem(toggle)
    menu.addItem(open)
    menu.addItem(.separator())
    menu.addItem(quit)
    item.menu = menu
    statusItem = item
    toggleItem = toggle
  }

  private var floaterView: FloaterView?
  private var toastText: String?
  private var toastTimer: Timer?
  private var collapseTimer: Timer?
  private var hovering = false
  private var floaterEnabled = true

  private func buildPanel() {
    let panel = NSPanel(
      contentRect: NSRect(x: 0, y: 0, width: 60, height: 10),
      styleMask: [.borderless, .nonactivatingPanel],
      backing: .buffered,
      defer: false
    )
    panel.level = .floating
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.hasShadow = false
    panel.hidesOnDeactivate = false
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
    let view = FloaterView(frame: panel.contentView!.bounds)
    view.autoresizingMask = [.width, .height]
    view.onAction = { [weak self] action in
      guard let self else { return }
      switch action {
      case "record": self.channel?.invokeMethod("menuAction", arguments: self.recording ? "stop" : "start")
      case "dictate": self.channel?.invokeMethod("menuAction", arguments: "dictate")
      case "open": self.openApp()
      case "always", "notnow": self.channel?.invokeMethod("menuAction", arguments: action)
      case "more": self.showReadyMenu()
      default: break
      }
    }
    view.onHover = { [weak self] inside in self?.setHover(inside) }
    panel.contentView = view
    self.panel = panel
    floaterView = view
  }

  private func setHover(_ inside: Bool) {
    collapseTimer?.invalidate()
    if inside {
      hovering = true
      refresh()
    } else {
      // A short delay so moving between the dot and its buttons does not flicker.
      collapseTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: false) { [weak self] _ in
        self?.hovering = false
        self?.refresh()
      }
    }
  }

  /// The "..." menu on the call prompt; Never is rarely wanted, so it hides here.
  private func showReadyMenu() {
    let menu = NSMenu()
    let item = NSMenuItem(
      title: floaterLabel.isEmpty ? "Never ask for this app" : "Never ask for \(floaterLabel)",
      action: #selector(neverForApp), keyEquivalent: "")
    item.target = self
    menu.addItem(item)
    menu.addItem(.separator())
    let note = NSMenuItem(title: "Change later in Settings > Meetings", action: nil, keyEquivalent: "")
    note.isEnabled = false
    menu.addItem(note)
    if let view = floaterView {
      menu.popUp(positioning: nil, at: NSPoint(x: view.bounds.midX, y: view.bounds.maxY + 4), in: view)
    }
  }

  @objc private func neverForApp() {
    channel?.invokeMethod("menuAction", arguments: "never")
  }

  private func showToast(_ text: String) {
    toastText = text
    refresh()
    toastTimer?.invalidate()
    toastTimer = Timer.scheduledTimer(withTimeInterval: 4.5, repeats: false) { [weak self] _ in
      self?.toastText = nil
      self?.refresh()
    }
  }

  private func refresh() {
    statusItem?.button?.image = NSImage(
      systemSymbolName: recording ? "record.circle.fill" : "waveform",
      accessibilityDescription: "Voice Weave"
    )
    toggleItem?.title = recording ? "Stop recording" : "Record meeting"
    guard let panel, let floaterView else { return }
    guard floaterEnabled else {
      panel.orderOut(nil)
      return
    }
    let mode = ["recording", "dictating", "ready", "working"].contains(floater) ? floater : "idle"
    if mode == "recording" && floaterView.mode != "recording" { floaterView.recordingSince = Date() }
    floaterView.mode = mode
    updateMicMonitor(dictating: mode == "dictating")
    floaterView.label = floaterLabel
    // Redraw once a second so the timer and the working dots move.
    if (mode == "recording" || mode == "working") && tickTimer == nil {
      tickTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak floaterView] _ in
        floaterView?.tick += 1
        floaterView?.needsDisplay = true
      }
    } else if mode != "recording" && mode != "working" {
      tickTimer?.invalidate()
      tickTimer = nil
    }
    floaterView.expanded = hovering && mode == "idle"
    floaterView.readyExpanded = hovering && mode == "ready"
    floaterView.toast = toastText
    let size = floaterView.preferredSize()
    // Hairline and toast-only states let clicks through to whatever is underneath.
    panel.ignoresMouseEvents = false
    if let screen = NSScreen.main {
      let frame = screen.visibleFrame
      panel.setFrame(
        NSRect(x: frame.midX - size.width / 2, y: frame.minY + 6, width: size.width, height: size.height),
        display: true
      )
    }
    floaterView.needsDisplay = true
    panel.orderFrontRegardless()
  }

  /// Puts [text] on the clipboard and presses Command-V in the app that has
  /// focus, so dictation lands at the cursor with no trip back to Voice Weave.
  /// Returns false when Accessibility is missing; the text is still on the
  /// clipboard then.
  private func paste(_ text: String) -> Bool {
    let board = NSPasteboard.general
    board.clearContents()
    board.setString(text, forType: .string)
    guard AXIsProcessTrusted() else { return false }
    let source = CGEventSource(stateID: .combinedSessionState)
    let down = CGEvent(keyboardEventSource: source, virtualKey: 9, keyDown: true)
    let up = CGEvent(keyboardEventSource: source, virtualKey: 9, keyDown: false)
    down?.flags = .maskCommand
    up?.flags = .maskCommand
    down?.post(tap: .cghidEventTap)
    up?.post(tap: .cghidEventTap)
    return true
  }

  private var micEngine: AVAudioEngine?

  /// Measures the microphone only to draw the dictation waveform; nothing is
  /// stored or sent.
  private func updateMicMonitor(dictating: Bool) {
    if dictating, micEngine == nil, AVCaptureDevice.authorizationStatus(for: .audio) == .authorized {
      let engine = AVAudioEngine()
      let input = engine.inputNode
      let format = input.outputFormat(forBus: 0)
      guard format.sampleRate > 0 else { return }
      input.installTap(onBus: 0, bufferSize: 2048, format: format) { [weak self] buffer, _ in
        guard let data = buffer.floatChannelData?[0] else { return }
        var peak: Float = 0
        for i in 0..<Int(buffer.frameLength) { peak = max(peak, abs(data[i])) }
        DispatchQueue.main.async { self?.floaterView?.push(source: 0, mic: CGFloat(peak)) }
      }
      do {
        try engine.start()
        micEngine = engine
      } catch {
        input.removeTap(onBus: 0)
      }
    } else if !dictating, let engine = micEngine {
      engine.inputNode.removeTap(onBus: 0)
      engine.stop()
      micEngine = nil
    }
  }

  @objc private func toggleRecording() {
    channel?.invokeMethod("menuAction", arguments: recording ? "stop" : "start")
  }

  @objc private func openApp() {
    NSApp.activate(ignoringOtherApps: true)
    NSApp.windows.first { $0.canBecomeMain }?.makeKeyAndOrderFront(nil)
  }

  @objc private func quitApp() {
    NSApp.terminate(nil)
  }
}

/// The floating "weave": a hairline when idle that opens into three round
/// buttons on hover; while recording a pill with two mirrored waveform lanes
/// (call audio above the midline, your microphone below) and a stop button;
/// while dictating a listening pill; plus short toast messages above it.
final class FloaterView: NSView {
  var mode = "idle"
  var expanded = false
  var readyExpanded = false
  var toast: String?
  var label = ""
  var recordingSince = Date()
  var tick = 0
  var onAction: ((String) -> Void)?
  var onHover: ((Bool) -> Void)?

  private let columns = 26
  private var levelHistory = [CGFloat](repeating: 0, count: 26)
  private var micDominant = [Bool](repeating: false, count: 26)
  private let call = NSColor(calibratedRed: 0.25, green: 0.82, blue: 0.76, alpha: 1)
  private let you = NSColor(calibratedRed: 1.0, green: 0.74, blue: 0.3, alpha: 1)
  private let toastFont = NSFont.systemFont(ofSize: 12, weight: .medium)

  override var acceptsFirstResponder: Bool { false }
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    trackingAreas.forEach(removeTrackingArea)
    addTrackingArea(NSTrackingArea(
      rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil
    ))
  }

  override func mouseEntered(with event: NSEvent) { onHover?(true) }
  override func mouseExited(with event: NSEvent) { onHover?(false) }

  func push(source: CGFloat, mic: CGFloat) {
    // One line: how loud the voice input is, whoever is speaking.
    levelHistory.removeFirst(); levelHistory.append(max(source, mic))
    micDominant.removeFirst(); micDominant.append(mic > source)
    if mode == "recording" || mode == "dictating" { needsDisplay = true }
  }

  private var pillSize: NSSize {
    switch mode {
    case "recording": return NSSize(width: 276, height: 36)
    case "dictating": return NSSize(width: 190, height: 32)
    case "ready": return readyExpanded ? NSSize(width: readyLayout().width, height: 34) : NSSize(width: 196, height: 30)
    case "working": return NSSize(width: 230, height: 30)
    default: return expanded ? NSSize(width: 72, height: 22) : NSSize(width: 72, height: 14)
    }
  }

  private func toastWidth() -> CGFloat {
    guard let toast else { return 0 }
    return min(420, (toast as NSString).size(withAttributes: [.font: toastFont]).width + 36)
  }

  func preferredSize() -> NSSize {
    let pill = pillSize
    let buttons: CGFloat = expanded ? 44 : 0
    let toastHeight: CGFloat = toast == nil ? 0 : 36
    return NSSize(
      width: max(pill.width, expanded ? 150 : 0, toastWidth()),
      height: pill.height + buttons + toastHeight
    )
  }

  private var pillRect: NSRect {
    let pill = pillSize
    return NSRect(x: (bounds.width - pill.width) / 2, y: 0, width: pill.width, height: pill.height)
  }

  private func buttonRects() -> [(String, String, NSRect)] {
    let pill = pillRect
    let names = [("dictate", "mic.fill"), ("record", "record.circle"), ("open", "macwindow")]
    let size: CGFloat = 34
    let gap: CGFloat = 12
    let total = CGFloat(names.count) * size + CGFloat(names.count - 1) * gap
    let startX = (bounds.width - total) / 2
    return names.enumerated().map { index, item in
      (item.0, item.1, NSRect(x: startX + CGFloat(index) * (size + gap), y: pill.maxY + 6, width: size, height: size))
    }
  }

  override func mouseDown(with event: NSEvent) {
    let point = convert(event.locationInWindow, from: nil)
    if expanded, let hit = buttonRects().first(where: { $0.2.contains(point) }) {
      onAction?(hit.0)
      return
    }
    if mode == "ready", readyExpanded {
      if let hit = readyLayout().buttons.first(where: { $0.rect.contains(point) }) { onAction?(hit.action) }
      return
    }
    if toast != nil, point.y > pillRect.maxY + (expanded ? 44 : 0) {
      onAction?("open")
      return
    }
    guard pillRect.contains(point) else { return }
    switch mode {
    case "recording": onAction?("record")
    case "ready": onAction?("record")
    case "dictating": onAction?("dictate")
    case "working": onAction?("open")
    default: break
    }
  }

  override func draw(_ dirtyRect: NSRect) {
    let pill = pillRect
    if mode == "idle" && !expanded {
      // A small light capsule with a dark rim, so it reads on any wallpaper.
      let line = NSRect(x: pill.midX - 28, y: pill.midY - 3, width: 56, height: 6)
      NSColor(white: 0, alpha: 0.45).setFill()
      NSBezierPath(roundedRect: line.insetBy(dx: -1, dy: -1), xRadius: 4, yRadius: 4).fill()
      NSColor(white: 1, alpha: 0.85).setFill()
      NSBezierPath(roundedRect: line, xRadius: 3, yRadius: 3).fill()
    } else {
      NSColor(white: 0.08, alpha: 0.88).setFill()
      NSBezierPath(roundedRect: pill, xRadius: pill.height / 2, yRadius: pill.height / 2).fill()
    }
    switch mode {
    case "recording": drawRecording(pill)
    case "dictating": drawDictating(pill)
    case "working": drawWorking(pill)
    case "ready": drawReady(pill)
    default:
      if expanded {
        NSColor(white: 0.7, alpha: 1).setFill()
        NSBezierPath(ovalIn: NSRect(x: pill.midX - 3, y: pill.midY - 3, width: 6, height: 6)).fill()
        drawButtons()
      }
    }
    if let toast { drawToast(toast, above: pill) }
  }

  private func drawButtons() {
    for (_, symbol, rect) in buttonRects() {
      NSColor(white: 0.08, alpha: 0.9).setFill()
      NSBezierPath(ovalIn: rect).fill()
      if let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
        .withSymbolConfiguration(.init(pointSize: 14, weight: .medium)) {
        let tinted = image.copy() as! NSImage
        tinted.lockFocus()
        NSColor.white.set()
        NSRect(origin: .zero, size: tinted.size).fill(using: .sourceAtop)
        tinted.unlockFocus()
        tinted.draw(in: NSRect(
          x: rect.midX - tinted.size.width / 2, y: rect.midY - tinted.size.height / 2,
          width: tinted.size.width, height: tinted.size.height
        ))
      }
    }
  }

  private func drawRecording(_ pill: NSRect) {
    NSColor.systemRed.setFill()
    NSBezierPath(ovalIn: NSRect(x: pill.minX + 14, y: pill.midY - 4, width: 8, height: 8)).fill()
    let elapsed = Int(Date().timeIntervalSince(recordingSince))
    let clock = String(format: "%d:%02d", elapsed / 60, elapsed % 60)
    NSAttributedString(string: clock, attributes: [
      .foregroundColor: NSColor(white: 1, alpha: 0.85),
      .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium),
    ]).draw(at: NSPoint(x: pill.minX + 28, y: pill.midY - 7))
    let area = NSRect(x: pill.minX + 72, y: pill.minY + 4, width: pill.width - 72 - 52, height: pill.height - 8)
    drawWave(in: area)
    let stop = NSRect(x: pill.maxX - 40, y: pill.midY - 12, width: 24, height: 24)
    NSColor(white: 1, alpha: 0.9).setStroke()
    let ring = NSBezierPath(ovalIn: stop.insetBy(dx: 1, dy: 1)); ring.lineWidth = 1.5; ring.stroke()
    NSColor.white.setFill()
    NSBezierPath(roundedRect: stop.insetBy(dx: 7.5, dy: 7.5), xRadius: 2, yRadius: 2).fill()
  }

  /// One mirrored waveform: taller bars mean louder voice input. Teal bars are
  /// the call, amber bars are your microphone.
  private func drawWave(in area: NSRect) {
    let step = area.width / CGFloat(columns)
    for i in 0..<columns {
      let x = area.minX + CGFloat(i) * step
      let half = max(1.5, min(area.height / 2, sqrt(levelHistory[i]) * area.height / 2 * 1.4))
      let fade = 0.35 + 0.65 * CGFloat(i) / CGFloat(columns)
      (micDominant[i] ? you : call).withAlphaComponent(fade).setFill()
      NSBezierPath(
        roundedRect: NSRect(x: x, y: area.midY - half, width: step - 2, height: half * 2), xRadius: 1, yRadius: 1
      ).fill()
    }
  }

  private func drawDictating(_ pill: NSRect) {
    you.setFill()
    NSBezierPath(ovalIn: NSRect(x: pill.minX + 14, y: pill.midY - 4, width: 8, height: 8)).fill()
    drawWave(in: NSRect(x: pill.minX + 34, y: pill.minY + 5, width: pill.width - 34 - 16, height: pill.height - 10))
  }

  private func drawWorking(_ pill: NSRect) {
    // Three threads that take turns brightening: work is happening, nothing to do.
    for i in 0..<3 {
      (i == tick % 3 ? call : NSColor(white: 1, alpha: 0.3)).setFill()
      NSBezierPath(roundedRect: NSRect(x: pill.minX + 14 + CGFloat(i) * 7, y: pill.midY - 6, width: 3, height: 12), xRadius: 1.5, yRadius: 1.5).fill()
    }
    let attrs: [NSAttributedString.Key: Any] = [.foregroundColor: NSColor.white, .font: toastFont]
    let text = label.isEmpty ? "Working" : label
    NSAttributedString(string: text, attributes: attrs)
      .draw(in: NSRect(x: pill.minX + 44, y: pill.midY - 8, width: pill.width - 56, height: 16))
  }

  private let readyFont = NSFont.systemFont(ofSize: 12, weight: .semibold)

  /// Width and button rectangles for the expanded call prompt:
  /// dot, app name, Record now, Always, Not now and a "..." button.
  private func readyLayout() -> (width: CGFloat, buttons: [(action: String, title: String, rect: NSRect)]) {
    let pillHeight: CGFloat = 34
    let nameWidth = (label as NSString).size(withAttributes: [.font: toastFont]).width
    var x: CGFloat = 14 + 8 + 8 + nameWidth + 10
    var out: [(String, String, CGFloat)] = []
    for (action, title) in [("record", "Record now"), ("always", "Always"), ("notnow", "Not now")] {
      out.append((action, title, (title as NSString).size(withAttributes: [.font: readyFont]).width + 22))
    }
    let originX = (bounds.width - (x + out.reduce(0) { $0 + $1.2 + 6 } + 30 + 8)) / 2
    var buttons: [(action: String, title: String, rect: NSRect)] = []
    var cursor = max(0, originX) + x
    for (action, title, w) in out {
      buttons.append((action, title, NSRect(x: cursor, y: (pillHeight - 24) / 2, width: w, height: 24)))
      cursor += w + 6
    }
    buttons.append(("more", "\u{2026}", NSRect(x: cursor, y: (pillHeight - 24) / 2, width: 24, height: 24)))
    x += out.reduce(0) { $0 + $1.2 + 6 } + 30 + 8
    return (x, buttons)
  }

  private func drawReady(_ pill: NSRect) {
    if readyExpanded {
      NSColor.systemRed.setFill()
      NSBezierPath(ovalIn: NSRect(x: pill.minX + 14, y: pill.midY - 4, width: 8, height: 8)).fill()
      NSAttributedString(string: label, attributes: [
        .foregroundColor: NSColor(white: 1, alpha: 0.75), .font: toastFont,
      ]).draw(at: NSPoint(x: pill.minX + 30, y: pill.midY - 8))
      for (i, b) in readyLayout().buttons.enumerated() {
        let rect = b.rect.offsetBy(dx: 0, dy: pill.minY)
        (i == 0 ? NSColor.systemRed : NSColor(white: 1, alpha: 0.16)).setFill()
        NSBezierPath(roundedRect: rect, xRadius: 12, yRadius: 12).fill()
        let text = NSAttributedString(string: b.title, attributes: [
          .foregroundColor: NSColor.white, .font: readyFont,
        ])
        let size = text.size()
        text.draw(at: NSPoint(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2))
      }
      return
    }
    NSColor.systemRed.setFill()
    NSBezierPath(ovalIn: NSRect(x: pill.minX + 14, y: pill.midY - 4, width: 8, height: 8)).fill()
    let attrs: [NSAttributedString.Key: Any] = [.foregroundColor: NSColor.white, .font: toastFont]
    NSAttributedString(string: "Record this meeting", attributes: attrs)
      .draw(at: NSPoint(x: pill.minX + 32, y: pill.midY - 8))
  }

  private func drawToast(_ text: String, above pill: NSRect) {
    let width = toastWidth()
    let y = pill.maxY + (expanded ? 44 : 0) + 6
    let rect = NSRect(x: (bounds.width - width) / 2, y: y, width: width, height: 28)
    NSColor(white: 0.08, alpha: 0.92).setFill()
    NSBezierPath(roundedRect: rect, xRadius: 14, yRadius: 14).fill()
    let attrs: [NSAttributedString.Key: Any] = [.foregroundColor: NSColor.white, .font: toastFont]
    let size = (text as NSString).size(withAttributes: attrs)
    NSAttributedString(string: text, attributes: attrs)
      .draw(at: NSPoint(x: rect.midX - min(size.width, width - 24) / 2, y: rect.midY - size.height / 2))
  }
}
