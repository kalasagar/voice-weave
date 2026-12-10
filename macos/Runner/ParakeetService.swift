import Darwin
import CoreML
import FluidAudio
import Foundation

struct SpeechToken: Sendable {
  let text: String
  let start: Double
  let end: Double
}

struct SpeechSegment: Sendable {
  let text: String
  let start: Double
  let end: Double
}

struct SpeechOutput: Sendable {
  let text: String
  let duration: Double
  let tokens: [SpeechToken]
  let segments: [SpeechSegment]
}

enum SpeechFailure: Error {
  case busy
  case audioUnavailable
  case modelUnavailable
  case publicSampleRequired
  case windowCoverageUnverified
  case pressureUnavailable
  case memoryPressure
}

actor ParakeetService {
  private var busy = false

  func transcribe(audioURL: URL, modelURL: URL) async throws -> SpeechOutput {
    guard !busy else { throw SpeechFailure.busy }
    busy = true
    defer { busy = false }

    guard audioURL.isFileURL, FileManager.default.fileExists(atPath: audioURL.path) else {
      throw SpeechFailure.audioUnavailable
    }
    var isDirectory: ObjCBool = false
    guard modelURL.isFileURL,
          FileManager.default.fileExists(atPath: modelURL.path, isDirectory: &isDirectory),
          isDirectory.boolValue else {
      throw SpeechFailure.modelUnavailable
    }
    try requireNormalMemoryPressure()
    try Task.checkCancellation()

    // FluidAudio's default debug logger can contain recognized text.
    AppLogger.minimumLevel = .fault
    AppLogger.mirrorsToConsole = false
    let models = try AsrModels.loadLocal(
        from: modelURL, version: .ultra,
        configuration: MLModelConfigurationUtils.defaultConfiguration(computeUnits: .cpuAndNeuralEngine),
        encoderComputeUnits: .cpuAndNeuralEngine)
    let manager = AsrManager(config: ASRConfig(parallelChunkConcurrency: 1), models: models)
    do {
      try Task.checkCancellation()
      try requireNormalMemoryPressure()
      var state = try TdtDecoderState(decoderLayers: await manager.decoderLayerCount)
      let output = try await manager.transcribe(audioURL, decoderState: &state, language: .english)
      try Task.checkCancellation()
      try requireNormalMemoryPressure()
      let tokens = (output.tokenTimings ?? []).map {
        SpeechToken(text: $0.token, start: $0.startTime, end: $0.endTime)
      }
      await manager.cleanup()
      return SpeechOutput(text: output.text, duration: output.duration, tokens: tokens, segments: [])
    } catch {
      await manager.cleanup()
      throw error
    }
  }

}

func requireNormalMemoryPressure() throws {
  var level: UInt32 = 0
  var size = MemoryLayout<UInt32>.size
  guard sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0) == 0,
        size == MemoryLayout<UInt32>.size else {
    throw SpeechFailure.pressureUnavailable
  }
  // This sysctl returns dispatch flags: 1=normal, 2=warning, 4=critical.
  // Warning is accepted; only critical stops work.
  guard level <= 2 else { throw SpeechFailure.memoryPressure }
}
