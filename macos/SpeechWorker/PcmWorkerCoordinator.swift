import Darwin
import Foundation

protocol PcmTranscriptionSession: Actor {
  func append(_ chunk: PcmEncodedChunk) async throws
  func finish() async throws -> SpeechOutput
  func cancel() async
}

enum PcmWorkerFailure: Error, LocalizedError {
  case unavailable
  case notVerified
  case unsupportedModel
  case invalidFormat
  case lockUnavailable
  case modelAccess
  case stopUnconfirmed

  var errorDescription: String? {
    switch self {
    case .unavailable: return "The speech session is unavailable. Keep the saved audio and retry."
    case .notVerified: return "This model is not yet verified for private audio. Choose another or wait."
    case .unsupportedModel: return "The selected model is not recognized. Choose an available model."
    case .invalidFormat: return "The saved audio format is invalid. Keep the asset for recovery."
    case .lockUnavailable: return "Another inference may be running. Wait before retrying."
    case .modelAccess: return "The selected local model is unavailable. Check its files and retry."
    case .stopUnconfirmed: return "Speech cleanup was not confirmed. Wait before retrying."
    }
  }
}

/// One XPC connection owns one session and its scoped model access and lock.
actor PcmWorkerCoordinator {
  private enum Phase { case idle, starting, active, processing, finished, invalidated }
  private var phase = Phase.idle
  private var invalidated = false
  private var session: (any PcmTranscriptionSession)?
  private var modelURL: URL?
  private var inferenceLock: FileHandle?
  private var lockAcquired = false
  private var cleanupTask: Task<Bool, Never>?

  func begin(
    model: String, encoding: String, sampleRate: Int64, channels: Int64,
    interleaved: Bool, modelsBookmark: Data, inferenceLock: FileHandle
  ) async throws {
    guard CaptureSafety.privateCaptureVerified, CaptureSafety.privateTranscriptionVerified,
          CaptureSafety.transcriptionModelIsVerified(model) else {
      throw PcmWorkerFailure.notVerified
    }
    guard phase == .idle, !invalidated else { throw PcmWorkerFailure.unavailable }
    guard let selectedModel = TranscriptionModel(rawValue: model) else {
      throw PcmWorkerFailure.unsupportedModel
    }
    guard sampleRate > 0, sampleRate <= Int64(Int.max),
          channels >= 1, channels <= Int64(PcmChunkEncoder.maxChannels) else {
      throw PcmWorkerFailure.invalidFormat
    }
    phase = .starting
    self.inferenceLock = inferenceLock
    var candidate: (any PcmTranscriptionSession)?
    do {
      try Task.checkCancellation()
      try requireNormalMemoryPressure()
      guard flock(inferenceLock.fileDescriptor, LOCK_EX | LOCK_NB) == 0 else {
        throw PcmWorkerFailure.lockUnavailable
      }
      lockAcquired = true
      // The app passes the models folder path; the worker's read-only sandbox exception covers
      // only this folder, and the checks below reject anything outside it.
      guard let path = String(data: modelsBookmark, encoding: .utf8), !path.isEmpty,
            let home = getpwuid(getuid()).map({ String(cString: $0.pointee.pw_dir) }) else {
        throw PcmWorkerFailure.modelAccess
      }
      let allowedRoot = home + "/Library/Application Support/VoiceWeave/models/"
      let url = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
      guard url.isFileURL, url.lastPathComponent == model,
            (url.path + "/").hasPrefix(allowedRoot),
            FileManager.default.isReadableFile(atPath: url.path) else {
        throw PcmWorkerFailure.modelAccess
      }
      modelURL = url
      let format = PcmFormatDescriptor(
        encoding: encoding, sampleRateHz: Int(sampleRate), channels: Int(channels),
        interleaved: interleaved
      )
      switch selectedModel {
      case .parakeetUltra:
        candidate = try await ParakeetPcmSession(format: format, modelURL: url, source: .microphone)
      case .whisperKitVaani:
        candidate = try WhisperPcmSession(format: format, modelURL: url)
      case .speakerDiarizer:
        candidate = try await DiarizerPcmSession(format: format, modelURL: url)
      }
      try Task.checkCancellation()
      guard !invalidated else { throw CancellationError() }
      session = candidate
      candidate = nil
      phase = .active
    } catch {
      if let candidate { await candidate.cancel() }
      phase = .invalidated
      guard await cleanup() else { throw PcmWorkerFailure.stopUnconfirmed }
      throw error
    }
  }

  func append(_ chunk: PcmEncodedChunk) async throws {
    guard phase == .active, !invalidated, let session else { throw PcmWorkerFailure.unavailable }
    phase = .processing
    do {
      try await session.append(chunk)
      try Task.checkCancellation()
      guard !invalidated else { throw CancellationError() }
      phase = .active
    } catch {
      phase = .invalidated
      guard await cleanup() else { throw PcmWorkerFailure.stopUnconfirmed }
      throw error
    }
  }

  func finish() async throws -> SpeechOutput {
    guard phase == .active, !invalidated, let session else { throw PcmWorkerFailure.unavailable }
    phase = .processing
    do {
      let output = try await session.finish()
      try Task.checkCancellation()
      guard !invalidated else { throw CancellationError() }
      phase = .finished
      guard await cleanup() else { throw PcmWorkerFailure.stopUnconfirmed }
      return output
    } catch {
      phase = .invalidated
      guard await cleanup() else { throw PcmWorkerFailure.stopUnconfirmed }
      throw error
    }
  }

  func invalidate() async {
    invalidated = true
    // The in-flight initializer owns its partially loaded model and will clean
    // it up before releasing the inference lock.
    if phase == .starting { return }
    phase = .invalidated
    _ = await cleanup()
  }

  /// Confirms teardown only after any in-flight initializer has returned.
  func stopAndConfirm() async -> Bool {
    invalidated = true
    guard phase != .starting else { return false }
    phase = .invalidated
    return await cleanup()
  }

  private func cleanup() async -> Bool {
    if let cleanupTask { return await cleanupTask.value }
    let session = self.session
    let modelURL = self.modelURL
    let handle = self.inferenceLock
    let acquired = self.lockAcquired
    self.session = nil
    self.modelURL = nil
    self.inferenceLock = nil
    self.lockAcquired = false
    let task = Task {
      if let session { await session.cancel() }
      modelURL?.stopAccessingSecurityScopedResource()
      var confirmed = true
      if let handle {
        if acquired && flock(handle.fileDescriptor, LOCK_UN) != 0 { confirmed = false }
        do { try handle.close() } catch { confirmed = false }
      }
      return confirmed
    }
    cleanupTask = task
    return await task.value
  }
}
