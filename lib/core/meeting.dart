class TranscriptSegment {
  const TranscriptSegment({
    required this.id,
    required this.text,
    required this.start,
    required this.end,
    this.speaker,
  });

  final String id;
  final String text;
  final Duration start;
  final Duration end;
  final String? speaker;

  /// Whether the segment has a non-negative start and an end not before it.
  bool get hasValidRange => !start.isNegative && end >= start;

  Map<String, Object?> toJson() => {
    'id': id,
    'text': text,
    'start_ms': start.inMilliseconds,
    'end_ms': end.inMilliseconds,
    'speaker': speaker,
  };

  factory TranscriptSegment.fromJson(Map<String, Object?> json) {
    return TranscriptSegment(
      id: json['id'] as String,
      text: json['text'] as String,
      start: Duration(milliseconds: json['start_ms'] as int),
      end: Duration(milliseconds: json['end_ms'] as int),
      speaker: json['speaker'] as String?,
    );
  }
}

enum TranscriptRevisionDisposition { current, pendingReview }

class TranscriptRevision {
  const TranscriptRevision({
    required this.id,
    required this.meetingId,
    required this.modelId,
    required this.createdAt,
    required this.segments,
  });

  final String id;
  final String meetingId;
  final String modelId;
  final DateTime createdAt;
  final List<TranscriptSegment> segments;
}

class Meeting {
  const Meeting({
    required this.id,
    required this.title,
    required this.startedAt,
    this.notes = '',
    this.transcript = const [],
  });

  final String id;
  final String title;
  final DateTime startedAt;
  final String notes;
  final List<TranscriptSegment> transcript;

  Map<String, Object?> toJson() => {
    'id': id,
    'title': title,
    'started_at': startedAt.toUtc().toIso8601String(),
    'notes': notes,
    'transcript': transcript.map((segment) => segment.toJson()).toList(),
  };

  factory Meeting.fromJson(Map<String, Object?> json) {
    final segments = json['transcript'] as List<Object?>? ?? const [];
    return Meeting(
      id: json['id'] as String,
      title: json['title'] as String,
      startedAt: DateTime.parse(json['started_at'] as String),
      notes: json['notes'] as String? ?? '',
      transcript: segments
          .map(
            (segment) =>
                TranscriptSegment.fromJson(segment as Map<String, Object?>),
          )
          .toList(),
    );
  }
}
