import 'dart:convert';

import '../../core/evidence.dart';
import '../../core/follow_up.dart';
import '../../core/meeting.dart';
import '../../storage/encrypted_meeting_store.dart';
import 'local_model_client.dart';
import 'prompts.dart';
import 'transcript_windows.dart';

/// Raised when meeting intelligence cannot proceed, e.g. no transcript
/// exists or the model's response could not be parsed. Never includes
/// meeting or transcript content.
class MeetingIntelligenceFailure implements Exception {
  const MeetingIntelligenceFailure(this.message);

  final String message;

  @override
  String toString() => message;
}

/// One claim the model made, together with only the citations that passed
/// local verification against the stored transcript.
class IntelligenceClaim {
  const IntelligenceClaim({
    required this.text,
    required this.sources,
    this.label = '',
  });

  final String text;

  /// The model's section label (for example "decisions"); empty if absent.
  final String label;
  final List<SourceReference> sources;
}

/// The outcome of one generation (summarize, answer or draftFollowUp).
///
/// [text] is assembled only from claims whose citations verified; claims
/// that failed verification are dropped from [text] and counted in
/// [unsupportedClaimCount] instead. A citation surviving verification means
/// its quote matches the stored transcript exactly: that is "cited", not
/// proof the claim itself is true.
class IntelligenceResult {
  const IntelligenceResult({
    required this.text,
    required this.modelId,
    required this.windowed,
    required this.unsupportedClaimCount,
    required this.sources,
    this.claims = const [],
  });

  final String text;
  final String modelId;
  final bool windowed;
  final int unsupportedClaimCount;
  final List<SourceReference> sources;

  /// The verified claims behind [text], with their section labels.
  final List<IntelligenceClaim> claims;
}

/// Generates reviewable notes, cited answers and follow-up drafts from a
/// meeting transcript via a local model, verifying every citation against
/// the stored transcript before it is surfaced or persisted.
class MeetingIntelligence {
  MeetingIntelligence({
    required EncryptedMeetingStore store,
    required ChatModelClient modelClient,
    this.windowCharBudget = 6000,
  }) : _store = store,
       _modelClient = modelClient;

  final EncryptedMeetingStore _store;
  final ChatModelClient _modelClient;

  /// Approximate character budget per window; see transcript_windows.dart.
  final int windowCharBudget;

  /// Summarizes the meeting's current transcript into notes, decisions and
  /// action items, each claim cited back to its transcript segment.
  Future<IntelligenceResult> summarize(
    String meetingId, {
    String? templateInstructions,
    LocalModelCancellation? cancellation,
  }) async {
    final revision = await _requireCurrentRevision(meetingId);
    return _runOverWindows(
      meetingId: meetingId,
      revision: revision,
      segments: revision.segments,
      systemPrompt: IntelligencePrompts.summarizeSystemPrompt,
      buildUserPrompt: (windowText, windowIndex, totalWindows) =>
          IntelligencePrompts.summarizeUserPrompt(
            windowText: windowText,
            windowIndex: windowIndex,
            totalWindows: totalWindows,
            templateInstructions: templateInstructions,
          ),
      cancellation: cancellation,
    );
  }

  /// A short title (at most six words) for the meeting, or null if the model
  /// gives nothing usable. Titles are labels, so no citation check applies.
  Future<String?> suggestTitle(String meetingId) async {
    final revision = await _requireCurrentRevision(meetingId);
    final text = revision.segments.map((s) => s.text).join(' ');
    final excerpt = text.length > 3000 ? text.substring(0, 3000) : text;
    final chat = await _modelClient.chat(
      systemPrompt:
          'You write short, plain meeting titles from a transcript excerpt.',
      userPrompt:
          'Give a title of at most six words that says what this meeting was '
          'about. Respond with ONLY JSON: {"title": "..."}.\n'
          'Transcript excerpt:\n"""\n$excerpt\n"""',
    );
    try {
      final decoded = jsonDecode(chat.content);
      final title = decoded is Map ? decoded['title'] : null;
      if (title is String && title.trim().isNotEmpty) {
        return title.trim().replaceAll(RegExp(r'[\"\n]'), '');
      }
    } catch (_) {
      // Not JSON: no title rather than a guess.
    }
    return null;
  }

  /// Extracts who committed to what, each cited back to the transcript.
  Future<IntelligenceResult> extractCommitments(
    String meetingId, {
    LocalModelCancellation? cancellation,
  }) async {
    final revision = await _requireCurrentRevision(meetingId);
    return _runOverWindows(
      meetingId: meetingId,
      revision: revision,
      segments: revision.segments,
      systemPrompt: IntelligencePrompts.commitmentsSystemPrompt,
      buildUserPrompt: (windowText, windowIndex, totalWindows) =>
          IntelligencePrompts.commitmentsUserPrompt(
            windowText: windowText,
            windowIndex: windowIndex,
            totalWindows: totalWindows,
          ),
      cancellation: cancellation,
    );
  }

  /// Answers [question] using transcript segments retrieved by the store's
  /// full-text search, bounding what is sent to the model instead of the
  /// entire transcript.
  Future<IntelligenceResult> answer(
    String meetingId,
    String question, {
    int searchLimit = 20,
    LocalModelCancellation? cancellation,
  }) async {
    final revision = await _requireCurrentRevision(meetingId);
    final searchResults = await _store.searchTranscripts(
      question,
      limit: searchLimit,
    );
    final relevantSegmentIds = searchResults
        .where((result) => result.source.meetingId == meetingId)
        .map((result) => result.source.segmentId)
        .toSet();
    final segments = relevantSegmentIds.isEmpty
        ? revision.segments
        : revision.segments
              .where((segment) => relevantSegmentIds.contains(segment.id))
              .toList();
    if (segments.isEmpty) {
      throw const MeetingIntelligenceFailure(
        'No transcript content is available to answer from.',
      );
    }
    return _runOverWindows(
      meetingId: meetingId,
      revision: revision,
      segments: segments,
      systemPrompt: IntelligencePrompts.answerSystemPrompt,
      buildUserPrompt: (windowText, windowIndex, totalWindows) =>
          IntelligencePrompts.answerUserPrompt(
            question: question,
            windowText: windowText,
            windowIndex: windowIndex,
            totalWindows: totalWindows,
          ),
      cancellation: cancellation,
    );
  }

  /// Drafts a follow-up message for [itemId] and persists it as a pending
  /// suggestion via the store's existing suggestion API. The suggestion
  /// never overwrites the user-owned [FollowUpItem] text; it is additive and
  /// reviewable, and only carries sources that passed local verification.
  Future<IntelligenceResult> draftFollowUp({
    required String meetingId,
    required String itemId,
    required String instructions,
    required String suggestionId,
    required DateTime createdAt,
    String? owner,
    DateTime? dueAt,
    LocalModelCancellation? cancellation,
  }) async {
    final revision = await _requireCurrentRevision(meetingId);
    final result = await _runOverWindows(
      meetingId: meetingId,
      revision: revision,
      segments: revision.segments,
      systemPrompt: IntelligencePrompts.followUpSystemPrompt,
      buildUserPrompt: (windowText, windowIndex, totalWindows) =>
          IntelligencePrompts.followUpUserPrompt(
            instructions: instructions,
            windowText: windowText,
            windowIndex: windowIndex,
            totalWindows: totalWindows,
          ),
      cancellation: cancellation,
    );
    await _store.appendFollowUpSuggestion(
      FollowUpSuggestion(
        id: suggestionId,
        itemId: itemId,
        text: result.text,
        modelId: result.modelId,
        createdAt: createdAt,
        sources: [
          for (final source in result.sources) FollowUpSource.attached(source),
        ],
        owner: owner,
        dueAt: dueAt,
      ),
    );
    return result;
  }

  Future<TranscriptRevision> _requireCurrentRevision(String meetingId) async {
    final revision = await _store.readCurrentTranscript(meetingId);
    if (revision == null || revision.segments.isEmpty) {
      throw const MeetingIntelligenceFailure(
        'No transcript is available for this meeting.',
      );
    }
    return revision;
  }

  Future<IntelligenceResult> _runOverWindows({
    required String meetingId,
    required TranscriptRevision revision,
    required List<TranscriptSegment> segments,
    required String systemPrompt,
    required String Function(
      String windowText,
      int windowIndex,
      int totalWindows,
    )
    buildUserPrompt,
    LocalModelCancellation? cancellation,
  }) async {
    final windows = windowTranscript(
      meetingId: meetingId,
      revisionId: revision.id,
      segments: segments,
      charBudget: windowCharBudget,
    );
    final segmentTextById = {
      for (final segment in revision.segments) segment.id: segment.text,
    };
    final segmentStartById = {
      for (final segment in revision.segments) segment.id: segment.start,
    };
    final claims = <IntelligenceClaim>[];
    var unsupportedCount = 0;
    var modelId = '';

    for (final window in windows.windows) {
      final chat = await _modelClient.chat(
        systemPrompt: systemPrompt,
        userPrompt: buildUserPrompt(
          window.renderText(),
          window.index,
          window.totalWindows,
        ),
        cancellation: cancellation,
      );
      modelId = chat.modelId;
      for (final raw in _parseModelClaims(chat.content)) {
        final verifiedSources = <SourceReference>[];
        var supported = raw.citations.isNotEmpty;
        for (final citation in raw.citations) {
          final segmentText = segmentTextById[citation.segmentId];
          final offset = segmentText?.indexOf(citation.quote) ?? -1;
          if (segmentText == null || offset < 0) {
            supported = false;
            continue;
          }
          final reference = SourceReference(
            meetingId: meetingId,
            revisionId: revision.id,
            segmentId: citation.segmentId,
            startOffset: offset,
            endOffset: offset + citation.quote.length,
            quote: citation.quote,
          );
          final snapshot = SourceSnapshot(
            meetingId: meetingId,
            revisionId: revision.id,
            segmentId: citation.segmentId,
            text: segmentText,
          );
          if (checkSourceReference(reference, snapshot) ==
              SourceMatch.matching) {
            verifiedSources.add(reference);
          } else {
            supported = false;
          }
        }
        if (supported) {
          claims.add(
            IntelligenceClaim(
              text: raw.text,
              sources: verifiedSources,
              label: raw.label,
            ),
          );
        } else {
          unsupportedCount++;
        }
      }
    }

    return IntelligenceResult(
      text: _renderClaims(claims, segmentStartById),
      modelId: modelId,
      windowed: windows.wasWindowed,
      unsupportedClaimCount: unsupportedCount,
      sources: [for (final claim in claims) ...claim.sources],
      claims: claims,
    );
  }

  /// Groups verified claims under their section label, keeping first-seen order.
  static String _renderClaims(
    List<IntelligenceClaim> claims,
    Map<String, Duration> starts,
  ) {
    String stamp(IntelligenceClaim c) {
      final first = c.sources.isEmpty
          ? null
          : starts[c.sources.first.segmentId];
      if (first == null) return '';
      final m = first.inMinutes.toString().padLeft(2, '0');
      final s = (first.inSeconds % 60).toString().padLeft(2, '0');
      return ' [$m:$s]';
    }

    final byLabel = <String, List<String>>{};
    for (final claim in claims) {
      byLabel
          .putIfAbsent(claim.label, () => [])
          .add('- ${claim.text}${stamp(claim)}');
    }
    if (byLabel.length <= 1) {
      return byLabel.values.expand((lines) => lines).join('\n');
    }
    return byLabel.entries
        .map(
          (e) =>
              '${e.key.isEmpty ? 'other' : e.key.replaceAll('_', ' ')}:\n${e.value.join('\n')}',
        )
        .join('\n\n');
  }

  List<_RawClaim> _parseModelClaims(String content) {
    Object? decoded;
    try {
      decoded = jsonDecode(content);
    } catch (_) {
      throw const MeetingIntelligenceFailure(
        'The model response was not valid JSON.',
      );
    }
    if (decoded is! Map<String, Object?> || decoded['sections'] is! List) {
      throw const MeetingIntelligenceFailure(
        'The model response was missing the expected sections.',
      );
    }
    final claims = <_RawClaim>[];
    for (final section in decoded['sections'] as List) {
      if (section is! Map<String, Object?> || section['claims'] is! List) {
        continue;
      }
      final label = section['label'] is String
          ? section['label'] as String
          : '';
      for (final claim in section['claims'] as List) {
        if (claim is! Map<String, Object?>) continue;
        final text = claim['text'];
        final citationsJson = claim['citations'];
        if (text is! String || citationsJson is! List) continue;
        final citations = <_RawCitation>[
          for (final citation in citationsJson)
            if (citation is Map<String, Object?> &&
                citation['segmentId'] is String &&
                citation['quote'] is String)
              _RawCitation(
                segmentId: citation['segmentId'] as String,
                quote: citation['quote'] as String,
              ),
        ];
        claims.add(_RawClaim(text: text, citations: citations, label: label));
      }
    }
    return claims;
  }
}

class _RawClaim {
  const _RawClaim({
    required this.text,
    required this.citations,
    this.label = '',
  });

  final String text;
  final String label;
  final List<_RawCitation> citations;
}

class _RawCitation {
  const _RawCitation({required this.segmentId, required this.quote});

  final String segmentId;
  final String quote;
}
