import 'dart:math';

import 'package:flutter/foundation.dart';

import '../../core/evidence.dart';
import '../../core/meeting.dart';
import '../../storage/encrypted_meeting_store.dart';

/// Read side of a single meeting: notes, current transcript and whichever
/// transcript revision is currently displayed (current or historical).
class OpenMeeting {
  const OpenMeeting({
    required this.id,
    required this.title,
    required this.startedAt,
  });

  final String id;
  final String title;
  final DateTime startedAt;
}

/// Non-fatal conflict surfaced when a notes save is rejected because the
/// stored notes changed since they were last read. The caller's unsaved
/// text is never discarded by this state; only an explicit reload does that.
class NotesConflict {
  const NotesConflict({required this.message, this.latestServerNotes});

  final String message;
  final String? latestServerNotes;
}

/// Drives the Meetings & Memory UI over [EncryptedMeetingStore].
///
/// Owns bounded paging of the meeting list, a single open meeting's notes
/// and transcript, speaker-label edits (each a new immutable revision) and
/// bounded transcript search. No AI summaries and no capture/recording
/// controls live here by design; this controller only ever browses and
/// edits data that already exists in storage.
class MemoryController extends ChangeNotifier {
  MemoryController(
    this._store, {
    this.meetingsPageSize = 20,
    this.searchResultLimit = 25,
    this.revisionHistoryPageSize = 25,
  }) : assert(meetingsPageSize > 0 && meetingsPageSize <= 25),
       assert(searchResultLimit > 0 && searchResultLimit <= 100),
       assert(revisionHistoryPageSize > 0 && revisionHistoryPageSize <= 100);

  final EncryptedMeetingStore _store;
  final int meetingsPageSize;
  final int searchResultLimit;
  final int revisionHistoryPageSize;

  final Random _idRandom = Random.secure();

  // ---------------------------------------------------------------------
  // Meeting list (bounded paging; note bodies are not loaded here).
  // ---------------------------------------------------------------------

  List<MeetingOverview> _meetings = const [];
  List<MeetingOverview> get meetings => List.unmodifiable(_meetings);

  bool _meetingsLoading = false;
  bool get meetingsLoading => _meetingsLoading;

  bool _meetingsLoaded = false;
  bool get meetingsLoaded => _meetingsLoaded;

  bool _hasMoreMeetings = true;
  bool get hasMoreMeetings => _hasMoreMeetings;

  String? _meetingsError;
  String? get meetingsError => _meetingsError;

  /// Loads the first page. Safe to call again; it replaces the current list.
  Future<void> loadInitialMeetings() async {
    if (_meetingsLoading) return;
    _meetingsLoading = true;
    _meetingsError = null;
    notifyListeners();
    try {
      final page = await _store.listMeetings(limit: meetingsPageSize);
      _meetings = page.meetings;
      _hasMoreMeetings = page.nextBeforeId != null;
      _meetingsLoaded = true;
    } on StorageFailure catch (e) {
      _meetingsError = e.message;
    } catch (_) {
      _meetingsError = 'Could not load meetings. Try again.';
    } finally {
      _meetingsLoading = false;
      notifyListeners();
    }
  }

  /// Appends the next page. No-ops while a load is already in flight or
  /// once the list is known to be exhausted.
  Future<void> loadMoreMeetings() async {
    if (_meetingsLoading || !_hasMoreMeetings || _meetings.isEmpty) return;
    _meetingsLoading = true;
    _meetingsError = null;
    notifyListeners();
    try {
      final page = await _store.listMeetings(
        limit: meetingsPageSize,
        beforeId: _meetings.last.id,
      );
      _meetings = List.unmodifiable([..._meetings, ...page.meetings]);
      _hasMoreMeetings = page.nextBeforeId != null;
    } on StorageFailure catch (e) {
      _meetingsError = e.message;
    } catch (_) {
      _meetingsError = 'Could not load more meetings. Try again.';
    } finally {
      _meetingsLoading = false;
      notifyListeners();
    }
  }

  Future<void> refreshMeetings() {
    _meetings = const [];
    _hasMoreMeetings = true;
    _meetingsLoaded = false;
    return loadInitialMeetings();
  }

  // ---------------------------------------------------------------------
  // Open meeting: notes + transcript.
  // ---------------------------------------------------------------------

  OpenMeeting? _open;
  OpenMeeting? get open => _open;

  bool _meetingLoading = false;
  bool get meetingLoading => _meetingLoading;

  String? _meetingError;
  String? get meetingError => _meetingError;

  /// The segment to scroll to once the transcript is open, set when the
  /// meeting was opened from a search result.
  String? _focusSegmentId;
  String? get focusSegmentId => _focusSegmentId;

  List<TranscriptSegment> _segments = const [];
  List<TranscriptSegment> get segments => List.unmodifiable(_segments);

  String? _currentRevisionId;
  String? get currentRevisionId => _currentRevisionId;

  /// The revision actually shown by [segments]: the current one unless the
  /// user stepped into history via [viewRevision].
  String? _displayedRevisionId;
  String? get displayedRevisionId => _displayedRevisionId;

  bool get isViewingCurrentRevision =>
      _displayedRevisionId == null ||
      _displayedRevisionId == _currentRevisionId;

  String _savedNotes = '';
  String _draftNotes = '';
  String get draftNotes => _draftNotes;
  bool get notesDirty => _draftNotes != _savedNotes;

  bool _notesSaving = false;
  bool get notesSaving => _notesSaving;

  NotesConflict? _notesConflict;
  NotesConflict? get notesConflict => _notesConflict;

  String? _notesError;
  String? get notesError => _notesError;

  bool _labelSaving = false;
  bool get labelSaving => _labelSaving;

  String? _labelError;
  String? get labelError => _labelError;

  List<TranscriptRevisionSummary> _revisions = const [];
  List<TranscriptRevisionSummary> get revisions =>
      List.unmodifiable(_revisions);

  bool _revisionsLoading = false;
  bool get revisionsLoading => _revisionsLoading;

  String? _revisionsError;
  String? get revisionsError => _revisionsError;

  /// Opens a meeting. Title and start time come from the tile or search
  /// result the caller already has; there is no separate "get one meeting"
  /// call on the store, so a redundant metadata read is avoided.
  Future<void> openMeeting({
    required String meetingId,
    required String title,
    required DateTime startedAt,
    String? focusSegmentId,
  }) async {
    if (_meetingLoading) return;
    _meetingLoading = true;
    _meetingError = null;
    // Set before the reads complete so a failure still shows the meeting's
    // title with a retry action instead of silently closing the detail view.
    _open = OpenMeeting(id: meetingId, title: title, startedAt: startedAt);
    notifyListeners();
    try {
      final notes = await _store.readMeetingNotes(meetingId);
      final transcript = await _store.readCurrentTranscript(meetingId);
      _savedNotes = notes;
      _draftNotes = notes;
      _notesConflict = null;
      _notesError = null;
      _labelError = null;
      _segments = transcript?.segments ?? const [];
      _currentRevisionId = transcript?.id;
      _displayedRevisionId = transcript?.id;
      _focusSegmentId = focusSegmentId;
      _revisions = const [];
      _revisionsError = null;
    } on StorageFailure catch (e) {
      _meetingError = e.message;
    } catch (_) {
      _meetingError = 'Could not open the meeting. Try again.';
    } finally {
      _meetingLoading = false;
      notifyListeners();
    }
  }

  /// Retries loading notes and transcript for the meeting already shown in
  /// the header after a load failure.
  Future<void> retryOpenMeeting() {
    final meeting = _open;
    if (meeting == null) return Future.value();
    return openMeeting(
      meetingId: meeting.id,
      title: meeting.title,
      startedAt: meeting.startedAt,
      focusSegmentId: _focusSegmentId,
    );
  }

  void closeMeeting() {
    _open = null;
    _meetingError = null;
    _segments = const [];
    _currentRevisionId = null;
    _displayedRevisionId = null;
    _focusSegmentId = null;
    _savedNotes = '';
    _draftNotes = '';
    _notesConflict = null;
    _notesError = null;
    _labelError = null;
    _revisions = const [];
    _revisionsError = null;
    notifyListeners();
  }

  /// Clears the "scroll to this segment" request once the view has honored it.
  void consumeFocusSegment() {
    if (_focusSegmentId == null) return;
    _focusSegmentId = null;
    notifyListeners();
  }

  // ---------------------------------------------------------------------
  // Notes: compare-and-swap save that never discards unsaved text.
  // ---------------------------------------------------------------------

  void updateDraftNotes(String text) {
    _draftNotes = text;
    notifyListeners();
  }

  /// Saves the draft against the notes last known to be on disk. On
  /// conflict the draft is kept untouched; [notesConflict] names the next
  /// action (reload the latest copy, or save again to overwrite it).
  Future<void> saveNotes() async {
    final meeting = _open;
    if (meeting == null || _notesSaving) return;
    _notesSaving = true;
    _notesError = null;
    _notesConflict = null;
    notifyListeners();
    try {
      await _store.saveNotes(
        meeting.id,
        _draftNotes,
        expectedNotes: _savedNotes,
      );
      _savedNotes = _draftNotes;
    } on StorageFailure catch (e) {
      String? latest;
      try {
        latest = await _store.readMeetingNotes(meeting.id);
      } catch (_) {
        latest = null;
      }
      _notesConflict = NotesConflict(
        message: e.message,
        latestServerNotes: latest,
      );
    } catch (_) {
      _notesError = 'Could not save notes. Try again.';
    } finally {
      _notesSaving = false;
      notifyListeners();
    }
  }

  /// Explicit user action: discard the local draft and take the latest
  /// stored notes after a conflict.
  Future<void> discardDraftAndReloadNotes() async {
    final meeting = _open;
    if (meeting == null) return;
    try {
      final notes = await _store.readMeetingNotes(meeting.id);
      _savedNotes = notes;
      _draftNotes = notes;
      _notesConflict = null;
      _notesError = null;
    } on StorageFailure catch (e) {
      _notesError = e.message;
    } catch (_) {
      _notesError = 'Could not reload notes. Try again.';
    }
    notifyListeners();
  }

  /// Explicit user action after a conflict: re-reads the current stored
  /// notes as the new expected value, then saves the draft over it. This
  /// deliberately overwrites whatever is stored; it is only ever called
  /// from a user tapping "Save anyway".
  Future<void> overwriteNotesWithDraft() async {
    final meeting = _open;
    if (meeting == null || _notesSaving) return;
    _notesSaving = true;
    _notesError = null;
    notifyListeners();
    try {
      final latest = await _store.readMeetingNotes(meeting.id);
      await _store.saveNotes(meeting.id, _draftNotes, expectedNotes: latest);
      _savedNotes = _draftNotes;
      _notesConflict = null;
    } on StorageFailure catch (e) {
      _notesConflict = NotesConflict(message: e.message);
    } catch (_) {
      _notesError = 'Could not save notes. Try again.';
    } finally {
      _notesSaving = false;
      notifyListeners();
    }
  }

  // ---------------------------------------------------------------------
  // Speaker labels: each edit creates a new immutable transcript revision.
  // No voice identification and no voiceprints are involved here.
  // ---------------------------------------------------------------------

  /// Renames the speaker on one segment of the currently displayed
  /// revision. Refused when a historical (non-current) revision is being
  /// viewed, since the store only accepts edits against the current one.
  Future<void> editSpeakerLabel(String segmentId, String? newLabel) async {
    final meeting = _open;
    final expectedRevisionId = _currentRevisionId;
    if (meeting == null || expectedRevisionId == null) {
      _labelError =
          'Open the meeting transcript before editing a speaker label.';
      notifyListeners();
      return;
    }
    if (!isViewingCurrentRevision) {
      _labelError =
          'Switch to the current transcript before editing a speaker label.';
      notifyListeners();
      return;
    }
    if (_labelSaving) return;
    _labelSaving = true;
    _labelError = null;
    notifyListeners();
    final trimmed = newLabel?.trim();
    try {
      final changed = await _store.saveSpeakerLabel(
        meetingId: meeting.id,
        expectedRevisionId: expectedRevisionId,
        newRevisionId: _newId(),
        createdAt: DateTime.now(),
        segmentId: segmentId,
        speaker: (trimmed == null || trimmed.isEmpty) ? null : trimmed,
      );
      if (changed) {
        final transcript = await _store.readCurrentTranscript(meeting.id);
        _segments = transcript?.segments ?? const [];
        _currentRevisionId = transcript?.id;
        _displayedRevisionId = transcript?.id;
      }
    } on StorageFailure catch (e) {
      _labelError = e.message;
    } catch (_) {
      _labelError = 'Could not save the speaker label. Try again.';
    } finally {
      _labelSaving = false;
      notifyListeners();
    }
  }

  // ---------------------------------------------------------------------
  // Transcript revision history (read-only browsing of past revisions).
  // ---------------------------------------------------------------------

  Future<void> loadRevisionHistory() async {
    final meeting = _open;
    if (meeting == null || _revisionsLoading) return;
    _revisionsLoading = true;
    _revisionsError = null;
    notifyListeners();
    try {
      final page = await _store.listTranscriptRevisions(
        meeting.id,
        limit: revisionHistoryPageSize,
      );
      _revisions = page.revisions;
    } on StorageFailure catch (e) {
      _revisionsError = e.message;
    } catch (_) {
      _revisionsError = 'Could not load transcript history. Try again.';
    } finally {
      _revisionsLoading = false;
      notifyListeners();
    }
  }

  /// Displays a past revision's segments without changing which revision is
  /// current. Speaker-label edits are disabled while a historical revision
  /// is shown; see [isViewingCurrentRevision].
  Future<void> viewRevision(String revisionId) async {
    final meeting = _open;
    if (meeting == null) return;
    _meetingError = null;
    notifyListeners();
    try {
      final revision = await _store.readTranscriptRevision(
        meeting.id,
        revisionId,
      );
      if (revision == null) {
        _meetingError =
            'That transcript revision is unavailable. Refresh and try again.';
      } else {
        _segments = revision.segments;
        _displayedRevisionId = revision.id;
      }
    } on StorageFailure catch (e) {
      _meetingError = e.message;
    } catch (_) {
      _meetingError = 'Could not read that transcript revision. Try again.';
    }
    notifyListeners();
  }

  Future<void> viewCurrentRevision() async {
    final meeting = _open;
    final revisionId = _currentRevisionId;
    if (meeting == null || revisionId == null) return;
    await viewRevision(revisionId);
  }

  // ---------------------------------------------------------------------
  // Transcript search.
  // ---------------------------------------------------------------------

  List<TranscriptSearchResult> _searchResults = const [];
  List<TranscriptSearchResult> get searchResults =>
      List.unmodifiable(_searchResults);

  bool _searching = false;
  bool get searching => _searching;

  String? _searchError;
  String? get searchError => _searchError;

  String _lastSearchQuery = '';
  String get lastSearchQuery => _lastSearchQuery;

  int _searchToken = 0;

  /// Runs a bounded transcript search. A later call always wins over an
  /// earlier one still in flight, so typed-ahead queries never show stale
  /// results; this is the in-flight guard for search.
  Future<void> search(String query) async {
    _lastSearchQuery = query;
    final trimmed = query.trim();
    final token = ++_searchToken;
    if (trimmed.isEmpty) {
      _searchResults = const [];
      _searchError = null;
      _searching = false;
      notifyListeners();
      return;
    }
    _searching = true;
    _searchError = null;
    notifyListeners();
    try {
      final results = await _store.searchTranscripts(
        trimmed,
        limit: searchResultLimit,
      );
      if (token != _searchToken) return;
      _searchResults = results;
    } on StorageFailure catch (e) {
      if (token != _searchToken) return;
      _searchError = e.message;
    } catch (_) {
      if (token != _searchToken) return;
      _searchError = 'Could not search transcripts. Try again.';
    } finally {
      if (token == _searchToken) {
        _searching = false;
        notifyListeners();
      }
    }
  }

  /// Opens the meeting a search result belongs to, focused on that segment.
  Future<void> openSearchResult(TranscriptSearchResult result) {
    return openMeeting(
      meetingId: result.source.meetingId,
      title: result.meetingTitle,
      startedAt: result.startedAt,
      focusSegmentId: result.source.segmentId,
    );
  }

  /// Checks whether a search result's quoted source still matches the
  /// stored transcript exactly. Call lazily (for example when a result
  /// becomes visible) since this is a separate read per citation.
  Future<SourceMatch> checkCitation(SourceReference source) {
    return _store.checkCurrentSource(source);
  }

  // ---------------------------------------------------------------------
  // Deletion: no delete API exists on EncryptedMeetingStore today.
  // ---------------------------------------------------------------------

  /// Always false: [EncryptedMeetingStore] exposes no method to delete a
  /// meeting or its audio. The view should render a disabled control.
  /// [needs data: delete API]
  bool get canDeleteMeeting => false;

  String _newId() {
    final millis = DateTime.now().microsecondsSinceEpoch;
    final suffix = _idRandom.nextInt(1 << 32).toRadixString(16).padLeft(8, '0');
    return '$millis-$suffix';
  }
}
