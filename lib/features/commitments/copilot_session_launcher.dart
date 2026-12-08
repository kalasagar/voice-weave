import 'dart:io';

import 'package:path_provider/path_provider.dart';

import '../../core/follow_up.dart';
import '../../storage/encrypted_meeting_store.dart';
import '../intelligence/copilot_model_client.dart';

class CopilotLaunchFailure implements Exception {
  const CopilotLaunchFailure(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Opens an interactive GitHub Copilot CLI session in Terminal, started with
/// the selected commitments and their cited transcript quotes as context.
///
/// The context is written to a file in the app's support folder and the
/// session is started by opening a `.command` script, so no Automation
/// permission is needed. Only items the user selected are included.
Future<void> openCopilotSession(
  EncryptedMeetingStore store,
  List<FollowUpItem> items,
) async {
  if (items.isEmpty) {
    throw const CopilotLaunchFailure('Select at least one commitment first.');
  }
  final copilot = CopilotModelClient.findExecutable();
  if (copilot == null) {
    throw const CopilotLaunchFailure('The Copilot CLI is not installed.');
  }
  final buffer = StringBuffer()
    ..writeln('Help me work on these commitments from my meetings.')
    ..writeln('Quotes are verbatim from the meeting transcripts.')
    ..writeln('Start by asking which one to take first.')
    ..writeln();
  for (final item in items) {
    buffer.writeln('## ${item.text}');
    buffer.writeln('Status: ${item.status}');
    if (item.owner != null) buffer.writeln('Owner: ${item.owner}');
    if (item.dueAt != null) {
      buffer.writeln('Due: ${item.dueAt!.toIso8601String().substring(0, 10)}');
    }
    try {
      final sources = await store.listFollowUpItemSources(item.id, limit: 5);
      for (final entry in sources.sources) {
        final reference = entry.source.reference;
        if (reference != null) buffer.writeln('- "${reference.quote}"');
      }
    } catch (_) {
      // Sources are optional context; the commitment itself still goes in.
    }
    buffer.writeln();
  }
  final support = await getApplicationSupportDirectory();
  final dir = Directory('${support.path}/VoiceWeave/copilot-sessions');
  await dir.create(recursive: true);
  final stamp = DateTime.now().millisecondsSinceEpoch;
  final context = File('${dir.path}/commitments-$stamp.md');
  await context.writeAsString(buffer.toString());
  final script = File('${dir.path}/session-$stamp.command');
  await script.writeAsString(
    '#!/bin/zsh\n'
    'cd "\$HOME"\n'
    'exec ${_quote(copilot)} -i "\$(cat ${_quote(context.path)})"\n',
  );
  await Process.run('chmod', ['700', script.path]);
  final result = await Process.run('open', ['-a', 'Terminal', script.path]);
  if (result.exitCode != 0) {
    throw const CopilotLaunchFailure('Terminal could not be opened.');
  }
}

String _quote(String value) => "'${value.replaceAll("'", "'\\''")}'";
