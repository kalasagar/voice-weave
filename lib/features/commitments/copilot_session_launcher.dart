import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

import '../../core/follow_up.dart';
import '../../storage/encrypted_meeting_store.dart';
import '../intelligence/copilot_model_client.dart';
import '../mcp/mcp_host.dart';

class CopilotLaunchFailure implements Exception {
  const CopilotLaunchFailure(this.message);

  final String message;

  @override
  String toString() => message;
}

/// One commitment and the meeting it came from.
typedef CopilotTarget = ({
  FollowUpItem item,
  String meetingId,
  String meetingTitle,
  DateTime meetingStart,
});

/// One meeting whose files the user chose to attach.
class CopilotMeeting {
  const CopilotMeeting({
    required this.id,
    required this.title,
    required this.startedAt,
    this.summary = false,
    this.transcript = false,
    this.notes = false,
  });

  final String id;
  final String title;
  final DateTime startedAt;
  final bool summary;
  final bool transcript;
  final bool notes;
}

/// What goes into the session folder besides the commitments themselves:
/// exactly the files the user ticked, per meeting.
class CopilotContext {
  const CopilotContext({
    this.meetings = const [],
    this.prompt,
    this.alsoWriteFiles = true,
  });

  /// Also write the attached files into the session folder. Needed while
  /// Copilot blocks the live tools; the folder is private to the user and is
  /// swept after a day.
  final bool alsoWriteFiles;

  final List<CopilotMeeting> meetings;

  /// The opening message; a sensible default is used when null or empty.
  final String? prompt;
}

/// What actually exists for one meeting, so the panel can say what a session
/// will receive instead of guessing.
class MeetingFiles {
  const MeetingFiles({
    required this.hasSummary,
    required this.hasNotes,
    required this.transcriptLines,
    required this.transcriptBytes,
  });

  final bool hasSummary;
  final bool hasNotes;
  final int transcriptLines;
  final int transcriptBytes;

  bool get hasTranscript => transcriptLines > 0;
}

const _summaryMarker = 'AI summary';

Future<MeetingFiles> probeMeetingFiles(
  EncryptedMeetingStore store,
  String meetingId,
) async {
  var hasSummary = false, hasNotes = false, lines = 0, bytes = 0;
  try {
    final notes = await store.readMeetingNotes(meetingId);
    final at = notes.lastIndexOf(_summaryMarker);
    hasSummary = at >= 0;
    hasNotes = (at >= 0 ? notes.substring(0, at) : notes).trim().isNotEmpty;
    final transcript = await store.readCurrentTranscript(meetingId);
    if (transcript != null) {
      lines = transcript.segments.length;
      for (final seg in transcript.segments) {
        bytes += seg.text.length + 16;
      }
    }
  } catch (_) {
    // Unreadable means nothing to attach; the panel will say so.
  }
  return MeetingFiles(
    hasSummary: hasSummary,
    hasNotes: hasNotes,
    transcriptLines: lines,
    transcriptBytes: bytes,
  );
}

const defaultCopilotPrompt =
    'Help me work on these commitments from my meetings. Read the attached '
    'meeting context first, then work only on the commitments in the '
    'selection.';

/// Opens an interactive GitHub Copilot CLI session in Terminal. The session
/// starts inside a folder holding `commitments.md` (with verbatim quotes) and,
/// for each meeting, its summary, transcript and notes as plain files, so
/// Copilot has what it needs to start work. Only the selected commitments'
/// meetings are included.
///
/// The session is started by opening a `.command` script, so no Automation
/// permission is needed.
Future<int> openCopilotSession(
  EncryptedMeetingStore store,
  List<CopilotTarget> targets, {
  CopilotContext context = const CopilotContext(),
  Future<void> Function()? onChanged,
}) async {
  if (targets.isEmpty) {
    throw const CopilotLaunchFailure('Select at least one commitment first.');
  }
  final copilot = CopilotModelClient.findExecutable();
  if (copilot == null) {
    throw const CopilotLaunchFailure('The Copilot CLI is not installed.');
  }
  final scope = McpScope(
    commitments: [
      for (final t in targets)
        McpCommitment(
          id: t.item.id,
          text: t.item.text,
          status: t.item.status,
          createdAt: t.item.createdAt,
          meetingId: t.meetingId,
          meetingTitle: t.meetingTitle,
        ),
    ],
    meetings: [
      for (final m in context.meetings)
        McpMeeting(
          id: m.id,
          title: m.title,
          startedAt: m.startedAt,
          summary: m.summary,
          transcript: m.transcript,
          notes: m.notes,
        ),
    ],
  );
  // The session reads meetings through the app, so no decrypted copy is
  // written to disk and the session can start in any directory.
  final mcp = await McpHost.instance.start(store, scope, onChanged: onChanged);
  final support = await getApplicationSupportDirectory();
  final dir = Directory(
    '${support.path}/VoiceWeave/copilot-sessions/session-${DateTime.now().millisecondsSinceEpoch}',
  );
  await dir.create(recursive: true);
  await Process.run('chmod', ['700', dir.path]);
  await File('${dir.path}/mcp.json').writeAsString(
    jsonEncode({
      'mcpServers': {
        'voiceweave': {
          'type': 'local',
          'command': mcp.shim,
          'args': [mcp.socket],
          'tools': ['*'],
        },
      },
    }),
  );
  var fileCount = 0;
  if (context.alsoWriteFiles) {
    fileCount = await _writeFiles(store, targets, context, dir.path);
  }
  final prompt = (context.prompt ?? '').trim().isEmpty
      ? defaultCopilotPrompt
      : context.prompt!.trim();
  await File('${dir.path}/prompt.txt').writeAsString(
    '$prompt\n\nUse the voiceweave tools to read the meetings. Call '
    'get_selection first: it lists the commitments to work on and which '
    'meeting files are attached.'
    '${context.alsoWriteFiles ? '\n\nIf the voiceweave tools are not available, read the same context from the files in ${dir.path} (start with commitments.md).' : ''}',
  );
  final script = File('${dir.path}/start.command');
  await script.writeAsString(
    '#!/bin/zsh\n'
    'cd "\$HOME"\n'
    'exec ${_quote(copilot)} '
    '${context.alsoWriteFiles ? '--add-dir ${_quote(dir.path)} ' : ''}'
    '--additional-mcp-config '
    '${_quote('@${dir.path}/mcp.json')} '
    '-i "\$(cat ${_quote('${dir.path}/prompt.txt')})"\n',
  );
  await Process.run('chmod', ['700', script.path]);
  final result = await Process.run('open', ['-a', 'Terminal', script.path]);
  if (result.exitCode != 0) {
    throw const CopilotLaunchFailure('Terminal could not be opened.');
  }
  return fileCount > 0
      ? fileCount
      : scope.meetings.fold<int>(0, (n, m) => n + m.attachedCount);
}

String _slug(String title) {
  final s = title
      .toLowerCase()
      .replaceAll(RegExp(r'[^a-z0-9]+'), '-')
      .replaceAll(RegExp(r'^-+|-+$'), '');
  return s.isEmpty ? 'meeting' : (s.length > 40 ? s.substring(0, 40) : s);
}

/// Writes commitments.md plus the attached files per meeting. Returns how
/// many files were written.
Future<int> _writeFiles(
  EncryptedMeetingStore store,
  List<CopilotTarget> targets,
  CopilotContext context,
  String dir,
) async {
  final folders = <String, String>{};
  for (final m in context.meetings) {
    folders[m.id] =
        'meetings/${(folders.length + 1).toString().padLeft(2, '0')}-${_slug(m.title)}';
  }
  final out = StringBuffer(
    '# Commitments to work on\n\nQuotes are verbatim.\n\n',
  );
  for (final t in targets) {
    out.writeln('## ${t.item.text}');
    out.writeln(
      '- Meeting: ${t.meetingTitle} (${folders[t.meetingId] ?? 'not attached'})',
    );
    try {
      final sources = await store.listFollowUpItemSources(t.item.id, limit: 3);
      for (final e in sources.sources) {
        final q = e.source.reference?.quote;
        if (q != null) out.writeln('- Quote: "$q"');
      }
    } catch (_) {
      // Quotes are extra context.
    }
    out.writeln();
  }
  await File('$dir/commitments.md').writeAsString(out.toString());
  var n = 1;
  for (final m in context.meetings) {
    final folder = '$dir/${folders[m.id]}';
    await Directory(folder).create(recursive: true);
    try {
      final notes = await store.readMeetingNotes(m.id);
      final at = notes.lastIndexOf(_summaryMarker);
      if (m.summary && at >= 0) {
        await File('$folder/summary.md')
            .writeAsString('# ${m.title}\n\n${notes.substring(at).trim()}\n');
        n++;
      }
      if (m.notes) {
        final mine = (at >= 0 ? notes.substring(0, at) : notes).trim();
        if (mine.isNotEmpty) {
          await File('$folder/notes.md').writeAsString('$mine\n');
          n++;
        }
      }
      if (m.transcript) {
        final t = await store.readCurrentTranscript(m.id);
        if (t != null && t.segments.isNotEmpty) {
          final b = StringBuffer('# ${m.title}, transcript\n\n');
          for (final seg in t.segments) {
            final sec = (seg.start.inSeconds % 60).toString().padLeft(2, '0');
            b.writeln(
              '[${seg.start.inMinutes}:$sec] ${seg.speaker ?? 'Speaker'}: ${seg.text}',
            );
          }
          await File('$folder/transcript.md').writeAsString(b.toString());
          n++;
        }
      }
    } catch (_) {
      // An unreadable meeting leaves the others in place.
    }
  }
  return n;
}

String _quote(String value) => "'${value.replaceAll("'", "'\\''")}'";
