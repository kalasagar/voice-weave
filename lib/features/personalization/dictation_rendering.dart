import '../../storage/encrypted_meeting_store.dart' show VocabularyTerm;
import 'vocabulary_apply.dart';

/// One change actually folded into [DictationRendering.suggestedText].
/// [start]/[end] are UTF-16 code unit offsets into the *original*
/// [DictationRendering.sourceText] (matching [VocabularySuggestion]'s
/// convention), not into the suggested text, so a caller can always map a
/// change back to the untouched source.
class AppliedChange {
  const AppliedChange({
    required this.start,
    required this.end,
    required this.original,
    required this.replacement,
  });

  final int start;
  final int end;
  final String original;
  final String replacement;
}

/// The result of personalizing [sourceText] for one target app's style.
///
/// [sourceText] is always the caller's untouched input, repeated here only
/// for convenience; nothing in this file ever mutates it. [suggestedText]
/// is a separate, clearly-labeled rendering the user must explicitly
/// choose to use; it is never written back over the source.
class DictationRendering {
  const DictationRendering({
    required this.sourceText,
    required this.suggestedText,
    required this.appliedChanges,
    required this.styleUsed,
    required this.notes,
  });

  final String sourceText;
  final String suggestedText;
  final List<AppliedChange> appliedChanges;

  /// One of `'verbatim'`, `'clean-up'`, or `'rewrite-unavailable'` -
  /// the style actually used to build [suggestedText], which may differ
  /// from the requested style (e.g. an unrecognized or unavailable style
  /// falls back to `'verbatim'`/`'rewrite-unavailable'`); see [notes].
  final String styleUsed;

  /// Human-readable explanations for any fallback or skipped step, e.g. a
  /// personalization load failure or an unavailable style. Empty when
  /// nothing needs explaining.
  final List<String> notes;
}

/// Builds a suggested rendering of [sourceText] for one target app, given
/// that app's [appStyle] (`'verbatim'`, `'clean-up'`, `'rewrite'`, or
/// `null`/unrecognized) and the user's [vocabulary].
///
/// Pure and deterministic: no I/O, no clock, no randomness. [sourceText] is
/// never mutated or truncated; it is always returned verbatim as
/// [DictationRendering.sourceText].
///
/// - `'rewrite'` is not implemented here (it needs a local LLM). Rather
///   than silently falling back to clean-up, this returns [sourceText]
///   unchanged with a note that rewrite is not available yet.
/// - `'clean-up'` applies vocabulary suggestions first, then the
///   deterministic clean-up pass described on [_cleanUp].
/// - `'verbatim'`, `null`, or any unrecognized style applies vocabulary
///   suggestions only (no clean-up), so the user can still see vocabulary
///   corrections without any other change to their wording.
///
/// A vocabulary that fails bounds-checking (see [applyVocabulary]) is
/// skipped with a note rather than thrown, since a rendering is always
/// expected to produce *some* usable suggestion.
DictationRendering renderForTarget({
  required String sourceText,
  required List<VocabularyTerm> vocabulary,
  String? appStyle,
}) {
  final notes = <String>[];

  if (appStyle == 'rewrite') {
    notes.add('Rewrite is not available yet.');
    return DictationRendering(
      sourceText: sourceText,
      suggestedText: sourceText,
      appliedChanges: const [],
      styleUsed: 'rewrite-unavailable',
      notes: List.unmodifiable(notes),
    );
  }

  // Clean-up is the default, as in Vaani; only an explicit 'verbatim' app
  // style keeps the words exactly as spoken.
  final style = appStyle == 'verbatim' ? 'verbatim' : 'clean-up';
  if (appStyle != null && appStyle != 'verbatim' && appStyle != 'clean-up') {
    notes.add('Unrecognized style "$appStyle"; using clean-up.');
  }

  var suggestions = const <VocabularySuggestion>[];
  if (vocabulary.isNotEmpty) {
    try {
      suggestions = applyVocabulary(sourceText, vocabulary);
    } on VocabularyApplyFailure catch (e) {
      notes.add('Vocabulary suggestions skipped: ${e.message}');
    }
  }

  final buffer = StringBuffer();
  final appliedChanges = <AppliedChange>[];
  var cursor = 0;
  for (final suggestion in suggestions) {
    // applyVocabulary can, in principle, return suggestions for different
    // terms that overlap the same span; keep the earliest (it is already
    // sorted by start) and drop anything that would overlap it, rather
    // than risk a corrupted rebuild.
    if (suggestion.start < cursor) continue;
    buffer.write(sourceText.substring(cursor, suggestion.start));
    buffer.write(suggestion.suggestedText);
    appliedChanges.add(
      AppliedChange(
        start: suggestion.start,
        end: suggestion.end,
        original: suggestion.matchedText,
        replacement: suggestion.suggestedText,
      ),
    );
    cursor = suggestion.end;
  }
  buffer.write(sourceText.substring(cursor));
  final vocabularyApplied = buffer.toString();

  final suggestedText = style == 'clean-up'
      ? _cleanUp(vocabularyApplied)
      : vocabularyApplied;

  return DictationRendering(
    sourceText: sourceText,
    suggestedText: suggestedText,
    appliedChanges: List.unmodifiable(appliedChanges),
    styleUsed: style,
    notes: List.unmodifiable(notes),
  );
}

/// Deterministic, conservative clean-up. Applied only to the suggested
/// rendering, never to the stored source text:
///
/// 1. Trims leading/trailing whitespace.
/// 2. Collapses any run of whitespace (spaces, tabs, newlines) to a
///    single space.
/// 3. Upper-cases the first letter found, if any (sentence-case start).
/// 4. Appends a period only when the result is non-empty and its last
///    character is a letter or digit, i.e. there is no existing terminal
///    punctuation. Text already ending in other punctuation (",", ";",
///    "-", "?", "!", etc.) is left alone, since it is ambiguous whether
///    the dictation was mid-sentence.
/// Spoken self-corrections and filler words, the way Vaani handles them:
/// "Thursday, no, Tuesday" becomes "Tuesday"; "scratch that" drops the
/// clause being said; "um", "uh" and stuttered repeats ("the the") go.
String applySpokenCorrections(String text) {
  var result = text;
  // "scratch that" / "delete that": drop back to the previous sentence end.
  final scratch = RegExp(
    r'(?:^|(?<=[.!?]\s))[^.!?]*?[,\s]*\b(?:scratch that|delete that|never mind that)\b[.,]?\s*',
    caseSensitive: false,
  );
  result = result.replaceAll(scratch, '');
  // "A, no, B" / "A, I mean B" for single words.
  result = result.replaceAllMapped(
    RegExp(
      r'\b(\w+)\s*,\s*(?:no|I mean|sorry)\s*,?\s+(\w+)\b',
      caseSensitive: false,
    ),
    (m) => m.group(2)!,
  );
  // Fillers.
  result = result.replaceAll(
    RegExp(r'\b(?:um+|uh+|uhm+|er+m?|hmm+)\b[,.]?\s*', caseSensitive: false),
    '',
  );
  // Stuttered repeats of the same short word.
  result = result.replaceAllMapped(
    RegExp(r'\b(\w{1,6})(?:\s+\1\b)+', caseSensitive: false),
    (m) => m.group(1)!,
  );
  return result;
}

String _cleanUp(String text) {
  var result = applySpokenCorrections(text)
      .trim()
      .replaceAll(RegExp(r'\s+'), ' ');
  if (result.isEmpty) return result;
  final firstLetter = result.indexOf(RegExp('[a-zA-Z]'));
  if (firstLetter != -1) {
    result = result.replaceRange(
      firstLetter,
      firstLetter + 1,
      result[firstLetter].toUpperCase(),
    );
  }
  if (RegExp('[a-zA-Z0-9]').hasMatch(result[result.length - 1])) {
    result = '$result.';
  }
  return result;
}
