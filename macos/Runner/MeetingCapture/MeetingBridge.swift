import AppKit
import AVFoundation
import CoreAudio
import FlutterMacOS
import Foundation

/// Native meeting capture: one user-selected process ("far end") plus an optional
/// separate microphone stream, each its own encrypted audio asset.
///
/// Mirrors `DictationBridge`'s discipline: every capturing method fails closed
/// through `CaptureSafety`, audio flows through a bounded `PcmChunkPump` into an
/// acknowledged `FlutterPcmChunkWriter`, and quitting is blocked until every
/// started asset is confirmed finalized. The far-end and microphone streams are
/// never mixed; each keeps its own pump, writer and asset id.
final class MeetingBridge: NSObject {
  private let systemCapture = MeetingSystemAudioCapture()
  private let micCapture = DictationMicrophoneCapture()

  private var channel: FlutterMethodChannel?
  private var messenger: FlutterBinaryMessenger?

  private var sourceAssetId: String?
  private var sourcePump: PcmChunkPump?
  private var sourceWriter: FlutterPcmChunkWriter?
  private var sourcePendingOutcome: PcmPumpOutcome?
  private var sourceRecovering = false

  private var micAssetId: String?

  /// Ids that started capturing but have not yet been confirmed sealed by Dart.
  private var pendingAssetIds: Set<String> = []
  private var isFinishingMeeting = false
  private var recordingIndicator: NSStatusItem?

  var blocksTermination: Bool {
    !pendingAssetIds.isEmpty || micCapture.hasActiveOrRetainedAudio
      || [.starting, .recording, .interrupted, .stopping].contains(systemCapture.currentState)
  }

  func register(with messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: "voiceweave/meeting", binaryMessenger: messenger)
    self.channel = channel
    self.messenger = messenger
    systemCapture.onEvent = { [weak self] event in self?.handleSourceEvent(event) }
    micCapture.onStopping = { [weak self] in self?.showStoppingIndicator() }
    micCapture.onInterruption = { [weak self] result in
      self?.channel?.invokeMethod("micCaptureEnded", arguments: Self.describe(result))
      self?.handleMicInterruption()
    }
    channel.setMethodCallHandler { [weak self] call, reply in
      guard let self else {
        reply(FlutterError(code: "meeting_unavailable", message: "Meeting capture is unavailable.", details: nil))
        return
      }
      self.handle(call, reply: reply)
    }
  }

  private func handle(_ call: FlutterMethodCall, reply: @escaping FlutterResult) {
    switch call.method {
    case "capability":
      reply(MeetingSystemAudioCapture.capability().asDictionary)
    case "availableSources":
      reply(MeetingSystemAudioCapture.availableSources().map(Self.describe))
    case "sourceFormat":
      guard CaptureSafety.memoryPressureIsNormal() else {
        reply(FlutterError(
          code: "meeting_failed",
          message: "Memory pressure is high or unavailable. Try again when it is normal.", details: nil
        ))
        return
      }
      // The real tap format is read from a short-lived probe tap so the registered asset
      // matches what the running tap delivers; a later mismatch still fails closed.
      guard let pidValue = call.arguments as? Int, pidValue >= 0, pidValue <= Int(Int32.max) else {
        reply(FlutterError(code: "invalid_meeting", message: "Choose a source application first.", details: nil))
        return
      }
      guard #available(macOS 14.2, *) else {
        reply(FlutterError(code: "meeting_failed", message: "Source audio needs macOS 14.2 or later.", details: nil))
        return
      }
      do {
        let format = try MeetingProcessTapBackend.probeFormat(
          pid: pidValue == 0 ? ProcessInfo.processInfo.processIdentifier : pid_t(pidValue)
        )
        reply([
          "encoding": format.encoding,
          "sampleRateHz": format.sampleRateHz,
          "channels": format.channels,
          "interleaved": format.interleaved,
        ])
      } catch {
        reply(Self.failure(error))
      }
    case "micInputFormat":
      do {
        let format = try micCapture.inputFormat()
        reply([
          "encoding": format.encoding,
          "sampleRateHz": format.sampleRateHz,
          "channels": format.channels,
          "interleaved": format.interleaved,
        ])
      } catch {
        reply(Self.failure(error))
      }
    case "start":
      handleStart(call, reply: reply)
    case "stop":
      handleStop(reply: reply)
    case "status":
      reply([
        "sourceState": systemCapture.currentState.rawValue,
        "sourceAssetId": Self.anyOrNull(sourceAssetId),
        "micActive": micCapture.isRecording,
        "micAssetId": Self.anyOrNull(micAssetId),
      ])
    case "reconcile":
      guard let stream = call.arguments as? String, stream == "source" || stream == "mic" else {
        reply(FlutterError(code: "invalid_meeting", message: "Choose a valid stream to recover.", details: nil))
        return
      }
      if stream == "mic" {
        micCapture.reconcilePending { result in
          switch result {
          case .success(let outcome): reply(Self.describe(outcome))
          case .failure(let error): reply(Self.failure(error))
          }
        }
      } else {
        reconcileSource { result in
          switch result {
          case .success(let outcome): reply(Self.describe(outcome))
          case .failure(let error): reply(FlutterError(code: "meeting_failed", message: error.message, details: nil))
          }
        }
      }
    case "storageFinalized":
      guard let assetId = call.arguments as? String else {
        reply(FlutterError(code: "invalid_meeting", message: "The audio asset ID is invalid.", details: nil))
        return
      }
      guard pendingAssetIds.contains(assetId) else {
        reply(FlutterError(code: "invalid_meeting", message: "No pending audio asset matches this ID.", details: nil))
        return
      }
      let sourceStillActive = assetId == sourceAssetId
        && [.starting, .recording, .interrupted, .stopping].contains(systemCapture.currentState)
      let micStillActive = assetId == micAssetId && micCapture.hasActiveOrRetainedAudio
      guard !sourceStillActive, !micStillActive else {
        reply(FlutterError(
          code: "meeting_unfinalized", message: "Stop and recover the active capture before closing it.", details: nil
        ))
        return
      }
      pendingAssetIds.remove(assetId)
      if assetId == sourceAssetId { sourceAssetId = nil }
      if assetId == micAssetId { micAssetId = nil }
      if pendingAssetIds.isEmpty { removeRecordingIndicator() }
      reply(nil)
    default:
      reply(FlutterMethodNotImplemented)
    }
  }

  // MARK: - Start

  private func handleStart(_ call: FlutterMethodCall, reply: @escaping FlutterResult) {
    guard CaptureSafety.privateCaptureVerified else {
      reply(Self.captureUnavailable())
      return
    }
    guard let messenger, let arguments = call.arguments as? [String: Any],
          let assetId = arguments["assetId"] as? String,
          let encoding = arguments["encoding"] as? String,
          let rate = Self.integer(arguments["sampleRateHz"]),
          let channels = Self.integer(arguments["channels"]),
          let interleaved = Self.boolean(arguments["interleaved"]),
          let pidValue = Self.integer(arguments["pid"]),
          let micEnabled = Self.boolean(arguments["micEnabled"]) else {
      reply(FlutterError(code: "invalid_meeting", message: "The audio asset, source or format is invalid.", details: nil))
      return
    }
    guard sourceAssetId == nil, !pendingAssetIds.contains(assetId) else {
      reply(FlutterError(
        code: "meeting_unfinalized", message: "Finish the previous capture before starting another.", details: nil
      ))
      return
    }
    var micAssetId: String?
    var micFormat: PcmFormatDescriptor?
    if micEnabled {
      guard let id = arguments["micAssetId"] as? String,
            let micEncoding = arguments["micEncoding"] as? String,
            let micRate = Self.integer(arguments["micSampleRateHz"]),
            let micChannels = Self.integer(arguments["micChannels"]),
            let micInterleaved = Self.boolean(arguments["micInterleaved"]) else {
        reply(FlutterError(code: "invalid_meeting", message: "The microphone asset or format is invalid.", details: nil))
        return
      }
      micAssetId = id
      micFormat = PcmFormatDescriptor(
        encoding: micEncoding, sampleRateHz: micRate, channels: micChannels, interleaved: micInterleaved
      )
    }
    // pid 0 means "system audio": represented by Voice Weave's own process.
    let sourcePID = pidValue == 0 ? ProcessInfo.processInfo.processIdentifier : pid_t(pidValue)
    guard pidValue >= 0, pidValue <= Int(Int32.max),
          let app = NSRunningApplication(processIdentifier: sourcePID), !app.isTerminated else {
      reply(FlutterError(
        code: "source_changed",
        message: "The selected application is no longer running. Choose a source again.", details: nil
      ))
      return
    }
    let source = MeetingAudioSource(application: app)
    let expectedFormat = PcmFormatDescriptor(
      encoding: encoding, sampleRateHz: rate, channels: channels, interleaved: interleaved
    )
    guard showRecordingIndicator() else {
      reply(FlutterError(
        code: "indicator_unavailable", message: "The recording indicator is unavailable. Nothing was captured.", details: nil
      ))
      return
    }
    do {
      try beginSourcePump(assetId: assetId, format: expectedFormat, messenger: messenger)
    } catch {
      removeRecordingIndicatorIfIdle()
      reply(Self.failure(error))
      return
    }
    Task { @MainActor in
      do {
        try await systemCapture.start(source: source)
      } catch {
        teardownSourcePump()
        removeRecordingIndicatorIfIdle()
        reply(Self.failure(error))
        return
      }
      if let micAssetId, let micFormat {
        do {
          try micCapture.start(assetId: micAssetId, format: micFormat, messenger: messenger)
        } catch {
          // Never leave half a meeting recording: roll the source back too.
          _ = try? await systemCapture.stop()
          teardownSourcePump()
          removeRecordingIndicatorIfIdle()
          reply(Self.failure(error))
          return
        }
      }
      self.sourceAssetId = assetId
      self.micAssetId = micAssetId
      pendingAssetIds.insert(assetId)
      if let micAssetId { pendingAssetIds.insert(micAssetId) }
      reply(nil)
    }
  }

  private func beginSourcePump(
    assetId: String, format: PcmFormatDescriptor, messenger: FlutterBinaryMessenger
  ) throws {
    let writer = try FlutterPcmChunkWriter(assetId: assetId, messenger: messenger)
    let pump = try PcmChunkPump(
      format: format, nextSequence: 0, nextFrame: 0,
      writer: writer.write,
      onFailure: { [weak self] failure in
        self?.channel?.invokeMethod("sourceCaptureFailed", arguments: failure.localizedDescription)
      }
    )
    sourceWriter = writer
    sourcePump = pump
    sourcePendingOutcome = nil
    // The backend copies each buffer before calling this closure, so it is
    // safe to hand off to the pump without retaining the original buffer.
    try systemCapture.setAudioHandler { [weak pump] buffer in
      try pump?.enqueue(buffer)
    }
  }

  private func teardownSourcePump() {
    try? systemCapture.setAudioHandler(nil)
    sourcePump = nil
    sourceWriter = nil
    sourcePendingOutcome = nil
  }

  // MARK: - Stop

  private func handleStop(reply: @escaping FlutterResult) {
    showStoppingIndicator()
    Task { @MainActor in
      let source = await stopSource()
      let mic = await stopMic()
      reply([
        "source": [
          "attempted": source.attempted,
          "summary": Self.anyOrNull(source.summary.map(Self.describe)),
          "error": Self.anyOrNull(source.errorMessage),
        ],
        "mic": [
          "attempted": mic.attempted,
          "outcome": Self.anyOrNull(mic.outcome.map(Self.describe)),
          "error": Self.anyOrNull(mic.errorMessage),
        ],
      ])
    }
  }

  private struct SourceStopResult {
    let attempted: Bool
    let summary: MeetingCaptureSummary?
    let errorMessage: String?
  }

  private func stopSource() async -> SourceStopResult {
    guard sourceAssetId != nil || sourcePump != nil || systemCapture.currentState != .idle else {
      return SourceStopResult(attempted: false, summary: nil, errorMessage: nil)
    }
    var stopError: String?
    var summary: MeetingCaptureSummary?
    do {
      summary = try await systemCapture.stop()
    } catch {
      stopError = error.localizedDescription
    }
    let outcome = await finishSourcePump()
    if let outcome, !outcome.unresolvedChunks.isEmpty {
      sourcePendingOutcome = outcome
    } else {
      sourceWriter = nil
    }
    sourcePump = nil
    return SourceStopResult(attempted: true, summary: summary ?? systemCapture.lastSummary, errorMessage: stopError)
  }

  private func finishSourcePump() async -> PcmPumpOutcome? {
    guard let pump = sourcePump else { return nil }
    return await withCheckedContinuation { continuation in
      pump.finish { outcome in continuation.resume(returning: outcome) }
    }
  }

  private struct MicStopResult {
    let attempted: Bool
    let outcome: DictationCaptureResult?
    let errorMessage: String?
  }

  private func stopMic() async -> MicStopResult {
    guard micCapture.hasActiveOrRetainedAudio else {
      return MicStopResult(attempted: false, outcome: nil, errorMessage: nil)
    }
    return await withCheckedContinuation { continuation in
      micCapture.stop { result in
        switch result {
        case .success(let outcome):
          continuation.resume(returning: MicStopResult(attempted: true, outcome: outcome, errorMessage: nil))
        case .failure(let error):
          continuation.resume(returning: MicStopResult(
            attempted: true, outcome: nil, errorMessage: error.localizedDescription
          ))
        }
      }
    }
  }

  // MARK: - Cross-stream lifecycle

  /// The far end and the microphone are separate assets, but one meeting
  /// session: if one stream ends unexpectedly, the other is stopped too
  /// rather than left recording alone, and both results reach Dart.
  private func handleSourceEvent(_ event: MeetingCaptureEvent) {
    channel?.invokeMethod("sourceEvent", arguments: Self.describe(event))
    guard event.state == .stopped || event.state == .failed else { return }
    guard !isFinishingMeeting, micAssetId != nil, micCapture.hasActiveOrRetainedAudio else { return }
    isFinishingMeeting = true
    Task { @MainActor in
      let mic = await stopMic()
      channel?.invokeMethod("micCaptureEnded", arguments: [
        "outcome": Self.anyOrNull(mic.outcome.map(Self.describe)),
        "error": Self.anyOrNull(mic.errorMessage),
      ])
      isFinishingMeeting = false
    }
  }

  private func handleMicInterruption() {
    guard !isFinishingMeeting, sourceAssetId != nil,
          [.starting, .recording].contains(systemCapture.currentState) else { return }
    isFinishingMeeting = true
    Task { @MainActor in
      _ = await stopSource()
      isFinishingMeeting = false
    }
  }

  // MARK: - Source recovery

  private struct SourceRecoveryFailure: Error { let message: String }

  private func reconcileSource(completion: @escaping (Result<PcmPumpOutcome, SourceRecoveryFailure>) -> Void) {
    guard !sourceRecovering, let outcome = sourcePendingOutcome, !outcome.unresolvedChunks.isEmpty,
          let writer = sourceWriter else {
      completion(.failure(SourceRecoveryFailure(message: "No retained source audio is available for recovery.")))
      return
    }
    sourceRecovering = true
    reconcileSourceNext(writer: writer, completion: completion)
  }

  private func reconcileSourceNext(
    writer: FlutterPcmChunkWriter,
    completion: @escaping (Result<PcmPumpOutcome, SourceRecoveryFailure>) -> Void
  ) {
    guard let current = sourcePendingOutcome else {
      sourceRecovering = false
      completion(.failure(SourceRecoveryFailure(
        message: "Retained source audio is unavailable. Keep the asset for recovery."
      )))
      return
    }
    guard let chunk = current.unresolvedChunks.first else {
      sourceRecovering = false
      completion(.success(current))
      return
    }
    writer.reconcile(chunk) { [weak self] result in
      DispatchQueue.main.async {
        guard let self else { return }
        guard case .success = result else {
          self.sourceRecovering = false
          completion(.failure(SourceRecoveryFailure(
            message: "Audio recovery was not confirmed. Keep the remaining chunks and inspect the asset before retrying."
          )))
          return
        }
        let remaining = Array(current.unresolvedChunks.dropFirst())
        self.sourcePendingOutcome = PcmPumpOutcome(
          acknowledgedNextSequence: chunk.sequence + 1,
          acknowledgedNextFrame: chunk.startFrame + Int64(chunk.frames),
          unresolvedChunks: remaining,
          unconfirmedSequence: remaining.first?.sequence,
          knownRejectedFrames: current.knownRejectedFrames,
          failure: current.failure
        )
        self.reconcileSourceNext(writer: writer, completion: completion)
      }
    }
  }

  // MARK: - Recording indicator

  private func showRecordingIndicator() -> Bool {
    guard recordingIndicator == nil else { return true }
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    guard item.isVisible, let button = item.button else {
      NSStatusBar.system.removeStatusItem(item)
      return false
    }
    button.title = "MEETING REC"
    button.setAccessibilityLabel("Voice Weave recording a meeting")
    let menu = NSMenu()
    let stop = NSMenuItem(title: "Stop meeting capture", action: #selector(stopFromIndicator), keyEquivalent: "")
    stop.target = self
    menu.addItem(stop)
    item.menu = menu
    recordingIndicator = item
    return true
  }

  private func showStoppingIndicator() {
    guard let item = recordingIndicator else { return }
    item.button?.title = "STOPPING"
    item.button?.setAccessibilityLabel("Voice Weave stopping meeting capture")
    if let action = item.menu?.items.first {
      action.title = "Stopping meeting capture..."
      action.action = nil
      action.isEnabled = false
    }
  }

  private func removeRecordingIndicator() {
    guard let item = recordingIndicator else { return }
    NSStatusBar.system.removeStatusItem(item)
    recordingIndicator = nil
  }

  /// Only removes the indicator if nothing started; a partially started
  /// capture that failed mid-way may still hold assets pending recovery.
  private func removeRecordingIndicatorIfIdle() {
    guard pendingAssetIds.isEmpty, sourceAssetId == nil, micAssetId == nil,
          !micCapture.hasActiveOrRetainedAudio else { return }
    removeRecordingIndicator()
  }

  @objc private func stopFromIndicator() {
    showStoppingIndicator()
    Task { @MainActor in
      _ = await stopSource()
      _ = await stopMic()
    }
  }

  // MARK: - Helpers

  private static func defaultOutputSampleRate() -> Double {
    var address = AudioObjectPropertyAddress(
      mSelector: kAudioHardwarePropertyDefaultOutputDevice,
      mScope: kAudioObjectPropertyScopeGlobal,
      mElement: kAudioObjectPropertyElementMain
    )
    var device = AudioObjectID(kAudioObjectUnknown)
    var size = UInt32(MemoryLayout<AudioObjectID>.size)
    guard AudioObjectGetPropertyData(
      AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device
    ) == noErr, device != kAudioObjectUnknown else {
      return 48_000
    }
    address.mSelector = kAudioDevicePropertyNominalSampleRate
    var rate: Double = 48_000
    size = UInt32(MemoryLayout<Double>.size)
    guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &rate) == noErr, rate > 0 else {
      return 48_000
    }
    return rate
  }

  private static func anyOrNull(_ value: Any?) -> Any { value ?? NSNull() }

  private static func integer(_ value: Any?) -> Int? {
    guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else {
      return nil
    }
    let type = String(cString: number.objCType)
    guard type != "f", type != "d" else { return nil }
    return number as? Int
  }

  private static func boolean(_ value: Any?) -> Bool? {
    guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else {
      return nil
    }
    return number.boolValue
  }

  private static func describe(_ source: MeetingAudioSource) -> [String: Any] {
    [
      "name": source.displayName,
      "bundleId": source.bundleIdentifier ?? NSNull(),
      "pid": Int(source.processID),
    ]
  }

  private static func describe(_ event: MeetingCaptureEvent) -> [String: Any] {
    [
      "sessionId": event.sessionId.uuidString,
      "sequence": event.sequence,
      "state": event.state.rawValue,
      "source": event.source.map(describe) ?? NSNull(),
      "message": event.message ?? NSNull(),
    ]
  }

  private static func describe(_ summary: MeetingCaptureSummary) -> [String: Any] {
    [
      "backend": summary.backend.rawValue,
      "framesCaptured": summary.framesCaptured,
      "sampleRate": summary.sampleRate,
      "finalState": summary.finalState.rawValue,
      "interruptionReason": summary.interruptionReason ?? NSNull(),
    ]
  }

  private static func describe(_ outcome: PcmPumpOutcome) -> [String: Any] {
    [
      "nextSequence": outcome.acknowledgedNextSequence,
      "frameCount": outcome.acknowledgedNextFrame,
      "unresolvedChunks": outcome.unresolvedChunks.count,
      "rejectedFrames": outcome.knownRejectedFrames,
    ]
  }

  private static func describe(_ capture: DictationCaptureResult) -> [String: Any] {
    let reason: Any
    switch capture.status {
    case .complete: reason = NSNull()
    case .partial(let error): reason = error.localizedDescription
    }
    return [
      "assetId": capture.audioAssetId,
      "complete": capture.status.isComplete,
      "reason": reason,
      "nextSequence": capture.audio.acknowledgedNextSequence,
      "frameCount": capture.audio.acknowledgedNextFrame,
      "unresolvedChunks": capture.audio.unresolvedChunks.count,
      "rejectedFrames": capture.audio.knownRejectedFrames,
    ]
  }

  private static func failure(_ error: Error) -> FlutterError {
    if let error = error as? MeetingCaptureError {
      return FlutterError(code: error.code, message: error.localizedDescription, details: nil)
    }
    if let error = error as? DictationError {
      let code: String
      switch error {
      case .notRecording: code = "mic_not_recording"
      case .privacyNotVerified: code = "privacy_not_verified"
      default: code = "mic_failed"
      }
      return FlutterError(code: code, message: error.localizedDescription, details: nil)
    }
    return FlutterError(code: "meeting_failed", message: error.localizedDescription, details: nil)
  }

  private static func captureUnavailable() -> FlutterError {
    FlutterError(
      code: "privacy_not_verified",
      message: "Private recording is unavailable until protected storage and local-only processing are verified.",
      details: nil
    )
  }
}
