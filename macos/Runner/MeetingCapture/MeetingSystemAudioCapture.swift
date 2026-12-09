import AVFoundation
import Cocoa

/// One application the user explicitly chose as the audio source.
/// Capture is always scoped to this process; there is no "everything" mode.
struct MeetingAudioSource: Equatable {
  let processID: pid_t
  let bundleIdentifier: String?
  let displayName: String
  /// Together with the bundle identifier, distinguishes this process from a later one that reuses its PID.
  let launchDate: Date?

  init(application: NSRunningApplication) {
    processID = application.processIdentifier
    bundleIdentifier = application.bundleIdentifier
    displayName = application.localizedName ?? application.bundleIdentifier
      ?? "pid \(application.processIdentifier)"
    launchDate = application.launchDate
  }

  /// True only if the process now at this PID is the one that was selected.
  func matchesRunningProcess() -> Bool {
    guard let launchDate,
          let app = NSRunningApplication(processIdentifier: processID),
          !app.isTerminated else {
      return false
    }
    return app.bundleIdentifier == bundleIdentifier && app.launchDate == launchDate
  }
}

/// Which native mechanism serves the selected source on this OS.
enum MeetingCaptureBackend: String {
  /// CoreAudio process tap, macOS 14.2+. Audio only, no screen content.
  case processTap
}

struct MeetingCaptureCapability {
  /// Nil when this OS cannot capture a single selected source's audio.
  let backend: MeetingCaptureBackend?
  /// Permission the user will be asked to grant, named so the UI can explain it before start.
  let requiredPermission: String?
  /// Honest limits of this backend, to be shown rather than hidden.
  let limitations: [String]

  var isAvailable: Bool { backend != nil }

  var asDictionary: [String: Any] {
    [
      "available": isAvailable,
      "backend": backend?.rawValue ?? NSNull(),
      "requiredPermission": requiredPermission ?? NSNull(),
      "limitations": limitations,
    ]
  }
}

enum MeetingCaptureState: String {
  case idle, starting, recording, interrupted, stopping, stopped, failed
}

enum MeetingCaptureError: Error, LocalizedError {
  case alreadyRunning
  case privacyNotVerified
  case unavailableOnThisSystem(String)
  case sourceChanged(String)
  case sourceNotAudioCapable(String)
  case permissionDenied(String)
  case backendFailure(String)
  /// Teardown could not be confirmed; capture may still be running. `stop()` can be retried.
  case stopUnconfirmed(String)

  var code: String {
    switch self {
    case .alreadyRunning: return "already_running"
    case .privacyNotVerified: return "privacy_not_verified"
    case .unavailableOnThisSystem: return "unavailable_on_this_system"
    case .sourceChanged: return "source_changed"
    case .sourceNotAudioCapable: return "source_not_audio_capable"
    case .permissionDenied: return "permission_denied"
    case .backendFailure: return "backend_failure"
    case .stopUnconfirmed: return "stop_unconfirmed"
    }
  }

  var errorDescription: String? {
    switch self {
    case .alreadyRunning:
      return "A capture is already running or not yet confirmed stopped. Stop it before starting another."
    case .privacyNotVerified:
      return "Recording is off. You haven't agreed to the recording terms yet. Agree in Settings > Privacy & data to use dictation and meeting recording."
    case .unavailableOnThisSystem(let detail), .sourceChanged(let detail),
      .sourceNotAudioCapable(let detail), .permissionDenied(let detail),
      .backendFailure(let detail), .stopUnconfirmed(let detail):
      return detail
    }
  }
}

/// A lifecycle fact the UI should surface; `message` explains failures and interruptions.
struct MeetingCaptureEvent {
  let sessionId: UUID
  let sequence: Int64
  let state: MeetingCaptureState
  let source: MeetingAudioSource?
  let message: String?
  let at: Date
}

/// Final timing and volume for one capture, returned by `stop()`.
struct MeetingCaptureSummary {
  let sessionId: UUID
  let source: MeetingAudioSource
  let backend: MeetingCaptureBackend
  let startedAt: Date?
  let endedAt: Date
  let framesCaptured: Int64
  let sampleRate: Double
  let finalState: MeetingCaptureState
  let interruptionReason: String?
}

/// Receives backend output. Callbacks may arrive on any thread.
protocol MeetingCaptureSink: AnyObject {
  func backendDidProduce(_ buffer: AVAudioPCMBuffer)
  func backendDidInterrupt(_ message: String)
}

protocol MeetingAudioBackend: AnyObject {
  func start(source: MeetingAudioSource, sink: MeetingCaptureSink) async throws
  /// Returns only once teardown is confirmed; throws if any step could not be, and may be retried.
  func stop() async throws
}

/// User-selected system-audio capture, separate from microphone composition.
///
/// Integration:
/// - `capability()` and `availableSources()` read state only; they never start capture
///   or prompt for permission.
/// - `start(source:)` begins capture of exactly that process. The OS permission prompt, if
///   any, appears here and only here.
/// - Playback is never muted and no screen frames are requested.
/// - Needs `NSAudioCaptureUsageDescription` in Info.plist for the process-tap backend.
///   No new entitlement is needed with the sandbox off.
/// - macOS 14.0/14.1: source-specific capture is reported unavailable and `start` throws;
///   nothing broader is captured in its place.
/// - `stop()` returns only after teardown is confirmed. If it throws `stopUnconfirmed`,
///   capture may still be running; the state becomes `failed`, counters are kept, and
///   `stop()` may be retried. `start` is refused until a stop is confirmed.
/// - If the source quits or the backend reports an interruption, the adapter emits
///   `interrupted` (audio delivery ends at once) and then tears down automatically. `stopped`
///   follows only after confirmation, with the reason and `lastSummary` set; if teardown
///   cannot be confirmed it emits `failed`, keeps the backend, and `stop()` retries it.
final class MeetingSystemAudioCapture {
  private final class SessionSink: MeetingCaptureSink {
    let sessionId = UUID()
    weak var owner: MeetingSystemAudioCapture?
    weak var backend: MeetingAudioBackend?

    init(owner: MeetingSystemAudioCapture, backend: MeetingAudioBackend) {
      self.owner = owner
      self.backend = backend
    }

    func backendDidProduce(_ buffer: AVAudioPCMBuffer) {
      guard let backend else { return }
      owner?.backendDidProduce(buffer, from: backend)
    }

    func backendDidInterrupt(_ message: String) {
      guard let backend else { return }
      owner?.backendDidInterrupt(message, from: backend)
    }
  }

  var onEvent: ((MeetingCaptureEvent) -> Void)?

  private let lock = NSLock()
  private var audioHandler: ((AVAudioPCMBuffer) throws -> Void)?
  private var state: MeetingCaptureState = .idle
  private var source: MeetingAudioSource?
  private var backend: MeetingAudioBackend?
  private var sessionSink: SessionSink?
  private var sessionId: UUID?
  private var eventSequence: Int64 = 0
  private var backendKind: MeetingCaptureBackend?
  private var startedAt: Date?
  private var frames: Int64 = 0
  private var sampleRate: Double = 0
  private var terminationObserver: NSObjectProtocol?
  private var pressureObserver: DispatchSourceMemoryPressure?
  private var pendingInterruption: String?
  private var interruptionReason: String?
  private var summary: MeetingCaptureSummary?

  /// The handler must be installed before capture and remain until teardown.
  /// It must accept native-format buffers without blocking the audio callback.
  /// Throw if a buffer was not accepted so capture stops rather than dropping it silently.
  func setAudioHandler(_ handler: ((AVAudioPCMBuffer) throws -> Void)?) throws {
    lock.lock()
    defer { lock.unlock() }
    guard backend == nil, state != .starting, state != .stopping else {
      throw MeetingCaptureError.alreadyRunning
    }
    audioHandler = handler
  }

  /// 14.2+ uses process taps. Earlier releases have no mechanism proven to isolate one
  /// source's audio, so they are reported unavailable.
  static func capability() -> MeetingCaptureCapability {
    guard CaptureSafety.privateCaptureVerified else {
      return MeetingCaptureCapability(
        backend: nil,
        requiredPermission: nil,
        limitations: [
          "Private recording is unavailable until protected storage and local-only processing are verified.",
        ]
      )
    }
    if #available(macOS 14.2, *) {
      return MeetingCaptureCapability(
        backend: .processTap,
        requiredPermission: "System Audio Recording",
        limitations: [
          "Captures only the selected process's audio output; helper processes and browser tabs may not be included.",
          "An application that is not currently an audio process cannot be tapped until it produces audio.",
        ]
      )
    }
    return MeetingCaptureCapability(
      backend: nil,
      requiredPermission: nil,
      limitations: [
        "macOS 14.0 and 14.1 have no process taps, and ScreenCaptureKit is not proven to isolate one application's audio.",
        "Source-specific system-audio capture is unavailable; no wider source is captured instead.",
        "Update to macOS 14.2 or later.",
      ]
    )
  }

  /// Running regular applications other than this one. Listing does not touch any of them.
  static func availableSources() -> [MeetingAudioSource] {
    let ownPID = ProcessInfo.processInfo.processIdentifier
    return NSWorkspace.shared.runningApplications
      .filter { $0.activationPolicy == .regular && $0.processIdentifier != ownPID && !$0.isTerminated }
      .map { MeetingAudioSource(application: $0) }
      .sorted { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }
  }

  var currentState: MeetingCaptureState {
    lock.lock()
    defer { lock.unlock() }
    return state
  }

  var selectedSource: MeetingAudioSource? {
    lock.lock()
    defer { lock.unlock() }
    return source
  }

  func start(source: MeetingAudioSource) async throws {
    guard CaptureSafety.privateCaptureVerified else { throw MeetingCaptureError.privacyNotVerified }
    guard CaptureSafety.memoryPressureIsNormal() else {
      throw MeetingCaptureError.backendFailure("Memory pressure is high or unavailable. Try again when it is normal.")
    }
    guard #available(macOS 14.2, *) else {
      throw MeetingCaptureError.unavailableOnThisSystem(
        "Source-specific system audio needs macOS 14.2 or later; nothing was captured."
      )
    }
    guard source.matchesRunningProcess() else {
      throw MeetingCaptureError.sourceChanged(
        "Could not confirm the selected \(source.displayName) process. Choose the source again."
      )
    }
    let backend = MeetingProcessTapBackend()
    let sink = try beginStart(source: source, backend: backend)
    observeMemoryPressure(for: backend)
    // Registered before the backend starts so a source exit during startup is not missed.
    observeTermination(of: source, backend: backend)
    do {
      try await backend.start(source: source, sink: sink)
    } catch {
      let startError = error
      try await abortStart(backend: backend, source: source, cause: startError)
      throw startError
    }

    switch confirmStart() {
    case .recording:
      break
    case .interruptedDuringStart(let reason):
      // The source went away while starting: release the tap before reporting the failure.
      try await stopInternal(expectedBackend: backend)
      throw MeetingCaptureError.backendFailure("Capture was interrupted while starting: \(reason)")
    case .notStarting:
      // A concurrent teardown already owns the backend.
      throw MeetingCaptureError.backendFailure("Capture was cancelled while starting.")
    }
  }

  /// Stops capture and returns timing once teardown is confirmed.
  /// Returns nil when nothing was running. Throws `stopUnconfirmed` if the backend could not
  /// prove it stopped; in that case counters are preserved and the call may be repeated.
  @discardableResult
  func stop() async throws -> MeetingCaptureSummary? {
    try await stopInternal(expectedBackend: nil)
  }

  /// Timing of the most recent confirmed stop, including an automatic stop after interruption.
  var lastSummary: MeetingCaptureSummary? {
    lock.lock()
    defer { lock.unlock() }
    return summary
  }

  @discardableResult
  private func stopInternal(expectedBackend: MeetingAudioBackend?) async throws -> MeetingCaptureSummary? {
    guard let plan = try beginStop(expectedBackend: expectedBackend) else { return nil }

    do {
      try await plan.backend.stop()
    } catch {
      let message = "Capture of \(plan.source.displayName) may still be running: \(error.localizedDescription). Retry stop."
      markStopFailed(message: message)
      throw MeetingCaptureError.stopUnconfirmed(message)
    }

    removeTerminationObserver()
    removeMemoryPressureObserver()
    let result = finishStop(plan)
    return result
  }

  /// Automatic teardown after an interruption. A failure is already reported as `failed`
  /// with the unconfirmed-stop message and the backend is retained for a manual `stop()`.
  private func teardownAfterInterruption(backend: MeetingAudioBackend) {
    Task { [weak self] in
      _ = try? await self?.stopInternal(expectedBackend: backend)
    }
  }

  // MARK: - State transitions (synchronous so locks are never held across a suspension)

  private enum StartOutcome {
    case recording
    case interruptedDuringStart(String)
    case notStarting
  }

  private struct StopPlan {
    let sessionId: UUID
    let backend: MeetingAudioBackend
    let source: MeetingAudioSource
    let kind: MeetingCaptureBackend
    let startedAt: Date?
    let interruptionReason: String?
  }

  private func beginStart(source: MeetingAudioSource, backend: MeetingAudioBackend) throws -> SessionSink {
    lock.lock()
    defer { lock.unlock() }
    // Any retained backend means a capture is live or a stop is still unconfirmed.
    guard self.backend == nil, state != .starting, state != .stopping else {
      throw MeetingCaptureError.alreadyRunning
    }
    guard audioHandler != nil else {
      throw MeetingCaptureError.backendFailure("No audio handler is ready; capture was not started.")
    }
    state = .starting
    self.source = source
    self.backend = backend
    let sink = SessionSink(owner: self, backend: backend)
    sessionSink = sink
    sessionId = sink.sessionId
    eventSequence = 0
    backendKind = .processTap
    frames = 0
    sampleRate = 0
    startedAt = nil
    pendingInterruption = nil
    interruptionReason = nil
    summary = nil
    emitWhileLocked(.starting, sessionId: sink.sessionId, source: source, message: nil)
    return sink
  }

  private func confirmStart() -> StartOutcome {
    lock.lock()
    defer { lock.unlock() }
    guard state == .starting else { return .notStarting }
    if let reason = pendingInterruption {
      pendingInterruption = nil
      state = .interrupted
      if let sessionId {
        emitWhileLocked(.interrupted, sessionId: sessionId, source: source, message: reason)
      }
      return .interruptedDuringStart(reason)
    }
    state = .recording
    startedAt = Date()
    if let sessionId {
      emitWhileLocked(.recording, sessionId: sessionId, source: source, message: nil)
    }
    return .recording
  }

  /// A failed start keeps its backend if cleanup is unconfirmed, so nothing is silently leaked.
  private func abortStart(
    backend: MeetingAudioBackend, source: MeetingAudioSource, cause: Error
  ) async throws {
    do {
      try await backend.stop()
    } catch {
      let message = "\(cause.localizedDescription) Cleanup could not be confirmed: \(error.localizedDescription). Call stop() to retry."
      markAbortFailed(message: message)
      throw MeetingCaptureError.stopUnconfirmed(message)
    }
    removeTerminationObserver()
    removeMemoryPressureObserver()
    markAbortSucceeded(message: cause.localizedDescription)
  }

  private func markAbortSucceeded(message: String) {
    lock.lock()
    defer { lock.unlock() }
    if let sessionId {
      emitWhileLocked(.failed, sessionId: sessionId, source: source, message: message)
    }
    backend = nil
    sessionSink = nil
    sessionId = nil
    state = .failed
    pendingInterruption = nil
    interruptionReason = nil
  }

  private func markAbortFailed(message: String) {
    lock.lock()
    defer { lock.unlock() }
    state = .failed
    if let sessionId {
      emitWhileLocked(.failed, sessionId: sessionId, source: source, message: message)
    }
  }

  private func beginStop(expectedBackend: MeetingAudioBackend?) throws -> StopPlan? {
    lock.lock()
    defer { lock.unlock() }
    guard let backend, let source, let kind = backendKind else { return nil }
    guard let sessionId else {
      throw MeetingCaptureError.stopUnconfirmed(
        "Capture metadata is incomplete; stopping was not confirmed. Keep the app open and retry stop."
      )
    }
    if let expectedBackend, backend !== expectedBackend { return nil }
    guard state != .starting, state != .stopping else {
      throw MeetingCaptureError.alreadyRunning
    }
    state = .stopping
    emitWhileLocked(.stopping, sessionId: sessionId, source: source, message: nil)
    return StopPlan(
      sessionId: sessionId, backend: backend, source: source, kind: kind,
      startedAt: startedAt, interruptionReason: interruptionReason
    )
  }

  private func markStopFailed(message: String) {
    lock.lock()
    state = .failed
    if let sessionId {
      emitWhileLocked(.failed, sessionId: sessionId, source: source, message: message)
    }
    lock.unlock()
  }

  private func finishStop(_ plan: StopPlan) -> MeetingCaptureSummary {
    lock.lock()
    defer { lock.unlock() }
    backend = nil
    sessionSink = nil
    sessionId = nil
    state = .stopped
    let result = MeetingCaptureSummary(
      sessionId: plan.sessionId,
      source: plan.source,
      backend: plan.kind,
      startedAt: plan.startedAt,
      endedAt: Date(),
      framesCaptured: frames,
      sampleRate: sampleRate,
      finalState: plan.interruptionReason == nil ? .stopped : .interrupted,
      interruptionReason: plan.interruptionReason
    )
    summary = result
    emitWhileLocked(.stopped, sessionId: plan.sessionId, source: plan.source, message: plan.interruptionReason)
    return result
  }

  private func backendDidProduce(_ buffer: AVAudioPCMBuffer, from expected: MeetingAudioBackend) {
    lock.lock()
    guard backend === expected, state == .starting || state == .recording else {
      lock.unlock()
      return
    }
    guard let handler = audioHandler else {
      lock.unlock()
      backendDidInterrupt("The audio handler is unavailable; capture is stopping.", from: expected)
      return
    }
    frames += Int64(buffer.frameLength)
    sampleRate = buffer.format.sampleRate
    lock.unlock()
    do {
      try handler(buffer)
    } catch {
      backendDidInterrupt(
        "The audio receiver rejected a buffer: \(error.localizedDescription). Capture is stopping.",
        from: expected
      )
    }
  }

  /// Marks the capture interrupted, stops delivering audio, then tears the backend down.
  /// During startup the reason is parked and handled when the backend finishes starting,
  /// and during a stop it is ignored because teardown is already underway.
  private func backendDidInterrupt(_ message: String, from expected: MeetingAudioBackend) {
    lock.lock()
    guard backend === expected else {
      lock.unlock()
      return
    }
    switch state {
    case .starting:
      if pendingInterruption == nil {
        pendingInterruption = message
        interruptionReason = message
      }
      lock.unlock()
      return
    case .recording:
      state = .interrupted
      interruptionReason = message
      if let sessionId {
        emitWhileLocked(.interrupted, sessionId: sessionId, source: source, message: message)
      }
    default:
      lock.unlock()
      return
    }
    lock.unlock()
    teardownAfterInterruption(backend: expected)
  }

  // MARK: - Interruption by source exit

  private func observeMemoryPressure(for backend: MeetingAudioBackend) {
    let observer = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
    observer.setEventHandler { [weak self] in
      self?.backendDidInterrupt("Memory pressure is high; stopping capture.", from: backend)
    }
    lock.lock()
    pressureObserver = observer
    lock.unlock()
    observer.resume()
  }

  private func removeMemoryPressureObserver() {
    lock.lock()
    let observer = pressureObserver
    pressureObserver = nil
    lock.unlock()
    observer?.cancel()
  }

  private func observeTermination(of source: MeetingAudioSource, backend: MeetingAudioBackend) {
    removeTerminationObserver()
    let observer = NSWorkspace.shared.notificationCenter.addObserver(
      forName: NSWorkspace.didTerminateApplicationNotification,
      object: nil,
      queue: nil
    ) { [weak self] note in
      let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
      guard app?.processIdentifier == source.processID else { return }
      self?.backendDidInterrupt("\(source.displayName) quit; stopping capture.", from: backend)
    }
    lock.lock()
    terminationObserver = observer
    lock.unlock()
  }

  private func removeTerminationObserver() {
    lock.lock()
    let observer = terminationObserver
    terminationObserver = nil
    lock.unlock()
    if let observer {
      NSWorkspace.shared.notificationCenter.removeObserver(observer)
    }
  }

  // Called under lock so event ordering follows state transitions.
  private func emitWhileLocked(
    _ state: MeetingCaptureState, sessionId: UUID, source: MeetingAudioSource?, message: String?
  ) {
    let event = MeetingCaptureEvent(
      sessionId: sessionId, sequence: eventSequence, state: state, source: source, message: message, at: Date()
    )
    eventSequence += 1
    DispatchQueue.main.async { [weak self] in
      self?.onEvent?(event)
    }
  }
}
