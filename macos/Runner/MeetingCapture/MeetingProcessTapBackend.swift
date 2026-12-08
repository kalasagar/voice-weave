import AVFoundation
import CoreAudio
import Darwin

/// CoreAudio process tap scoped to one process, macOS 14.2+.
///
/// The tap is created `.unmuted` so the user keeps hearing the application, and it is
/// private so no other process can see the tap or its aggregate device.
@available(macOS 14.2, *)
final class MeetingProcessTapBackend: MeetingAudioBackend {
  private var tapID = AudioObjectID(kAudioObjectUnknown)
  private var aggregateID = AudioObjectID(kAudioObjectUnknown)
  private var ioProcID: AudioDeviceIOProcID?
  private let queue = DispatchQueue(label: "voiceweave.meeting.processtap", qos: .userInitiated)

  func start(source: MeetingAudioSource, sink: MeetingCaptureSink) async throws {
    guard CaptureSafety.privateCaptureVerified else { throw MeetingCaptureError.privacyNotVerified }
    guard CaptureSafety.memoryPressureIsNormal() else {
      throw MeetingCaptureError.backendFailure("Memory pressure is high or unavailable. Try again when it is normal.")
    }
    // Re-check right before the tap is built to shrink the PID-reuse window.
    guard source.matchesRunningProcess() else {
      throw MeetingCaptureError.sourceChanged(
        "Could not confirm the selected \(source.displayName) process. Choose the source again."
      )
    }
    let description = try Self.tapDescription(forPID: source.processID, displayName: source.displayName)
    description.uuid = UUID()
    description.muteBehavior = .unmuted
    description.isPrivate = true
    description.name = "Voice Weave \(source.displayName)"

    var newTap = AudioObjectID(kAudioObjectUnknown)
    var status = AudioHardwareCreateProcessTap(description, &newTap)
    guard status == noErr else {
      throw MeetingCaptureError.permissionDenied(
        "The system refused the audio tap (status \(status)). Allow System Audio Recording for Voice Weave in System Settings > Privacy & Security."
      )
    }
    tapID = newTap

    var format = try Self.tapFormat(newTap)
    guard let avFormat = AVAudioFormat(streamDescription: &format) else {
      throw MeetingCaptureError.backendFailure("The tap reported an unsupported audio format.")
    }

    // The tap list alone scopes capture; the output device is only a clock reference.
    var aggregate: [String: Any] = [
      kAudioAggregateDeviceNameKey: "Voice Weave Tap",
      kAudioAggregateDeviceUIDKey: UUID().uuidString,
      kAudioAggregateDeviceIsPrivateKey: true,
      kAudioAggregateDeviceTapAutoStartKey: true,
      kAudioAggregateDeviceTapListKey: [
        [
          kAudioSubTapUIDKey: description.uuid.uuidString,
          kAudioSubTapDriftCompensationKey: true,
        ]
      ],
    ]
    if let outputUID = Self.defaultOutputDeviceUID() {
      aggregate[kAudioAggregateDeviceMainSubDeviceKey] = outputUID
      aggregate[kAudioAggregateDeviceSubDeviceListKey] = [[kAudioSubDeviceUIDKey: outputUID]]
    }

    var newAggregate = AudioObjectID(kAudioObjectUnknown)
    status = AudioHardwareCreateAggregateDevice(aggregate as CFDictionary, &newAggregate)
    guard status == noErr else {
      throw MeetingCaptureError.backendFailure("Could not create the private tap device (status \(status)).")
    }
    aggregateID = newAggregate

    var procID: AudioDeviceIOProcID?
    status = AudioDeviceCreateIOProcIDWithBlock(&procID, newAggregate, queue) {
      [weak sink] _, inputData, _, _, _ in
      guard let sink else { return }
      Self.deliver(inputData, format: avFormat, to: sink)
    }
    guard status == noErr, let procID else {
      throw MeetingCaptureError.backendFailure("Could not attach the audio reader (status \(status)).")
    }
    ioProcID = procID

    guard CaptureSafety.memoryPressureIsNormal() else {
      throw MeetingCaptureError.backendFailure("Memory pressure is high or unavailable. Capture was not started.")
    }
    status = AudioDeviceStart(newAggregate, procID)
    guard status == noErr else {
      throw MeetingCaptureError.backendFailure("Could not start audio delivery (status \(status)).")
    }
  }

  /// Releases every CoreAudio object created by `start`; safe after a partial start.
  /// Each ID is cleared only after its own call succeeds, so a failed stop can be retried and
  /// the error names what could not be confirmed. Every step is attempted even if one fails.
  func stop() async throws {
    var failures: [String] = []

    if let procID = ioProcID, aggregateID != kAudioObjectUnknown {
      let stopStatus = AudioDeviceStop(aggregateID, procID)
      if stopStatus != noErr { failures.append("AudioDeviceStop status \(stopStatus)") }
      let destroyStatus = AudioDeviceDestroyIOProcID(aggregateID, procID)
      if destroyStatus == noErr {
        ioProcID = nil
      } else {
        failures.append("AudioDeviceDestroyIOProcID status \(destroyStatus)")
      }
    }
    if aggregateID != kAudioObjectUnknown {
      let status = AudioHardwareDestroyAggregateDevice(aggregateID)
      if status == noErr {
        aggregateID = AudioObjectID(kAudioObjectUnknown)
        ioProcID = nil
      } else {
        failures.append("AudioHardwareDestroyAggregateDevice status \(status)")
      }
    }
    if tapID != kAudioObjectUnknown {
      let status = AudioHardwareDestroyProcessTap(tapID)
      if status == noErr {
        tapID = AudioObjectID(kAudioObjectUnknown)
      } else {
        failures.append("AudioHardwareDestroyProcessTap status \(status)")
      }
    }

    if !failures.isEmpty {
      throw MeetingCaptureError.backendFailure(
        "Audio teardown not confirmed: \(failures.joined(separator: "; "))."
      )
    }
  }

  // MARK: - Helpers

  /// The input list is only valid during the callback, so frames are copied out.
  private static func deliver(
    _ list: UnsafePointer<AudioBufferList>,
    format: AVAudioFormat,
    to sink: MeetingCaptureSink
  ) {
    let source = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: list))
    guard let first = source.first, format.streamDescription.pointee.mBytesPerFrame > 0 else {
      sink.backendDidInterrupt("The captured audio format is unavailable; capture is stopping.")
      return
    }
    let bytesPerFrame = format.streamDescription.pointee.mBytesPerFrame
    let expectedBuffers = format.isInterleaved ? 1 : Int(format.channelCount)
    let channelsPerBuffer = format.isInterleaved ? format.channelCount : 1
    if first.mDataByteSize == 0, source.allSatisfy({ $0.mDataByteSize == 0 }) {
      return
    }
    guard source.count == expectedBuffers,
          first.mDataByteSize % bytesPerFrame == 0,
          UInt64(first.mDataByteSize) * UInt64(source.count) <= UInt64(PcmChunkEncoder.maxChunkBytes),
          source.allSatisfy({
            $0.mData != nil && $0.mDataByteSize == first.mDataByteSize
              && $0.mNumberChannels == channelsPerBuffer
          }) else {
      sink.backendDidInterrupt("A captured audio buffer was incomplete or too large; capture is stopping.")
      return
    }
    // Interleaved data has one buffer holding every channel; planar has one per channel.
    let frameCount = AVAudioFrameCount(first.mDataByteSize / bytesPerFrame)
    guard let copy = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount) else {
      sink.backendDidInterrupt("A captured audio buffer could not be allocated; capture is stopping.")
      return
    }
    copy.frameLength = frameCount
    let destination = UnsafeMutableAudioBufferListPointer(copy.mutableAudioBufferList)
    guard source.count == destination.count else {
      sink.backendDidInterrupt("The captured audio channel layout changed; capture is stopping.")
      return
    }
    for index in 0..<source.count {
      guard let from = source[index].mData, let to = destination[index].mData,
            destination[index].mDataByteSize >= source[index].mDataByteSize else {
        sink.backendDidInterrupt("A captured audio buffer could not be copied; capture is stopping.")
        return
      }
      memcpy(to, from, Int(source[index].mDataByteSize))
    }
    sink.backendDidProduce(copy)
  }

  private static func audioObject(forPID pid: pid_t) -> AudioObjectID? {
    var address = AudioObjectPropertyAddress(
      mSelector: kAudioHardwarePropertyTranslatePIDToProcessObject,
      mScope: kAudioObjectPropertyScopeGlobal,
      mElement: kAudioObjectPropertyElementMain
    )
    var inputPID = pid
    var object = AudioObjectID(kAudioObjectUnknown)
    var size = UInt32(MemoryLayout<AudioObjectID>.size)
    let status = AudioObjectGetPropertyData(
      AudioObjectID(kAudioObjectSystemObject), &address,
      UInt32(MemoryLayout<pid_t>.size), &inputPID, &size, &object
    )
    return status == noErr && object != kAudioObjectUnknown ? object : nil
  }

  /// The tap for `pid`. Voice Weave's own pid stands for "system audio": a global
  /// stereo mix of everything the Mac plays, minus Voice Weave itself. Any other pid
  /// taps that app and its helper processes.
  private static func tapDescription(forPID pid: pid_t, displayName: String) throws -> CATapDescription {
    let ownPID = ProcessInfo.processInfo.processIdentifier
    if pid == ownPID {
      return CATapDescription(
        stereoGlobalTapButExcludeProcesses: CaptureSafety.audioProcessObjects(forAppPID: ownPID)
      )
    }
    let processObjects = CaptureSafety.audioProcessObjects(forAppPID: pid)
    guard !processObjects.isEmpty else {
      throw MeetingCaptureError.sourceNotAudioCapable(
        "\(displayName) is not registered with CoreAudio yet. Start its audio, then try again."
      )
    }
    return CATapDescription(stereoMixdownOfProcesses: processObjects)
  }

  private static func pid(ofAudioObject object: AudioObjectID) -> pid_t? {
    var address = AudioObjectPropertyAddress(
      mSelector: kAudioProcessPropertyPID,
      mScope: kAudioObjectPropertyScopeGlobal,
      mElement: kAudioObjectPropertyElementMain
    )
    var pid: pid_t = 0
    var size = UInt32(MemoryLayout<pid_t>.size)
    let status = AudioObjectGetPropertyData(object, &address, 0, nil, &size, &pid)
    return status == noErr ? pid : nil
  }

  /// Reads the format a tap on this process would deliver, using a short-lived private tap
  /// that is destroyed before returning. The registered asset must match this exactly.
  static func probeFormat(pid: pid_t) throws -> PcmFormatDescriptor {
    let description = try tapDescription(forPID: pid, displayName: "the selected application")
    description.uuid = UUID()
    description.muteBehavior = .unmuted
    description.isPrivate = true
    description.name = "Voice Weave format probe"
    var tap = AudioObjectID(kAudioObjectUnknown)
    let status = AudioHardwareCreateProcessTap(description, &tap)
    guard status == noErr else {
      throw MeetingCaptureError.permissionDenied(
        "The system refused the audio tap (status \(status)). Allow System Audio Recording for Voice Weave in System Settings > Privacy & Security."
      )
    }
    defer { _ = AudioHardwareDestroyProcessTap(tap) }
    var asbd = try tapFormat(tap)
    guard let format = AVAudioFormat(streamDescription: &asbd) else {
      throw MeetingCaptureError.backendFailure("The tap reported an unsupported audio format.")
    }
    return try PcmChunkEncoder.describe(format)
  }

  private static func tapFormat(_ tap: AudioObjectID) throws -> AudioStreamBasicDescription {
    var address = AudioObjectPropertyAddress(
      mSelector: kAudioTapPropertyFormat,
      mScope: kAudioObjectPropertyScopeGlobal,
      mElement: kAudioObjectPropertyElementMain
    )
    var format = AudioStreamBasicDescription()
    var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
    let status = AudioObjectGetPropertyData(tap, &address, 0, nil, &size, &format)
    guard status == noErr else {
      throw MeetingCaptureError.backendFailure("Could not read the tap audio format (status \(status)).")
    }
    return format
  }

  private static func defaultOutputDeviceUID() -> String? {
    var address = AudioObjectPropertyAddress(
      mSelector: kAudioHardwarePropertyDefaultOutputDevice,
      mScope: kAudioObjectPropertyScopeGlobal,
      mElement: kAudioObjectPropertyElementMain
    )
    var device = AudioObjectID(kAudioObjectUnknown)
    var size = UInt32(MemoryLayout<AudioObjectID>.size)
    guard
      AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device) == noErr,
      device != kAudioObjectUnknown
    else { return nil }

    address.mSelector = kAudioDevicePropertyDeviceUID
    var uid: Unmanaged<CFString>?
    size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
    guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &uid) == noErr, let uid else {
      return nil
    }
    return uid.takeRetainedValue() as String
  }
}
