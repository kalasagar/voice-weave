import Foundation

enum DictationPermissionStatus: String {
  case authorized
  case denied
  case restricted
  case notDetermined
}

enum DictationError: Error, Equatable {
  case microphonePermissionDenied
  case microphonePermissionNotDetermined
  case privacyNotVerified
  case noInputDevice
  case alreadyRecording
  case notRecording
  case captureFailed(String)
  case captureInterrupted(String)
  case captureCancelled
  case shortcutInvalid
  case shortcutUnavailable(Int32)
  case shortcutCleanupUnconfirmed(Int32)
  case shortcutRestoreFailed
  case accessibilityPermissionMissing
  case targetUnavailable
  case targetSecure
  case targetNotEditable
  case targetSelectionUnavailable
  case targetChanged
  case insertionFailed(Int32)
}

extension DictationError: LocalizedError {
  var errorDescription: String? {
    switch self {
    case .microphonePermissionDenied: return "Microphone access is denied or restricted."
    case .microphonePermissionNotDetermined: return "Microphone access has not been requested yet."
    case .privacyNotVerified:
      return "Recording is off. You haven't agreed to the recording terms yet. Agree in Settings > Privacy & data to use dictation and meeting recording."
    case .noInputDevice: return "No microphone input is available."
    case .alreadyRecording: return "A dictation capture is already running."
    case .notRecording: return "No dictation capture is running."
    case .captureFailed(let detail): return "Microphone capture failed: \(detail)"
    case .captureInterrupted(let detail): return "Microphone capture was interrupted: \(detail)"
    case .captureCancelled: return "Capture was cancelled; the audio recorded so far was kept."
    case .shortcutInvalid: return "The shortcut needs at least one modifier key."
    case .shortcutUnavailable(let status): return "The shortcut could not be registered (status \(status))."
    case .shortcutCleanupUnconfirmed(let status):
      return "Shortcut removal was not confirmed (status \(status)). Retry removal or quit Voice Weave before changing it."
    case .shortcutRestoreFailed:
      return "The new shortcut failed and the previous one could not be restored. Retry removal or quit Voice Weave, then choose another."
    case .accessibilityPermissionMissing: return "Accessibility access is required to insert text."
    case .targetUnavailable: return "No verifiable focused text target is available."
    case .targetSecure: return "The focused field is secure; insertion was refused."
    case .targetNotEditable: return "The focused element does not accept inserted text."
    case .targetSelectionUnavailable: return "The insertion position is unavailable. Copy the text into the app instead."
    case .targetChanged: return "The target or insertion position changed; insertion was refused. Copy the text instead."
    case .insertionFailed(let status): return "Text insertion failed (accessibility status \(status))."
    }
  }
}

enum DictationCaptureStatus {
  case complete
  /// Recording ended early; retain the asset and any unresolved chunks.
  case partial(DictationError)

  var isComplete: Bool {
    if case .complete = self { return true }
    return false
  }
}

struct DictationCaptureResult {
  let status: DictationCaptureStatus
  let audioAssetId: String
  let startedAt: Date
  let endedAt: Date
  let durationSeconds: Double
  /// Retain unresolved chunks and reconcile ambiguous writes before retrying.
  let audio: PcmPumpOutcome
  let sampleRate: Double
  let channelCount: Int
}
