import 'package:material_ui/material_ui.dart';

import '../features/intelligence/ai_settings.dart';
import 'ds.dart';

/// The wording of the recording terms, shared by Settings and the prompt.
class RecordingTermsText extends StatelessWidget {
  const RecordingTermsText({super.key});

  Widget _point(String text) => Padding(
    padding: const EdgeInsets.only(top: 6),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Padding(
          padding: EdgeInsets.only(top: 6, right: 10),
          child: Icon(Icons.circle, size: 5, color: muted),
        ),
        Expanded(child: Text(text, style: const TextStyle(height: 1.4))),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      const Text(
        'Voice Weave records calls, meetings and your voice. Before you '
        'record, make sure everyone who can be heard knows and agrees. '
        'You are responsible for following the laws and policies that '
        'apply to you.',
        style: TextStyle(height: 1.4),
      ),
      _point(
        'Audio and transcripts stay on this Mac, encrypted. Nothing is '
        'uploaded or shared.',
      ),
      _point(
        'Summaries use only transcript text, and only if you allow '
        'GitHub Copilot in Summaries. Otherwise a local model is used.',
      ),
      _point('No analytics, no accounts, no telemetry.'),
    ],
  );
}

/// Asks once for the agreement that unlocks recording and dictation.
/// Returns true when the user agreed.
Future<bool> showRecordingTerms(
  BuildContext context,
  AiSettings settings,
) async {
  final agreed = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('Before you record'),
      content: const SizedBox(width: 460, child: RecordingTermsText()),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: const Text('Not now'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, true),
          child: const Text('I agree to get consent from everyone I record'),
        ),
      ],
    ),
  );
  if (agreed == true) await settings.update(recordingConsent: true);
  return agreed == true;
}
