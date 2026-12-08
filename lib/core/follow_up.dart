import 'evidence.dart';

enum FollowUpKind { commitment, draft }

/// User-owned content; generated suggestions are stored separately.
class FollowUpItem {
  const FollowUpItem({
    required this.id,
    required this.kind,
    required this.text,
    required this.status,
    required this.version,
    required this.createdAt,
    required this.updatedAt,
    this.owner,
    this.dueAt,
  });

  final String id;
  final FollowUpKind kind;
  final String text;
  final String status;
  final int version;
  final DateTime createdAt;
  final DateTime updatedAt;
  final String? owner;
  final DateTime? dueAt;
}

/// A detached source preserves no quotation or identifiers from the meeting.
class FollowUpSource {
  const FollowUpSource.attached(SourceReference this.reference)
    : detached = false;
  const FollowUpSource.detached() : detached = true, reference = null;

  final bool detached;
  final SourceReference? reference;
}

/// Source correspondence is not proof that a suggestion is supported.
class FollowUpSuggestion {
  const FollowUpSuggestion({
    required this.id,
    required this.itemId,
    required this.text,
    required this.modelId,
    required this.createdAt,
    required this.sources,
    this.owner,
    this.dueAt,
  });

  final String id;
  final String itemId;
  final String text;
  final String modelId;
  final DateTime createdAt;
  final List<FollowUpSource> sources;
  final String? owner;
  final DateTime? dueAt;
}

class FollowUpItemPage {
  const FollowUpItemPage({required this.items, required this.nextAfterId});

  final List<FollowUpItem> items;
  final String? nextAfterId;
}

class FollowUpSuggestionPage {
  const FollowUpSuggestionPage({
    required this.suggestions,
    required this.nextAfterId,
  });

  final List<FollowUpSuggestion> suggestions;
  final String? nextAfterId;
}

class FollowUpSourceEntry {
  const FollowUpSourceEntry({required this.position, required this.source});

  final int position;
  final FollowUpSource source;
}

class FollowUpSourcePage {
  const FollowUpSourcePage({
    required this.sources,
    required this.nextAfterPosition,
  });

  final List<FollowUpSourceEntry> sources;
  final int? nextAfterPosition;
}

class MeetingFollowUpImpact {
  const MeetingFollowUpImpact({required this.item, required this.sourceCount});

  final FollowUpItem item;
  final int sourceCount;
}

class MeetingFollowUpImpactPage {
  const MeetingFollowUpImpactPage({
    required this.items,
    required this.nextAfterId,
  });

  final List<MeetingFollowUpImpact> items;
  final String? nextAfterId;
}
