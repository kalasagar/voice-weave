import '../../storage/encrypted_meeting_store.dart' show VocabularyTerm;

/// Defensive bounds for [applyVocabulary]. Exceeding either produces a
/// clear [VocabularyApplyFailure] rather than a silent truncation, so a
/// caller cannot mistake a partial scan for a complete one.
const vocabularyApplyMaxTerms = 500;
const vocabularyApplyMaxTermLength = 128;
const vocabularyApplyMaxTextLength = 200000;

/// Raised when [applyVocabulary] is asked to do more work than its bounds
/// allow; the caller must shorten the input rather than retry as-is.
class VocabularyApplyFailure implements Exception {
  const VocabularyApplyFailure(this.message);

  final String message;

  @override
  String toString() => message;
}

/// One suggested replacement of the text at `[start, end)` in the source
/// text with [suggestedText]. Offsets are UTF-16 code unit indices into the
/// original string, matching Dart's [String] indexing.
class VocabularySuggestion {
  const VocabularySuggestion({
    required this.start,
    required this.end,
    required this.matchedText,
    required this.suggestedText,
  });

  final int start;
  final int end;
  final String matchedText;
  final String suggestedText;
}

/// Finds whole-word, case-insensitive occurrences of each vocabulary term
/// in [sourceText] whose written casing differs from [VocabularyTerm.term],
/// and returns them as suggested replacements ordered by position.
///
/// This never mutates [sourceText] and never returns a suggestion identical
/// to the text it would replace; the source is the caller's only copy of
/// record. Matching is whole-word only (a term matching "lin" will not
/// match inside "linked") so vocabulary never silently alters an unrelated
/// identifier.
///
/// Work is bounded by design rather than relying on backtracking-safe
/// regular expressions: matching is a linear scan per term, and [sourceText]
/// and the term list are each capped, failing clearly above the cap instead
/// of silently truncating either.
List<VocabularySuggestion> applyVocabulary(
  String sourceText,
  List<VocabularyTerm> vocabulary,
) {
  if (sourceText.length > vocabularyApplyMaxTextLength) {
    throw const VocabularyApplyFailure(
      'The text is too long to check against your vocabulary. Shorten it '
      'and try again.',
    );
  }
  if (vocabulary.length > vocabularyApplyMaxTerms) {
    throw const VocabularyApplyFailure(
      'Too many vocabulary terms to check at once. Remove some and try '
      'again.',
    );
  }
  for (final entry in vocabulary) {
    if (entry.term.length > vocabularyApplyMaxTermLength) {
      throw VocabularyApplyFailure(
        'The vocabulary term "${entry.term}" is too long to check. Shorten '
        'it and try again.',
      );
    }
  }

  final suggestions = <VocabularySuggestion>[];
  final lowerText = sourceText.toLowerCase();
  for (final entry in vocabulary) {
    final term = entry.term.trim();
    if (term.isEmpty) continue;
    // The term itself (fixing its casing) and, if the user gave one, the way
    // it tends to be mis-heard or spoken (replaced by the term).
    // Several mis-hearings can share one entry, separated by commas.
    final spoken = [
      for (final s in (entry.spokenForm ?? '').split(RegExp(r'[,;]')))
        if (s.trim().isNotEmpty) s.trim(),
    ];
    for (final needle in {term, ...spoken}) {
      final lowerTerm = needle.toLowerCase();
      var searchStart = 0;
      while (searchStart <= lowerText.length) {
        final index = lowerText.indexOf(lowerTerm, searchStart);
        if (index == -1) break;
        final end = index + lowerTerm.length;
        searchStart = index + 1;
        final matched = sourceText.substring(index, end);
        if (matched == term) continue; // Already written in canonical form.
        final beforeIsWord =
            index > 0 && _isWordChar(sourceText.codeUnitAt(index - 1));
        final afterIsWord =
            end < sourceText.length && _isWordChar(sourceText.codeUnitAt(end));
        if (beforeIsWord || afterIsWord) continue; // Part of a larger word.
        suggestions.add(
          VocabularySuggestion(
            start: index,
            end: end,
            matchedText: matched,
            suggestedText: term,
          ),
        );
      }
    }
  }
  suggestions.sort(
    (a, b) => a.start != b.start
        ? a.start.compareTo(b.start)
        : a.end.compareTo(b.end),
  );
  return suggestions;
}

/// ASCII letters, digits and underscore are treated as word characters for
/// the whole-word boundary check; this is a boundary test, not a text
/// normalizer, so characters outside ASCII simply count as non-word and
/// still terminate a match.
bool _isWordChar(int codeUnit) {
  return (codeUnit >= 0x41 && codeUnit <= 0x5A) || // A-Z
      (codeUnit >= 0x61 && codeUnit <= 0x7A) || // a-z
      (codeUnit >= 0x30 && codeUnit <= 0x39) || // 0-9
      codeUnit == 0x5F; // _
}
