import AVFoundation
import Foundation

enum PcmSpeechConversionFailure: Error, LocalizedError {
  case invalidState
  case discontinuity
  case unsupportedFormat
  case conversionFailed

  var errorDescription: String? {
    switch self {
    case .invalidState:
      return "Audio conversion is no longer active. Keep the saved audio and retry."
    case .discontinuity:
      return "Audio chunks are missing or out of order. Keep the saved audio for recovery."
    case .unsupportedFormat:
      return "Speech input needs a supported PCM format at 8 kHz or higher. Keep the audio and choose a supported input."
    case .conversionFailed:
      return "Audio conversion failed. Keep the saved audio and retry."
    }
  }
}

/// Converts ordered PCM chunks to 16-kHz mono speech samples without files.
/// One owner calls this serially; emitted pointers are valid only during the callback.
final class PcmSpeechConverter {
  static let outputRate = 16_000.0
  static let outputFrames: AVAudioFrameCount = 4096
  static let minimumInputRate = 8_000
  private let descriptor: PcmFormatDescriptor
  private let converter: AVAudioConverter
  private let output: AVAudioPCMBuffer
  private var nextSequence: Int64 = 0
  private var nextFrame: Int64 = 0
  private var closed = false

  init(format: PcmFormatDescriptor) throws {
    guard format.sampleRateHz >= Self.minimumInputRate else {
      throw PcmSpeechConversionFailure.unsupportedFormat
    }
    let common: AVAudioCommonFormat
    switch format.encoding {
    case "signed16LittleEndian": common = .pcmFormatInt16
    case "float32LittleEndian": common = .pcmFormatFloat32
    default: throw PcmSpeechConversionFailure.unsupportedFormat
    }
    guard format.channels >= 1, format.channels <= PcmChunkEncoder.maxChannels,
          Double(format.sampleRateHz) < Double(Int64.max),
          let inputFormat = AVAudioFormat(
            commonFormat: common, sampleRate: Double(format.sampleRateHz),
            channels: AVAudioChannelCount(format.channels), interleaved: format.interleaved
          ),
          try PcmChunkEncoder.describe(inputFormat) == format,
          inputFormat.streamDescription.pointee.mFramesPerPacket == 1,
          let outputFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32, sampleRate: Self.outputRate,
            channels: 1, interleaved: false
          ),
          let converter = AVAudioConverter(from: inputFormat, to: outputFormat),
          let output = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: Self.outputFrames) else {
      throw PcmSpeechConversionFailure.unsupportedFormat
    }
    self.descriptor = format
    self.converter = converter
    self.output = output
  }

  func append(
    _ chunk: PcmEncodedChunk, emit: (UnsafeBufferPointer<Float>) throws -> Void
  ) throws {
    guard !closed else { throw PcmSpeechConversionFailure.invalidState }
    guard chunk.sequence == nextSequence, chunk.startFrame == nextFrame else {
      closed = true
      throw PcmSpeechConversionFailure.discontinuity
    }
    do {
      let input = try PcmChunkDecoder.decode(chunk, format: descriptor)
      try convert(input, endOfStream: false, emit: emit)
      nextSequence += 1
      nextFrame += Int64(chunk.frames)
    } catch {
      closed = true
      throw error
    }
  }

  func finish(emit: (UnsafeBufferPointer<Float>) throws -> Void) throws {
    guard !closed else { throw PcmSpeechConversionFailure.invalidState }
    closed = true
    try convert(nil, endOfStream: true, emit: emit)
  }

  private func convert(
    _ input: AVAudioPCMBuffer?, endOfStream: Bool,
    emit: (UnsafeBufferPointer<Float>) throws -> Void
  ) throws {
    var offset: AVAudioFrameCount = 0
    var inputFailure = false
    let source = input.map { UnsafeMutableAudioBufferListPointer($0.mutableAudioBufferList) }
    let bytesPerFrame = input.map { Int($0.format.streamDescription.pointee.mBytesPerFrame) } ?? 0
    let inputBlock: AVAudioConverterInputBlock = { requested, status in
      guard let input, let source, offset < input.frameLength else {
        status.pointee = endOfStream ? .endOfStream : .noDataNow
        return nil
      }
      let count = min(requested, input.frameLength - offset)
      guard count > 0, let slice = AVAudioPCMBuffer(pcmFormat: input.format, frameCapacity: count) else {
        inputFailure = true
        status.pointee = .noDataNow
        return nil
      }
      slice.frameLength = count
      let destination = UnsafeMutableAudioBufferListPointer(slice.mutableAudioBufferList)
      guard destination.count == source.count else {
        inputFailure = true
        status.pointee = .noDataNow
        return nil
      }
      let byteCount = Int(count) * bytesPerFrame
      let endOffset = (Int(offset) + Int(count)) * bytesPerFrame
      for index in 0..<source.count {
        guard let from = source[index].mData, let to = destination[index].mData,
              Int(source[index].mDataByteSize) >= endOffset,
              Int(destination[index].mDataByteSize) >= byteCount else {
          inputFailure = true
          status.pointee = .noDataNow
          return nil
        }
        memcpy(to, from.advanced(by: Int(offset) * bytesPerFrame), byteCount)
      }
      offset += count
      status.pointee = .haveData
      return slice
    }

    while true {
      let previousOffset = offset
      output.frameLength = 0
      var error: NSError?
      let status = converter.convert(to: output, error: &error, withInputFrom: inputBlock)
      guard !inputFailure, status != .error, error == nil else {
        throw PcmSpeechConversionFailure.conversionFailed
      }
      if output.frameLength > 0 {
        guard let samples = output.floatChannelData?[0] else {
          throw PcmSpeechConversionFailure.conversionFailed
        }
        try emit(UnsafeBufferPointer(start: samples, count: Int(output.frameLength)))
      }
      switch status {
      case .inputRanDry:
        guard !endOfStream, input == nil || offset == input?.frameLength else {
          throw PcmSpeechConversionFailure.conversionFailed
        }
        return
      case .endOfStream:
        guard endOfStream else { throw PcmSpeechConversionFailure.conversionFailed }
        return
      case .haveData:
        guard output.frameLength > 0 || offset > previousOffset else {
          throw PcmSpeechConversionFailure.conversionFailed
        }
      case .error:
        throw PcmSpeechConversionFailure.conversionFailed
      @unknown default:
        throw PcmSpeechConversionFailure.conversionFailed
      }
    }
  }
}
