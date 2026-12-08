import AVFoundation
import CryptoKit
import Foundation
import WhisperKit

enum TranscriptionModel: String {
  case parakeetUltra = "parakeet-ultra"
  case whisperKitVaani = "whisperkit-vaani"
  /// Speaker diarization; not a transcription model, but it travels the same worker path.
  case speakerDiarizer = "speaker-diarizer"
}

actor SpeechCoordinator {
  static let publicSampleReadLimit = 329_019
  private let parakeet = ParakeetService()
  private var busy = false

  static func isApprovedPublicSample(_ data: Data) -> Bool {
    data.count == publicSampleReadLimit - 1
      && SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined()
        == "0be02da431e9c02bb8b1cb9445c2a8577b9b0f0d42a766a5d3621b0e294f3786"
  }

  func transcribe(model: TranscriptionModel, audioURL: URL, modelsRoot: URL) async throws -> SpeechOutput {
    guard !busy else { throw SpeechFailure.busy }
    busy = true
    defer { busy = false }
    try Task.checkCancellation()
    try requireNormalMemoryPressure()
    // Recheck the snapshot here so another caller cannot bypass the UI's gate.
    try requireApprovedPublicSample(audioURL)
    try Task.checkCancellation()

    switch model {
    case .parakeetUltra:
      return try await parakeet.transcribe(
        audioURL: audioURL, modelURL: modelsRoot.appendingPathComponent("parakeet-ultra")
      )
    case .whisperKitVaani:
      return try await transcribeWhisper(
        audioURL: audioURL, modelRoot: modelsRoot.appendingPathComponent("whisperkit-vaani")
      )
    case .speakerDiarizer:
      throw SpeechFailure.modelUnavailable
    }
  }

  private func requireApprovedPublicSample(_ audioURL: URL) throws {
    guard audioURL.isFileURL,
          let handle = try? FileHandle(forReadingFrom: audioURL) else {
      throw SpeechFailure.publicSampleRequired
    }
    defer { try? handle.close() }
    guard let data = try? handle.read(upToCount: Self.publicSampleReadLimit),
          Self.isApprovedPublicSample(data) else {
      throw SpeechFailure.publicSampleRequired
    }
  }

  private func transcribeWhisper(audioURL: URL, modelRoot: URL) async throws -> SpeechOutput {
    let model = modelRoot.appendingPathComponent("model", isDirectory: true)
    let tokenizer = modelRoot.appendingPathComponent("tokenizer", isDirectory: true)
    guard audioURL.isFileURL, FileManager.default.fileExists(atPath: audioURL.path) else {
      throw SpeechFailure.audioUnavailable
    }
    guard FileManager.default.fileExists(atPath: model.path),
          FileManager.default.fileExists(atPath: tokenizer.appendingPathComponent("tokenizer.json").path) else {
      throw SpeechFailure.modelUnavailable
    }
    let file = try AVAudioFile(forReading: audioURL)
    let duration = Double(file.length) / file.processingFormat.sampleRate
    // Longer repeated speech was dropped in public checks; do not silently return partial text.
    guard duration <= 30 else { throw SpeechFailure.windowCoverageUnverified }
    let config = WhisperKitConfig(
      modelFolder: model.path, tokenizerFolder: tokenizer, verbose: false,
      prewarm: false, load: false, download: false
    )
    let engine = try await WhisperKit(config)
    do {
      // Prewarming releases each component before the next to reduce peak memory.
      try await engine.prewarmModels()
      try Task.checkCancellation()
      try requireNormalMemoryPressure()
      try await engine.loadModels()
      try Task.checkCancellation()
      try requireNormalMemoryPressure()
      let input = AudioInputOptions(audioLoadingMode: .incremental(chunkDurationSeconds: 30, maxBufferedChunks: 1))
      let options = DecodingOptions(language: "en", concurrentWorkerCount: 1)
      let results = try await engine.transcribe(audioPath: audioURL.path, audioInputOptions: input, decodeOptions: options)
      try Task.checkCancellation()
      try requireNormalMemoryPressure()
      let segments = results.flatMap(\.segments).map {
        SpeechSegment(text: $0.text, start: Double($0.start), end: Double($0.end))
      }
      let text = results.map(\.text).joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
      await engine.unloadModels()
      return SpeechOutput(text: text, duration: duration, tokens: [], segments: segments)
    } catch {
      await engine.unloadModels()
      throw error
    }
  }
}
