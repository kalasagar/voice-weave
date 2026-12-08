import Foundation
import WhisperKit

/// One bounded WhisperKit job. The owner holds the inference lock and gates
/// private input; over-30-second audio is rejected rather than silently truncated.
actor WhisperPcmSession: PcmTranscriptionSession {
  private static let maximumSamples = 30 * Int(PcmSpeechConverter.outputRate)
  private let converter: PcmSpeechConverter
  private let modelURL: URL
  private let sourceRate: Double
  private var samples: [Float] = []
  private var inputFrames: Int64 = 0
  private var closed = false
  private var finishing = false
  private var finishWaiters: [CheckedContinuation<Void, Never>] = []

  init(format: PcmFormatDescriptor, modelURL: URL) throws {
    self.converter = try PcmSpeechConverter(format: format)
    self.modelURL = modelURL
    self.sourceRate = Double(format.sampleRateHz)
  }

  func append(_ chunk: PcmEncodedChunk) async throws {
    guard !closed, !finishing else { throw PcmSpeechSessionFailure.closed }
    do {
      try Task.checkCancellation()
      try requireNormalMemoryPressure()
      guard chunk.frames > 0, inputFrames <= Int64.max - Int64(chunk.frames),
            Double(inputFrames + Int64(chunk.frames)) / sourceRate <= 30 else {
        throw SpeechFailure.windowCoverageUnverified
      }
      try converter.append(chunk) { try appendSamples($0) }
      inputFrames += Int64(chunk.frames)
    } catch {
      closed = true
      samples.removeAll(keepingCapacity: false)
      throw error
    }
  }

  func finish() async throws -> SpeechOutput {
    guard !closed, !finishing else { throw PcmSpeechSessionFailure.closed }
    finishing = true
    defer {
      finishing = false
      let waiters = finishWaiters
      finishWaiters.removeAll()
      waiters.forEach { $0.resume() }
    }
    var engine: WhisperKit?
    do {
      guard inputFrames > 0 else { throw PcmSpeechSessionFailure.noAudio }
      try Task.checkCancellation()
      try requireNormalMemoryPressure()
      try converter.finish { try appendSamples($0) }
      let model = modelURL.appendingPathComponent("model", isDirectory: true)
      let tokenizer = modelURL.appendingPathComponent("tokenizer", isDirectory: true)
      guard FileManager.default.fileExists(atPath: model.path),
            FileManager.default.fileExists(atPath: tokenizer.appendingPathComponent("tokenizer.json").path) else {
        throw SpeechFailure.modelUnavailable
      }
      let config = WhisperKitConfig(
        modelFolder: model.path, tokenizerFolder: tokenizer, verbose: false,
        prewarm: false, load: false, download: false
      )
      let loaded = try await WhisperKit(config)
      engine = loaded
      try Task.checkCancellation()
      guard !closed else { throw CancellationError() }
      try await loaded.prewarmModels()
      try Task.checkCancellation()
      try requireNormalMemoryPressure()
      guard !closed else { throw CancellationError() }
      try await loaded.loadModels()
      try Task.checkCancellation()
      try requireNormalMemoryPressure()
      guard !closed else { throw CancellationError() }
      let options = DecodingOptions(language: "en", concurrentWorkerCount: 1)
      let results = try await loaded.transcribe(audioArray: samples, decodeOptions: options)
      try Task.checkCancellation()
      try requireNormalMemoryPressure()
      guard !closed else { throw CancellationError() }
      let text = results.map(\.text).joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
      await loaded.unloadModels()
      engine = nil
      closed = true
      samples.removeAll(keepingCapacity: false)
      return SpeechOutput(text: text, duration: Double(inputFrames) / sourceRate, tokens: [], segments: [])
    } catch {
      if let engine { await engine.unloadModels() }
      closed = true
      samples.removeAll(keepingCapacity: false)
      throw error
    }
  }

  func cancel() async {
    closed = true
    if finishing {
      await withCheckedContinuation { finishWaiters.append($0) }
    } else {
      samples.removeAll(keepingCapacity: false)
    }
  }

  private func appendSamples(_ input: UnsafeBufferPointer<Float>) throws {
    guard input.allSatisfy(\.isFinite) else { throw PcmSpeechConversionFailure.conversionFailed }
    guard input.count <= Self.maximumSamples - samples.count else {
      throw SpeechFailure.windowCoverageUnverified
    }
    samples.append(contentsOf: input)
  }
}
