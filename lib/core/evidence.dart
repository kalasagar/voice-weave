/// A reference to an exact span of an immutable transcript segment.
///
/// Offsets are UTF-16 code units, matching Dart string indexing. A matching
/// quotation establishes correspondence to a source, not that a claim is true.
class SourceReference {
  const SourceReference({
    required this.meetingId,
    required this.revisionId,
    required this.segmentId,
    required this.startOffset,
    required this.endOffset,
    required this.quote,
  });

  final String meetingId;
  final String revisionId;
  final String segmentId;
  final int startOffset;
  final int endOffset;
  final String quote;
}

class SourceSnapshot {
  const SourceSnapshot({
    required this.meetingId,
    required this.revisionId,
    required this.segmentId,
    required this.text,
  });

  final String meetingId;
  final String revisionId;
  final String segmentId;
  final String text;
}

enum SourceMatch {
  matching,
  staleRevision,
  unavailable,
  invalidRange,
  quotationChanged,
}

/// Checks a source reference without judging whether its quotation entails a claim.
SourceMatch checkSourceReference(
  SourceReference reference,
  SourceSnapshot? current,
) {
  if (current == null ||
      current.meetingId != reference.meetingId ||
      current.segmentId != reference.segmentId) {
    return SourceMatch.unavailable;
  }
  if (current.revisionId != reference.revisionId) {
    return SourceMatch.staleRevision;
  }
  final start = reference.startOffset;
  final end = reference.endOffset;
  if (start < 0 ||
      end <= start ||
      end > current.text.length ||
      _splitsSurrogatePair(current.text, start) ||
      _splitsSurrogatePair(current.text, end)) {
    return SourceMatch.invalidRange;
  }
  return current.text.substring(start, end) == reference.quote
      ? SourceMatch.matching
      : SourceMatch.quotationChanged;
}

bool _splitsSurrogatePair(String text, int offset) {
  if (offset <= 0 || offset >= text.length) return false;
  final before = text.codeUnitAt(offset - 1);
  final after = text.codeUnitAt(offset);
  return before >= 0xD800 &&
      before <= 0xDBFF &&
      after >= 0xDC00 &&
      after <= 0xDFFF;
}
