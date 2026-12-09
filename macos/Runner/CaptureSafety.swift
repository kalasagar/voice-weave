import AppKit
import CoreAudio
import Darwin
import Foundation

enum CaptureSafety {
  private static let personalUseKey = "voiceweave.personalUseMode"
  private static let lock = NSLock()
  private static var workerSessionAuthorized = false

  /// The user's one-time agreement to the recording terms (consent of everyone
  /// they record, applicable law and policy), off by default. Set from Settings.
  static var personalUseEnabled: Bool {
    UserDefaults.standard.bool(forKey: personalUseKey)
  }

  static func setPersonalUseEnabled(_ enabled: Bool) {
    UserDefaults.standard.set(enabled, forKey: personalUseKey)
  }

  /// The sandboxed speech worker cannot read the app's preferences, so the app passes
  /// its choice with each session and the worker clears it when the session ends.
  static func setWorkerSession(authorized: Bool) {
    lock.lock()
    workerSessionAuthorized = authorized
    lock.unlock()
  }

  private static var authorized: Bool {
    lock.lock()
    defer { lock.unlock() }
    return personalUseEnabled || workerSessionAuthorized
  }

  static var privateCaptureVerified: Bool { authorized }
  static var privateTranscriptionVerified: Bool { authorized }

  /// Parakeet is the default. WhisperKit is allowed again at the operator's
  /// request; the memory-pressure check on every capture and transcription
  /// still applies to it.
  static func transcriptionModelIsVerified(_ modelId: String) -> Bool {
    authorized
      && (modelId == "parakeet-ultra" || modelId == "whisperkit-vaani" || modelId == "speaker-diarizer")
  }

  static func memoryPressureIsNormal() -> Bool {
    var level: UInt32 = 0
    var size = MemoryLayout<UInt32>.size
    // The sysctl reports dispatch flags: 1 normal, 2 warning, 4 critical.
    // Warning is accepted; only critical or an unreadable level stops work.
    return sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0) == 0
      && size == MemoryLayout<UInt32>.size && level <= 2
  }

  /// CoreAudio process objects for the app `pid` belongs to: the process itself
  /// plus helper processes that live inside the same app bundle. Apps such as
  /// the new Teams and Chrome play call audio from helpers, so tapping only
  /// the main process hears silence.
  static func audioProcessObjects(forAppPID pid: pid_t) -> [AudioObjectID] {
    var address = AudioObjectPropertyAddress(
      mSelector: kAudioHardwarePropertyProcessObjectList,
      mScope: kAudioObjectPropertyScopeGlobal,
      mElement: kAudioObjectPropertyElementMain
    )
    var size: UInt32 = 0
    guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size) == noErr,
      size > 0
    else { return [] }
    var objects = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
    guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &objects) == noErr
    else { return [] }
    let bundlePath = NSRunningApplication(processIdentifier: pid)?.bundleURL?.path
    var result: [AudioObjectID] = []
    for object in objects {
      guard let objectPID = processPID(of: object) else { continue }
      if objectPID == pid {
        result.append(object)
        continue
      }
      guard let bundlePath, bundlePath.hasSuffix(".app") else { continue }
      var buffer = [CChar](repeating: 0, count: 4096)
      if proc_pidpath(objectPID, &buffer, UInt32(buffer.count)) > 0,
        String(cString: buffer).hasPrefix(bundlePath + "/")
      {
        result.append(object)
      }
    }
    return result
  }

  private static func processPID(of object: AudioObjectID) -> pid_t? {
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
}
