import '../../core/evidence.dart';
import '../../core/meeting.dart';

/// One bounded slice of transcript text assigned to a window.
///
/// [startOffset]/[endOffset] are UTF-16 offsets into the *original*
/// segment's text (not into this chunk's text), so a [SourceReference] built
/// from this chunk matches the stored transcript exactly even when a single
/// long segment has been split across chunks.
class TranscriptChunk {
  const TranscriptChunk({
    required this.segmentId,
    required this.text,
    required this.startOffset,
    required this.endOffset,
    required this.start,
    required this.end,
    this.speaker,
  });

  final String segmentId;
  final String text;
  final int startOffset;
  final int endOffset;
  final Duration start;
  final Duration end;
  final String? speaker;

  /// Builds the exact source reference for this chunk; [text] is the quote.
  SourceReference toSourceReference({
    required String meetingId,
    required String revisionId,
  }) => SourceReference(
    meetingId: meetingId,
    revisionId: revisionId,
    segmentId: segmentId,
    startOffset: startOffset,
    endOffset: endOffset,
    quote: text,
  );
}

/// One bounded window of chunks, sized to fit the configured character
/// budget, to be sent to the model as a single map-reduce step.
class TranscriptWindow {
  const TranscriptWindow({
    required this.index,
    required this.totalWindows,
    required this.chunks,
  });

  final int index;
  final int totalWindows;
  final List<TranscriptChunk> chunks;

  /// One labelled line per chunk so the model can cite a real segment ID.
  String renderText() => chunks
      .map((chunk) => '[segmentId: ${chunk.segmentId}] ${chunk.text}')
      .join('\n');
}

/// Result of windowing one transcript revision.
class TranscriptWindows {
  const TranscriptWindows({
    required this.meetingId,
    required this.revisionId,
    required this.windows,
    required this.charBudget,
  });

  final String meetingId;
  final String revisionId;
  final List<TranscriptWindow> windows;
  final int charBudget;

  /// True whenever the transcript did not fit a single window, meaning it
  /// was processed as map-reduce; callers must report this, never hide it.
  bool get wasWindowed => windows.length > 1;
}

/// Splits [segments] into bounded windows of at most [charBudget] characters.
///
/// The budget approximates a token budget using characters directly (this
/// layer has no tokenizer); as a rough rule of thumb, 1 token is about 4
/// characters of English text, so callers converting from a token budget
/// should multiply by about 4 first. A segment whose own text exceeds
/// [charBudget] is split across multiple chunks/windows rather than
/// truncated, preserving its segment id and exact offsets so every chunk can
/// still cite back to the stored transcript precisely.
TranscriptWindows windowTranscript({
  required String meetingId,
  required String revisionId,
  required List<TranscriptSegment> segments,
  required int charBudget,
}) {
  if (charBudget < 1) {
    throw ArgumentError.value(charBudget, 'charBudget', 'Must be at least 1.');
  }
  final windows = <List<TranscriptChunk>>[[]];
  var currentLength = 0;

  for (final segment in segments) {
    final text = segment.text;
    if (text.isEmpty) continue;
    if (text.length <= charBudget) {
      if (currentLength > 0 && currentLength + text.length > charBudget) {
        windows.add([]);
        currentLength = 0;
      }
      windows.last.add(
        TranscriptChunk(
          segmentId: segment.id,
          text: text,
          startOffset: 0,
          endOffset: text.length,
          start: segment.start,
          end: segment.end,
          speaker: segment.speaker,
        ),
      );
      currentLength += text.length;
    } else {
      // The segment alone exceeds the budget: split it across windows
      // instead of truncating, preserving exact offsets for citation.
      var offset = 0;
      while (offset < text.length) {
        if (currentLength > 0) {
          windows.add([]);
          currentLength = 0;
        }
        final end = offset + charBudget < text.length
            ? offset + charBudget
            : text.length;
        final slice = text.substring(offset, end);
        windows.last.add(
          TranscriptChunk(
            segmentId: segment.id,
            text: slice,
            startOffset: offset,
            endOffset: end,
            start: segment.start,
            end: segment.end,
            speaker: segment.speaker,
          ),
        );
        currentLength = slice.length;
        offset = end;
      }
    }
  }

  final total = windows.length;
  return TranscriptWindows(
    meetingId: meetingId,
    revisionId: revisionId,
    windows: [
      for (var i = 0; i < windows.length; i++)
        TranscriptWindow(index: i, totalWindows: total, chunks: windows[i]),
    ],
    charBudget: charBudget,
  );
}
