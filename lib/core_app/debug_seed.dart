import '../core/meeting.dart';
import '../storage/encrypted_meeting_store.dart';

/// Invented meetings used only to capture documentation screenshots against a
/// throwaway database. Nothing here comes from a real conversation.
class MockMeeting {
  const MockMeeting(this.id, this.title, this.startedAt, this.lines);

  final String id;
  final String title;
  final DateTime startedAt;

  /// (speaker, text) pairs, spoken roughly six seconds apart.
  final List<(String, String)> lines;
}

List<MockMeeting> mockMeetings(DateTime now) {
  DateTime at(int daysAgo, int hour, int minute) => DateTime(
    now.year,
    now.month,
    now.day,
    hour,
    minute,
  ).subtract(Duration(days: daysAgo));
  return [
    MockMeeting('mock-roadmap', 'Q3 roadmap review', at(0, 10, 30), const [
      (
        'Them',
        "Thanks everyone. Let's start with the launch date for the new reporting release.",
      ),
      (
        'You',
        "Engineering is aiming for the second week of October, so it lines up with the partner release.",
      ),
      (
        'Them',
        "That works for us. Maya, can you share the revised launch plan with the partners?",
      ),
      (
        'You',
        "Sure, I'll send the updated launch plan over to the partners today.",
      ),
      (
        'Them',
        "The main risk is the reporting migration. Dev, do we know how big that is?",
      ),
      (
        'You',
        "Not yet. Let me size the reporting migration and come back to you on Thursday.",
      ),
      (
        'Them',
        "Good. We should keep October for now and revisit once we have that estimate.",
      ),
      (
        'You',
        "Agreed. We keep the October date and review again after the migration estimate.",
      ),
      (
        'Them',
        "On budget, Q4 depends on finance. Priya, could you set up time with them?",
      ),
      (
        'You',
        "I'll set up time with finance to walk through the Q4 numbers this week.",
      ),
      (
        'Them',
        "One open question: does the partner team need a separate onboarding session?",
      ),
      (
        'You',
        "Good point. Let's find out when Maya sends the plan. That's all from me.",
      ),
    ]),
    MockMeeting(
      'mock-onboarding',
      'Customer onboarding sync',
      at(0, 9, 0),
      const [
        (
          'Them',
          "Welcome. Today we want to agree the pilot plan and the security steps.",
        ),
        (
          'You',
          "Great. First, we need your security questionnaire completed before we can start.",
        ),
        ('Them', "We have the questionnaire ready. Can you send it to us?"),
        ('You', "Yes, I'll send the security questionnaire to you by Friday."),
        (
          'Them',
          "And the pilot start date? Our legal team still needs to sign off.",
        ),
        (
          'You',
          "I'll confirm the pilot start date once legal signs off on your side.",
        ),
        (
          'Them',
          "Perfect. We'd also like a short training session for our admins.",
        ),
        (
          'You',
          "We can do that in the first week of the pilot. I'll propose two time slots.",
        ),
      ],
    ),
    MockMeeting(
      'mock-design',
      'Design critique: checkout flow',
      at(1, 11, 0),
      const [
        (
          'Them',
          "Let's review the checkout flow. The drop-off is highest on the payment step.",
        ),
        (
          'You',
          "I think we can collapse the address and payment steps into a single page.",
        ),
        ('Them', "That could help. Do we have a prototype of that variant?"),
        (
          'You',
          "Not yet, but I can have a clickable one-page checkout ready for the next critique.",
        ),
        ('Them', "Great. Let's also check how it behaves on small screens."),
        ('You', "Agreed, I'll include the mobile layout in the prototype."),
      ],
    ),
    MockMeeting('mock-sync', 'Weekly team sync', at(1, 16, 0), const [
      ('Them', "Quick weekly sync. Anything blocking anyone?"),
      ('You', "Nothing blocking. The new onboarding screens are in review."),
      ('Them', "Good. The next release candidate is planned for Wednesday."),
      ('You', "Sounds good. I'll flag anything I find before then."),
    ]),
  ];
}

/// Writes the invented meetings and their transcripts into [store].
Future<void> seedMockMeetings(EncryptedMeetingStore store) async {
  for (final m in mockMeetings(DateTime.now())) {
    await store.createMeeting(id: m.id, title: m.title, startedAt: m.startedAt);
    final segments = <TranscriptSegment>[
      for (final (i, line) in m.lines.indexed)
        TranscriptSegment(
          id: '${m.id}-$i',
          text: line.$2,
          start: Duration(seconds: i * 6),
          end: Duration(seconds: i * 6 + 5),
          speaker: line.$1,
        ),
    ];
    await store.appendTranscriptRevision(
      meetingId: m.id,
      revisionId: '${m.id}-rev1',
      modelId: 'mock',
      createdAt: m.startedAt,
      segments: segments,
    );
  }
}
