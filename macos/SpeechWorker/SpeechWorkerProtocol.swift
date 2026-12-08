import Foundation

@objc protocol SpeechWorkerProtocol {
  func transcribePublicSample(
    model: String,
    audioBookmark: Data,
    modelsBookmark: Data,
    inferenceLock: FileHandle,
    reply: @escaping (String?, Double, String?) -> Void
  )

  func beginPcm(
    model: String, encoding: String, sampleRate: Int64, channels: Int64,
    interleaved: Bool, modelsBookmark: Data, inferenceLock: FileHandle,
    personalUse: Bool, reply: @escaping (String?) -> Void
  )

  func appendPcm(
    sequence: Int64, startFrame: Int64, frames: Int64, bytes: Data,
    reply: @escaping (String?) -> Void
  )

  // The fourth parameter is JSON `Data` (ObjC-compatible across XPC) shaped
  // `{"segments": [{"text": String, "startMs": Int, "endMs": Int}], "estimated": Bool}`,
  // nil only when `reply`'s error string is set. Additive versus the prior
  // three-parameter reply: existing callers that ignore the new parameter
  // are unaffected.
  func finishPcm(reply: @escaping (String?, Double, String?, Data?) -> Void)

  func stopPcm(reply: @escaping (Bool) -> Void)
}
