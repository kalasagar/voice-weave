import 'dart:convert';

import 'local_model_client.dart';
import 'summary_templates.dart';

const _headChars = 3500;
const _tailChars = 1500;
const _minConfidence = 0.5;

const _systemPrompt =
    'You classify meeting transcripts. Pick the single best template id from '
    'the list. Reply with strict JSON only: '
    '{"id": "<one of the ids>", "confidence": <0 to 1>}';

/// Asks the model which template best fits [transcript]. Returns the id only
/// when it is a known id with confidence >= 0.5; otherwise (or on any
/// failure) returns [fallbackId].
Future<String?> pickTemplateId({
  required ChatModelClient client,
  required String transcript,
  required List<SummaryTemplate> templates,
  String? fallbackId,
}) async {
  try {
    if (templates.isEmpty || transcript.trim().isEmpty) return fallbackId;
    final text = transcript.length <= _headChars + _tailChars
        ? transcript
        : '${transcript.substring(0, _headChars)}\n[...]\n'
              '${transcript.substring(transcript.length - _tailChars)}';
    final list = templates
        .map((t) => '${t.id}: ${t.name} - ${t.description ?? t.name}')
        .join('\n');
    final result = await client.chat(
      systemPrompt: _systemPrompt,
      userPrompt: 'Templates:\n$list\n\nTranscript:\n$text',
    );
    final id = _parse(result.content, {for (final t in templates) t.id});
    return id ?? fallbackId;
  } catch (_) {
    return fallbackId;
  }
}

String? _parse(String content, Set<String> ids) {
  final start = content.indexOf('{');
  final end = content.lastIndexOf('}');
  if (start < 0 || end <= start) return null;
  final decoded = jsonDecode(content.substring(start, end + 1));
  if (decoded is! Map) return null;
  final id = decoded['id'];
  final conf = decoded['confidence'];
  if (id is! String || !ids.contains(id.trim())) return null;
  if (conf is! num || conf < _minConfidence) return null;
  return id.trim();
}
