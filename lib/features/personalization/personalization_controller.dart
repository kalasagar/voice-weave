import 'dart:math';

import 'package:flutter/foundation.dart';

import '../../storage/encrypted_meeting_store.dart';

/// Style labels this feature writes and accepts. The store's `style` column
/// is a plain string; this is the closed set used to validate input and
/// populate style pickers. Personalization only ever suggests a rendering
/// in the chosen style; the dictated source text is never altered.
const appStyleChoices = <String>['verbatim', 'clean-up', 'rewrite'];

const _pageSize = 25;

const _unset = Object();

/// One bounded page of [VocabularyTerm]s plus the paging and in-flight
/// bookkeeping the view needs. Paging never grows past what the user
/// explicitly asked to load.
@immutable
class VocabularyListState {
  const VocabularyListState({
    this.terms = const [],
    this.nextAfterId,
    this.loading = false,
    this.loadingMore = false,
    this.error,
  });

  final List<VocabularyTerm> terms;
  final String? nextAfterId;
  final bool loading;
  final bool loadingMore;
  final String? error;

  bool get hasMore => nextAfterId != null;
  bool get isEmpty => terms.isEmpty && !loading;

  VocabularyListState copyWith({
    List<VocabularyTerm>? terms,
    Object? nextAfterId = _unset,
    bool? loading,
    bool? loadingMore,
    Object? error = _unset,
  }) {
    return VocabularyListState(
      terms: terms ?? this.terms,
      nextAfterId: identical(nextAfterId, _unset)
          ? this.nextAfterId
          : nextAfterId as String?,
      loading: loading ?? this.loading,
      loadingMore: loadingMore ?? this.loadingMore,
      error: identical(error, _unset) ? this.error : error as String?,
    );
  }
}

/// One bounded page of [AppStyle]s plus the paging and in-flight
/// bookkeeping the view needs.
@immutable
class AppStyleListState {
  const AppStyleListState({
    this.styles = const [],
    this.nextAfterId,
    this.loading = false,
    this.loadingMore = false,
    this.error,
  });

  final List<AppStyle> styles;
  final String? nextAfterId;
  final bool loading;
  final bool loadingMore;
  final String? error;

  bool get hasMore => nextAfterId != null;
  bool get isEmpty => styles.isEmpty && !loading;

  AppStyleListState copyWith({
    List<AppStyle>? styles,
    Object? nextAfterId = _unset,
    bool? loading,
    bool? loadingMore,
    Object? error = _unset,
  }) {
    return AppStyleListState(
      styles: styles ?? this.styles,
      nextAfterId: identical(nextAfterId, _unset)
          ? this.nextAfterId
          : nextAfterId as String?,
      loading: loading ?? this.loading,
      loadingMore: loadingMore ?? this.loadingMore,
      error: identical(error, _unset) ? this.error : error as String?,
    );
  }
}

/// Drives the vocabulary and app-style lists backed by
/// [EncryptedMeetingStore]'s `vocabulary_terms` and `app_styles` tables.
///
/// Paging is keyset-based and bounded to [_pageSize] entries per request.
/// Edits are optimistic: a save carries the version last seen for that
/// entry, and a version conflict reports the store's message, which names
/// the next action (refresh), while leaving the caller's in-progress edit
/// untouched, since this controller never holds unsaved edit text itself.
/// Names that keep coming up in meetings, grouped when they are spelled or
/// heard differently ("Priya", "Pria"), so the user can say they are one
/// thing and how to write it.
@immutable
class SuggestionGroup {
  const SuggestionGroup({
    required this.variants,
    required this.quote,
    required this.meeting,
  });

  /// Each spelling that was heard, with how often. Most frequent first.
  final List<MapEntry<String, int>> variants;

  /// One sentence the most frequent spelling appeared in.
  final String quote;
  final String meeting;

  String get primary => variants.first.key;
  int get total => variants.fold(0, (a, e) => a + e.value);
  bool get isSameThing => variants.length > 1;
  String get key => variants.map((e) => e.key).join('|');
}

class PersonalizationController extends ChangeNotifier {
  PersonalizationController({required EncryptedMeetingStore store})
    // ignore: prefer_initializing_formals
    : _store = store;

  final EncryptedMeetingStore _store;
  final _random = Random.secure();

  VocabularyListState _vocabulary = const VocabularyListState();
  VocabularyListState get vocabulary => _vocabulary;

  AppStyleListState _appStyles = const AppStyleListState();
  AppStyleListState get appStyles => _appStyles;

  bool _creatingTerm = false;
  bool get isCreatingTerm => _creatingTerm;

  final _savingTerm = <String, bool>{};
  bool isSavingTerm(String id) => _savingTerm[id] ?? false;

  final _termError = <String, String>{};
  String? termErrorFor(String id) => _termError[id];

  void clearTermError(String id) {
    if (_termError.remove(id) != null) notifyListeners();
  }

  bool _creatingStyle = false;
  bool get isCreatingStyle => _creatingStyle;

  final _savingStyle = <String, bool>{};
  bool isSavingStyle(String id) => _savingStyle[id] ?? false;

  final _styleError = <String, String>{};
  String? styleErrorFor(String id) => _styleError[id];

  void clearStyleError(String id) {
    if (_styleError.remove(id) != null) notifyListeners();
  }

  String _newId() => List<int>.generate(
    16,
    (_) => _random.nextInt(256),
  ).map((byte) => byte.toRadixString(16).padLeft(2, '0')).join();

  // --- Suggestions from meetings -------------------------------------

  List<String> _suggested = const [];

  /// Names, product words and acronyms that keep appearing in recent
  /// transcripts and are not in the vocabulary yet.
  List<String> get suggestedTerms => _suggested;

  static final _word = RegExp(r"[A-Za-z][A-Za-z0-9]{2,}");

  List<SuggestionGroup> _groups = const [];
  List<SuggestionGroup> get suggestionGroups => _groups;

  Future<void> loadSuggestions() async {
    try {
      final page = await _store.listMeetings(limit: 10);
      final counts = <String, int>{};
      final quotes = <String, (String, String)>{};
      for (final meeting in page.meetings) {
        final revision = await _store.readCurrentTranscript(meeting.id);
        if (revision == null) continue;
        for (final segment in revision.segments) {
          final before = counts.keys.toSet();
          _countCandidates(segment.text, counts);
          for (final w in counts.keys) {
            if (!before.contains(w)) quotes[w] = (segment.text, meeting.title);
          }
        }
      }
      final known = <String>{};
      for (final v in _vocabulary.terms) {
        known.add(v.term.toLowerCase());
        for (final s in (v.spokenForm ?? '').split(RegExp(r'[,;]'))) {
          if (s.trim().isNotEmpty) known.add(s.trim().toLowerCase());
        }
      }
      final words =
          counts.entries
              .where((e) => !known.contains(e.key.toLowerCase()))
              .toList()
            ..sort((a, b) => b.value.compareTo(a.value));
      final clusters = <List<MapEntry<String, int>>>[];
      for (final w in words) {
        final home = clusters.where(
          (c) => c.any((m) => _soundsAlike(m.key, w.key)),
        );
        if (home.isEmpty) {
          clusters.add([w]);
        } else {
          home.first.add(w);
        }
      }
      final groups = <SuggestionGroup>[
        for (final c in clusters)
          if (c.length > 1 || c.first.value >= 2)
            SuggestionGroup(
              variants: c,
              quote: quotes[c.first.key]?.$1 ?? '',
              meeting: quotes[c.first.key]?.$2 ?? '',
            ),
      ];
      groups.sort((a, b) {
        final s = (b.isSameThing ? 1 : 0) - (a.isSameThing ? 1 : 0);
        return s != 0 ? s : b.total.compareTo(a.total);
      });
      _groups = groups.take(8).toList();
      _suggested = [for (final g in _groups) g.primary];
      notifyListeners();
    } catch (_) {
      // Suggestions are optional; the list simply stays as it was.
    }
  }

  /// Rough "same name, spelled differently": same first letter, similar
  /// length, and a small edit distance or the same consonant skeleton.
  static bool _soundsAlike(String a, String b) {
    final x = a.toLowerCase();
    final y = b.toLowerCase();
    if (x == y || x.isEmpty || y.isEmpty || x[0] != y[0]) return false;
    if ((x.length - y.length).abs() > 2 || x.length < 4 || y.length < 4) {
      return false;
    }
    String skeleton(String s) => s
        .replaceAll('ph', 'f')
        .replaceAll(RegExp(r'[aeiouyhw]'), '')
        .replaceAllMapped(RegExp(r'(.)\1+'), (m) => m.group(1)!);
    if (skeleton(x).length >= 2 && skeleton(x) == skeleton(y)) return true;
    return _distance(x, y) <= 2;
  }

  static int _distance(String a, String b) {
    var prev = List<int>.generate(b.length + 1, (i) => i);
    for (var i = 1; i <= a.length; i++) {
      final cur = <int>[i];
      for (var j = 1; j <= b.length; j++) {
        cur.add(
          [
            prev[j] + 1,
            cur[j - 1] + 1,
            prev[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1),
          ].reduce((p, q) => p < q ? p : q),
        );
      }
      prev = cur;
    }
    return prev[b.length];
  }

  static const _notNames = {
    'the',
    'and',
    'but',
    'that',
    'this',
    'okay',
    'thanks',
    'thank',
    'good',
    'great',
    'sure',
    'yes',
    'yeah',
    'not',
    'now',
    'then',
    'here',
    'there',
    'what',
    'when',
    'where',
    'why',
    'how',
    'who',
    'one',
    'two',
    'let',
    'lets',
    'can',
    'could',
    'would',
    'should',
    'will',
    'just',
    'also',
    'well',
    'right',
    'agreed',
    'monday',
    'tuesday',
    'wednesday',
    'thursday',
    'friday',
    'saturday',
    'sunday',
    'january',
    'february',
    'march',
    'april',
    'june',
    'july',
    'august',
    'september',
    'october',
    'november',
    'december',
    'today',
    'tomorrow',
    'yesterday',
    'next',
    'last',
    'first',
    'sorry',
    'please',
    'hello',
    'welcome',
    'quick',
    'engineering',
    'maybe',
    'actually',
    'anyway',
    'so',
    'if',
    'on',
    'in',
    'for',
    'to',
    'we',
    'you',
    'they',
    'it',
    'he',
    'she',
    'i',
    'my',
    'our',
    'your',
    'their',
    'its',
    'all',
    'any',
    'some',
    'no',
    'do',
  };

  /// Names, acronyms and CamelCase words, plus runs of capitalised words
  /// ("Lumen Health"). A capitalised word at the start of a sentence only
  /// counts when it is never written in lower case and is not a common word.
  static void _countCandidates(String text, Map<String, int> counts) {
    final lower = {for (final m in _word.allMatches(text)) m.group(0)!}
      ..removeWhere((w) => w[0] != w[0].toLowerCase());
    var startsSentence = true;
    var last = 0;
    final run = <String>[];
    void flush() {
      if (run.isNotEmpty) {
        final phrase = run.join(' ');
        counts[phrase] = (counts[phrase] ?? 0) + 1;
        run.clear();
      }
    }

    for (final match in _word.allMatches(text)) {
      final gap = text.substring(last, match.start);
      if (RegExp(r'[.!?]').hasMatch(gap)) startsSentence = true;
      final adjacent = RegExp(r'^\s*$').hasMatch(gap) && run.isNotEmpty;
      final word = match.group(0)!;
      final key = word.toLowerCase();
      final upper = word.toUpperCase() == word && word.length <= 6;
      final camel = RegExp(r'[a-z][A-Z]').hasMatch(word);
      final capital = RegExp(r'^[A-Z][a-z]+$').hasMatch(word);
      final named = capital && !_notNames.contains(key);
      final counted =
          upper ||
          camel ||
          (named && !startsSentence) ||
          (named && startsSentence && !lower.contains(key));
      if (counted && (capital || !run.isNotEmpty)) {
        if (!adjacent) flush();
        run.add(word);
      } else {
        flush();
        if (counted) counts[word] = (counts[word] ?? 0) + 1;
      }
      startsSentence = false;
      last = match.end;
    }
    flush();
  }

  // --- Vocabulary -----------------------------------------------------

  /// Loads the first page, discarding any pages already loaded.
  Future<void> loadVocabularyFirstPage() async {
    if (_vocabulary.loading) return;
    _vocabulary = _vocabulary.copyWith(loading: true, error: null);
    notifyListeners();
    try {
      final page = await _store.listVocabularyTerms(limit: _pageSize);
      _vocabulary = VocabularyListState(
        terms: page.terms,
        nextAfterId: page.nextAfterId,
      );
    } catch (e) {
      _vocabulary = _vocabulary.copyWith(loading: false, error: _messageOf(e));
    }
    notifyListeners();
  }

  /// Reloads from the start; this is the "refresh" a conflict message
  /// points the user at. It intentionally does not re-walk every page
  /// previously loaded via [loadMoreVocabulary], so it stays bounded.
  Future<void> refreshVocabulary() => loadVocabularyFirstPage();

  /// Loads the next bounded page after the last-seen id.
  Future<void> loadMoreVocabulary() async {
    final current = _vocabulary;
    if (current.loading || current.loadingMore || !current.hasMore) return;
    _vocabulary = current.copyWith(loadingMore: true, error: null);
    notifyListeners();
    try {
      final page = await _store.listVocabularyTerms(
        limit: _pageSize,
        afterId: current.nextAfterId,
      );
      _vocabulary = _vocabulary.copyWith(
        terms: [...current.terms, ...page.terms],
        nextAfterId: page.nextAfterId,
        loadingMore: false,
      );
    } catch (e) {
      _vocabulary = _vocabulary.copyWith(
        loadingMore: false,
        error: _messageOf(e),
      );
    }
    notifyListeners();
  }

  /// Adds a new vocabulary term. Returns true on success. Guards against
  /// double submit while a create is already in flight.
  Future<bool> addVocabularyTerm({
    required String term,
    String? spokenForm,
  }) async {
    if (_creatingTerm) return false;
    final trimmedTerm = term.trim();
    if (trimmedTerm.isEmpty) {
      _vocabulary = _vocabulary.copyWith(error: 'Enter a term to add.');
      notifyListeners();
      return false;
    }
    final trimmedSpoken = spokenForm?.trim();
    _creatingTerm = true;
    notifyListeners();
    try {
      final now = DateTime.now().toUtc();
      final entry = VocabularyTerm(
        id: _newId(),
        term: trimmedTerm,
        spokenForm: (trimmedSpoken == null || trimmedSpoken.isEmpty)
            ? null
            : trimmedSpoken,
        version: 0,
        createdAt: now,
        updatedAt: now,
      );
      await _store.createVocabularyTerm(entry);
      // Ids are random, so list order (by id) does not reflect recency; the
      // new term is shown first locally until the next refresh re-sorts it.
      _vocabulary = _vocabulary.copyWith(
        terms: [entry, ..._vocabulary.terms],
        error: null,
      );
      return true;
    } catch (e) {
      _vocabulary = _vocabulary.copyWith(error: _messageOf(e));
      return false;
    } finally {
      _creatingTerm = false;
      notifyListeners();
    }
  }

  /// Saves an edit to [existing] using [existing.version] as the expected
  /// version. On a version conflict this leaves [existing] as last loaded
  /// and records the store's message, which names the next action.
  Future<bool> saveVocabularyTerm(
    VocabularyTerm existing, {
    required String term,
    String? spokenForm,
  }) async {
    if (isSavingTerm(existing.id)) return false;
    final trimmedTerm = term.trim();
    if (trimmedTerm.isEmpty) {
      _termError[existing.id] = 'Enter a term to save.';
      notifyListeners();
      return false;
    }
    final trimmedSpoken = spokenForm?.trim();
    _savingTerm[existing.id] = true;
    notifyListeners();
    try {
      final updatedAt = DateTime.now().toUtc();
      await _store.updateVocabularyTerm(
        id: existing.id,
        expectedVersion: existing.version,
        term: trimmedTerm,
        spokenForm: (trimmedSpoken == null || trimmedSpoken.isEmpty)
            ? null
            : trimmedSpoken,
        updatedAt: updatedAt,
      );
      final saved = VocabularyTerm(
        id: existing.id,
        term: trimmedTerm,
        spokenForm: (trimmedSpoken == null || trimmedSpoken.isEmpty)
            ? null
            : trimmedSpoken,
        version: existing.version + 1,
        createdAt: existing.createdAt,
        updatedAt: updatedAt,
      );
      _vocabulary = _vocabulary.copyWith(
        terms: [
          for (final t in _vocabulary.terms)
            if (t.id == saved.id) saved else t,
        ],
      );
      _termError.remove(existing.id);
      return true;
    } on StorageFailure catch (e) {
      // The store's message already names the next action (refresh); keep
      // it verbatim so storage's own wording is not duplicated here.
      _termError[existing.id] = e.message;
      return false;
    } catch (e) {
      _termError[existing.id] = _messageOf(e);
      return false;
    } finally {
      _savingTerm[existing.id] = false;
      notifyListeners();
    }
  }

  /// Removes [existing] only if no other edit has changed it. On a version
  /// conflict this records the store's message instead of removing it
  /// locally, so the view does not show a term as gone when it is not.
  Future<bool> removeVocabularyTerm(VocabularyTerm existing) async {
    if (isSavingTerm(existing.id)) return false;
    _savingTerm[existing.id] = true;
    notifyListeners();
    try {
      await _store.removeVocabularyTerm(
        id: existing.id,
        expectedVersion: existing.version,
      );
      _vocabulary = _vocabulary.copyWith(
        terms: [
          for (final t in _vocabulary.terms)
            if (t.id != existing.id) t,
        ],
      );
      _termError.remove(existing.id);
      return true;
    } on StorageFailure catch (e) {
      _termError[existing.id] = e.message;
      return false;
    } catch (e) {
      _termError[existing.id] = _messageOf(e);
      return false;
    } finally {
      _savingTerm[existing.id] = false;
      notifyListeners();
    }
  }

  // --- App styles -------------------------------------------------------

  /// Loads the first page, discarding any pages already loaded.
  Future<void> loadAppStylesFirstPage() async {
    if (_appStyles.loading) return;
    _appStyles = _appStyles.copyWith(loading: true, error: null);
    notifyListeners();
    try {
      final page = await _store.listAppStyles(limit: _pageSize);
      _appStyles = AppStyleListState(
        styles: page.styles,
        nextAfterId: page.nextAfterId,
      );
    } catch (e) {
      _appStyles = _appStyles.copyWith(loading: false, error: _messageOf(e));
    }
    notifyListeners();
  }

  Future<void> refreshAppStyles() => loadAppStylesFirstPage();

  /// Loads the next bounded page after the last-seen id.
  Future<void> loadMoreAppStyles() async {
    final current = _appStyles;
    if (current.loading || current.loadingMore || !current.hasMore) return;
    _appStyles = current.copyWith(loadingMore: true, error: null);
    notifyListeners();
    try {
      final page = await _store.listAppStyles(
        limit: _pageSize,
        afterId: current.nextAfterId,
      );
      _appStyles = _appStyles.copyWith(
        styles: [...current.styles, ...page.styles],
        nextAfterId: page.nextAfterId,
        loadingMore: false,
      );
    } catch (e) {
      _appStyles = _appStyles.copyWith(
        loadingMore: false,
        error: _messageOf(e),
      );
    }
    notifyListeners();
  }

  /// Adds a new per-app style preference. Returns true on success. Guards
  /// against double submit while a create is already in flight.
  Future<bool> addAppStyle({
    required String appKey,
    required String style,
    String? note,
  }) async {
    if (_creatingStyle) return false;
    final trimmedKey = appKey.trim();
    if (trimmedKey.isEmpty) {
      _appStyles = _appStyles.copyWith(
        error: 'Name the app to set a style for.',
      );
      notifyListeners();
      return false;
    }
    if (!appStyleChoices.contains(style)) {
      _appStyles = _appStyles.copyWith(
        error: 'Choose a valid style before saving.',
      );
      notifyListeners();
      return false;
    }
    final trimmedNote = note?.trim();
    _creatingStyle = true;
    notifyListeners();
    try {
      final now = DateTime.now().toUtc();
      final entry = AppStyle(
        id: _newId(),
        appKey: trimmedKey,
        style: style,
        note: (trimmedNote == null || trimmedNote.isEmpty) ? null : trimmedNote,
        version: 0,
        createdAt: now,
        updatedAt: now,
      );
      await _store.createAppStyle(entry);
      _appStyles = _appStyles.copyWith(
        styles: [entry, ..._appStyles.styles],
        error: null,
      );
      return true;
    } catch (e) {
      _appStyles = _appStyles.copyWith(error: _messageOf(e));
      return false;
    } finally {
      _creatingStyle = false;
      notifyListeners();
    }
  }

  /// Saves an edit to [existing] using [existing.version] as the expected
  /// version. On a version conflict this leaves [existing] as last loaded
  /// and records the store's message, which names the next action.
  Future<bool> saveAppStyle(
    AppStyle existing, {
    required String style,
    String? note,
  }) async {
    if (isSavingStyle(existing.id)) return false;
    if (!appStyleChoices.contains(style)) {
      _styleError[existing.id] = 'Choose a valid style before saving.';
      notifyListeners();
      return false;
    }
    final trimmedNote = note?.trim();
    _savingStyle[existing.id] = true;
    notifyListeners();
    try {
      final updatedAt = DateTime.now().toUtc();
      await _store.updateAppStyle(
        id: existing.id,
        expectedVersion: existing.version,
        style: style,
        note: (trimmedNote == null || trimmedNote.isEmpty) ? null : trimmedNote,
        updatedAt: updatedAt,
      );
      final saved = AppStyle(
        id: existing.id,
        appKey: existing.appKey,
        style: style,
        note: (trimmedNote == null || trimmedNote.isEmpty) ? null : trimmedNote,
        version: existing.version + 1,
        createdAt: existing.createdAt,
        updatedAt: updatedAt,
      );
      _appStyles = _appStyles.copyWith(
        styles: [
          for (final s in _appStyles.styles)
            if (s.id == saved.id) saved else s,
        ],
      );
      _styleError.remove(existing.id);
      return true;
    } on StorageFailure catch (e) {
      _styleError[existing.id] = e.message;
      return false;
    } catch (e) {
      _styleError[existing.id] = _messageOf(e);
      return false;
    } finally {
      _savingStyle[existing.id] = false;
      notifyListeners();
    }
  }

  /// Removes [existing] only if no other edit has changed it.
  Future<bool> removeAppStyle(AppStyle existing) async {
    if (isSavingStyle(existing.id)) return false;
    _savingStyle[existing.id] = true;
    notifyListeners();
    try {
      await _store.removeAppStyle(
        id: existing.id,
        expectedVersion: existing.version,
      );
      _appStyles = _appStyles.copyWith(
        styles: [
          for (final s in _appStyles.styles)
            if (s.id != existing.id) s,
        ],
      );
      _styleError.remove(existing.id);
      return true;
    } on StorageFailure catch (e) {
      _styleError[existing.id] = e.message;
      return false;
    } catch (e) {
      _styleError[existing.id] = _messageOf(e);
      return false;
    } finally {
      _savingStyle[existing.id] = false;
      notifyListeners();
    }
  }

  String _messageOf(Object error) {
    if (error is StorageFailure) return error.message;
    return 'Something went wrong. Try again.';
  }
}
