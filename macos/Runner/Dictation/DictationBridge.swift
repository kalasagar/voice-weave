import AppKit
import CoreFoundation
import FlutterMacOS
import Foundation

/// Native dictation and local speech control.
final class DictationBridge: NSObject {
  private struct PreparedTarget {
    let token: String
    let target: DictationTarget
    var assetId: String?
  }

  private let capture = DictationMicrophoneCapture()
  private let speech = SpeechWorkerClient()
  private let shortcut = DictationShortcut()
  private var channel: FlutterMethodChannel?
  private var messenger: FlutterBinaryMessenger?
  private var pendingAssetId: String?
  private var transcriptProtection = false
  private var preparedTarget: PreparedTarget?
  private var recordingIndicator: NSStatusItem?

  var blocksTermination: Bool {
    pendingAssetId != nil || capture.hasActiveOrRetainedAudio || transcriptProtection
  }

  func register(with messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: "voiceweave/dictation", binaryMessenger: messenger)
    self.channel = channel
    self.messenger = messenger
    capture.onStopping = { [weak self] in self?.showStoppingIndicator() }
    capture.onInterruption = { [weak self] result in
      self?.showSavingIndicator(recoveryNeeded: !result.audio.unresolvedChunks.isEmpty)
      self?.channel?.invokeMethod("captureEnded", arguments: Self.describe(result))
    }
    channel.setMethodCallHandler { [weak self] call, reply in
      guard let self else {
        reply(FlutterError(code: "dictation_unavailable", message: "Dictation is unavailable.", details: nil))
        return
      }
      self.handle(call, reply: reply)
    }
  }

  private func handle(_ call: FlutterMethodCall, reply: @escaping FlutterResult) {
    switch call.method {
    case "holdTranscriptProtection":
      transcriptProtection = true
      reply(nil)
    case "releaseTranscriptProtection":
      transcriptProtection = false
      reply(nil)
    case "personalUseEnabled":
      reply(CaptureSafety.personalUseEnabled)
    case "memoryPressureNormal":
      reply(CaptureSafety.memoryPressureIsNormal())
    case "setPersonalUse":
      guard let enabled = call.arguments as? Bool else {
        reply(FlutterError(code: "invalid_setting", message: "The setting value is invalid.", details: nil))
        return
      }
      guard !capture.hasActiveOrRetainedAudio, pendingAssetId == nil else {
        reply(FlutterError(code: "dictation_unfinalized", message: "Finish dictation before changing this setting.", details: nil))
        return
      }
      CaptureSafety.setPersonalUseEnabled(enabled)
      reply(enabled)
    case "privateProcessingAvailable":
      reply(CaptureSafety.privateCaptureVerified && CaptureSafety.privateTranscriptionVerified)
    case "modelProcessingAvailable":
      guard let model = call.arguments as? String, TranscriptionModel(rawValue: model) != nil else {
        reply(FlutterError(code: "invalid_model", message: "Choose an available transcription model.", details: nil))
        return
      }
      reply(
        CaptureSafety.privateCaptureVerified && CaptureSafety.privateTranscriptionVerified
          && CaptureSafety.transcriptionModelIsVerified(model)
      )
    case "permissionStatus":
      reply(DictationMicrophoneCapture.permissionStatus().rawValue)
    case "requestPermission":
      Task { @MainActor in
        reply(await DictationMicrophoneCapture.requestPermission().rawValue)
      }
    case "requestInsertionPermission":
      reply(DictationTargetInserter.accessibilityTrusted(prompt: true))
    case "registerDefaultShortcut":
      registerShortcut(.defaultToggle, reply: reply)
    case "registerShortcut":
      guard let arguments = call.arguments as? [String: Any],
            let keyCode = Self.integer(arguments["keyCode"]),
            let modifiers = Self.integer(arguments["modifiers"]),
            keyCode >= 0, keyCode <= Int(UInt32.max), modifiers > 0, modifiers <= 15 else {
        reply(FlutterError(code: "invalid_shortcut", message: "Choose a valid shortcut with a modifier.", details: nil))
        return
      }
      registerShortcut(
        DictationShortcutKey(keyCode: UInt32(keyCode), modifiers: .init(rawValue: UInt8(modifiers))),
        reply: reply
      )
    case "unregisterShortcut":
      guard !capture.hasActiveOrRetainedAudio, pendingAssetId == nil else {
        reply(FlutterError(code: "dictation_unfinalized", message: "Finish dictation before changing its shortcut.", details: nil))
        return
      }
      do {
        try shortcut.unregister()
        reply(nil)
      } catch {
        reply(Self.failure(error))
      }
    case "captureTarget":
      guard CaptureSafety.privateCaptureVerified, CaptureSafety.privateTranscriptionVerified else {
        reply(Self.transcriptionUnavailable())
        return
      }
      guard preparedTarget == nil, !capture.hasActiveOrRetainedAudio, pendingAssetId == nil else {
        reply(FlutterError(
          code: "target_in_use", message: "Finish or discard the previous target before choosing another.", details: nil
        ))
        return
      }
      do {
        let target = try DictationTargetInserter.captureFocusedTarget()
        let token = UUID().uuidString
        preparedTarget = PreparedTarget(token: token, target: target, assetId: nil)
        let application: Any = target.applicationName.map { $0 as Any } ?? NSNull()
        reply(["token": token, "application": application])
      } catch {
        reply(Self.failure(error))
      }
    case "discardTarget":
      guard let token = call.arguments as? String else {
        reply(FlutterError(code: "invalid_target", message: "The dictation target is unavailable.", details: nil))
        return
      }
      if preparedTarget == nil {
        reply(nil)
        return
      }
      guard preparedTarget?.token == token else {
        reply(FlutterError(code: "invalid_target", message: "The dictation target is unavailable.", details: nil))
        return
      }
      preparedTarget = nil
      reply(nil)
    case "inputFormat":
      do {
        let format = try capture.inputFormat()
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
      guard CaptureSafety.privateCaptureVerified, CaptureSafety.privateTranscriptionVerified else {
        reply(Self.transcriptionUnavailable())
        return
      }
      guard let messenger, let arguments = call.arguments as? [String: Any],
            let assetId = arguments["assetId"] as? String,
            let encoding = arguments["encoding"] as? String,
            let rate = Self.integer(arguments["sampleRateHz"]),
            let channels = Self.integer(arguments["channels"]),
            let interleaved = Self.boolean(arguments["interleaved"]) else {
        reply(FlutterError(code: "invalid_dictation", message: "The audio asset or format is invalid.", details: nil))
        return
      }
      guard pendingAssetId == nil else {
        reply(FlutterError(
          code: "dictation_unfinalized",
          message: "Finish the previous dictation before starting another.", details: nil
        ))
        return
      }
      let targetToken = arguments["targetToken"] as? String
      if arguments["targetToken"] != nil && targetToken == nil {
        reply(FlutterError(code: "invalid_target", message: "The dictation target is invalid.", details: nil))
        return
      }
      if let targetToken {
        guard preparedTarget?.token == targetToken, preparedTarget?.assetId == nil else {
          reply(FlutterError(code: "invalid_target", message: "The dictation target is unavailable.", details: nil))
          return
        }
      } else if preparedTarget?.assetId == nil && preparedTarget != nil {
        reply(FlutterError(
          code: "target_in_use", message: "Use or discard the prepared target before recording.", details: nil
        ))
        return
      }
      guard showRecordingIndicator() else {
        reply(FlutterError(
          code: "indicator_unavailable",
          message: "The recording indicator is unavailable. Nothing was recorded.", details: nil
        ))
        return
      }
      do {
        try capture.start(
          assetId: assetId,
          format: PcmFormatDescriptor(
            encoding: encoding, sampleRateHz: rate, channels: channels, interleaved: interleaved
          ),
          messenger: messenger
        )
        if targetToken != nil { preparedTarget?.assetId = assetId }
        pendingAssetId = assetId
        reply(nil)
      } catch {
        if targetToken != nil { preparedTarget = nil }
        if capture.hasActiveOrRetainedAudio {
          pendingAssetId = assetId
          showStoppingIndicator()
        } else {
          removeRecordingIndicator()
        }
        reply(Self.failure(error))
      }
    case "stop":
      showStoppingIndicator()
      capture.stop { [weak self] result in
        if case .success(let outcome) = result {
          self?.showSavingIndicator(recoveryNeeded: !outcome.audio.unresolvedChunks.isEmpty)
        }
        Self.reply(result, to: reply)
      }
    case "cancel":
      showStoppingIndicator()
      capture.cancel { [weak self] result in
        if case .success(let outcome) = result {
          self?.showSavingIndicator(recoveryNeeded: !outcome.audio.unresolvedChunks.isEmpty)
        }
        Self.reply(result, to: reply)
      }
    case "reconcile":
      capture.reconcilePending { [weak self] result in
        if case .success(let outcome) = result {
          self?.showSavingIndicator(recoveryNeeded: !outcome.audio.unresolvedChunks.isEmpty)
        }
        Self.reply(result, to: reply)
      }
    case "storageFinalized":
      guard let assetId = call.arguments as? String else {
        reply(FlutterError(code: "invalid_dictation", message: "The audio asset ID is invalid.", details: nil))
        return
      }
      guard !capture.hasActiveOrRetainedAudio,
            pendingAssetId == nil || pendingAssetId == assetId else {
        reply(FlutterError(
          code: "dictation_unfinalized",
          message: "Stop and recover the active dictation before closing it.", details: nil
        ))
        return
      }
      pendingAssetId = nil
      removeRecordingIndicator()
      reply(nil)
    case "beginTranscription":
      guard CaptureSafety.privateCaptureVerified, CaptureSafety.privateTranscriptionVerified else {
        reply(Self.transcriptionUnavailable())
        return
      }
      guard let arguments = call.arguments as? [String: Any],
            let modelName = arguments["model"] as? String,
            let model = TranscriptionModel(rawValue: modelName),
            let encoding = arguments["encoding"] as? String,
            let rate = Self.integer(arguments["sampleRateHz"]),
            let channels = Self.integer(arguments["channels"]),
            let interleaved = Self.boolean(arguments["interleaved"]),
            let support = FileManager.default.urls(
              for: .applicationSupportDirectory, in: .userDomainMask
            ).first else {
        reply(FlutterError(code: "invalid_transcription", message: "The model or audio format is invalid.", details: nil))
        return
      }
      guard CaptureSafety.transcriptionModelIsVerified(model.rawValue) else {
        reply(Self.transcriptionUnavailable())
        return
      }
      let format = PcmFormatDescriptor(
        encoding: encoding, sampleRateHz: rate, channels: channels, interleaved: interleaved
      )
      let modelsRoot = support.appendingPathComponent("VoiceWeave/models", isDirectory: true)
      Task { @MainActor in
        do {
          try await speech.beginPcm(model: model, format: format, modelsRoot: modelsRoot)
          reply(nil)
        } catch {
          reply(Self.failure(error))
        }
      }
    case "appendTranscription":
      guard CaptureSafety.privateCaptureVerified, CaptureSafety.privateTranscriptionVerified else {
        reply(Self.transcriptionUnavailable())
        return
      }
      guard let arguments = call.arguments as? [String: Any],
            let sequence = Self.integer(arguments["sequence"]),
            let startFrame = Self.integer(arguments["startFrame"]),
            let frames = Self.integer(arguments["frames"]),
            let bytes = arguments["bytes"] as? FlutterStandardTypedData,
            bytes.data.count <= PcmChunkEncoder.maxChunkBytes else {
        reply(FlutterError(code: "invalid_transcription", message: "The audio chunk is invalid.", details: nil))
        return
      }
      let chunk = PcmEncodedChunk(
        sequence: Int64(sequence), startFrame: Int64(startFrame), frames: frames, bytes: bytes.data
      )
      Task { @MainActor in
        do {
          try await speech.appendPcm(chunk)
          reply(nil)
        } catch {
          reply(Self.failure(error))
        }
      }
    case "finishTranscription":
      guard CaptureSafety.privateCaptureVerified, CaptureSafety.privateTranscriptionVerified else {
        reply(Self.transcriptionUnavailable())
        return
      }
      Task { @MainActor in
        do {
          let result = try await speech.finishPcm()
          reply([
            "text": result.output.text,
            "duration": result.output.duration,
            "segments": result.output.segments.map {
              [
                "text": $0.text,
                "startMs": Int(($0.start * 1000).rounded()),
                "endMs": Int(($0.end * 1000).rounded()),
              ]
            },
            "timingsEstimated": result.timingsEstimated,
          ])
        } catch {
          reply(Self.failure(error))
        }
      }
    case "cancelTranscription":
      Task { @MainActor in
        do {
          try await speech.cancelPcm()
          reply(nil)
        } catch {
          reply(Self.failure(error))
        }
      }
    case "insertTranscription":
      guard CaptureSafety.privateCaptureVerified, CaptureSafety.privateTranscriptionVerified else {
        reply(Self.transcriptionUnavailable())
        return
      }
      guard let arguments = call.arguments as? [String: Any],
            let token = arguments["targetToken"] as? String,
            let assetId = arguments["assetId"] as? String,
            let text = arguments["text"] as? String,
            let prepared = preparedTarget, prepared.token == token, prepared.assetId == assetId else {
        reply(FlutterError(code: "invalid_target", message: "The dictation target is unavailable. Copy the text instead.", details: nil))
        return
      }
      // The result may be ambiguous even on an accessibility error; never retry implicitly.
      preparedTarget = nil
      do {
        let outcome = try DictationTargetInserter.insert(text, into: prepared.target)
        reply(["confirmed": outcome.confirmed])
      } catch {
        let detail = (error as? DictationError)?.localizedDescription ?? "Text insertion failed."
        reply(FlutterError(
          code: "insertion_unconfirmed",
          message: "\(detail) Check the target before copying or retrying.",
          details: nil
        ))
      }
    default:
      reply(FlutterMethodNotImplemented)
    }
  }

  private static func integer(_ value: Any?) -> Int? {
    guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else {
      return nil
    }
    let type = String(cString: number.objCType)
    guard type != "f", type != "d" else { return nil }
    return number as? Int
  }

  private func registerShortcut(_ key: DictationShortcutKey, reply: FlutterResult) {
    guard CaptureSafety.privateCaptureVerified, CaptureSafety.privateTranscriptionVerified else {
      reply(Self.transcriptionUnavailable())
      return
    }
    guard !capture.hasActiveOrRetainedAudio, pendingAssetId == nil else {
      reply(FlutterError(
        code: "dictation_unfinalized", message: "Finish dictation before changing its shortcut.", details: nil
      ))
      return
    }
    do {
      try shortcut.register(key) { [weak self] in
        self?.channel?.invokeMethod("shortcutPressed", arguments: nil)
      }
      reply(nil)
    } catch {
      reply(Self.failure(error))
    }
  }

  private func showRecordingIndicator() -> Bool {
    guard recordingIndicator == nil else { return false }
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    guard item.isVisible, let button = item.button else {
      NSStatusBar.system.removeStatusItem(item)
      return false
    }
    button.title = "REC"
    button.setAccessibilityLabel("Voice Weave recording")
    let menu = NSMenu()
    let stop = NSMenuItem(title: "Stop recording", action: #selector(stopFromIndicator), keyEquivalent: "")
    stop.target = self
    menu.addItem(stop)
    item.menu = menu
    recordingIndicator = item
    return true
  }

  private func showSavingIndicator(recoveryNeeded: Bool) {
    guard let item = recordingIndicator else { return }
    item.button?.title = recoveryNeeded ? "RECOVERY" : "SAVING"
    item.button?.setAccessibilityLabel(
      recoveryNeeded ? "Voice Weave audio needs recovery" : "Voice Weave saving audio"
    )
    if let action = item.menu?.items.first {
      action.title = recoveryNeeded ? "Recover audio" : "Saving audio..."
      action.action = recoveryNeeded ? #selector(recoverFromIndicator) : nil
      action.isEnabled = recoveryNeeded
    }
  }

  private func showStoppingIndicator() {
    guard let item = recordingIndicator else { return }
    item.button?.title = "STOPPING"
    item.button?.setAccessibilityLabel("Voice Weave stopping recording")
    if let action = item.menu?.items.first {
      action.title = "Stopping recording..."
      action.action = nil
      action.isEnabled = false
    }
  }

  private func removeRecordingIndicator() {
    guard let item = recordingIndicator else { return }
    NSStatusBar.system.removeStatusItem(item)
    recordingIndicator = nil
  }

  @objc private func stopFromIndicator() {
    showStoppingIndicator()
    capture.stopFromIndicator()
  }

  @objc private func recoverFromIndicator() {
    showSavingIndicator(recoveryNeeded: false)
    capture.reconcilePending { [weak self] result in
      switch result {
      case .success(let outcome):
        self?.showSavingIndicator(recoveryNeeded: !outcome.audio.unresolvedChunks.isEmpty)
        self?.channel?.invokeMethod("captureEnded", arguments: Self.describe(outcome))
      case .failure:
        self?.showSavingIndicator(recoveryNeeded: true)
      }
    }
  }

  private static func boolean(_ value: Any?) -> Bool? {
    guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else {
      return nil
    }
    return number.boolValue
  }

  private static func reply(
    _ result: Result<DictationCaptureResult, DictationError>, to reply: FlutterResult
  ) {
    switch result {
    case .success(let capture): reply(describe(capture))
    case .failure(let error): reply(failure(error))
    }
  }

  private static func failure(_ error: Error) -> FlutterError {
    let code: String
    switch error as? DictationError {
    case .notRecording?: code = "dictation_not_recording"
    case .privacyNotVerified?: code = "privacy_not_verified"
    default: code = "dictation_failed"
    }
    return FlutterError(code: code, message: error.localizedDescription, details: nil)
  }

  private static func transcriptionUnavailable() -> FlutterError {
    FlutterError(
      code: "privacy_not_verified",
      message: "Recording is off. You haven't agreed to the recording terms yet. Agree in Settings > Privacy & data to use dictation and meeting recording.",
      details: nil
    )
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
}
