import 'dart:math';

import 'package:flutter/foundation.dart';

import '../../core/follow_up.dart';
import '../../storage/encrypted_meeting_store.dart';
import 'copilot_session_launcher.dart' as launcher;
import 'copilot_session_launcher.dart' show CopilotLaunchFailure;

/// Status values a commitment may hold. The store's `status` column is a
/// plain string; this is the closed set this feature writes and accepts.
const commitmentStatuses = <String>['open', 'done', 'dropped', 'proposed'];

/// Status values a draft may hold.
const draftStatuses = <String>['draft', 'reviewed', 'copied'];

/// Allowed statuses for [kind], used to validate input before it reaches
/// storage and to populate status pickers.
List<String> statusesFor(FollowUpKind kind) =>
    kind == FollowUpKind.commitment ? commitmentStatuses : draftStatuses;

const _pageSize = 10;

/// One page of [FollowUpItem]s plus the bookkeeping needed to keep paging
/// bounded: the list never grows past what the user explicitly asked to load.
@immutable
class FollowUpListState {
  const FollowUpListState({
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
  bool get isEmpty => items.isEmpty && !loading;

  FollowUpListState copyWith({
    List<FollowUpItem>? items,
    Object? nextAfterId = _unset,
    bool? loading,
    bool? loadingMore,
    Object? error = _unset,
  }) {
    return FollowUpListState(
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

/// A bounded page of a single item's linked sources.
@immutable
class FollowUpSourceListState {
  const FollowUpSourceListState({
    this.sources = const [],
    this.nextAfterPosition,
    this.loading = false,
    this.loadingMore = false,
    this.error,
  });

  final List<FollowUpSourceEntry> sources;
  final int? nextAfterPosition;
  final bool loading;
  final bool loadingMore;
  final String? error;

  bool get hasMore => nextAfterPosition != null;

  FollowUpSourceListState copyWith({
    List<FollowUpSourceEntry>? sources,
    Object? nextAfterPosition = _unset,
    bool? loading,
    bool? loadingMore,
    Object? error = _unset,
  }) {
    return FollowUpSourceListState(
      sources: sources ?? this.sources,
      nextAfterPosition: identical(nextAfterPosition, _unset)
          ? this.nextAfterPosition
          : nextAfterPosition as int?,
      loading: loading ?? this.loading,
      loadingMore: loadingMore ?? this.loadingMore,
      error: identical(error, _unset) ? this.error : error as String?,
    );
  }
}

/// A bounded page of a single item's model-generated suggestions. These are
/// read-only and kept out of [FollowUpListState]; they never overwrite a
/// user's edit, only [CommitmentsController.acceptSuggestion] copies text
/// out, and only when the user asks for it.
@immutable
class FollowUpSuggestionListState {
  const FollowUpSuggestionListState({
    this.suggestions = const [],
    this.nextAfterId,
    this.loading = false,
    this.loadingMore = false,
    this.error,
  });

  final List<FollowUpSuggestion> suggestions;
  final String? nextAfterId;
  final bool loading;
  final bool loadingMore;
  final String? error;

  bool get hasMore => nextAfterId != null;

  FollowUpSuggestionListState copyWith({
    List<FollowUpSuggestion>? suggestions,
    Object? nextAfterId = _unset,
    bool? loading,
    bool? loadingMore,
    Object? error = _unset,
  }) {
    return FollowUpSuggestionListState(
      suggestions: suggestions ?? this.suggestions,
      nextAfterId: identical(nextAfterId, _unset)
          ? this.nextAfterId
          : nextAfterId as String?,
      loading: loading ?? this.loading,
      loadingMore: loadingMore ?? this.loadingMore,
      error: identical(error, _unset) ? this.error : error as String?,
    );
  }
}

/// Text copied out of a suggestion for the user to review and save
/// explicitly; accepting a suggestion never writes to storage by itself.
@immutable
class AcceptedSuggestionDraft {
  const AcceptedSuggestionDraft({required this.text, this.owner, this.dueAt});

  final String text;
  final String? owner;
  final DateTime? dueAt;
}

/// Drives the commitments and drafts lists backed by
/// [EncryptedMeetingStore]'s `follow_up_*` tables.
///
/// Paging is keyset-based and bounded to [_pageSize] items per request;
/// nothing here ever loads a whole table. Edits are optimistic: a save
/// carries the version last seen for that item, and a version conflict
/// reports a message naming the next action (refresh) while leaving the
/// caller's in-progress text untouched, since this controller never holds
/// unsaved edit text itself.
class CommitmentsController extends ChangeNotifier {
  CommitmentsController({required EncryptedMeetingStore store})
    // ignore: prefer_initializing_formals
    : _store = store;

  final EncryptedMeetingStore _store;
  final _random = Random.secure();

  FollowUpListState _commitments = const FollowUpListState();
  FollowUpListState _drafts = const FollowUpListState();

  FollowUpListState stateFor(FollowUpKind kind) =>
      kind == FollowUpKind.commitment ? _commitments : _drafts;

  void _setStateFor(FollowUpKind kind, FollowUpListState state) {
    if (kind == FollowUpKind.commitment) {
      _commitments = state;
    } else {
      _drafts = state;
    }
    notifyListeners();
  }

  final _creating = <FollowUpKind, bool>{};
  bool isCreating(FollowUpKind kind) => _creating[kind] ?? false;

  final _savingItem = <String, bool>{};
  bool isSaving(String itemId) => _savingItem[itemId] ?? false;

  /// Per-item message such as a version conflict; cleared by
  /// [clearItemError] once the user has acted on it.
  final _itemError = <String, String>{};
  String? errorFor(String itemId) => _itemError[itemId];

  void clearItemError(String itemId) {
    if (_itemError.remove(itemId) != null) notifyListeners();
  }

  final _sourcesByItem = <String, FollowUpSourceListState>{};
  FollowUpSourceListState sourcesFor(String itemId) =>
      _sourcesByItem[itemId] ?? const FollowUpSourceListState();

  final _suggestionsByItem = <String, FollowUpSuggestionListState>{};
  FollowUpSuggestionListState suggestionsFor(String itemId) =>
      _suggestionsByItem[itemId] ?? const FollowUpSuggestionListState();

  String _newId() => List<int>.generate(
    16,
    (_) => _random.nextInt(256),
  ).map((byte) => byte.toRadixString(16).padLeft(2, '0')).join();

  /// Loads the first page, discarding any pages already loaded.
  Future<void> loadFirstPage(FollowUpKind kind) async {
    final current = stateFor(kind);
    if (current.loading) return;
    _setStateFor(kind, current.copyWith(loading: true, error: null));
    try {
      final page = await _store.listFollowUpItems(kind, limit: _pageSize);
      _setStateFor(
        kind,
        FollowUpListState(items: page.items, nextAfterId: page.nextAfterId),
      );
    } catch (e) {
      _setStateFor(
        kind,
        stateFor(kind).copyWith(loading: false, error: _messageOf(e)),
      );
    }
  }

  /// Reloads from the start, replacing the currently loaded items with a
  /// single fresh page. This is the "refresh" a conflict message points the
  /// user at; it intentionally does not re-walk every page previously
  /// loaded via [loadMore], so it stays bounded.
  Future<void> refresh(FollowUpKind kind) => loadFirstPage(kind);

  /// Loads the next bounded page after the last-seen id, appending to the
  /// already-loaded items.
  Future<void> loadMore(FollowUpKind kind) async {
    final current = stateFor(kind);
    if (current.loading || current.loadingMore || !current.hasMore) return;
    _setStateFor(kind, current.copyWith(loadingMore: true, error: null));
    try {
      final page = await _store.listFollowUpItems(
        kind,
        limit: _pageSize,
        afterId: current.nextAfterId,
      );
      _setStateFor(
        kind,
        stateFor(kind).copyWith(
          items: [...current.items, ...page.items],
          nextAfterId: page.nextAfterId,
          loadingMore: false,
        ),
      );
    } catch (e) {
      _setStateFor(
        kind,
        stateFor(kind).copyWith(loadingMore: false, error: _messageOf(e)),
      );
    }
  }

  final Set<String> _selected = {};
  Set<String> get selectedIds => Set.unmodifiable(_selected);

  void toggleSelected(String id) {
    if (!_selected.remove(id)) _selected.add(id);
    notifyListeners();
  }

  void clearSelection() {
    _selected.clear();
    notifyListeners();
  }

  /// Selected commitments among the loaded items, for a Copilot session.
  List<FollowUpItem> get selectedItems => [
    for (final item in stateFor(FollowUpKind.commitment).items)
      if (_selected.contains(item.id)) item,
  ];

  /// Opens a Copilot CLI session with the selected commitments as context.
  Future<String?> openCopilotSession() async {
    try {
      await launcher.openCopilotSession(_store, [
        // This older list has no meeting at hand; the Focus page chooses
        // the meeting material.
        for (final item in selectedItems)
          (
            item: item,
            meetingId: '',
            meetingTitle: 'Meeting',
            meetingStart: item.createdAt,
          ),
      ]);
      return null;
    } on CopilotLaunchFailure catch (e) {
      return e.message;
    } catch (_) {
      return 'The Copilot session could not be started.';
    }
  }

  /// Accepts a proposed commitment, or rejects it as dropped.
  Future<bool> review(FollowUpItem item, {required bool accept}) => save(
    item,
    text: item.text,
    status: accept ? 'open' : 'dropped',
    owner: item.owner,
    dueAt: item.dueAt,
  );

  /// Creates a new item of [kind]. Returns true on success. Guards against
  /// double submit while a create for that kind is already in flight.
  Future<bool> create(
    FollowUpKind kind, {
    required String text,
    String? owner,
    DateTime? dueAt,
  }) async {
    if (isCreating(kind)) return false;
    final trimmed = text.trim();
    if (trimmed.isEmpty) {
      _setStateFor(
        kind,
        stateFor(kind).copyWith(error: 'Enter some text before saving.'),
      );
      return false;
    }
    _creating[kind] = true;
    notifyListeners();
    try {
      final now = DateTime.now().toUtc();
      final item = FollowUpItem(
        id: _newId(),
        kind: kind,
        text: trimmed,
        status: kind == FollowUpKind.commitment
            ? 'open'
            : statusesFor(kind).first,
        version: 0,
        createdAt: now,
        updatedAt: now,
        owner: owner,
        dueAt: dueAt,
      );
      await _store.createFollowUpItem(item);
      // Ids are random, so list order (by id) does not reflect recency; the
      // new item is shown first locally until the next refresh re-sorts it.
      final current = stateFor(kind);
      _setStateFor(
        kind,
        current.copyWith(items: [item, ...current.items], error: null),
      );
      return true;
    } catch (e) {
      _setStateFor(kind, stateFor(kind).copyWith(error: _messageOf(e)));
      return false;
    } finally {
      _creating[kind] = false;
      notifyListeners();
    }
  }

  /// Saves an edit to [item] with the given new field values, using
  /// [item.version] as the expected version. On a version conflict (another
  /// edit landed first) this leaves [item] as last loaded and records a
  /// message naming the next action; it never touches the caller's own
  /// unsaved text since that text lives in the view, not here.
  Future<bool> save(
    FollowUpItem item, {
    required String text,
    required String status,
    String? owner,
    DateTime? dueAt,
  }) async {
    if (isSaving(item.id)) return false;
    final trimmed = text.trim();
    if (trimmed.isEmpty) {
      _itemError[item.id] = 'Enter some text before saving.';
      notifyListeners();
      return false;
    }
    if (!statusesFor(item.kind).contains(status)) {
      _itemError[item.id] = 'Choose a valid status before saving.';
      notifyListeners();
      return false;
    }
    _savingItem[item.id] = true;
    notifyListeners();
    try {
      final updatedAt = DateTime.now().toUtc();
      await _store.updateFollowUpItem(
        id: item.id,
        expectedVersion: item.version,
        text: trimmed,
        status: status,
        owner: owner,
        dueAt: dueAt,
        updatedAt: updatedAt,
      );
      final saved = FollowUpItem(
        id: item.id,
        kind: item.kind,
        text: trimmed,
        status: status,
        version: item.version + 1,
        createdAt: item.createdAt,
        updatedAt: updatedAt,
        owner: owner,
        dueAt: dueAt,
      );
      _replaceItem(saved);
      _itemError.remove(item.id);
      return true;
    } on StorageFailure catch (e) {
      // The store's message already names the next action (refresh); keep
      // it verbatim so storage's own wording is not duplicated here.
      _itemError[item.id] = e.message;
      return false;
    } catch (e) {
      _itemError[item.id] = _messageOf(e);
      return false;
    } finally {
      _savingItem[item.id] = false;
      notifyListeners();
    }
  }

  void _replaceItem(FollowUpItem updated) {
    final kind = updated.kind;
    final current = stateFor(kind);
    final items = [
      for (final existing in current.items)
        if (existing.id == updated.id) updated else existing,
    ];
    _setStateFor(kind, current.copyWith(items: items));
  }

  /// Loads the first page of sources linked directly to [itemId].
  Future<void> loadSources(String itemId) async {
    final current = sourcesFor(itemId);
    if (current.loading) return;
    _sourcesByItem[itemId] = current.copyWith(loading: true, error: null);
    notifyListeners();
    try {
      final page = await _store.listFollowUpItemSources(
        itemId,
        limit: _pageSize,
      );
      _sourcesByItem[itemId] = FollowUpSourceListState(
        sources: page.sources,
        nextAfterPosition: page.nextAfterPosition,
      );
    } catch (e) {
      _sourcesByItem[itemId] = sourcesFor(itemId)
          .copyWith(loading: false, error: _messageOf(e));
    }
    notifyListeners();
  }

  Future<void> loadMoreSources(String itemId) async {
    final current = sourcesFor(itemId);
    if (current.loading || current.loadingMore || !current.hasMore) return;
    _sourcesByItem[itemId] = current.copyWith(loadingMore: true, error: null);
    notifyListeners();
    try {
      final page = await _store.listFollowUpItemSources(
        itemId,
        limit: _pageSize,
        afterPosition: current.nextAfterPosition,
      );
      _sourcesByItem[itemId] = sourcesFor(itemId).copyWith(
        sources: [...current.sources, ...page.sources],
        nextAfterPosition: page.nextAfterPosition,
        loadingMore: false,
      );
    } catch (e) {
      _sourcesByItem[itemId] = sourcesFor(itemId)
          .copyWith(loadingMore: false, error: _messageOf(e));
    }
    notifyListeners();
  }

  /// Loads the first page of model-generated suggestions for [itemId].
  /// These are always rendered separately from the item's own text.
  Future<void> loadSuggestions(String itemId) async {
    final current = suggestionsFor(itemId);
    if (current.loading) return;
    _suggestionsByItem[itemId] = current.copyWith(loading: true, error: null);
    notifyListeners();
    try {
      final page = await _store.listFollowUpSuggestions(
        itemId,
        limit: _pageSize,
      );
      _suggestionsByItem[itemId] = FollowUpSuggestionListState(
        suggestions: page.suggestions,
        nextAfterId: page.nextAfterId,
      );
    } catch (e) {
      _suggestionsByItem[itemId] = suggestionsFor(itemId)
          .copyWith(loading: false, error: _messageOf(e));
    }
    notifyListeners();
  }

  Future<void> loadMoreSuggestions(String itemId) async {
    final current = suggestionsFor(itemId);
    if (current.loading || current.loadingMore || !current.hasMore) return;
    _suggestionsByItem[itemId] = current.copyWith(
      loadingMore: true,
      error: null,
    );
    notifyListeners();
    try {
      final page = await _store.listFollowUpSuggestions(
        itemId,
        limit: _pageSize,
        afterId: current.nextAfterId,
      );
      _suggestionsByItem[itemId] = suggestionsFor(itemId).copyWith(
        suggestions: [...current.suggestions, ...page.suggestions],
        nextAfterId: page.nextAfterId,
        loadingMore: false,
      );
    } catch (e) {
      _suggestionsByItem[itemId] = suggestionsFor(itemId)
          .copyWith(loadingMore: false, error: _messageOf(e));
    }
    notifyListeners();
  }

  /// Copies a suggestion's text (and owner/due date, if any) out for the
  /// user to place into their own edit and save explicitly. This never
  /// writes to storage and never touches the item in place: accepting is
  /// the user's act, not this controller's.
  AcceptedSuggestionDraft acceptSuggestion(FollowUpSuggestion suggestion) {
    return AcceptedSuggestionDraft(
      text: suggestion.text,
      owner: suggestion.owner,
      dueAt: suggestion.dueAt,
    );
  }

  /// True if [source] is reported by the store as no longer a trustworthy
  /// citation (meeting, revision or quotation changed, or unavailable).
  bool isSourceDetached(FollowUpSource source) => source.detached;

  String _messageOf(Object error) {
    if (error is StorageFailure) return error.message;
    return 'Something went wrong. Try again.';
  }
}
