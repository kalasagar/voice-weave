import 'package:flutter/foundation.dart';

/// Top-level destinations of the Voice Weave shell, in navigation order.
enum VoiceWeaveSection {
  dictate('Dictate', 'Speak and insert text where you are working.'),
  meetings('Meetings', 'Capture and transcribe meetings on this Mac.'),
  memory('Memory', 'Search what was said in earlier sessions.'),
  commitments('Commitments', 'Track what people agreed to do.'),
  preparation('Preparation', 'Review context before a meeting.'),
  settings('Settings', 'Models, permissions and privacy.');

  const VoiceWeaveSection(this.label, this.summary);

  final String label;
  final String summary;
}

/// Truthful capability status. The shell never implies [available] on its own;
/// the coordinator must report it from real domain or native state.
enum CapabilityStatus {
  /// Not connected to a working implementation yet. This is the default.
  unavailable,
  loading,
  working,
  recording,
  needsPermission,
  needsSetup,
  available,
  error,
}

/// What the shell shows for one section. [message] is always shown so a state
/// is never conveyed by colour alone.
@immutable
class SectionState {
  const SectionState({
    this.status = CapabilityStatus.unavailable,
    this.message = 'Not available in this build yet.',
    this.actionLabel,
    this.details = const [],
    this.progress,
    this.progressLabel,
  });

  final CapabilityStatus status;
  final String message;

  /// Label of the primary action. The action is enabled only when the
  /// matching callback in [PresentationCallbacks] is non-null and the state
  /// permits an action.
  final String? actionLabel;

  /// Real, already-produced content lines (for example a transcript). Empty
  /// means nothing exists; the shell never fills this in itself.
  final List<String> details;
  final double? progress;
  final String? progressLabel;
}

/// A selectable speech model.
@immutable
class ModelChoice {
  const ModelChoice({
    required this.id,
    required this.label,
    this.description = '',
    this.enabled = false,
    this.unavailableReason,
  });

  final String id;
  final String label;
  final String description;
  final bool enabled;
  final String? unavailableReason;
}

@immutable
class DictationHistoryEntry {
  const DictationHistoryEntry({
    required this.id,
    required this.label,
    required this.preview,
  });

  final String id;
  final String label;
  final String preview;
}

@immutable
class SavedAudioEntry {
  const SavedAudioEntry({
    required this.id,
    required this.label,
    required this.ready,
  });

  final String id;
  final String label;
  final bool ready;
}

/// Immutable snapshot the coordinator passes to the shell on every change.
@immutable
class PresentationState {
  const PresentationState({
    this.sections = const {},
    this.models = const [],
    this.selectedModelId,
    this.settingsMessage,
    this.shortcutMessage,
    this.dictationHistory = const [],
    this.historyMessage,
    this.historyText,
    this.historyLoading = false,
    this.historyHasMore = false,
    this.personalUseEnabled = false,
    this.personalUseBusy = false,
    this.vocabularyReplacements = false,
    this.savedAudio = const [],
    this.audioMessage,
    this.audioLoading = false,
    this.audioHasMore = false,
    this.canTranscribeSavedAudio = false,
    this.privacyNote =
        'Private recording and transcription are disabled until protected '
        'storage and local-only processing are verified.',
  });

  /// Missing sections render as [SectionState] defaults (unavailable).
  final Map<VoiceWeaveSection, SectionState> sections;
  final List<ModelChoice> models;
  final String? selectedModelId;

  /// Optional error or status line for the Settings section.
  final String? settingsMessage;
  final String? shortcutMessage;
  final List<DictationHistoryEntry> dictationHistory;
  final String? historyMessage;
  final String? historyText;
  final bool historyLoading;
  final bool historyHasMore;
  final bool personalUseEnabled;
  final bool personalUseBusy;
  final bool vocabularyReplacements;
  final List<SavedAudioEntry> savedAudio;
  final String? audioMessage;
  final bool audioLoading;
  final bool audioHasMore;
  final bool canTranscribeSavedAudio;
  final String privacyNote;

  SectionState sectionOf(VoiceWeaveSection section) =>
      sections[section] ?? const SectionState();
}

/// Actions the shell can request. Every callback is optional; a null callback
/// disables its control and the shell says why.
@immutable
class PresentationCallbacks {
  const PresentationCallbacks({
    this.onSectionAction,
    this.onModelSelected,
    this.onRefreshModels,
    this.onOpenPermissionSettings,
    this.onOpenDevelopmentPreview,
    this.onEnableDefaultShortcut,
    this.onDisableShortcut,
    this.onCopyText,
    this.onRefreshHistory,
    this.onLoadMoreHistory,
    this.onOpenHistory,
    this.onCopyHistory,
    this.onPersonalUseChanged,
    this.onVocabularyReplacementsChanged,
    this.onRefreshAudio,
    this.onMoreAudio,
    this.onTranscribeAudio,
  });

  /// Primary action of a section (start dictation, start capture, ...).
  final ValueChanged<VoiceWeaveSection>? onSectionAction;
  final ValueChanged<String>? onModelSelected;
  final VoidCallback? onRefreshModels;
  final ValueChanged<String>? onOpenPermissionSettings;

  /// Opens development checks when the host explicitly exposes them.
  final VoidCallback? onOpenDevelopmentPreview;
  final VoidCallback? onEnableDefaultShortcut;
  final VoidCallback? onDisableShortcut;
  final VoidCallback? onCopyText;
  final VoidCallback? onRefreshHistory;
  final VoidCallback? onLoadMoreHistory;
  final ValueChanged<String>? onOpenHistory;
  final VoidCallback? onCopyHistory;
  final ValueChanged<bool>? onPersonalUseChanged;
  final ValueChanged<bool>? onVocabularyReplacementsChanged;
  final VoidCallback? onRefreshAudio;
  final VoidCallback? onMoreAudio;
  final ValueChanged<String>? onTranscribeAudio;
}
