import '../../core_app/telemetry.dart';
import '../intelligence/copilot_model_client.dart';
import '../intelligence/local_model_client.dart';

/// Writes a short, polite check-in message for something someone promised.
/// Only the commitment sentence and the person's name are sent, never audio.
/// The user copies and sends it; nothing is sent for them.
class NudgeDrafter {
  NudgeDrafter({ChatModelClient? client})
    : _client = client ?? CopilotModelClient();

  final ChatModelClient _client;

  /// Returns the draft, or throws [LocalModelFailure] with a readable reason.
  Future<String> draft({
    required String person,
    required String commitment,
    required int daysAgo,
    bool shorter = false,
  }) async {
    final when = daysAgo <= 0
        ? 'earlier today'
        : daysAgo == 1
        ? 'yesterday'
        : '$daysAgo days ago';
    final watch = Stopwatch()..start();
    try {
      final result = await _client.chat(
        systemPrompt:
            'You write one short, friendly check-in message. Plain text only, '
            'no greeting list, no markdown, no subject line.',
        userPrompt:
            'Write a ${shorter ? 'one-sentence' : 'two or three sentence'} '
            'message to $person asking for an update on something they said '
            '$when: "$commitment". Do not invent details.',
      );
      Telemetry.instance.event(
        'focus.nudge_draft',
        durationMs: watch.elapsedMilliseconds,
        labels: {'length': shorter ? 'short' : 'normal', 'source': 'ui'},
      );
      return result.content.trim();
    } catch (e) {
      Telemetry.instance.event(
        'focus.nudge_draft',
        outcome: Telemetry.outcomeFailed,
        durationMs: watch.elapsedMilliseconds,
        labels: {'length': shorter ? 'short' : 'normal', 'source': 'ui'},
        error: e,
      );
      rethrow;
    }
  }
}
