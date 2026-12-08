/// All prompt text sent to the local meeting-intelligence model.
///
/// Kept in one place so prompts can be reviewed and changed without hunting
/// through the call sites. Every prompt demands a single strict JSON object
/// so that every claim's citations can be checked against the stored
/// transcript before anything is shown or saved; a claim without a citation
/// that survives verification is discarded by the caller, never trusted on
/// the model's word alone.
class IntelligencePrompts {
  const IntelligencePrompts._();

  static const String _jsonContract = '''
Respond with ONLY a single JSON object, no other text, matching exactly:
{
  "sections": [
    {
      "label": "string",
      "claims": [
        {
          "text": "string",
          "citations": [
            { "segmentId": "string", "quote": "exact verbatim substring from the transcript segment" }
          ]
        }
      ]
    }
  ]
}
Every claim must include at least one citation. Each citation's "segmentId"
must be copied from the "[segmentId: ...]" label of the line it quotes, and
every "quote" must be copied character-for-character from the text of that
same line (not the label); never paraphrase, shorten or correct a quote. If
this window is only part of a larger transcript, summarize only what is shown
in this window.''';

  static const String summarizeSystemPrompt =
      'You are a careful meeting-notes assistant. You summarize only what is '
      'explicitly stated in the supplied transcript window. You never invent '
      'facts, names, dates or commitments that are not present in the text.';

  static String summarizeUserPrompt({
    required String windowText,
    required int windowIndex,
    required int totalWindows,
    String? templateInstructions,
  }) =>
      'This is transcript window ${windowIndex + 1} of $totalWindows.\n'
      '${templateInstructions ?? 'Produce the sections "notes", "decisions" and "action_items".'} '
      'Describe only what is in this window. Always include an '
      '"action_items" section (it may have no claims).\n'
      '$_jsonContract\n'
      'Transcript window:\n"""\n$windowText\n"""';

  static const String answerSystemPrompt =
      'You are a careful meeting Q&A assistant. Answer strictly from the '
      'supplied transcript window. If the window does not contain the '
      'answer, return an empty "claims" list for the "answer" section '
      'rather than guessing.';

  static String answerUserPrompt({
    required String question,
    required String windowText,
    required int windowIndex,
    required int totalWindows,
  }) =>
      'This is transcript window ${windowIndex + 1} of $totalWindows.\n'
      'Question: $question\n'
      'Produce one section labelled "answer" whose claims answer the '
      'question using only this window.\n'
      '$_jsonContract\n'
      'Transcript window:\n"""\n$windowText\n"""';

  static const String followUpSystemPrompt =
      'You are a careful assistant drafting a follow-up message for a '
      'meeting participant. Draft only from the supplied transcript window '
      'and instructions; never invent commitments that are not in the text.';

  static String followUpUserPrompt({
    required String instructions,
    required String windowText,
    required int windowIndex,
    required int totalWindows,
  }) =>
      'This is transcript window ${windowIndex + 1} of $totalWindows.\n'
      'Drafting instructions: $instructions\n'
      'Produce one section labelled "draft" whose claims compose the '
      'follow-up message, grounded only in this window.\n'
      '$_jsonContract\n'
      'Transcript window:\n"""\n$windowText\n"""';

  static const String commitmentsSystemPrompt =
      'You extract commitments from a meeting transcript. A commitment is '
      'something a named person or team agreed to do. Use only what is '
      'explicitly said; never invent owners, dates or tasks.';

  static String commitmentsUserPrompt({
    required String windowText,
    required int windowIndex,
    required int totalWindows,
  }) =>
      'This is transcript window ${windowIndex + 1} of $totalWindows.\n'
      'Produce one section labelled "commitments". Each claim is one '
      'commitment written as "<who> will <what>" and, only if stated, '
      '"by <when>". If nobody committed to anything in this window, return '
      'no claims.\n'
      '$_jsonContract\n'
      'Transcript window:\n"""\n$windowText\n"""';
}
