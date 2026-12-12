import '../../core_app/telemetry.dart';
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

/// One meeting the user pointed the session at, and which of its material
/// (summary, transcript, notes) they ticked.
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

  int get materialCount =>
      (summary ? 1 : 0) + (transcript ? 1 : 0) + (notes ? 1 : 0);
}

/// What the user chose besides the commitments themselves.
class CopilotContext {
  const CopilotContext({this.meetings = const [], this.prompt});

  final List<CopilotMeeting> meetings;

  /// The user's own request; a sensible default is used when null or empty.
  final String? prompt;
}

/// What actually exists for one meeting, so the panel can say what a session
/// will be pointed at instead of guessing.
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
    // Unreadable means nothing to point at; the panel will say so.
  }
  return MeetingFiles(
    hasSummary: hasSummary,
    hasNotes: hasNotes,
    transcriptLines: lines,
    transcriptBytes: bytes,
  );
}

const defaultCopilotPrompt =
    'Help me work on these commitments from my meetings. Read the meeting '
    'material I pointed you at first, then work only on the commitments in '
    'the selection.';

/// What the first message says before the user's own prompt.
const _sessionIntro =
    'You have the VoiceWeave MCP tools, which read my Voice Weave meetings '
    'and commitments. Call GetSelection first: it lists the commitments I '
    'chose to work on and which meeting material (summary, transcript, '
    'notes) I pointed you at. Read details with GetMeeting, GetSummary or '
    'GetTranscript only as you need them. Then follow my request below. If '
    'the VoiceWeave tools are not available, tell me; Voice Weave has to be '
    'running.';

/// Opens an interactive GitHub Copilot CLI session in Terminal. Nothing from
/// the meetings is copied to disk: the session folder holds only `.mcp.json`
/// (pointing at the app-wide server socket), the first message and the start
/// script. The commitments and the material the user ticked are published as
/// the server's GetSelection context, and Copilot reads the rest through the
/// MCP tools.
///
/// The session is started by opening a `.command` script, so no Automation
/// permission is needed.
///
/// Returns how many pieces of meeting material (summary, transcript, notes)
/// the session was pointed at.
Future<int> openCopilotSession(
  EncryptedMeetingStore store,
  List<CopilotTarget> targets, {
  CopilotContext context = const CopilotContext(),
}) async {
  if (targets.isEmpty) {
    throw const CopilotLaunchFailure('Select at least one commitment first.');
  }
  final copilot = CopilotModelClient.findExecutable();
  if (copilot == null) {
    throw const CopilotLaunchFailure('The Copilot CLI is not installed.');
  }
  final host = McpHost.instance;
  await host.start();
  if (!host.state.value.listening) {
    throw CopilotLaunchFailure(
      host.state.value.problem ??
          'The Voice Weave MCP server is not running, so Copilot could not '
              'be given your meetings.',
    );
  }
  host.setSelection(
    McpSelection(
      commitments: [
        for (final t in targets)
          McpPickedCommitment(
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
          McpPickedMeeting(
            id: m.id,
            title: m.title,
            startedAt: m.startedAt,
            summary: m.summary,
            transcript: m.transcript,
            notes: m.notes,
          ),
      ],
    ),
  );
  final reg = await host.registration();
  final support = await getApplicationSupportDirectory();
  final dir = Directory(
    '${support.path}/VoiceWeave/copilot-sessions/session-${DateTime.now().millisecondsSinceEpoch}',
  );
  await dir.create(recursive: true);
  await Process.run('chmod', ['700', dir.path]);
  // A workspace .mcp.json loads even where --additional-mcp-config is
  // blocked by the registry policy.
  await File('${dir.path}/.mcp.json').writeAsString(
    jsonEncode({
      'mcpServers': {
        reg.name: {
          'type': 'local',
          'command': reg.command,
          'args': reg.args,
          'tools': ['*'],
        },
      },
    }),
  );
  final prompt = (context.prompt ?? '').trim().isEmpty
      ? defaultCopilotPrompt
      : context.prompt!.trim();
  await File(
    '${dir.path}/prompt.txt',
  ).writeAsString('$_sessionIntro\n\n$prompt\n');
  final script = File('${dir.path}/start.command');
  await script.writeAsString(
    '#!/bin/zsh\n'
    'cd ${_quote(dir.path)}\n'
    'exec ${_quote(copilot)} '
    '-i "\$(cat ${_quote('${dir.path}/prompt.txt')})"\n',
  );
  await Process.run('chmod', ['700', script.path]);
  final result = await Process.run('open', ['-a', 'Terminal', script.path]);
  Telemetry.instance.event(
    'copilot.terminal_open',
    outcome: result.exitCode == 0
        ? Telemetry.outcomeOk
        : Telemetry.outcomeFailed,
    labels: {'selection_id': host.selectionId},
    errorCode: result.exitCode == 0 ? null : 'exit_${result.exitCode}',
  );
  if (result.exitCode != 0) {
    throw const CopilotLaunchFailure('Terminal could not be opened.');
  }
  return context.meetings.fold<int>(0, (n, m) => n + m.materialCount);
}

String _quote(String value) => "'${value.replaceAll("'", "'\\''")}'";
