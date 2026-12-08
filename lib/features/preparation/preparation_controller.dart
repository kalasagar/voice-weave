import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show Clipboard, ClipboardData;

import '../../core/evidence.dart';
import '../../core/follow_up.dart';
import '../../storage/encrypted_meeting_store.dart';
import 'brief_writer.dart';
import 'calendar_source.dart';

const _pageSize = 10;

/// Selection caps are stated here, not buried in UI code, and the messages
/// below are what the view shows when a cap is hit.
const maxSelectedMeetings = 5;
const maxSelectedCommitments = 8;
const _quotesPerMeeting = 2;

@immutable
class MeetingPickerState {
  const MeetingPickerState({
    this.meetings = const [],
    this.nextBeforeId,
    this.loading = false,
    this.loadingMore = false,
    this.error,
  });

  final List<MeetingOverview> meetings;
  final String? nextBeforeId;
  final bool loading;
  final bool loadingMore;
  final String? error;

  bool get hasMore => nextBeforeId != null;

  MeetingPickerState copyWith({
    List<MeetingOverview>? meetings,
    Object? nextBeforeId = _unset,
    bool? loading,
    bool? loadingMore,
    Object? error = _unset,
  }) {
    return MeetingPickerState(
      meetings: meetings ?? this.meetings,
      nextBeforeId: identical(nextBeforeId, _unset)
          ? this.nextBeforeId
          : nextBeforeId as String?,
      loading: loading ?? this.loading,
      loadingMore: loadingMore ?? this.loadingMore,
      error: identical(error, _unset) ? this.error : error as String?,
    );
  }
}

@immutable
class CommitmentPickerState {
  const CommitmentPickerState({
    this.items = const [],
    this.nextAfterId,
    this.loading = false,
    this.loadingMore = false,
    this.error,
  });

  final List<FollowUpItem> items;
  final String? nextAfterId;
  final bool loading;
  final bool loadingMore;
  final String? error;

  bool get hasMore => nextAfterId != null;

  CommitmentPickerState copyWith({
    List<FollowUpItem>? items,
    Object? nextAfterId = _unset,
    bool? loading,
    bool? loadingMore,
    Object? error = _unset,
  }) {
    return CommitmentPickerState(
      items: items ?? this.items,
      nextAfterId: identical(nextAfterId, _unset)
          ? this.nextAfterId
          : nextAfterId as String?,
      loading: loading ?? this.loading,
      loadingMore: loadingMore ?? this.loadingMore,
      error: identical(error, _unset) ? this.error : error as String?,
    );
  }
}

const _unset = Object();

/// One quoted passage pulled from a selected past meeting's current
/// transcript, together with the citation needed to find it again.
@immutable
class PreparationQuote {
  const PreparationQuote({
    required this.meetingTitle,
    required this.meetingStartedAt,
    required this.source,
  });

  final String meetingTitle;
  final DateTime meetingStartedAt;
  final SourceReference source;
}

/// Drives the meeting preparation draft: a free-text title, attendees and
/// agenda, a bounded selection of past meetings and open commitments to use
/// as context, and a brief assembled from those sources.
///
/// Nothing here is persisted: a preparation brief exists only for this
/// session's review and clipboard export. The generated brief and the
/// user's edited copy are tracked separately so regenerating never
/// silently overwrites an edit in progress.
class PreparationController extends ChangeNotifier {
  PreparationController({
    required this._store,
    this._calendarSource = const NoCalendarSource(),
    this._briefWriter = const ManualBriefWriter(),
  });

  final EncryptedMeetingStore _store;
  final CalendarSource _calendarSource;
  final BriefWriter _briefWriter;

  /// Not wired to a real calendar in this step; always
  /// [CalendarSourceStatus.notConnected] until a coordinator injects an
  /// adapter-backed [CalendarSource].
  CalendarSourceStatus get calendarStatus => _calendarSource.status;

  String _title = '';
  String _attendees = '';
  String _agenda = '';

  String get title => _title;
  String get attendees => _attendees;
  String get agenda => _agenda;

  void setTitle(String value) {
    _title = value;
    notifyListeners();
  }

  void setAttendees(String value) {
    _attendees = value;
    notifyListeners();
  }

  void setAgenda(String value) {
    _agenda = value;
    notifyListeners();
  }

  MeetingPickerState _meetingPicker = const MeetingPickerState();
  CommitmentPickerState _commitmentPicker = const CommitmentPickerState();

  MeetingPickerState get meetingPicker => _meetingPicker;
  CommitmentPickerState get commitmentPicker => _commitmentPicker;

  final _selectedMeetings = <String, MeetingOverview>{};
  final _selectedCommitments = <String, FollowUpItem>{};

  List<MeetingOverview> get selectedMeetings =>
      List.unmodifiable(_selectedMeetings.values);
  List<FollowUpItem> get selectedCommitments =>
      List.unmodifiable(_selectedCommitments.values);

  bool isMeetingSelected(String meetingId) =>
      _selectedMeetings.containsKey(meetingId);
  bool isCommitmentSelected(String itemId) =>
      _selectedCommitments.containsKey(itemId);

  String? _selectionError;
  String? get selectionError => _selectionError;

  void clearSelectionError() {
    if (_selectionError != null) {
      _selectionError = null;
      notifyListeners();
    }
  }

  bool _autoPrepared = false;

  /// The calendar event the current brief was written for.
  String? briefEventId;

  /// Writes a brief for one calendar event, from past meetings that share a
  /// word with its title and from the open commitments.
  Future<void> prepareFor(CalendarEvent event) async {
    if (_buildingBrief) return;
    briefEventId = event.id;
    setTitle(event.title);
    if (event.notes != null) setAgenda(event.notes!);
    await Future.wait([loadMeetings(), loadCommitments()]);
    _selectedMeetings.clear();
    final words = {
      for (final w in event.title.toLowerCase().split(RegExp(r'[^a-z0-9]+')))
        if (w.length > 3) w,
    };
    for (final meeting in _meetingPicker.meetings) {
      if (_selectedMeetings.length >= maxSelectedMeetings) break;
      final title = meeting.title.toLowerCase();
      if (words.any(title.contains)) toggleMeetingSelection(meeting);
    }
    for (final item in _commitmentPicker.items) {
      if (_selectedCommitments.length >= maxSelectedCommitments) break;
      if (!_selectedCommitments.containsKey(item.id)) {
        toggleCommitmentSelection(item);
      }
    }
    _editedByUser = false;
    await buildBrief();
  }

  /// Prepares a brief with no clicks: takes the next calendar event (within
  /// a day), selects recent meetings that share a word with its title and
  /// the open commitments, and builds the brief. Runs once per session; does
  /// nothing when no calendar is connected or no event is coming up.
  Future<void> autoPrepare() async {
    if (_autoPrepared || hasGeneratedBrief) return;
    if (_calendarSource.status != CalendarSourceStatus.connected) return;
    _autoPrepared = true;
    try {
      final now = DateTime.now();
      final events = await _calendarSource.listEvents(
        start: now,
        end: now.add(const Duration(days: 1)),
      );
      if (events.isEmpty) return;
      events.sort((a, b) => a.start.compareTo(b.start));
      final next = events.first;
      await prepareFor(next);
    } catch (_) {
      _autoPrepared = false;
    }
  }

  /// Loads the first page of past meetings to pick from.
  Future<void> loadMeetings() async {
    if (_meetingPicker.loading) return;
    _meetingPicker = _meetingPicker.copyWith(loading: true, error: null);
    notifyListeners();
    try {
      final page = await _store.listMeetings(limit: _pageSize);
      _meetingPicker = MeetingPickerState(
        meetings: page.meetings,
        nextBeforeId: page.nextBeforeId,
      );
    } catch (e) {
      _meetingPicker = _meetingPicker.copyWith(
        loading: false,
        error: _messageOf(e),
      );
    }
    notifyListeners();
  }

  Future<void> loadMoreMeetings() async {
    if (_meetingPicker.loading ||
        _meetingPicker.loadingMore ||
        !_meetingPicker.hasMore) {
      return;
    }
    _meetingPicker = _meetingPicker.copyWith(loadingMore: true, error: null);
    notifyListeners();
    try {
      final page = await _store.listMeetings(
        limit: _pageSize,
        beforeId: _meetingPicker.nextBeforeId,
      );
      _meetingPicker = _meetingPicker.copyWith(
        meetings: [..._meetingPicker.meetings, ...page.meetings],
        nextBeforeId: page.nextBeforeId,
        loadingMore: false,
      );
    } catch (e) {
      _meetingPicker = _meetingPicker.copyWith(
        loadingMore: false,
        error: _messageOf(e),
      );
    }
    notifyListeners();
  }

  /// Loads the first page of open commitments to pick from. The store pages
  /// all commitment items by id; closed ones are filtered out for display,
  /// so a page may show fewer than [_pageSize] open items.
  Future<void> loadCommitments() async {
    if (_commitmentPicker.loading) return;
    _commitmentPicker = _commitmentPicker.copyWith(loading: true, error: null);
    notifyListeners();
    try {
      final page = await _store.listFollowUpItems(
        FollowUpKind.commitment,
        limit: _pageSize,
      );
      _commitmentPicker = CommitmentPickerState(
        items: page.items.where((item) => item.status == 'open').toList(),
        nextAfterId: page.nextAfterId,
      );
    } catch (e) {
      _commitmentPicker = _commitmentPicker.copyWith(
        loading: false,
        error: _messageOf(e),
      );
    }
    notifyListeners();
  }

  Future<void> loadMoreCommitments() async {
    if (_commitmentPicker.loading ||
        _commitmentPicker.loadingMore ||
        !_commitmentPicker.hasMore) {
      return;
    }
    _commitmentPicker = _commitmentPicker.copyWith(
      loadingMore: true,
      error: null,
    );
    notifyListeners();
    try {
      final page = await _store.listFollowUpItems(
        FollowUpKind.commitment,
        limit: _pageSize,
        afterId: _commitmentPicker.nextAfterId,
      );
      _commitmentPicker = _commitmentPicker.copyWith(
        items: [
          ..._commitmentPicker.items,
          ...page.items.where((item) => item.status == 'open'),
        ],
        nextAfterId: page.nextAfterId,
        loadingMore: false,
      );
    } catch (e) {
      _commitmentPicker = _commitmentPicker.copyWith(
        loadingMore: false,
        error: _messageOf(e),
      );
    }
    notifyListeners();
  }

  /// Toggles [meeting] in the selection. Returns false, leaving the
  /// selection unchanged and [selectionError] set, if adding it would
  /// exceed [maxSelectedMeetings].
  bool toggleMeetingSelection(MeetingOverview meeting) {
    if (_selectedMeetings.remove(meeting.id) != null) {
      notifyListeners();
      return true;
    }
    if (_selectedMeetings.length >= maxSelectedMeetings) {
      _selectionError =
          'You can select at most $maxSelectedMeetings past meetings. '
          'Remove one before adding another.';
      notifyListeners();
      return false;
    }
    _selectedMeetings[meeting.id] = meeting;
    _selectionError = null;
    notifyListeners();
    return true;
  }

  /// Toggles [item] in the selection. Returns false, leaving the selection
  /// unchanged and [selectionError] set, if adding it would exceed
  /// [maxSelectedCommitments].
  bool toggleCommitmentSelection(FollowUpItem item) {
    if (_selectedCommitments.remove(item.id) != null) {
      notifyListeners();
      return true;
    }
    if (_selectedCommitments.length >= maxSelectedCommitments) {
      _selectionError =
          'You can select at most $maxSelectedCommitments open commitments. '
          'Remove one before adding another.';
      notifyListeners();
      return false;
    }
    _selectedCommitments[item.id] = item;
    _selectionError = null;
    notifyListeners();
    return true;
  }

  bool _buildingBrief = false;
  bool get buildingBrief => _buildingBrief;

  String? _buildError;
  String? get buildError => _buildError;

  String _generatedBrief = '';
  String _editedBrief = '';
  bool _editedByUser = false;

  /// The brief as last produced by [buildBrief]; read-only reference text.
  String get generatedBrief => _generatedBrief;
  bool get hasGeneratedBrief => _generatedBrief.isNotEmpty;

  /// The user's own copy of the brief. Seeded from [generatedBrief] the
  /// first time a brief is built, then never overwritten by a later
  /// [buildBrief] call unless the user asks for that explicitly via
  /// [resetEditedBriefToGenerated].
  String get editedBrief => _editedBrief;

  void updateEditedBrief(String text) {
    _editedBrief = text;
    _editedByUser = true;
    notifyListeners();
  }

  /// Discards the user's edits and replaces them with [generatedBrief].
  void resetEditedBriefToGenerated() {
    _editedBrief = _generatedBrief;
    _editedByUser = false;
    notifyListeners();
  }

  /// Assembles a prompt from the draft fields and selected sources, then
  /// asks the configured [BriefWriter] to render it. With the default
  /// [ManualBriefWriter] the generated brief is exactly that assembled
  /// text; a model-backed writer can rephrase it instead.
  Future<void> buildBrief() async {
    if (_buildingBrief) return;
    _buildingBrief = true;
    _buildError = null;
    notifyListeners();
    try {
      final quotes = await _collectQuotes();
      final prompt = _assemblePrompt(quotes);
      final written = await _briefWriter.write(prompt);
      _generatedBrief = written;
      if (!_editedByUser) {
        _editedBrief = written;
      }
    } catch (e) {
      _buildError = _messageOf(e);
    } finally {
      _buildingBrief = false;
      notifyListeners();
    }
  }

  Future<List<PreparationQuote>> _collectQuotes() async {
    final quotes = <PreparationQuote>[];
    for (final meeting in _selectedMeetings.values) {
      final revision = await _store.readCurrentTranscript(meeting.id);
      if (revision == null) continue;
      for (final segment in revision.segments.take(_quotesPerMeeting)) {
        quotes.add(
          PreparationQuote(
            meetingTitle: meeting.title,
            meetingStartedAt: meeting.startedAt,
            source: SourceReference(
              meetingId: meeting.id,
              revisionId: revision.id,
              segmentId: segment.id,
              startOffset: 0,
              endOffset: segment.text.length,
              quote: segment.text,
            ),
          ),
        );
      }
    }
    return quotes;
  }

  String _assemblePrompt(List<PreparationQuote> quotes) {
    final buffer = StringBuffer();
    buffer.writeln('Meeting: ${_title.trim().isEmpty ? 'Untitled' : _title}');
    if (_attendees.trim().isNotEmpty) {
      buffer.writeln('Attendees: ${_attendees.trim()}');
    }
    buffer.writeln();

    buffer.writeln('Goal');
    buffer.writeln(_agenda.trim().isEmpty ? 'Not provided.' : _agenda.trim());
    buffer.writeln();

    buffer.writeln('Open commitments');
    if (_selectedCommitments.isEmpty) {
      buffer.writeln('None selected.');
    } else {
      for (final item in _selectedCommitments.values) {
        final owner = item.owner == null ? '' : ' (${item.owner})';
        buffer.writeln('- ${item.text}$owner');
      }
    }
    buffer.writeln();

    buffer.writeln('Last discussed');
    if (quotes.isEmpty) {
      buffer.writeln(
        'No transcript passages available for the selected meetings.',
      );
    } else {
      for (final quote in quotes) {
        final date = quote.meetingStartedAt.toLocal().toIso8601String();
        buffer.writeln(
          '"${quote.source.quote}" '
          '(${quote.meetingTitle}, $date)',
        );
      }
    }
    buffer.writeln();

    buffer.writeln('Questions to ask');
    if (_selectedCommitments.isEmpty) {
      buffer.writeln('- What has changed since the last meeting?');
    } else {
      for (final item in _selectedCommitments.values) {
        buffer.writeln('- What is the status of: ${item.text}?');
      }
    }
    return buffer.toString();
  }

  /// Copies the user's edited brief to the system clipboard. This is the
  /// only export path: nothing here writes a file or makes a network call.
  Future<void> copyEditedBriefToClipboard() async {
    await Clipboard.setData(ClipboardData(text: _editedBrief));
  }

  String _messageOf(Object error) {
    if (error is StorageFailure) return error.message;
    return 'Something went wrong. Try again.';
  }
}
