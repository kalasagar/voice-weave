import 'dart:io';

import 'package:path_provider/path_provider.dart';

/// A named set of instructions that shapes a meeting's summary.
///
/// Every template must still produce an "action_items" section: that section
/// is what becomes proposed commitments. The cited-JSON contract and the
/// citation check are appended by the prompt builder, not by the template.
class SummaryTemplate {
  const SummaryTemplate({
    required this.id,
    required this.name,
    required this.instructions,
    this.builtIn = true,
    this.path,
  });

  final String id;
  final String name;
  final String instructions;
  final bool builtIn;

  /// The markdown file this template is edited in, when it has one.
  final String? path;

  Map<String, Object?> toJson() => {
    'id': id,
    'name': name,
    'instructions': instructions,
  };

  static SummaryTemplate? fromJson(Object? raw) {
    if (raw is! Map<String, Object?>) return null;
    final id = raw['id'];
    final name = raw['name'];
    final instructions = raw['instructions'];
    if (id is! String || name is! String || instructions is! String) {
      return null;
    }
    if (id.trim().isEmpty || name.trim().isEmpty) return null;
    return SummaryTemplate(
      id: id,
      name: name,
      instructions: instructions,
      builtIn: false,
    );
  }
}

const defaultTemplateId = 'general';

const builtInTemplates = <SummaryTemplate>[
  SummaryTemplate(
    id: defaultTemplateId,
    name: 'General notes',
    instructions:
        'Produce the sections "in_brief" (one or two sentences), '
        '"key_points", "decisions", "action_items" and "open_questions". '
        'Omit a section that has nothing substantive.',
  ),
  SummaryTemplate(
    id: 'problem',
    name: 'Problem / incident review',
    instructions:
        'Produce the sections "problem", "impact", "root_cause", '
        '"decisions" and "action_items". Use "root_cause" only for causes '
        'that are explicitly stated.',
  ),
  SummaryTemplate(
    id: 'one_on_one',
    name: '1:1',
    instructions:
        'Produce the sections "topics", "feedback", "decisions" and '
        '"action_items". Keep personal remarks neutral and factual.',
  ),
  SummaryTemplate(
    id: 'customer',
    name: 'Customer / partner call',
    instructions:
        'Produce the sections "needs_and_asks", "concerns", "decisions" and '
        '"action_items". Name the party only when the transcript does.',
  ),
  SummaryTemplate(
    id: 'design',
    name: 'Design review',
    instructions:
        'Produce the sections "proposal", "feedback", "open_questions", '
        '"decisions" and "action_items".',
  ),
];

/// Template for [id] among [custom] and the built-ins, or the default.
SummaryTemplate resolveTemplate(String id, List<SummaryTemplate> custom) {
  for (final t in [...custom, ...builtInTemplates]) {
    if (t.id == id) return t;
  }
  return builtInTemplates.first;
}

/// Templates live as markdown files, one per template, so they can be edited
/// in any editor: the first line is "# Name", the rest is the instruction.
class TemplateFiles {
  const TemplateFiles._();

  static Future<Directory> directory() async {
    final support = await getApplicationSupportDirectory();
    return Directory('${support.path}/VoiceWeave/templates');
  }

  static String render(SummaryTemplate t) =>
      '# ${t.name}\n\n${t.instructions}\n';

  /// Reads every template file, first writing the built-ins if the folder is
  /// empty. Falls back to the built-ins if the folder cannot be read.
  static Future<List<SummaryTemplate>> load() async {
    try {
      final dir = await directory();
      await dir.create(recursive: true);
      final files = [
        for (final f in await dir.list().toList())
          if (f is File && f.path.endsWith('.md')) f,
      ];
      if (files.isEmpty) {
        for (final t in builtInTemplates) {
          await File('${dir.path}/${t.id}.md').writeAsString(render(t));
        }
        return await load();
      }
      files.sort((a, b) => a.path.compareTo(b.path));
      final templates = <SummaryTemplate>[];
      for (final file in files) {
        final lines = (await file.readAsString()).split('\n');
        final id = file.uri.pathSegments.last.replaceAll(RegExp(r'\.md$'), '');
        final heading = lines.firstWhere(
          (l) => l.startsWith('# '),
          orElse: () => '# $id',
        );
        final body = lines.where((l) => l != heading).join('\n').trim();
        if (body.isEmpty) continue;
        templates.add(
          SummaryTemplate(
            id: id,
            name: heading.substring(2).trim(),
            instructions: body,
            builtIn: false,
            path: file.path,
          ),
        );
      }
      return templates.isEmpty ? builtInTemplates : templates;
    } catch (_) {
      return builtInTemplates;
    }
  }

  /// Creates a new template file from a skeleton and returns its path.
  static Future<String> create() async {
    final dir = await directory();
    await dir.create(recursive: true);
    final id = 'template_${DateTime.now().millisecondsSinceEpoch}';
    final path = '${dir.path}/$id.md';
    await File(path).writeAsString(
      '# New template\n\n'
      'Produce the sections "summary", "decisions" and "action_items". '
      'Describe what matters for this kind of meeting here.\n',
    );
    return path;
  }
}
