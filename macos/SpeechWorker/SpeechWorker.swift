import Darwin
import Foundation

private final class SpeechWorker: NSObject, SpeechWorkerProtocol {
  private enum Mode { case idle, publicSample, pcm, closed }
  private let coordinator: SpeechCoordinator
  private let pcm = PcmWorkerCoordinator()
  private let lock = NSLock()
  private var active: Task<Void, Never>?
  private var invalidated = false
  private var mode = Mode.idle
  private var pressureMonitor: DispatchSourceMemoryPressure?

  init(coordinator: SpeechCoordinator) {
    self.coordinator = coordinator
  }

  func invalidate() {
    lock.lock()
    invalidated = true
    let task = active
    let monitor = pressureMonitor
    pressureMonitor = nil
    lock.unlock()
    task?.cancel()
    monitor?.cancel()
    CaptureSafety.setWorkerSession(authorized: false)
    let pcm = self.pcm
    Task { await pcm.invalidate() }
  }

  private func clearActive() {
    lock.lock()
    active = nil
    if mode == .publicSample { mode = .idle }
    lock.unlock()
  }

  func transcribePublicSample(
    model: String,
    audioBookmark: Data,
    modelsBookmark: Data,
    inferenceLock: FileHandle,
    reply: @escaping (String?, Double, String?) -> Void
  ) {
    guard let selected = TranscriptionModel(rawValue: model) else {
      reply(nil, 0, "The selected transcription model is not recognized.")
      return
    }

    lock.lock()
    guard !invalidated, active == nil, mode == .idle else {
      lock.unlock()
      reply(nil, 0, "The speech worker is unavailable or already busy.")
      return
    }
    mode = .publicSample
    let task = Task {
      do {
        try Task.checkCancellation()
        guard flock(inferenceLock.fileDescriptor, LOCK_EX | LOCK_NB) == 0 else {
          reply(nil, 0, "Another VoiceWeave inference job is running or its lock is unavailable.")
          return
        }
        defer { _ = flock(inferenceLock.fileDescriptor, LOCK_UN) }
        var audioStale = false
        let audioURL = try URL(
          resolvingBookmarkData: audioBookmark,
          options: [.withSecurityScope],
          relativeTo: nil,
          bookmarkDataIsStale: &audioStale
        )
        var modelsStale = false
        let modelsURL = try URL(
          resolvingBookmarkData: modelsBookmark,
          options: [.withSecurityScope],
          relativeTo: nil,
          bookmarkDataIsStale: &modelsStale
        )
        guard !audioStale, !modelsStale, modelsURL.isFileURL,
              modelsURL.lastPathComponent == selected.rawValue,
              audioURL.startAccessingSecurityScopedResource() else {
          reply(nil, 0, "The sample or model access expired. Try again.")
          return
        }
        defer { audioURL.stopAccessingSecurityScopedResource() }
        guard modelsURL.startAccessingSecurityScopedResource() else {
          reply(nil, 0, "Model access is unavailable. Try again.")
          return
        }
        defer { modelsURL.stopAccessingSecurityScopedResource() }

        try Task.checkCancellation()
        let output = try await self.coordinator.transcribe(
          model: selected,
          audioURL: audioURL,
          modelsRoot: modelsURL.deletingLastPathComponent()
        )
        reply(output.text, output.duration, nil)
      } catch {
        let message: String
        switch error {
        case SpeechFailure.publicSampleRequired:
          message = "Only the approved public sample can be transcribed in this build."
        case SpeechFailure.busy:
          message = "Another transcription is already running."
        case SpeechFailure.modelUnavailable:
          message = "The selected transcription model is not installed."
        case SpeechFailure.windowCoverageUnverified:
          message = "Long WhisperKit recordings are not verified."
        case SpeechFailure.memoryPressure, SpeechFailure.pressureUnavailable, is CancellationError:
          message = "Transcription stopped because memory pressure was high or unavailable."
        default:
          message = "The isolated speech worker could not transcribe the public sample."
        }
        reply(nil, 0, message)
      }
    }
    active = task
    lock.unlock()
    let monitor = DispatchSource.makeMemoryPressureSource(
      eventMask: [.warning, .critical], queue: DispatchQueue.global(qos: .utility)
    )
    monitor.setEventHandler { task.cancel() }
    monitor.resume()
    Task {
      await task.value
      monitor.cancel()
      self.clearActive()
    }
  }

  func beginPcm(
    model: String, encoding: String, sampleRate: Int64, channels: Int64,
    interleaved: Bool, modelsBookmark: Data, inferenceLock: FileHandle,
    personalUse: Bool, reply: @escaping (String?) -> Void
  ) {
    CaptureSafety.setWorkerSession(authorized: personalUse)
    guard CaptureSafety.privateCaptureVerified, CaptureSafety.privateTranscriptionVerified,
          CaptureSafety.transcriptionModelIsVerified(model) else {
      CaptureSafety.setWorkerSession(authorized: false)
      reply("This model is unavailable. Agree to the recording terms in Settings > Privacy & data and choose Parakeet.")
      return
    }
    guard modelsBookmark.count <= 1024 * 1024 else {
      reply("The selected model access is invalid. Choose the model again.")
      return
    }
    lock.lock()
    guard !invalidated, active == nil, mode == .idle else {
      lock.unlock()
      reply("The speech worker is unavailable or already busy.")
      return
    }
    mode = .pcm
    let monitor = DispatchSource.makeMemoryPressureSource(
      eventMask: [.warning, .critical], queue: DispatchQueue.global(qos: .utility)
    )
    monitor.setEventHandler { [weak self] in self?.invalidate() }
    pressureMonitor = monitor
    monitor.resume()
    let task = Task {
      do {
        try await self.pcm.begin(
          model: model, encoding: encoding, sampleRate: sampleRate, channels: channels,
          interleaved: interleaved, modelsBookmark: modelsBookmark, inferenceLock: inferenceLock
        )
        try Task.checkCancellation()
        self.completePcmCall(close: false)
        reply(nil)
      } catch {
        await self.pcm.invalidate()
        self.completePcmCall(close: true)
        reply(Self.pcmMessage(error))
      }
    }
    active = task
    lock.unlock()
  }

  func appendPcm(
    sequence: Int64, startFrame: Int64, frames: Int64, bytes: Data,
    reply: @escaping (String?) -> Void
  ) {
    guard frames > 0, frames <= Int64(Int.max), bytes.count <= PcmChunkEncoder.maxChunkBytes else {
      reply("The audio chunk is invalid or too large. Keep the saved audio.")
      return
    }
    lock.lock()
    guard !invalidated, active == nil, mode == .pcm else {
      lock.unlock()
      reply("The speech worker is unavailable or already busy.")
      return
    }
    let task = Task {
      do {
        try await self.pcm.append(PcmEncodedChunk(
          sequence: sequence, startFrame: startFrame, frames: Int(frames), bytes: bytes
        ))
        try Task.checkCancellation()
        self.completePcmCall(close: false)
        reply(nil)
      } catch {
        await self.pcm.invalidate()
        self.completePcmCall(close: true)
        reply(Self.pcmMessage(error))
      }
    }
    active = task
    lock.unlock()
  }

  func finishPcm(reply: @escaping (String?, Double, String?, Data?) -> Void) {
    lock.lock()
    guard !invalidated, active == nil, mode == .pcm else {
      lock.unlock()
      reply(nil, 0, "The speech worker is unavailable or already busy.", nil)
      return
    }
    let task = Task {
      do {
        let output = try await self.pcm.finish()
        try Task.checkCancellation()
        self.completePcmCall(close: true)
        reply(output.text, output.duration, nil, Self.encodeSegments(output))
      } catch {
        await self.pcm.invalidate()
        self.completePcmCall(close: true)
        reply(nil, 0, Self.pcmMessage(error), nil)
      }
    }
    active = task
    lock.unlock()
  }

  func stopPcm(reply: @escaping (Bool) -> Void) {
    lock.lock()
    guard mode != .publicSample else {
      lock.unlock()
      reply(false)
      return
    }
    invalidated = true
    let task = active
    let monitor = pressureMonitor
    pressureMonitor = nil
    mode = .closed
    lock.unlock()
    task?.cancel()
    monitor?.cancel()
    Task {
      await task?.value
      let confirmed = await self.pcm.stopAndConfirm()
      CaptureSafety.setWorkerSession(authorized: false)
      reply(confirmed)
    }
  }

  private func completePcmCall(close: Bool) {
    lock.lock()
    active = nil
    let monitor = close ? pressureMonitor : nil
    if close {
      pressureMonitor = nil
      mode = .closed
    }
    lock.unlock()
    if close { CaptureSafety.setWorkerSession(authorized: false) }
    monitor?.cancel()
  }

  private static func pcmMessage(_ error: Error) -> String {
    // Log the failure type only; never audio or transcript content.
    NSLog("SpeechWorker: PCM job failed: %{public}@", String(describing: error))
    switch error {
    case let failure as PcmWorkerFailure: return failure.localizedDescription
    case SpeechFailure.windowCoverageUnverified:
      return "WhisperKit recordings over 30 seconds are not verified. Keep the saved audio or choose another model."
    case SpeechFailure.memoryPressure, SpeechFailure.pressureUnavailable, is CancellationError:
      return "Transcription stopped or memory pressure was high. Keep the saved audio and retry."
    default:
      // The detail is error metadata only (type, code, file path, cause), never audio or text.
      let nsError = error as NSError
      var detail = "\(nsError.domain) \(nsError.code)"
      if let path = nsError.userInfo[NSFilePathErrorKey] as? String { detail += " file=\(path)" }
      if let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? NSError {
        detail += " cause=\(underlying.domain) \(underlying.code)"
      }
      detail += " \(String(String(describing: error).prefix(160)))"
      return "Local transcription did not finish (\(detail)). Keep the saved audio and retry."
    }
  }

  // A fixed-length estimated window used only when the session could not
  // supply real per-segment timing (e.g. WhisperKit, which does not publish
  // token timings). Bounded with maxEstimatedSegments so an unexpectedly
  // long recording cannot grow this without limit.
  private static let estimatedWindowSeconds: Double = 15
  private static let maxEstimatedSegments = 200

  /// JSON `{"segments": [...], "estimated": Bool}` for the XPC reply. Real,
  /// session-derived segments are passed through as-is (`estimated: false`);
  /// an empty segment list with non-empty text falls back to bounded
  /// fixed-length windows with proportionally split text, explicitly
  /// flagged `estimated: true` so no caller mistakes approximate times for
  /// decoder-derived ones.
  private static func encodeSegments(_ output: SpeechOutput) -> Data? {
    let segments: [[String: Any]]
    let estimated: Bool
    if !output.segments.isEmpty {
      segments = output.segments.map {
        ["text": $0.text, "startMs": Int(($0.start * 1000).rounded()), "endMs": Int(($0.end * 1000).rounded())]
      }
      estimated = false
    } else {
      segments = fallbackSegments(text: output.text, duration: output.duration)
      estimated = true
    }
    return try? JSONSerialization.data(withJSONObject: ["segments": segments, "estimated": estimated])
  }

  private static func fallbackSegments(text: String, duration: Double) -> [[String: Any]] {
    guard duration.isFinite, duration > 0 else { return [] }
    let words = text.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
    guard !words.isEmpty else { return [] }
    let windowCount = max(1, min(maxEstimatedSegments, Int((duration / estimatedWindowSeconds).rounded(.up))))
    var segments: [[String: Any]] = []
    segments.reserveCapacity(windowCount)
    for index in 0..<windowCount {
      let start = Double(index) * estimatedWindowSeconds
      let end = min(duration, start + estimatedWindowSeconds)
      let wordStart = (words.count * index) / windowCount
      let wordEnd = (words.count * (index + 1)) / windowCount
      let slice = wordStart < wordEnd ? words[wordStart..<wordEnd].joined(separator: " ") : ""
      segments.append([
        "text": slice,
        "startMs": Int((start * 1000).rounded()),
        "endMs": Int((end * 1000).rounded()),
      ])
    }
    return segments
  }
}

private final class SpeechWorkerDelegate: NSObject, NSXPCListenerDelegate {
  private let coordinator = SpeechCoordinator()

  func listener(
    _ listener: NSXPCListener,
    shouldAcceptNewConnection connection: NSXPCConnection
  ) -> Bool {
    let worker = SpeechWorker(coordinator: coordinator)
    connection.exportedInterface = NSXPCInterface(with: SpeechWorkerProtocol.self)
    connection.exportedObject = worker
    connection.invalidationHandler = { [weak worker] in worker?.invalidate() }
    connection.resume()
    return true
  }
}

@main
private struct SpeechWorkerMain {
  static func main() {
    let delegate = SpeechWorkerDelegate()
    let listener = NSXPCListener.service()
    listener.delegate = delegate
    withExtendedLifetime(delegate) {
      listener.resume()
    }
  }
}
