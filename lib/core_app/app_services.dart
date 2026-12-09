import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import '../features/automation/meeting_autopilot.dart';
import '../features/calendar/eventkit_calendar_source.dart';
import '../features/intelligence/ai_settings.dart';
import '../features/queue/processing_queue.dart';
import '../features/meeting_capture/meeting_capture_controller.dart';
import '../features/meeting_detection/meeting_detection_controller.dart';
import '../features/memory/memory_controller.dart';
import '../features/personalization/personalization_controller.dart';
import '../features/preparation/preparation_controller.dart';
import '../storage/encrypted_meeting_store.dart';
import 'commitments_board.dart';

/// One dictation in the history, newest first.
/// [text] is the cleaned-up text; [original] is the raw transcript.
typedef DictationEntry = ({
  String id,
  String text,
  String original,
  DateTime at,
});

/// What a UI needs to know about dictation, and the two things it can ask for.
@immutable
class DictationInfo {
  const DictationInfo({
    required this.status,
    required this.active,
    required this.items,
    required this.onCopy,
    required this.onToggle,
    this.hasMore = false,
    this.loadingMore = false,
    this.onLoadMore,
    this.onDelete,
  });

  /// "Ready", "Listening…", "Transcribing…" and so on.
  final String status;

  /// True while a dictation is recording or being processed.
  final bool active;

  /// The dictations loaded so far, newest first. [hasMore] says older ones
  /// can be loaded with [onLoadMore].
  final List<DictationEntry> items;
  final bool hasMore;
  final bool loadingMore;
  final VoidCallback? onLoadMore;

  /// Deletes one dictation (text and audio). Returns true when it is gone.
  final Future<bool> Function(String id)? onDelete;
  final void Function(String id) onCopy;
  final VoidCallback onToggle;
}

/// Everything a screen may use, handed over as one object. A UI never opens
/// the store, talks to native code or builds a controller itself: it reads
/// and calls what is here. Concepts differ only in how they lay this out.
@immutable
class AppServices {
  const AppServices({
    required this.store,
    required this.memory,
    required this.settings,
    required this.autopilot,
    required this.queue,
    required this.board,
    required this.capture,
    required this.detection,
    required this.personalization,
    required this.preparation,
    required this.calendar,
    required this.dictation,
    required this.speechSettings,
    required this.toggleRecording,
  });

  final EncryptedMeetingStore store;
  final MemoryController memory;
  final AiSettings settings;
  final MeetingAutopilot autopilot;

  /// Work waiting for the speech model or a summary, run in order.
  final ProcessingQueue queue;
  final CommitmentsBoard board;
  final MeetingCaptureController capture;
  final MeetingDetectionController detection;
  final PersonalizationController personalization;
  final PreparationController preparation;
  final EventKitCalendarSource calendar;
  final DictationInfo dictation;

  /// The speech-model and personal-use panel, built by the host because it
  /// reads native model state.
  final WidgetBuilder speechSettings;

  /// Starts recording the call (or system audio), or stops the recording.
  final VoidCallback toggleRecording;
}
