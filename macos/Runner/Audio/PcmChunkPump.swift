import AVFoundation
import Foundation

enum PcmPumpFailure: Error, LocalizedError {
  case notAccepting
  case invalidBuffer(PcmEncodingFailure)
  case queueFull
  case storageUnconfirmed

  var errorDescription: String? {
    switch self {
    case .notAccepting:
      return "Audio intake has stopped."
    case .invalidBuffer(let error):
      return "\(error.localizedDescription) The latest buffer was not retained."
    case .queueFull:
      return "The audio writer fell behind. Stop capture; the latest buffer was not retained."
    case .storageUnconfirmed:
      return "Audio storage did not confirm a chunk. Inspect the asset before retrying."
    }
  }
}

struct PcmPumpOutcome {
  let acknowledgedNextSequence: Int64
  let acknowledgedNextFrame: Int64
  /// Raw audio retained for recovery; do not log it or assume it is unsaved.
  let unresolvedChunks: [PcmEncodedChunk]
  let unconfirmedSequence: Int64?
  let knownRejectedFrames: Int64
  let failure: PcmPumpFailure?
}

/// Buffers a bounded amount of PCM while sending one chunk at a time.
///
/// The writer must report success only after durable storage commits, then
/// release the chunk. A failed or timed-out write is ambiguous and must be
/// reconciled before retry. The owner must stop and drain the producer before
/// finish, and retain the pump until finish returns.
final class PcmChunkPump {
  typealias Writer = (PcmEncodedChunk, @escaping (Result<Void, Error>) -> Void) -> Void
  typealias Completion = (PcmPumpOutcome) -> Void

  private static let maxQueuedBytes = 512 * 1024 * 1024
  private static let maxQueuedChunks = 100_000
  private static let writeTimeoutSeconds = 300
  private let format: PcmFormatDescriptor
  private let writer: Writer
  private let onFailure: (PcmPumpFailure) -> Void
  private let callbackQueue: DispatchQueue
  private let queue = DispatchQueue(label: "voiceweave.audio.chunk-pump")
  private let writerQueue = DispatchQueue(label: "voiceweave.audio.chunk-writer")
  private let lock = NSLock()
  // Protected by lock, including the order in which work is submitted to queue.
  private var accepting = true
  private var nextSequence: Int64
  private var nextFrame: Int64
  private var queuedBytes = 0
  private var queuedChunks = 0
  private var rejectedFrames: Int64 = 0
  // Confined to queue.
  private var acknowledgedNextSequence: Int64
  private var acknowledgedNextFrame: Int64
  private var pending: [PcmEncodedChunk] = []
  private var inFlight: PcmEncodedChunk?
  private var timer: DispatchSourceTimer?
  private var failure: PcmPumpFailure?
  private var unconfirmedSequence: Int64?
  private var finishCallbacks: [Completion] = []
  private var finalOutcome: PcmPumpOutcome?

  init(
    format: PcmFormatDescriptor,
    nextSequence: Int64,
    nextFrame: Int64,
    callbackQueue: DispatchQueue = .main,
    writer: @escaping Writer,
    onFailure: @escaping (PcmPumpFailure) -> Void
  ) throws {
    guard nextSequence >= 0, nextFrame >= 0 else {
      throw PcmPumpFailure.invalidBuffer(.invalidRange)
    }
    self.format = format
    self.nextSequence = nextSequence
    self.nextFrame = nextFrame
    self.acknowledgedNextSequence = nextSequence
    self.acknowledgedNextFrame = nextFrame
    self.callbackQueue = callbackQueue
    self.writer = writer
    self.onFailure = onFailure
  }

  /// Called while the input buffer is valid. Stop capture on error; rejected
  /// audio is not retained.
  func enqueue(_ buffer: AVAudioPCMBuffer) throws {
    lock.lock()
    defer { lock.unlock() }
    guard accepting else {
      countRejectedWhileLocked(buffer.frameLength)
      throw PcmPumpFailure.notAccepting
    }
    guard nextSequence < Int64.max else {
      failWhileLocked(.invalidBuffer(.invalidRange), rejectedFrames: buffer.frameLength)
      throw PcmPumpFailure.invalidBuffer(.invalidRange)
    }
    let chunk: PcmEncodedChunk
    do {
      chunk = try PcmChunkEncoder.encode(
        buffer, format: format, sequence: nextSequence, startFrame: nextFrame
      )
    } catch let error as PcmEncodingFailure {
      failWhileLocked(.invalidBuffer(error), rejectedFrames: buffer.frameLength)
      throw PcmPumpFailure.invalidBuffer(error)
    } catch {
      failWhileLocked(.invalidBuffer(.incompleteBuffer), rejectedFrames: buffer.frameLength)
      throw PcmPumpFailure.invalidBuffer(.incompleteBuffer)
    }
    guard queuedBytes + chunk.bytes.count <= Self.maxQueuedBytes,
          queuedChunks < Self.maxQueuedChunks else {
      failWhileLocked(.queueFull, rejectedFrames: buffer.frameLength)
      throw PcmPumpFailure.queueFull
    }
    queuedBytes += chunk.bytes.count
    queuedChunks += 1
    nextSequence += 1
    nextFrame += Int64(chunk.frames)
    queue.async {
      self.pending.append(chunk)
      self.drain()
    }
  }

  /// Stops accepting input and returns acknowledged and unconfirmed data.
  func finish(_ completion: @escaping Completion) {
    lock.lock()
    accepting = false
    queue.async {
      if let outcome = self.finalOutcome {
        self.callbackQueue.async { completion(outcome) }
      } else {
        self.finishCallbacks.append(completion)
        self.drain()
      }
    }
    lock.unlock()
  }

  private func failWhileLocked(_ error: PcmPumpFailure, rejectedFrames: AVAudioFrameCount) {
    accepting = false
    countRejectedWhileLocked(rejectedFrames)
    queue.async {
      self.recordFailure(error)
      self.drain()
    }
  }

  private func countRejectedWhileLocked(_ frames: AVAudioFrameCount) {
    let (total, overflow) = rejectedFrames.addingReportingOverflow(Int64(frames))
    rejectedFrames = overflow ? Int64.max : total
  }

  private func recordFailure(_ error: PcmPumpFailure) {
    guard failure == nil else { return }
    failure = error
    callbackQueue.async { self.onFailure(error) }
  }

  private func drain() {
    guard finalOutcome == nil, inFlight == nil else { return }
    if unconfirmedSequence != nil || pending.isEmpty {
      finishIfRequested()
      return
    }
    let chunk = pending.removeFirst()
    inFlight = chunk
    let timer = DispatchSource.makeTimerSource(queue: queue)
    timer.schedule(deadline: .now() + .seconds(Self.writeTimeoutSeconds))
    timer.setEventHandler { [weak self] in self?.writeFinished(chunk, success: false) }
    self.timer = timer
    timer.resume()
    let writer = self.writer
    writerQueue.async { [weak self] in
      writer(chunk) { [weak self] result in
        self?.queue.async {
          self?.writeFinished(chunk, success: (try? result.get()) != nil)
        }
      }
    }
  }

  private func writeFinished(_ chunk: PcmEncodedChunk, success: Bool) {
    guard let active = inFlight, active.sequence == chunk.sequence else { return }
    timer?.cancel()
    timer = nil
    inFlight = nil
    guard success,
          chunk.sequence == acknowledgedNextSequence,
          chunk.startFrame == acknowledgedNextFrame else {
      lock.lock()
      accepting = false
      lock.unlock()
      pending.insert(chunk, at: 0)
      unconfirmedSequence = chunk.sequence
      recordFailure(.storageUnconfirmed)
      finishIfRequested()
      return
    }
    acknowledgedNextSequence += 1
    acknowledgedNextFrame += Int64(chunk.frames)
    lock.lock()
    queuedBytes -= chunk.bytes.count
    queuedChunks -= 1
    lock.unlock()
    drain()
  }

  private func finishIfRequested() {
    guard !finishCallbacks.isEmpty, inFlight == nil,
          pending.isEmpty || unconfirmedSequence != nil else { return }
    lock.lock()
    let rejected = rejectedFrames
    lock.unlock()
    let outcome = PcmPumpOutcome(
      acknowledgedNextSequence: acknowledgedNextSequence,
      acknowledgedNextFrame: acknowledgedNextFrame,
      unresolvedChunks: pending,
      unconfirmedSequence: unconfirmedSequence,
      knownRejectedFrames: rejected,
      failure: failure
    )
    finalOutcome = outcome
    let callbacks = finishCallbacks
    finishCallbacks.removeAll()
    for callback in callbacks {
      callbackQueue.async { callback(outcome) }
    }
  }
}
