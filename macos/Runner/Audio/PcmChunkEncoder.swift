import AVFoundation
import Foundation

struct PcmFormatDescriptor: Equatable, Sendable {
  let encoding: String
  let sampleRateHz: Int
  let channels: Int
  let interleaved: Bool
}

struct PcmEncodedChunk: Sendable {
  let sequence: Int64
  let startFrame: Int64
  let frames: Int
  let bytes: Data
}

enum PcmEncodingFailure: Error, LocalizedError {
  case unsupportedFormat
  case formatChanged
  case invalidRange
  case chunkTooLarge
  case incompleteBuffer

  var errorDescription: String? {
    switch self {
    case .unsupportedFormat:
      return "This audio format is not supported. Choose a compatible input device."
    case .formatChanged:
      return "The audio format changed. Stop and start a new capture."
    case .invalidRange:
      return "The audio frame range is invalid. Keep any audio already saved."
    case .chunkTooLarge:
      return "An audio buffer is too large. Stop and keep the saved audio."
    case .incompleteBuffer:
      return "An audio buffer is incomplete. Stop and keep the saved audio."
    }
  }
}

enum PcmChunkEncoder {
  // This bound must match the encrypted store until the bridge negotiates it.
  static let maxChunkBytes = 256 * 1024
  static let maxChannels = 32

  static func describe(_ format: AVAudioFormat) throws -> PcmFormatDescriptor {
    let stream = format.streamDescription.pointee
    let rate = format.sampleRate
    let channels = Int(format.channelCount)
    guard rate.isFinite, rate > 0, rate.rounded(.towardZero) == rate,
          rate < Double(Int64.max), channels >= 1, channels <= maxChannels,
          stream.mFormatID == kAudioFormatLinearPCM,
          stream.mFormatFlags & kAudioFormatFlagIsBigEndian == 0 else {
      throw PcmEncodingFailure.unsupportedFormat
    }

    let encoding: String
    let bytesPerSample: Int
    switch format.commonFormat {
    case .pcmFormatInt16:
      encoding = "signed16LittleEndian"
      bytesPerSample = 2
    case .pcmFormatFloat32:
      encoding = "float32LittleEndian"
      bytesPerSample = 4
    default:
      throw PcmEncodingFailure.unsupportedFormat
    }
    let bytesPerFrame = bytesPerSample * (format.isInterleaved ? channels : 1)
    guard stream.mBitsPerChannel == UInt32(bytesPerSample * 8),
          stream.mBytesPerFrame == UInt32(bytesPerFrame) else {
      throw PcmEncodingFailure.unsupportedFormat
    }
    return PcmFormatDescriptor(
      encoding: encoding,
      sampleRateHz: Int(rate),
      channels: channels,
      interleaved: format.isInterleaved
    )
  }

  /// Copies exactly the valid frames; planar channels are stored in channel order.
  /// The caller must not mutate the buffer until this method returns.
  static func encode(
    _ buffer: AVAudioPCMBuffer,
    format expected: PcmFormatDescriptor,
    sequence: Int64,
    startFrame: Int64
  ) throws -> PcmEncodedChunk {
    let actual = try describe(buffer.format)
    guard actual == expected else { throw PcmEncodingFailure.formatChanged }
    let frames = Int(buffer.frameLength)
    guard sequence >= 0, startFrame >= 0, frames > 0,
          startFrame <= Int64.max - Int64(frames) else {
      throw PcmEncodingFailure.invalidRange
    }
    let bytesPerSample = actual.encoding == "signed16LittleEndian" ? 2 : 4
    let totalBytes = frames * actual.channels * bytesPerSample
    guard totalBytes <= maxChunkBytes else { throw PcmEncodingFailure.chunkTooLarge }
    let source = UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList)
    let expectedBuffers = actual.interleaved ? 1 : actual.channels
    let bytesPerBuffer = frames * bytesPerSample * (actual.interleaved ? actual.channels : 1)
    guard source.count == expectedBuffers else { throw PcmEncodingFailure.incompleteBuffer }
    for channel in source {
      guard channel.mData != nil, Int(channel.mDataByteSize) >= bytesPerBuffer else {
        throw PcmEncodingFailure.incompleteBuffer
      }
    }
    var data = Data(count: totalBytes)
    try data.withUnsafeMutableBytes { destination in
      guard let base = destination.baseAddress else {
        throw PcmEncodingFailure.incompleteBuffer
      }
      for index in 0..<source.count {
        memcpy(base.advanced(by: index * bytesPerBuffer), source[index].mData!, bytesPerBuffer)
      }
    }
    return PcmEncodedChunk(sequence: sequence, startFrame: startFrame, frames: frames, bytes: data)
  }
}

enum PcmChunkDecoder {
  /// Reconstructs one bounded chunk without writing an audio file.
  static func decode(_ chunk: PcmEncodedChunk, format: PcmFormatDescriptor) throws -> AVAudioPCMBuffer {
    let commonFormat: AVAudioCommonFormat
    let bytesPerSample: Int
    switch format.encoding {
    case "signed16LittleEndian":
      commonFormat = .pcmFormatInt16
      bytesPerSample = 2
    case "float32LittleEndian":
      commonFormat = .pcmFormatFloat32
      bytesPerSample = 4
    default:
      throw PcmEncodingFailure.unsupportedFormat
    }
    guard format.sampleRateHz > 0, Double(format.sampleRateHz) < Double(Int64.max),
          format.channels >= 1, format.channels <= PcmChunkEncoder.maxChannels,
          chunk.sequence >= 0, chunk.sequence < Int64.max,
          chunk.startFrame >= 0, chunk.frames > 0,
          chunk.startFrame <= Int64.max - Int64(chunk.frames) else {
      throw PcmEncodingFailure.invalidRange
    }
    let bytesPerFrame = bytesPerSample * format.channels
    guard chunk.frames <= PcmChunkEncoder.maxChunkBytes / bytesPerFrame else {
      throw PcmEncodingFailure.chunkTooLarge
    }
    guard chunk.bytes.count == chunk.frames * bytesPerFrame else {
      throw PcmEncodingFailure.incompleteBuffer
    }
    guard let nativeFormat = AVAudioFormat(
      commonFormat: commonFormat, sampleRate: Double(format.sampleRateHz),
      channels: AVAudioChannelCount(format.channels), interleaved: format.interleaved
    ), try PcmChunkEncoder.describe(nativeFormat) == format,
      let buffer = AVAudioPCMBuffer(pcmFormat: nativeFormat, frameCapacity: AVAudioFrameCount(chunk.frames))
    else {
      throw PcmEncodingFailure.unsupportedFormat
    }
    buffer.frameLength = AVAudioFrameCount(chunk.frames)
    let destination = UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList)
    let expectedBuffers = format.interleaved ? 1 : format.channels
    let bytesPerBuffer = chunk.bytes.count / expectedBuffers
    guard destination.count == expectedBuffers else { throw PcmEncodingFailure.incompleteBuffer }
    for channel in destination {
      guard channel.mData != nil, Int(channel.mDataByteSize) >= bytesPerBuffer else {
        throw PcmEncodingFailure.incompleteBuffer
      }
    }
    try chunk.bytes.withUnsafeBytes { source in
      guard let base = source.baseAddress else { throw PcmEncodingFailure.incompleteBuffer }
      for index in 0..<destination.count {
        memcpy(destination[index].mData!, base.advanced(by: index * bytesPerBuffer), bytesPerBuffer)
      }
    }
    return buffer
  }
}
