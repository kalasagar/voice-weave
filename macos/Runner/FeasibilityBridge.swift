import Cocoa
import Carbon
import FlutterMacOS
import AVFoundation
import Speech
import ApplicationServices
@preconcurrency import ScreenCaptureKit

/// Bridges the Flutter feasibility UI to native macOS capability checks.
///
/// Every method here is a measurement, not a simulation: it calls the real
/// AppKit/AVFoundation/Speech/ScreenCaptureKit/Accessibility APIs and reports
/// the actual authorization state and outcome. Several capabilities are gated
/// behind TCC prompts (Accessibility, Microphone, Speech Recognition, Screen
/// Recording) that require an interactive click in System Settings; those
/// paths are coded correctly but will read back as "not granted" until a
/// human grants them, which this bridge reports rather than hides.
final class FeasibilityBridge: NSObject {
  private static let hotkeyID = EventHotKeyID(signature: 0x56574149, id: 1)
  private static let modelPreferenceKey = "transcriptionModel"
  private static let supportedModels = ["parakeet-ultra", "whisperkit-vaani"]
  private var statusItem: NSStatusItem?
  private var hotkey: EventHotKeyRef?
  private var hotkeyHandler: EventHandlerRef?
  private var channel: FlutterMethodChannel?
  private let speech = SpeechWorkerClient()

  deinit {
    if let hotkey {
      UnregisterEventHotKey(hotkey)
    }
    if let hotkeyHandler {
      RemoveEventHandler(hotkeyHandler)
    }
  }

  func register(with messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(
      name: "voiceweave/feasibility",
      binaryMessenger: messenger
    )
    self.channel = channel
    channel.setMethodCallHandler { [weak self] call, result in
      self?.handle(call, result: result)
    }
  }

  private func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "openPrivacyPane":
      // Opens only a fixed System Settings pane; never an arbitrary URL.
      let panes = [
        "microphone": "Privacy_Microphone",
        "accessibility": "Privacy_Accessibility",
        "audioCapture": "Privacy_AudioCapture",
        "calendars": "Privacy_Calendars",
      ]
      guard let name = call.arguments as? String, let anchor = panes[name],
            let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)") else {
        result(FlutterError(code: "invalid_pane", message: "That settings pane is unavailable.", details: nil))
        return
      }
      result(NSWorkspace.shared.open(url))
    case "workspaceRequestedAtLaunch":
      result(ProcessInfo.processInfo.arguments.contains("--open-workspace"))
    case "selectedTranscriptionModel":
      result(UserDefaults.standard.string(forKey: Self.modelPreferenceKey) ?? "parakeet-ultra")
    case "transcriptionModelInventory":
      result(transcriptionModelInventory())
    case "selectTranscriptionModel":
      guard let model = call.arguments as? String, Self.supportedModels.contains(model) else {
        result(FlutterError(code: "invalid_model", message: "Choose an available transcription model.", details: nil))
        return
      }
      UserDefaults.standard.set(model, forKey: Self.modelPreferenceKey)
      result(model)
    case "transcribePublicSample":
      transcribePublicSample(result: result)
    case "menuBarStatus":
      result(menuBarStatus())
    case "hotkeyPermissionStatus":
      result(["trusted": AXIsProcessTrusted()])
    case "requestAccessibilityPermission":
      let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
      result(["trusted": AXIsProcessTrustedWithOptions(options)])
    case "registerHotkey":
      result(registerHotkey())
    case "focusInsertTest":
      focusInsertTest(result: result)
    case "micPermissionStatus":
      result(micPermissionStatus())
    case "requestMicPermission":
      requestMicPermission(result: result)
    case "micCaptureTest":
      micCaptureTest(result: result)
    case "screenRecordingPermissionStatus":
      result(["granted": CGPreflightScreenCaptureAccess()])
    case "requestScreenRecordingPermission":
      result(["granted": CGRequestScreenCaptureAccess()])
    case "systemAudioCaptureTest":
      systemAudioCaptureTest(result: result)
    case "speechPermissionStatus":
      result(speechPermissionStatus())
    case "localSpeechRecognitionTest":
      localSpeechRecognitionTest(result: result)
    case "localEgressAudit":
      result(localEgressAudit())
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func transcriptionModelInventory() -> [String: Bool] {
    guard let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
      return [:]
    }
    let models = support.appendingPathComponent("VoiceWeave/models", isDirectory: true)
    func hasFiles(_ root: URL, _ names: [String]) -> Bool {
      names.allSatisfy { FileManager.default.fileExists(atPath: root.appendingPathComponent($0).path) }
    }
    let parakeet = models.appendingPathComponent("parakeet-ultra", isDirectory: true)
    let whisper = models.appendingPathComponent("whisperkit-vaani", isDirectory: true)
    let diarizer = models.appendingPathComponent("speaker-diarizer", isDirectory: true)
    return [
      "speaker-diarizer": hasFiles(diarizer, [
        "speaker-diarization/Segmentation.mlmodelc", "speaker-diarization/Embedding.mlmodelc",
        "speaker-diarization/FBank.mlmodelc", "speaker-diarization/PldaRho.mlmodelc",
        "speaker-diarization/plda-parameters.json", "speaker-diarization/xvector-transform.json",
      ]),
      "parakeet-ultra": hasFiles(parakeet, [
        "Encoder.mlmodelc", "Decoder.mlmodelc", "Preprocessor.mlmodelc",
        "JointDecisionv3.mlmodelc", "parakeet_vocab.json",
      ]),
      "whisperkit-vaani": hasFiles(whisper, [
        "model/AudioEncoder.mlmodelc", "model/MelSpectrogram.mlmodelc",
        "model/TextDecoder.mlmodelc", "tokenizer/tokenizer.json",
        "tokenizer/tokenizer_config.json",
      ]),
    ]
  }

  // Only the known public sample may enter inference until egress is verified.
  private func transcribePublicSample(result: @escaping FlutterResult) {
    let selected = UserDefaults.standard.string(forKey: Self.modelPreferenceKey) ?? "parakeet-ultra"
    guard let model = TranscriptionModel(rawValue: selected) else {
      result(FlutterError(code: "invalid_model", message: "The saved model is not recognized. Choose a transcription model.", details: nil))
      return
    }
    let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
      .appendingPathComponent("VoiceWeave", isDirectory: true)
    let audio = support.appendingPathComponent("samples/public-ami.wav")
    let modelsRoot = support.appendingPathComponent("models", isDirectory: true)
    guard let handle = try? FileHandle(forReadingFrom: audio) else {
      result(FlutterError(code: "sample_unavailable", message: "The approved public sample is missing.", details: nil))
      return
    }
    defer { try? handle.close() }
    guard let data = try? handle.read(upToCount: SpeechCoordinator.publicSampleReadLimit),
          SpeechCoordinator.isApprovedPublicSample(data) else {
      result(FlutterError(code: "sample_unavailable", message: "The approved public sample is missing or changed.", details: nil))
      return
    }

    let task = Task {
      let temporaryDirectory = FileManager.default.temporaryDirectory
        .appendingPathComponent("VoiceWeave-\(UUID().uuidString)", isDirectory: true)
      do {
        try FileManager.default.createDirectory(
          at: temporaryDirectory, withIntermediateDirectories: false,
          attributes: [.posixPermissions: 0o700]
        )
        defer { try? FileManager.default.removeItem(at: temporaryDirectory) }
        let snapshot = temporaryDirectory.appendingPathComponent("public-ami.wav")
        try data.write(to: snapshot, options: .atomic)
        let output = try await speech.transcribePublicSample(model: model, audioURL: snapshot, modelsRoot: modelsRoot)
        await MainActor.run {
          result(["text": output.text, "duration": output.duration])
        }
      } catch {
        let message: String
        switch error {
        case is CancellationError:
          message = "Transcription was cancelled because memory pressure was high; the worker may take time to stop."
        case let workerError as SpeechWorkerFailure:
          message = workerError.localizedDescription
        default:
          message = "The public sample could not be transcribed."
        }
        await MainActor.run {
          result(FlutterError(code: "transcription_failed", message: message, details: nil))
        }
      }
    }
    let monitor = DispatchSource.makeMemoryPressureSource(
      eventMask: [.warning, .critical], queue: DispatchQueue.global(qos: .utility)
    )
    monitor.setEventHandler { task.cancel() }
    monitor.resume()
    Task {
      await task.value
      monitor.cancel()
    }
  }

  // MARK: - Menu bar / HUD

  private func menuBarStatus() -> [String: Any] {
    if statusItem == nil {
      let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
      item.button?.title = "VW"
      let menu = NSMenu()
      menu.addItem(NSMenuItem(title: "Voice Weave (feasibility build)", action: nil, keyEquivalent: ""))
      item.menu = menu
      statusItem = item
    }
    return ["created": statusItem != nil, "isVisible": statusItem?.isVisible ?? false]
  }

  // MARK: - Global hotkey (Cmd+Shift+V)

  private func registerHotkey() -> [String: Any] {
    if hotkey != nil {
      return ["registered": true, "accessibilityTrusted": AXIsProcessTrusted()]
    }
    var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
    let handlerStatus = InstallEventHandler(
      GetApplicationEventTarget(),
      { _, event, context in
        guard let event, let context else { return OSStatus(eventNotHandledErr) }
        var id = EventHotKeyID()
        let status = GetEventParameter(
          event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
          nil, MemoryLayout<EventHotKeyID>.size, nil, &id
        )
        guard status == noErr, id.signature == FeasibilityBridge.hotkeyID.signature,
              id.id == FeasibilityBridge.hotkeyID.id else {
          return OSStatus(eventNotHandledErr)
        }
        let bridge = Unmanaged<FeasibilityBridge>.fromOpaque(context).takeUnretainedValue()
        bridge.channel?.invokeMethod("hotkeyFired", arguments: nil)
        return noErr
      },
      1, &eventType, Unmanaged.passUnretained(self).toOpaque(), &hotkeyHandler
    )
    guard handlerStatus == noErr else {
      return ["registered": false, "errorCode": handlerStatus]
    }
    let status = RegisterEventHotKey(
      UInt32(kVK_ANSI_V), UInt32(cmdKey | shiftKey), Self.hotkeyID,
      GetApplicationEventTarget(), 0, &hotkey
    )
    if status != noErr {
      if let hotkeyHandler {
        RemoveEventHandler(hotkeyHandler)
        self.hotkeyHandler = nil
      }
      return ["registered": false, "errorCode": status]
    }
    return [
      "registered": hotkey != nil,
      "accessibilityTrusted": AXIsProcessTrusted(),
      "note": "The system registered Cmd+Shift+V; delivery has not been verified.",
    ]
  }

  // MARK: - Focus-preserving text insertion

  private func focusInsertTest(result: @escaping FlutterResult) {
    guard AXIsProcessTrusted() else {
      result([
        "ok": false,
        "reason": "Accessibility permission not granted; cannot query/set the focused element of another app",
      ])
      return
    }
    let systemWide = AXUIElementCreateSystemWide()
    var focusedRef: CFTypeRef?
    let err = AXUIElementCopyAttributeValue(systemWide, kAXFocusedUIElementAttribute as CFString, &focusedRef)
    guard err == .success, let focused = focusedRef else {
      result(["ok": false, "reason": "AXUIElementCopyAttributeValue failed with error \(err.rawValue)"])
      return
    }
    guard CFGetTypeID(focused) == AXUIElementGetTypeID() else {
      result(["ok": false, "reason": "focused object is not an accessibility element"])
      return
    }
    let element = focused as! AXUIElement
    var settable: DarwinBoolean = false
    let settableErr = AXUIElementIsAttributeSettable(element, kAXValueAttribute as CFString, &settable)
    result([
      "ok": false,
      "status": "unverified",
      "settableCheckError": settableErr.rawValue,
      "valueIsSettable": settable.boolValue,
      "reason": "focused element located, but cross-app text insertion was not performed",
    ])
  }

  // MARK: - Microphone

  private func micPermissionStatus() -> [String: Any] {
    let status = AVCaptureDevice.authorizationStatus(for: .audio)
    return ["status": describeAVAuth(status)]
  }

  private func requestMicPermission(result: @escaping FlutterResult) {
    AVCaptureDevice.requestAccess(for: .audio) { granted in
      DispatchQueue.main.async { result(["granted": granted]) }
    }
  }

  private func micCaptureTest(result: @escaping FlutterResult) {
    guard CaptureSafety.privateCaptureVerified else {
      result(["ok": false, "reason": "Audio capture is unavailable until privacy checks pass."])
      return
    }
    let status = AVCaptureDevice.authorizationStatus(for: .audio)
    guard status == .authorized else {
      result(["ok": false, "reason": "microphone permission is \(describeAVAuth(status)); cannot open input tap"])
      return
    }
    let engine = AVAudioEngine()
    let input = engine.inputNode
    let format = input.outputFormat(forBus: 0)
    let frameCount = AudioFrameCounter()
    input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
      frameCount.add(Int(buffer.frameLength))
    }
    do {
      try engine.start()
      DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
        engine.stop()
        input.removeTap(onBus: 0)
        let captured = frameCount.value
        result(["ok": captured > 0, "framesCaptured": captured, "sampleRate": format.sampleRate])
      }
    } catch {
      result(["ok": false, "reason": "AVAudioEngine.start() threw: \(error.localizedDescription)"])
    }
  }

  // MARK: - System audio capture (ScreenCaptureKit)

  private func systemAudioCaptureTest(result: @escaping FlutterResult) {
    guard CaptureSafety.privateCaptureVerified else {
      result(["ok": false, "reason": "Audio capture is unavailable until privacy checks pass."])
      return
    }
    guard CGPreflightScreenCaptureAccess() else {
      result(["ok": false, "reason": "Screen Recording permission not granted (required for system-audio tap via ScreenCaptureKit)"])
      return
    }
    guard #available(macOS 13.0, *) else {
      result(["ok": false, "reason": "ScreenCaptureKit audio capture requires macOS 13+"])
      return
    }
    Task {
      do {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first else {
          result(["ok": false, "reason": "no shareable display returned by ScreenCaptureKit"])
          return
        }
        let filter = SCContentFilter(display: display, excludingApplications: [], exceptingWindows: [])
        let config = SCStreamConfiguration()
        config.capturesAudio = true
        config.excludesCurrentProcessAudio = true
        let stream = SCStream(filter: filter, configuration: config, delegate: nil)
        let output = SystemAudioSampleCounter()
        try stream.addStreamOutput(output, type: .audio, sampleHandlerQueue: .main)
        try await stream.startCapture()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
          Task { @MainActor in
            do {
              try await stream.stopCapture()
              result([
                "ok": output.signalObserved,
                "audioSampleBuffersReceived": output.count,
                "audioBuffersMeasured": output.measuredCount,
                "peakAmplitude": output.peakAmplitude,
                "reason": output.signalObserved
                  ? "nonzero audio observed; its source is not identified"
                  : output.measuredCount > 0
                    ? "audio buffers observed, but no nonzero signal was measured"
                    : "no measurable audio buffers observed",
              ])
            } catch {
              result(["ok": false, "reason": "ScreenCaptureKit stop failed: \(error.localizedDescription)"])
            }
          }
        }
      } catch {
        result(["ok": false, "reason": "ScreenCaptureKit error: \(error.localizedDescription)"])
      }
    }
  }

  // MARK: - Local (on-device) speech recognition, via synthetic TTS audio

  private func speechPermissionStatus() -> [String: Any] {
    return ["status": describeSpeechAuth(SFSpeechRecognizer.authorizationStatus())]
  }

  /// Generates a short synthetic speech clip with the built-in macOS speech
  /// synthesizer (no human/work audio, no network), then runs
  /// SFSpeechRecognizer with requiresOnDeviceRecognition = true against it.
  /// This isolates "does on-device recognition work on this machine" from
  /// microphone permission, so it can be measured even before a human grants
  /// mic access.
  private func localSpeechRecognitionTest(result: @escaping FlutterResult) {
    guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-US")) else {
      result(["ok": false, "reason": "SFSpeechRecognizer unavailable for en-US locale"])
      return
    }
    let supportsOnDevice = recognizer.supportsOnDeviceRecognition
    guard supportsOnDevice else {
      result([
        "ok": false,
        "supportsOnDeviceRecognition": false,
        "reason": "on-device recognition is unavailable; audio will not be sent to a remote recognizer",
      ])
      return
    }
    let authStatus = SFSpeechRecognizer.authorizationStatus()
    guard authStatus == .authorized else {
      result([
        "ok": false,
        "supportsOnDeviceRecognition": supportsOnDevice,
        "reason": "Speech Recognition permission is \(describeSpeechAuth(authStatus)); cannot run recognitionTask",
      ])
      return
    }
    let expectedText = "voiceweave local meeting test"
    let synthesizer = AVSpeechSynthesizer()
    let utterance = AVSpeechUtterance(string: expectedText)
    let tmpURL = FileManager.default.temporaryDirectory
      .appendingPathComponent("voiceweave-synthetic-\(UUID().uuidString).caf")
    var outputFile: AVAudioFile?
    var kickedOffRecognition = false
    synthesizer.write(utterance) { buffer in
      guard let pcmBuffer = buffer as? AVAudioPCMBuffer else { return }
      if pcmBuffer.frameLength == 0 {
        // Synthesis finished (Apple's documented end-of-stream sentinel: a
        // zero-length buffer, not necessarily the last one that's short).
        if kickedOffRecognition { return }
        kickedOffRecognition = true
        guard recognizer.supportsOnDeviceRecognition else {
          result(["ok": false, "reason": "on-device recognition became unavailable"])
          return
        }
        let request = SFSpeechURLRecognitionRequest(url: tmpURL)
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = false
        recognizer.recognitionTask(with: request) { recognitionResult, error in
          if let error = error {
            result([
              "ok": false,
              "supportsOnDeviceRecognition": supportsOnDevice,
              "reason": "recognitionTask error: \(error.localizedDescription)",
            ])
            return
          }
          guard let recognitionResult = recognitionResult, recognitionResult.isFinal else { return }
          let transcript = recognitionResult.bestTranscription.formattedString
          result([
            "ok": true,
            "supportsOnDeviceRecognition": supportsOnDevice,
            "onDeviceRequired": true,
            "offlineVerified": false,
            "expectedText": expectedText,
            "transcribedText": transcript,
            "matched": transcript.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == expectedText,
          ])
        }
        return
      }
      if outputFile == nil {
        outputFile = try? AVAudioFile(forWriting: tmpURL, settings: pcmBuffer.format.settings)
      }
      try? outputFile?.write(from: pcmBuffer)
    }
  }

  // MARK: - Local-only egress audit

  private func localEgressAudit() -> [String: Any] {
    return [
      "ok": false,
      "status": "unverified",
      "reason": "source inspection alone cannot establish engine and operating-system network behavior",
    ]
  }

  private func describeAVAuth(_ status: AVAuthorizationStatus) -> String {
    switch status {
    case .authorized: return "authorized"
    case .denied: return "denied"
    case .restricted: return "restricted"
    case .notDetermined: return "notDetermined"
    @unknown default: return "unknown"
    }
  }

  private func describeSpeechAuth(_ status: SFSpeechRecognizerAuthorizationStatus) -> String {
    switch status {
    case .authorized: return "authorized"
    case .denied: return "denied"
    case .restricted: return "restricted"
    case .notDetermined: return "notDetermined"
    @unknown default: return "unknown"
    }
  }
}

private final class AudioFrameCounter: @unchecked Sendable {
  private let lock = NSLock()
  private var frames = 0

  func add(_ value: Int) {
    lock.lock()
    defer { lock.unlock() }
    frames += value
  }

  var value: Int {
    lock.lock()
    defer { lock.unlock() }
    return frames
  }
}

@available(macOS 13.0, *)
private final class SystemAudioSampleCounter: NSObject, SCStreamOutput, @unchecked Sendable {
  private(set) var count = 0
  private(set) var measuredCount = 0
  private(set) var peakAmplitude: Float = 0
  var signalObserved: Bool { peakAmplitude > 0 }

  func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
    guard type == .audio else { return }
    count += 1
    guard let description = CMSampleBufferGetFormatDescription(sampleBuffer) else { return }
    let format = AVAudioFormat(cmAudioFormatDescription: description)
    guard format.commonFormat == .pcmFormatFloat32 else { return }
    let frames = CMSampleBufferGetNumSamples(sampleBuffer)
    guard frames > 0, frames <= Int(Int32.max),
          let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)) else { return }
    pcm.frameLength = AVAudioFrameCount(frames)
    guard CMSampleBufferCopyPCMDataIntoAudioBufferList(
            sampleBuffer, at: 0, frameCount: Int32(frames), into: pcm.mutableAudioBufferList
          ) == noErr,
          let channels = pcm.floatChannelData else { return }

    measuredCount += 1
    for channel in 0..<Int(format.channelCount) {
      for frame in 0..<frames {
        let value = abs(channels[channel][frame * pcm.stride])
        if value.isFinite { peakAmplitude = max(peakAmplitude, value) }
      }
    }
  }
}
