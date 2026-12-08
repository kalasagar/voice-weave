import CoreFoundation
import FlutterMacOS
import Foundation

enum FlutterPcmWriteFailure: Error, LocalizedError {
  case invalidAsset
  case invalidChunk
  case unconfirmed

  var errorDescription: String? {
    switch self {
    case .invalidAsset:
      return "The audio asset ID is invalid."
    case .invalidChunk:
      return "The audio chunk range is invalid."
    case .unconfirmed:
      return "Audio storage did not confirm the chunk. Inspect the asset before retrying."
    }
  }
}

/// Sends one PCM chunk and accepts an acknowledgment only for that exact range.
final class FlutterPcmChunkWriter {
  private let assetId: String
  private let channel: FlutterMethodChannel

  init(assetId: String, messenger: FlutterBinaryMessenger) throws {
    guard assetId.utf8.count == 32, assetId.utf8.allSatisfy({
      (48...57).contains($0) || (97...102).contains($0)
    }) else {
      throw FlutterPcmWriteFailure.invalidAsset
    }
    self.assetId = assetId
    self.channel = FlutterMethodChannel(
      name: "voiceweave/audio/\(assetId)", binaryMessenger: messenger
    )
  }

  func write(_ chunk: PcmEncodedChunk, completion: @escaping (Result<Void, Error>) -> Void) {
    send(chunk, method: "appendChunk", completion: completion)
  }

  /// Confirms or commits a retained unconfirmed chunk without overwriting data.
  func reconcile(_ chunk: PcmEncodedChunk, completion: @escaping (Result<Void, Error>) -> Void) {
    send(chunk, method: "reconcileChunk", completion: completion)
  }

  private func send(
    _ chunk: PcmEncodedChunk, method: String,
    completion: @escaping (Result<Void, Error>) -> Void
  ) {
    guard chunk.sequence >= 0, chunk.sequence < Int64.max, chunk.startFrame >= 0,
          chunk.frames > 0, chunk.startFrame <= Int64.max - Int64(chunk.frames),
          !chunk.bytes.isEmpty, chunk.bytes.count <= PcmChunkEncoder.maxChunkBytes else {
      completion(.failure(FlutterPcmWriteFailure.invalidChunk))
      return
    }
    let expectedSequence = chunk.sequence + 1
    let expectedFrame = chunk.startFrame + Int64(chunk.frames)
    DispatchQueue.main.async {
      self.channel.invokeMethod(
        method,
        arguments: [
          "assetId": self.assetId,
          "sequence": chunk.sequence,
          "startFrame": chunk.startFrame,
          "frames": chunk.frames,
          "bytes": FlutterStandardTypedData(bytes: chunk.bytes),
        ]
      ) { result in
        guard let values = result as? [String: Any],
              Self.integer(values["nextSequence"]) == expectedSequence,
              Self.integer(values["frameCount"]) == expectedFrame else {
          completion(.failure(FlutterPcmWriteFailure.unconfirmed))
          return
        }
        completion(.success(()))
      }
    }
  }

  private static func integer(_ value: Any?) -> Int64? {
    guard let number = value as? NSNumber,
          CFGetTypeID(number) != CFBooleanGetTypeID() else {
      return nil
    }
    let type = String(cString: number.objCType)
    guard type != "f", type != "d" else { return nil }
    return number as? Int64
  }
}
