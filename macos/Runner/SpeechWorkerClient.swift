import Darwin
import Foundation

enum SpeechWorkerFailure: Error, LocalizedError {
  case accessUnavailable
  case lockUnavailable
  case busy
  case unavailable
  case timedOut
  case stopUnconfirmed
  case rejected(String)

  var errorDescription: String? {
    switch self {
    case .accessUnavailable:
      return "The isolated speech worker could not access the local sample or models."
    case .lockUnavailable:
      return "The inference lock is unavailable. Check the local workspace and try again."
    case .busy:
      return "Another transcription is already running."
    case .unavailable:
      return "The isolated speech worker is unavailable; its shutdown could not be confirmed."
    case .timedOut:
      return "Transcription timed out; the worker may take time to stop."
    case .stopUnconfirmed:
      return "The previous inference did not confirm shutdown. Keep Voice Weave open."
    case .rejected(let message):
      return message
    }
  }
}

/// `finishPcm`'s output plus whether its segment times are decoder-derived
/// (`false`) or an explicitly bounded fixed-window fallback (`true`), decoded
/// from the XPC reply's JSON segments payload rather than fabricated here.
struct PcmTranscriptionResult: Sendable {
  let output: SpeechOutput
  let timingsEstimated: Bool
}

/// One connection per request; cancellation invalidates it and requests worker cancellation.
actor SpeechWorkerClient {
  private var busy = false
  private var stopUnconfirmed = false
  private var pcmRequest: SpeechPcmRequest?
  private var pcmLock: FileHandle?
  private var pcmGeneration: UUID?
  private var pcmReady = false
  private var pcmOperation = false
  private var pcmCancelling = false
  private var pcmCancelTask: Task<Void, Error>?

  func transcribePublicSample(
    model: TranscriptionModel,
    audioURL: URL,
    modelsRoot: URL
  ) async throws -> SpeechOutput {
    guard !busy, !pcmCancelling else { throw SpeechWorkerFailure.busy }
    if stopUnconfirmed {
      throw SpeechWorkerFailure.stopUnconfirmed
    }
    busy = true
    defer { busy = false }
    try Task.checkCancellation()
    let audioBookmark: Data
    let modelsBookmark: Data
    do {
      let options: URL.BookmarkCreationOptions = [
        .withSecurityScope, .securityScopeAllowOnlyReadAccess,
      ]
      audioBookmark = try audioURL.bookmarkData(
        options: options, includingResourceValuesForKeys: nil, relativeTo: nil
      )
      let modelDirectory = modelsRoot.appendingPathComponent(model.rawValue, isDirectory: true)
      modelsBookmark = try modelDirectory.bookmarkData(
        options: options, includingResourceValuesForKeys: nil, relativeTo: nil
      )
    } catch {
      throw SpeechWorkerFailure.accessUnavailable
    }

    try Task.checkCancellation()
    let inferenceLock = try openInferenceLock()
    let request = SpeechWorkerRequest()
    let outcome: Result<SpeechOutput, Error>
    do {
      let output = try await withTaskCancellationHandler {
        try await withCheckedThrowingContinuation { continuation in
          request.start(
            model: model,
            audioBookmark: audioBookmark,
            modelsBookmark: modelsBookmark,
            inferenceLock: inferenceLock,
            continuation: continuation
          )
        }
      } onCancel: {
        request.cancel()
      }
      outcome = .success(output)
    } catch {
      outcome = .failure(error)
    }
    do {
      try inferenceLock.close()
    } catch {
      stopUnconfirmed = true
      throw SpeechWorkerFailure.stopUnconfirmed
    }
    do {
      return try outcome.get()
    } catch {
      switch error {
      case is CancellationError, SpeechWorkerFailure.timedOut, SpeechWorkerFailure.unavailable:
        stopUnconfirmed = true
      default:
        break
      }
      throw error
    }
  }

  /// Starts one isolated PCM job. The selected model is fixed for this job.
  func beginPcm(model: TranscriptionModel, format: PcmFormatDescriptor, modelsRoot: URL) async throws {
    guard CaptureSafety.privateCaptureVerified, CaptureSafety.privateTranscriptionVerified,
          CaptureSafety.transcriptionModelIsVerified(model.rawValue) else {
      throw SpeechWorkerFailure.rejected("Private transcription is unavailable until privacy and quality checks pass.")
    }
    guard !busy, !pcmCancelling else { throw SpeechWorkerFailure.busy }
    if stopUnconfirmed {
      throw SpeechWorkerFailure.stopUnconfirmed
    }
    busy = true
    let generation = UUID()
    pcmGeneration = generation
    do {
      try Task.checkCancellation()
      let modelDirectory = modelsRoot.appendingPathComponent(model.rawValue, isDirectory: true)
      // The sandboxed worker cannot resolve another process's bookmark, so send the path.
      let bookmark = Data(modelDirectory.standardizedFileURL.path.utf8)
      let handle = try openInferenceLock()
      let request = SpeechPcmRequest()
      pcmLock = handle
      pcmRequest = request
      pcmOperation = true
      try await request.begin(model: model, format: format, modelsBookmark: bookmark, inferenceLock: handle)
      guard pcmGeneration == generation, !pcmCancelling else { throw CancellationError() }
      pcmOperation = false
      pcmReady = true
    } catch {
      try await stopAfterFailure(generation: generation)
      throw error
    }
  }

  func appendPcm(_ chunk: PcmEncodedChunk) async throws {
    guard pcmReady, !pcmOperation, !pcmCancelling,
          let generation = pcmGeneration, let request = pcmRequest else {
      throw SpeechWorkerFailure.busy
    }
    pcmOperation = true
    do {
      try await request.append(chunk)
      guard pcmGeneration == generation, !pcmCancelling else { throw CancellationError() }
      pcmOperation = false
    } catch {
      try await stopAfterFailure(generation: generation)
      throw error
    }
  }

  func finishPcm() async throws -> PcmTranscriptionResult {
    guard pcmReady, !pcmOperation, !pcmCancelling,
          let generation = pcmGeneration, let request = pcmRequest else {
      throw SpeechWorkerFailure.busy
    }
    pcmOperation = true
    do {
      let output = try await request.finish()
      guard pcmGeneration == generation, !pcmCancelling else { throw CancellationError() }
      try await closePcm(generation: generation, unconfirmed: false)
      return output
    } catch {
      try await stopAfterFailure(generation: generation)
      throw error
    }
  }

  /// Requires the worker to acknowledge model cleanup before confirming stop.
  func cancelPcm() async throws {
    if let task = pcmCancelTask {
      try await task.value
      return
    }
    guard let generation = pcmGeneration, let request = pcmRequest else {
      if stopUnconfirmed { throw SpeechWorkerFailure.stopUnconfirmed }
      return
    }
    pcmCancelling = true
    let task = Task {
      let confirmed = await request.stopAndConfirm()
      try await self.closePcm(generation: generation, unconfirmed: !confirmed)
      if !confirmed { throw SpeechWorkerFailure.stopUnconfirmed }
    }
    pcmCancelTask = task
    do {
      try await task.value
      pcmCancelTask = nil
      pcmCancelling = false
    } catch {
      pcmCancelTask = nil
      pcmCancelling = false
      throw error
    }
  }

  private func stopAfterFailure(generation: UUID) async throws {
    if pcmCancelling { return }
    if pcmRequest == nil {
      try await closePcm(generation: generation, unconfirmed: false)
    } else {
      try await cancelPcm()
    }
  }

  private func closePcm(generation: UUID, unconfirmed: Bool) async throws {
    guard pcmGeneration == generation else { return }
    let request = pcmRequest
    let handle = pcmLock
    pcmRequest = nil
    pcmLock = nil
    pcmGeneration = nil
    pcmReady = false
    pcmOperation = false
    busy = false
    if unconfirmed { stopUnconfirmed = true }
    await request?.close()
    do {
      try handle?.close()
    } catch {
      stopUnconfirmed = true
      throw SpeechWorkerFailure.stopUnconfirmed
    }
  }


  private func openInferenceLock() throws -> FileHandle {
    guard let support = FileManager.default.urls(
      for: .applicationSupportDirectory, in: .userDomainMask
    ).first else {
      throw SpeechWorkerFailure.lockUnavailable
    }
    let path = support.appendingPathComponent("VoiceWeave/inference.lock").path
    let fd = open(path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, mode_t(0o600))
    guard fd >= 0 else { throw SpeechWorkerFailure.lockUnavailable }
    var info = stat()
    guard fstat(fd, &info) == 0,
          (info.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG),
          (info.st_mode & mode_t(0o077)) == 0,
          info.st_uid == geteuid() else {
      _ = close(fd)
      throw SpeechWorkerFailure.lockUnavailable
    }
    return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
  }

}

private final class SpeechWorkerRequest: @unchecked Sendable {
  private let queue = DispatchQueue(label: "voiceweave.speech.worker-request")
  private var continuation: CheckedContinuation<SpeechOutput, Error>?
  private var connection: NSXPCConnection?
  private var timer: DispatchSourceTimer?
  private var cancelled = false
  private var completed = false

  func start(
    model: TranscriptionModel,
    audioBookmark: Data,
    modelsBookmark: Data,
    inferenceLock: FileHandle,
    continuation: CheckedContinuation<SpeechOutput, Error>
  ) {
    queue.async { [self] in
      if self.cancelled {
        continuation.resume(throwing: CancellationError())
        return
      }

      self.continuation = continuation
      let connection = NSXPCConnection(serviceName: "com.voiceweave.voiceweave.SpeechWorker")
      self.connection = connection
      connection.remoteObjectInterface = NSXPCInterface(with: SpeechWorkerProtocol.self)
      connection.interruptionHandler = { [weak self] in
        self?.complete(.failure(SpeechWorkerFailure.unavailable))
      }
      connection.invalidationHandler = { [weak self] in
        self?.complete(.failure(SpeechWorkerFailure.unavailable))
      }
      let timer = DispatchSource.makeTimerSource(queue: self.queue)
      timer.schedule(deadline: .now() + .seconds(300))
      timer.setEventHandler { [weak self] in
        self?.finish(.failure(SpeechWorkerFailure.timedOut))
      }
      self.timer = timer
      timer.resume()
      connection.resume()
      guard let proxy = connection.remoteObjectProxyWithErrorHandler({ [weak self] _ in
        self?.complete(.failure(SpeechWorkerFailure.unavailable))
      }) as? SpeechWorkerProtocol else {
        self.finish(.failure(SpeechWorkerFailure.unavailable))
        return
      }
      proxy.transcribePublicSample(
        model: model.rawValue,
        audioBookmark: audioBookmark,
        modelsBookmark: modelsBookmark,
        inferenceLock: inferenceLock
      ) { [weak self] text, duration, error in
        if let error {
          self?.complete(.failure(SpeechWorkerFailure.rejected(error)))
        } else if let text, duration.isFinite, duration >= 0 {
          self?.complete(.success(SpeechOutput(text: text, duration: duration, tokens: [], segments: [])))
        } else {
          self?.complete(.failure(SpeechWorkerFailure.unavailable))
        }
      }
    }
  }

  func cancel() {
    queue.async {
      self.cancelled = true
      if self.continuation != nil {
        self.finish(.failure(CancellationError()))
      }
    }
  }

  private func complete(_ result: Result<SpeechOutput, Error>) {
    queue.async { self.finish(result) }
  }

  private func finish(_ result: Result<SpeechOutput, Error>) {
    guard !completed else { return }
    completed = true
    let continuation = self.continuation
    self.continuation = nil
    let connection = self.connection
    self.connection = nil
    timer?.cancel()
    timer = nil
    connection?.invalidate()
    continuation?.resume(with: result)
  }
}

private final class SpeechPcmRequest: @unchecked Sendable {
  private enum Reply {
    case accepted
    case output(PcmTranscriptionResult)
  }

  private let queue = DispatchQueue(label: "voiceweave.speech.pcm-request")
  private let connection: NSXPCConnection
  private var continuation: CheckedContinuation<Reply, Error>?
  private var requestId: UUID?
  private var timer: DispatchSourceTimer?
  private var stopTimer: DispatchSourceTimer?
  private var stopContinuation: CheckedContinuation<Bool, Never>?
  private var closed = false

  init() {
    connection = NSXPCConnection(serviceName: "com.voiceweave.voiceweave.SpeechWorker")
    connection.remoteObjectInterface = NSXPCInterface(with: SpeechWorkerProtocol.self)
    connection.interruptionHandler = { [weak self] in self?.fail(SpeechWorkerFailure.unavailable) }
    connection.invalidationHandler = { [weak self] in self?.fail(SpeechWorkerFailure.unavailable) }
    connection.resume()
  }

  func begin(
    model: TranscriptionModel, format: PcmFormatDescriptor,
    modelsBookmark: Data, inferenceLock: FileHandle
  ) async throws {
    let response = try await perform { proxy, complete in
      proxy.beginPcm(
        model: model.rawValue, encoding: format.encoding, sampleRate: Int64(format.sampleRateHz),
        channels: Int64(format.channels), interleaved: format.interleaved,
        modelsBookmark: modelsBookmark, inferenceLock: inferenceLock,
        personalUse: CaptureSafety.personalUseEnabled
      ) { message in
        if let message { complete(.failure(SpeechWorkerFailure.rejected(message))) }
        else { complete(.success(.accepted)) }
      }
    }
    guard case .accepted = response else { throw SpeechWorkerFailure.unavailable }
  }

  func append(_ chunk: PcmEncodedChunk) async throws {
    guard chunk.sequence >= 0, chunk.sequence < Int64.max, chunk.startFrame >= 0,
          chunk.frames > 0, chunk.startFrame <= Int64.max - Int64(chunk.frames),
          !chunk.bytes.isEmpty, chunk.bytes.count <= PcmChunkEncoder.maxChunkBytes else {
      throw SpeechWorkerFailure.rejected("The audio chunk is invalid. Keep the saved audio.")
    }
    let response = try await perform { proxy, complete in
      proxy.appendPcm(
        sequence: chunk.sequence, startFrame: chunk.startFrame,
        frames: Int64(chunk.frames), bytes: chunk.bytes
      ) { message in
        if let message { complete(.failure(SpeechWorkerFailure.rejected(message))) }
        else { complete(.success(.accepted)) }
      }
    }
    guard case .accepted = response else { throw SpeechWorkerFailure.unavailable }
  }

  func finish() async throws -> PcmTranscriptionResult {
    let response = try await perform { proxy, complete in
      proxy.finishPcm { text, duration, message, segmentsData in
        if let message {
          complete(.failure(SpeechWorkerFailure.rejected(message)))
        } else if let text, duration.isFinite, duration >= 0 {
          let (segments, estimated) = Self.decodeSegments(segmentsData)
          complete(
            .success(
              .output(
                PcmTranscriptionResult(
                  output: SpeechOutput(text: text, duration: duration, tokens: [], segments: segments),
                  timingsEstimated: estimated
                )
              )
            )
          )
        } else {
          complete(.failure(SpeechWorkerFailure.unavailable))
        }
      }
    }
    guard case .output(let result) = response else { throw SpeechWorkerFailure.unavailable }
    return result
  }

  /// Decodes the worker's `{"segments": [...], "estimated": Bool}` payload.
  /// Any malformed or missing payload degrades to no segments, marked
  /// estimated, rather than silently fabricating timing.
  private static func decodeSegments(_ data: Data?) -> ([SpeechSegment], Bool) {
    guard let data,
          let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let rawSegments = json["segments"] as? [[String: Any]] else {
      return ([], true)
    }
    let estimated = json["estimated"] as? Bool ?? true
    let segments = rawSegments.compactMap { entry -> SpeechSegment? in
      guard let text = entry["text"] as? String,
            let startMs = entry["startMs"] as? Int,
            let endMs = entry["endMs"] as? Int,
            startMs >= 0, endMs >= startMs else {
        return nil
      }
      return SpeechSegment(text: text, start: Double(startMs) / 1000, end: Double(endMs) / 1000)
    }
    return (segments, estimated)
  }

  func stopAndConfirm() async -> Bool {
    await withCheckedContinuation { continuation in
      queue.async { [self] in
        guard !self.closed, self.stopContinuation == nil else {
          continuation.resume(returning: false)
          return
        }
        self.stopContinuation = continuation
        let timer = DispatchSource.makeTimerSource(queue: self.queue)
        timer.schedule(deadline: .now() + .seconds(30))
        timer.setEventHandler { [weak self] in self?.finishStop(false) }
        self.stopTimer = timer
        timer.resume()
        guard let proxy = self.connection.remoteObjectProxyWithErrorHandler({ [weak self] _ in
          self?.fail(SpeechWorkerFailure.unavailable)
        }) as? SpeechWorkerProtocol else {
          self.finishStop(false)
          return
        }
        proxy.stopPcm { [weak self] confirmed in
          self?.queue.async { self?.finishStop(confirmed) }
        }
      }
    }
  }

  private func cancel() {
    queue.async { self.finishCurrent(.failure(CancellationError()), close: true) }
  }

  func close() async {
    await withCheckedContinuation { continuation in
      queue.async {
        self.finishCurrent(.failure(CancellationError()), close: true)
        continuation.resume()
      }
    }
  }

  private func perform(
    _ operation: @escaping (SpeechWorkerProtocol, @escaping (Result<Reply, Error>) -> Void) -> Void
  ) async throws -> Reply {
    try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        queue.async { [self] in
          guard !self.closed, self.continuation == nil else {
            continuation.resume(throwing: SpeechWorkerFailure.unavailable)
            return
          }
          let id = UUID()
          self.requestId = id
          self.continuation = continuation
          let timer = DispatchSource.makeTimerSource(queue: self.queue)
          timer.schedule(deadline: .now() + .seconds(300))
          timer.setEventHandler { [weak self] in
            self?.finishCurrent(.failure(SpeechWorkerFailure.timedOut), close: true)
          }
          self.timer = timer
          timer.resume()
          guard let proxy = self.connection.remoteObjectProxyWithErrorHandler({ [weak self] _ in
            self?.fail(SpeechWorkerFailure.unavailable)
          }) as? SpeechWorkerProtocol else {
            self.finishCurrent(.failure(SpeechWorkerFailure.unavailable), close: true)
            return
          }
          operation(proxy) { [weak self] result in self?.complete(result, id: id) }
        }
      }
    } onCancel: {
      self.cancel()
    }
  }

  private func complete(_ result: Result<Reply, Error>, id: UUID) {
    queue.async {
      guard self.requestId == id else { return }
      self.finishCurrent(result, close: false)
    }
  }

  private func fail(_ error: Error) {
    queue.async { self.finishCurrent(.failure(error), close: true) }
  }

  private func finishCurrent(_ result: Result<Reply, Error>, close: Bool) {
    let continuation = self.continuation
    self.continuation = nil
    requestId = nil
    timer?.cancel()
    timer = nil
    if close && !closed {
      closed = true
      connection.invalidate()
    }
    if close, let stop = stopContinuation {
      stopContinuation = nil
      stopTimer?.cancel()
      stopTimer = nil
      stop.resume(returning: false)
    }
    continuation?.resume(with: result)
  }

  private func finishStop(_ confirmed: Bool) {
    guard let stop = stopContinuation else { return }
    stopContinuation = nil
    stopTimer?.cancel()
    stopTimer = nil
    finishCurrent(.failure(CancellationError()), close: true)
    stop.resume(returning: confirmed)
  }
}
