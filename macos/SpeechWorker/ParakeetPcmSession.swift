import AVFoundation
import CoreML
import FluidAudio
import Foundation

enum PcmSpeechSessionFailure: Error, LocalizedError {
  case busy
  case closed
  case noAudio
  case bufferLimit
  case incompleteTranscript

  var errorDescription: String? {
    switch self {
    case .busy: return "Transcription is already processing audio."
    case .closed: return "This transcription session is closed. Start again from the saved audio."
    case .noAudio: return "No audio was supplied. Keep the saved asset and try again."
    case .bufferLimit: return "Audio processing fell behind. Keep the saved audio and retry."
    case .incompleteTranscript: return "Transcription was incomplete. Keep the saved audio and retry."
    }
  }
}

/// One local model and one ordered PCM stream. Its owner must hold the
/// inference lock, enforce the private-data gate and cancel on memory pressure.
actor ParakeetPcmSession: PcmTranscriptionSession {
  private let converter: PcmSpeechConverter
  private let manager: SlidingWindowAsrManager
  private var updates: AsyncThrowingStream<SlidingWindowTokenUpdate, Error>.AsyncIterator
  private let firstWindowSamples: Int
  private let subsequentWindowSamples: Int
  private let maxBufferedSamples: Int
  private let sourceRate: Double
  private var pending: [Float] = []
  private var firstWindow = true
  private var inputFrames: Int64 = 0
  // Merged per the revision's retainedTokenCount/stableTokenCount contract:
  // each update replaces the suffix after `retainedTokenCount` with its own
  // tokens. By the terminal update every token here is stable.
  private var tokenTimings: [TokenTiming] = []
  private var busy = false
  private var closed = false
  private var cleanupTask: Task<Void, Never>?

  init(format: PcmFormatDescriptor, modelURL: URL, source: AudioSource) async throws {
    try requireNormalMemoryPressure()
    try Task.checkCancellation()
    let converter = try PcmSpeechConverter(format: format)
    let config = SlidingWindowAsrConfig.default.applying(language: .english)
    // FluidAudio debug logging can include recognized text.
    AppLogger.minimumLevel = .fault
    AppLogger.mirrorsToConsole = false
    let manager = SlidingWindowAsrManager(config: config)
    do {
      let models = try AsrModels.loadLocal(
        from: modelURL, version: .ultra,
        configuration: MLModelConfigurationUtils.defaultConfiguration(computeUnits: .cpuAndNeuralEngine),
        encoderComputeUnits: .cpuAndNeuralEngine)
      try Task.checkCancellation()
      try requireNormalMemoryPressure()
      try await manager.loadModels(models)
      let updates = await manager.tokenUpdates
      try await manager.startStreaming(source: source)
      try Task.checkCancellation()
      let firstWindowSamples = Int((config.chunkSeconds + config.rightContextSeconds) * PcmSpeechConverter.outputRate)
      let subsequentWindowSamples = Int(config.chunkSeconds * PcmSpeechConverter.outputRate)
      let maximumChunkOutput =
        (PcmChunkEncoder.maxChunkBytes / 2) *
        Int(PcmSpeechConverter.outputRate) / PcmSpeechConverter.minimumInputRate +
        Int(PcmSpeechConverter.outputFrames)
      self.converter = converter
      self.manager = manager
      self.updates = updates.makeAsyncIterator()
      self.firstWindowSamples = firstWindowSamples
      self.subsequentWindowSamples = subsequentWindowSamples
      self.maxBufferedSamples = firstWindowSamples + maximumChunkOutput
      self.sourceRate = Double(format.sampleRateHz)
    } catch {
      await manager.cleanup()
      throw error
    }
  }

  func append(_ chunk: PcmEncodedChunk) async throws {
    guard !closed else { throw PcmSpeechSessionFailure.closed }
    guard !busy else { throw PcmSpeechSessionFailure.busy }
    busy = true
    defer { busy = false }
    do {
      try Task.checkCancellation()
      try requireNormalMemoryPressure()
      try converter.append(chunk) { try appendSamples($0) }
      inputFrames += Int64(chunk.frames)
      try await processFullWindows()
    } catch {
      closed = true
      await cleanup()
      throw error
    }
  }

  func finish() async throws -> SpeechOutput {
    guard !closed else { throw PcmSpeechSessionFailure.closed }
    guard !busy else { throw PcmSpeechSessionFailure.busy }
    busy = true
    defer { busy = false }
    do {
      guard inputFrames > 0 else { throw PcmSpeechSessionFailure.noAudio }
      try Task.checkCancellation()
      try requireNormalMemoryPressure()
      try converter.finish { try appendSamples($0) }
      try await processFullWindows()
      if !pending.isEmpty {
        let last = pending
        pending.removeAll(keepingCapacity: false)
        try await submit(last)
      }
      let text = try await manager.finish()
      var sawTerminal = false
      var iterator = updates
      while let update = try await iterator.next() {
        mergeTokenUpdate(update)
        if update.revision.isTerminal { sawTerminal = true }
      }
      updates = iterator
      guard sawTerminal else { throw PcmSpeechSessionFailure.incompleteTranscript }
      try Task.checkCancellation()
      try requireNormalMemoryPressure()
      closed = true
      await cleanup()
      return SpeechOutput(
        text: text, duration: Double(inputFrames) / sourceRate, tokens: [],
        segments: Self.buildSegments(from: tokenTimings)
      )
    } catch {
      closed = true
      await cleanup()
      throw error
    }
  }

  func cancel() async {
    closed = true
    await cleanup()
  }

  private func appendSamples(_ samples: UnsafeBufferPointer<Float>) throws {
    guard samples.allSatisfy(\.isFinite) else {
      throw PcmSpeechConversionFailure.conversionFailed
    }
    guard samples.count <= maxBufferedSamples - pending.count else {
      throw PcmSpeechSessionFailure.bufferLimit
    }
    pending.append(contentsOf: samples)
  }

  private func processFullWindows() async throws {
    var required = firstWindow ? firstWindowSamples : subsequentWindowSamples
    while pending.count >= required {
      let samples = Array(pending.prefix(required))
      pending.removeFirst(required)
      try await submit(samples)
      var iterator = updates
      guard let update = try await iterator.next(), !update.revision.isTerminal else {
        throw PcmSpeechSessionFailure.incompleteTranscript
      }
      updates = iterator
      mergeTokenUpdate(update)
      try Task.checkCancellation()
      try requireNormalMemoryPressure()
      guard !closed else { throw PcmSpeechSessionFailure.closed }
      firstWindow = false
      required = subsequentWindowSamples
    }
  }

  private func submit(_ samples: [Float]) async throws {
    guard let format = AVAudioFormat(
      commonFormat: .pcmFormatFloat32, sampleRate: PcmSpeechConverter.outputRate,
      channels: 1, interleaved: false
    ), let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)),
      let output = buffer.floatChannelData?[0] else {
      throw PcmSpeechSessionFailure.incompleteTranscript
    }
    buffer.frameLength = AVAudioFrameCount(samples.count)
    samples.withUnsafeBufferPointer { source in
      if let base = source.baseAddress { output.update(from: base, count: samples.count) }
    }
    await manager.streamAudio(buffer)
  }

  private func cleanup() async {
    if let cleanupTask {
      await cleanupTask.value
      return
    }
    let manager = self.manager
    let task = Task { await manager.cleanup() }
    cleanupTask = task
    await task.value
  }

  /// Applies one `SlidingWindowTokenUpdate`'s edit: truncate to the revision's
  /// retained prefix, then append its newly published tokens. By the terminal
  /// update every token is within `stableTokenCount` and this array is final.
  private func mergeTokenUpdate(_ update: SlidingWindowTokenUpdate) {
    tokenTimings = Array(tokenTimings.prefix(update.revision.retainedTokenCount)) + update.tokens
  }

  // A pause this long, or a sentence-ending token, starts a new segment; a
  // segment is also cut once it would otherwise grow past this span. Both
  // bound segment count together with maxSegments.
  private static let segmentPauseGapSeconds: TimeInterval = 0.6
  private static let maxSegmentSpanSeconds: TimeInterval = 30
  private static let maxSegments = 500

  /// Derives bounded, time-ordered segments from real decoder token timings
  /// (via FluidAudio's word aggregation). Returns `[]` when no usable timing
  /// exists so the caller can apply an explicitly estimated fallback instead
  /// of silently reporting untimed text as timed.
  private static func buildSegments(from tokenTimings: [TokenTiming]) -> [SpeechSegment] {
    let words = buildWordTimings(from: tokenTimings)
    guard !words.isEmpty else { return [] }
    var segments: [SpeechSegment] = []
    var bucket: [WordTiming] = []
    func flush() {
      guard let first = bucket.first, let last = bucket.last else { return }
      segments.append(
        SpeechSegment(
          text: bucket.map(\.word).joined(separator: " "), start: first.startTime, end: last.endTime
        )
      )
      bucket.removeAll(keepingCapacity: true)
    }
    for word in words {
      if let last = bucket.last {
        let gap = word.startTime - last.endTime
        let span = word.endTime - (bucket.first?.startTime ?? word.startTime)
        if gap >= segmentPauseGapSeconds || span >= maxSegmentSpanSeconds || endsSentence(last.word) {
          flush()
        }
      }
      bucket.append(word)
      if segments.count >= maxSegments { break }
    }
    if segments.count < maxSegments { flush() }
    return segments
  }

  private static func endsSentence(_ word: String) -> Bool {
    guard let last = word.last else { return false }
    return ".!?".contains(last)
  }
}

/// Offline speaker diarization of one PCM stream: who spoke when, as anonymous
/// speaker numbers. It reuses the transcription plumbing (same XPC calls,
/// inference lock, privacy gate and memory-pressure checks); the result is
/// returned as segments whose `text` is the speaker id ("S0", "S1", ...).
///
/// The speaker count is not capped; the clustering decides. The whole stream is
/// held as 16 kHz mono floats (about 3.8 MB per minute) until `finish`.
actor DiarizerPcmSession: PcmTranscriptionSession {
  private let converter: PcmSpeechConverter
  private let manager: OfflineDiarizerManager
  private var samples: [Float] = []
  private var inputFrames: Int64 = 0
  private let sourceRate: Double
  private var closed = false
  private static let maxSamples = 16_000 * 60 * 120  // two hours

  init(format: PcmFormatDescriptor, modelURL: URL) async throws {
    try requireNormalMemoryPressure()
    AppLogger.minimumLevel = .fault
    AppLogger.mirrorsToConsole = false
    let converter = try PcmSpeechConverter(format: format)
    let manager = OfflineDiarizerManager(config: .default)
    let models = try await OfflineDiarizerModels.load(from: modelURL)
    manager.initialize(models: models)
    self.converter = converter
    self.manager = manager
    self.sourceRate = Double(format.sampleRateHz)
  }

  func append(_ chunk: PcmEncodedChunk) async throws {
    guard !closed else { throw PcmSpeechSessionFailure.closed }
    try Task.checkCancellation()
    try requireNormalMemoryPressure()
    var added: [Float] = []
    try converter.append(chunk) { buffer in
      guard buffer.allSatisfy(\.isFinite) else { throw PcmSpeechConversionFailure.conversionFailed }
      added.append(contentsOf: buffer)
    }
    guard samples.count + added.count <= Self.maxSamples else { throw PcmSpeechSessionFailure.bufferLimit }
    samples.append(contentsOf: added)
    inputFrames += Int64(chunk.frames)
  }

  func finish() async throws -> SpeechOutput {
    guard !closed else { throw PcmSpeechSessionFailure.closed }
    defer { closed = true }
    guard inputFrames > 0 else { throw PcmSpeechSessionFailure.noAudio }
    var tail: [Float] = []
    try converter.finish { buffer in tail.append(contentsOf: buffer) }
    samples.append(contentsOf: tail)
    try Task.checkCancellation()
    try requireNormalMemoryPressure()
    let result = try await manager.process(audio: samples)
    try Task.checkCancellation()
    let segments = result.segments.map {
      SpeechSegment(text: $0.speakerId, start: Double($0.startTimeSeconds), end: Double($0.endTimeSeconds))
    }
    samples.removeAll(keepingCapacity: false)
    return SpeechOutput(
      text: "", duration: Double(inputFrames) / sourceRate, tokens: [], segments: segments
    )
  }

  func cancel() async {
    closed = true
    samples.removeAll(keepingCapacity: false)
  }
}
