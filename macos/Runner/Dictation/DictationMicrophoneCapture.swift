import AVFoundation
import FlutterMacOS
import Foundation

/// Microphone capture into an already registered encrypted audio asset.
/// Start and lifecycle callbacks run on the main queue.
final class DictationMicrophoneCapture {
  var onInterruption: ((DictationCaptureResult) -> Void)?
  var onStopping: (() -> Void)?

  private let engine = AVAudioEngine()
  private var pump: PcmChunkPump?
  private var writer: FlutterPcmChunkWriter?
  private var assetId: String?
  private var sessionId: UUID?
  private var tapCallbacks: DispatchGroup?
  private var startedAt: Date?
  private var format: PcmFormatDescriptor?
  private var pending: DictationCaptureResult?
  private var observer: NSObjectProtocol?
  private var pressureSource: DispatchSourceMemoryPressure?
  private var finishWaiters: [(Result<DictationCaptureResult, DictationError>) -> Void] = []
  private var finishIsInterruption = false
  private var isFinishing = false
  private var isRecovering = false
  private var recoveryAttempt: UUID?
  private(set) var isRecording = false

  var hasActiveOrRetainedAudio: Bool {
    isRecording || isFinishing || isRecovering || pending != nil || pump != nil
  }

  static func permissionStatus() -> DictationPermissionStatus {
    switch AVCaptureDevice.authorizationStatus(for: .audio) {
    case .authorized: return .authorized
    case .denied: return .denied
    case .restricted: return .restricted
    case .notDetermined: return .notDetermined
    @unknown default: return .denied
    }
  }

  static func requestPermission() async -> DictationPermissionStatus {
    if permissionStatus() == .notDetermined {
      _ = await AVCaptureDevice.requestAccess(for: .audio)
    }
    return permissionStatus()
  }

  /// Probe the format before creating the encrypted asset; never prompts.
  func inputFormat() throws -> PcmFormatDescriptor {
    guard CaptureSafety.privateCaptureVerified else { throw DictationError.privacyNotVerified }
    guard CaptureSafety.memoryPressureIsNormal() else {
      throw DictationError.captureFailed("Memory pressure is high or unavailable. Try again when it is normal.")
    }
    try requirePermission()
    guard !isRecording, !isFinishing else { throw DictationError.alreadyRecording }
    return try PcmChunkEncoder.describe(engine.inputNode.outputFormat(forBus: 0))
  }

  /// The receiver must already be registered for this new, empty asset.
  /// If the engine fails after delivering buffers, the partial result is still
  /// published asynchronously and retained for the next stop or cancel.
  func start(
    assetId: String,
    format expectedFormat: PcmFormatDescriptor,
    messenger: FlutterBinaryMessenger
  ) throws {
    guard CaptureSafety.privateCaptureVerified else { throw DictationError.privacyNotVerified }
    guard CaptureSafety.memoryPressureIsNormal() else {
      throw DictationError.captureFailed("Memory pressure is high or unavailable. Try again when it is normal.")
    }
    try requirePermission()
    guard !isRecording, !isFinishing, pending == nil else { throw DictationError.alreadyRecording }
    let input = engine.inputNode
    let actualFormat = input.outputFormat(forBus: 0)
    guard try PcmChunkEncoder.describe(actualFormat) == expectedFormat else {
      throw DictationError.captureFailed("The microphone format changed. Prepare a new audio asset.")
    }
    let writer = try FlutterPcmChunkWriter(assetId: assetId, messenger: messenger)
    let id = UUID()
    let callbacks = DispatchGroup()
    let pump = try PcmChunkPump(
      format: expectedFormat,
      nextSequence: 0,
      nextFrame: 0,
      writer: writer.write,
      onFailure: { [weak self] failure in
        self?.endEarly(id: id, reason: .captureFailed(failure.localizedDescription))
      }
    )
    self.pump = pump
    self.writer = writer
    self.assetId = assetId
    self.sessionId = id
    self.tapCallbacks = callbacks
    self.format = expectedFormat
    startedAt = Date()
    isRecording = true

    input.installTap(onBus: 0, bufferSize: 4096, format: actualFormat) { [weak self] buffer, _ in
      callbacks.enter()
      defer { callbacks.leave() }
      do {
        try pump.enqueue(buffer)
      } catch {
        DispatchQueue.main.async { [weak self] in
          self?.endEarly(id: id, reason: .captureFailed(error.localizedDescription))
        }
      }
    }
    observer = NotificationCenter.default.addObserver(
      forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
    ) { [weak self] _ in
      self?.endEarly(id: id, reason: .captureInterrupted("The audio device or route changed."))
    }
    let pressureSource = DispatchSource.makeMemoryPressureSource(
      eventMask: [.warning, .critical], queue: .main
    )
    pressureSource.setEventHandler { [weak self] in
      self?.endEarly(id: id, reason: .captureInterrupted("Memory pressure is high. Recording stopped."))
    }
    self.pressureSource = pressureSource
    pressureSource.resume()
    do {
      guard CaptureSafety.memoryPressureIsNormal() else {
        throw DictationError.captureFailed("Memory pressure is high or unavailable. Try again when it is normal.")
      }
      engine.prepare()
      try engine.start()
    } catch {
      let failure = (error as? DictationError) ?? .captureFailed(error.localizedDescription)
      beginFinish(status: .partial(failure), interruption: true)
      throw failure
    }
  }

  func stop(completion: @escaping (Result<DictationCaptureResult, DictationError>) -> Void) {
    request(.complete, completion: completion)
  }

  func cancel(completion: @escaping (Result<DictationCaptureResult, DictationError>) -> Void) {
    request(.partial(.captureCancelled), completion: completion)
  }

  /// Stops directly from the recording indicator without requiring Flutter.
  func stopFromIndicator() {
    DispatchQueue.main.async { [self] in
      if isRecording { beginFinish(status: .complete, interruption: true) }
    }
  }

  private func requirePermission() throws {
    switch Self.permissionStatus() {
    case .authorized: return
    case .notDetermined: throw DictationError.microphonePermissionNotDetermined
    case .denied, .restricted: throw DictationError.microphonePermissionDenied
    }
  }

  private func request(
    _ status: DictationCaptureStatus,
    completion: @escaping (Result<DictationCaptureResult, DictationError>) -> Void
  ) {
    DispatchQueue.main.async { [self] in
      if let result = pending {
        if result.audio.unresolvedChunks.isEmpty && !isRecovering {
          pending = nil
          writer = nil
        }
        completion(.success(result))
      } else if isFinishing {
        finishWaiters.append(completion)
      } else if isRecording {
        finishWaiters.append(completion)
        beginFinish(status: status, interruption: false)
      } else {
        completion(.failure(.notRecording))
      }
    }
  }

  /// Recovers retained chunks in order; an ambiguous retry stays available.
  /// Keep the capture and its Flutter receiver alive until recovery finishes.
  func reconcilePending(
    completion: @escaping (Result<DictationCaptureResult, DictationError>) -> Void
  ) {
    DispatchQueue.main.async { [self] in
      guard !isRecovering, let result = pending, !result.audio.unresolvedChunks.isEmpty,
            writer != nil else {
        completion(.failure(.captureFailed("No retained audio is available for recovery.")))
        return
      }
      isRecovering = true
      reconcileNext(completion: completion)
    }
  }

  private func reconcileNext(
    completion: @escaping (Result<DictationCaptureResult, DictationError>) -> Void
  ) {
    guard let result = pending, let writer else {
      isRecovering = false
      completion(.failure(.captureFailed("Retained audio is unavailable. Keep the asset for recovery.")))
      return
    }
    guard let chunk = result.audio.unresolvedChunks.first else {
      isRecovering = false
      completion(.success(result))
      return
    }
    guard chunk.sequence == result.audio.acknowledgedNextSequence,
          chunk.startFrame == result.audio.acknowledgedNextFrame else {
      isRecovering = false
      completion(.failure(.captureFailed("Retained audio is out of order. Keep it for recovery.")))
      return
    }
    let attempt = UUID()
    recoveryAttempt = attempt
    let timeout = DispatchWorkItem { [weak self] in
      guard let self, self.recoveryAttempt == attempt else { return }
      self.recoveryAttempt = nil
      self.isRecovering = false
      completion(.failure(.captureFailed(
        "Audio recovery was not confirmed. Keep the remaining chunks and inspect the asset before retrying."
      )))
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(30), execute: timeout)
    writer.reconcile(chunk) { [weak self] outcome in
      DispatchQueue.main.async {
        guard let self, self.recoveryAttempt == attempt else { return }
        self.recoveryAttempt = nil
        timeout.cancel()
        guard case .success = outcome, let current = self.pending else {
          self.isRecovering = false
          completion(.failure(.captureFailed(
            "Audio recovery was not confirmed. Keep the remaining chunks and inspect the asset before retrying."
          )))
          return
        }
        let remaining = Array(current.audio.unresolvedChunks.dropFirst())
        let audio = PcmPumpOutcome(
          acknowledgedNextSequence: chunk.sequence + 1,
          acknowledgedNextFrame: chunk.startFrame + Int64(chunk.frames),
          unresolvedChunks: remaining,
          unconfirmedSequence: remaining.first?.sequence,
          knownRejectedFrames: current.audio.knownRejectedFrames,
          failure: current.audio.failure
        )
        let status: DictationCaptureStatus
        if remaining.isEmpty, case .storageUnconfirmed? = current.audio.failure {
          status = .partial(.captureInterrupted(
            "Recording stopped early; the retained audio was recovered."
          ))
        } else {
          status = current.status
        }
        self.pending = DictationCaptureResult(
          status: status, audioAssetId: current.audioAssetId,
          startedAt: current.startedAt, endedAt: current.endedAt,
          durationSeconds: Double(audio.acknowledgedNextFrame) / current.sampleRate,
          audio: audio, sampleRate: current.sampleRate, channelCount: current.channelCount
        )
        self.reconcileNext(completion: completion)
      }
    }
  }

  private func endEarly(id: UUID, reason: DictationError) {
    guard sessionId == id, isRecording else { return }
    beginFinish(status: .partial(reason), interruption: true)
  }

  private func beginFinish(status: DictationCaptureStatus, interruption: Bool) {
    guard isRecording, let pump, let assetId, let format, let startedAt,
          let tapCallbacks else { return }
    let endedAt = Date()
    teardown()
    isFinishing = true
    finishIsInterruption = interruption
    onStopping?()
    // Drain callbacks that entered before tap teardown before finishing the pump.
    tapCallbacks.notify(queue: .main) { [self] in
      pump.finish { [self] outcome in
        let finalStatus: DictationCaptureStatus
        if let failure = outcome.failure {
          finalStatus = .partial(.captureFailed(failure.localizedDescription))
        } else if !outcome.unresolvedChunks.isEmpty || outcome.knownRejectedFrames > 0 {
          finalStatus = .partial(.captureFailed(
            "Some audio was not confirmed. Keep the remaining chunks for recovery."
          ))
        } else if outcome.acknowledgedNextFrame == 0 {
          finalStatus = .partial(.captureFailed("No audio frames were saved."))
        } else {
          finalStatus = status
        }
        let result = DictationCaptureResult(
          status: finalStatus, audioAssetId: assetId, startedAt: startedAt, endedAt: endedAt,
          durationSeconds: Double(outcome.acknowledgedNextFrame) / Double(format.sampleRateHz),
          audio: outcome, sampleRate: Double(format.sampleRateHz), channelCount: format.channels
        )
        self.pump = nil
        if outcome.unresolvedChunks.isEmpty { self.writer = nil }
        self.assetId = nil
        self.sessionId = nil
        self.tapCallbacks = nil
        self.startedAt = nil
        self.format = nil
        complete(result)
      }
    }
  }

  private func complete(_ result: DictationCaptureResult) {
    isFinishing = false
    let waiters = finishWaiters
    finishWaiters = []
    if !result.audio.unresolvedChunks.isEmpty { pending = result }
    if !waiters.isEmpty {
      waiters.forEach { $0(.success(result)) }
    } else if finishIsInterruption {
      pending = result
      onInterruption?(result)
    }
  }

  private func teardown() {
    pressureSource?.cancel()
    pressureSource = nil
    if let observer {
      NotificationCenter.default.removeObserver(observer)
      self.observer = nil
    }
    engine.inputNode.removeTap(onBus: 0)
    if engine.isRunning { engine.stop() }
    isRecording = false
  }
}
