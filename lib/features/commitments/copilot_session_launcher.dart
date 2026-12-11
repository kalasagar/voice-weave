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

/// One commitment and the meeting it came from.
typedef CopilotTarget = ({
  FollowUpItem item,
  String meetingId,
  String meetingTitle,
  DateTime meetingStart,
});

/// What goes into the session folder besides the commitments themselves.
class CopilotContext {
  const CopilotContext({
    this.summaries = true,
    this.transcripts = true,
    this.notes = false,
    this.prompt,
  });

  final bool summaries;
  final bool transcripts;
  final bool notes;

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
    'Help me work through these commitments from my meetings. Read the files '
    'in this folder first, then propose an order and start with the one that '
    'has waited longest.';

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
}) async {
  if (targets.isEmpty) {
    throw const CopilotLaunchFailure('Select at least one commitment first.');
  }
  final copilot = CopilotModelClient.findExecutable();
  if (copilot == null) {
    throw const CopilotLaunchFailure('The Copilot CLI is not installed.');
  }
  final support = await getApplicationSupportDirectory();
  final stamp = DateTime.now().millisecondsSinceEpoch;
  final dir = Directory(
    '${support.path}/VoiceWeave/copilot-sessions/session-$stamp',
  );
  await dir.create(recursive: true);

  // Meetings in the order their first commitment was selected.
  final meetingFolders = <String, String>{};
  for (final t in targets) {
    meetingFolders.putIfAbsent(
      t.meetingId,
      () =>
          'meetings/${(meetingFolders.length + 1).toString().padLeft(2, '0')}-'
          '${_slug(t.meetingTitle)}',
    );
  }

  final commitments = StringBuffer()
    ..writeln('# Commitments to work on')
    ..writeln()
    ..writeln('Quotes are verbatim from the meeting transcripts.')
    ..writeln();
  for (final t in targets) {
    commitments
      ..writeln('## ${t.item.text}')
      ..writeln('- Status: ${t.item.status}')
      ..writeln(
        '- Promised: ${_day(t.item.createdAt)} (${_ago(t.item.createdAt)})',
      )
      ..writeln(
        '- Meeting: ${t.meetingTitle}, ${_day(t.meetingStart)}'
        ' (${meetingFolders[t.meetingId]})',
      );
    if (t.item.owner != null) commitments.writeln('- Owner: ${t.item.owner}');
    try {
      final sources = await store.listFollowUpItemSources(t.item.id, limit: 5);
      for (final entry in sources.sources) {
        final quote = entry.source.reference?.quote;
        if (quote != null) commitments.writeln('- Quote: "$quote"');
      }
    } catch (_) {
      // Quotes are extra context; the commitment itself still goes in.
    }
    commitments.writeln();
  }
  await File('${dir.path}/commitments.md')
      .writeAsString(commitments.toString());

  var files = 1;
  final seen = <String>{};
  for (final t in targets) {
    if (!seen.add(t.meetingId)) continue;
    final folder = Directory('${dir.path}/${meetingFolders[t.meetingId]}');
    await folder.create(recursive: true);
    files += await _writeMeeting(store, t, folder, context);
  }

  final prompt = (context.prompt ?? '').trim().isEmpty
      ? defaultCopilotPrompt
      : context.prompt!.trim();
  await File('${dir.path}/prompt.txt').writeAsString(
    '$prompt\n\nFiles: commitments.md lists what to work on. Each folder under '
    'meetings/ holds that meeting\'s summary.md, transcript.md and notes.md '
    'when available.',
  );
  final script = File('${dir.path}/start.command');
  await script.writeAsString(
    '#!/bin/zsh\n'
    'cd ${_quote(dir.path)}\n'
    'exec ${_quote(copilot)} -i "\$(cat prompt.txt)"\n',
  );
  await Process.run('chmod', ['700', script.path]);
  final result = await Process.run('open', ['-a', 'Terminal', script.path]);
  if (result.exitCode != 0) {
    throw const CopilotLaunchFailure('Terminal could not be opened.');
  }
  return files;
}

/// Returns how many files were written for this meeting.
Future<int> _writeMeeting(
  EncryptedMeetingStore store,
  CopilotTarget t,
  Directory folder,
  CopilotContext context,
) async {
  var written = 0;
  try {
    final notes = await store.readMeetingNotes(t.meetingId);
    final at = notes.lastIndexOf(_summaryMarker);
    if (context.summaries && at >= 0) {
      await File(
        '${folder.path}/summary.md',
      ).writeAsString('# ${t.meetingTitle}\n\n${notes.substring(at).trim()}\n');
      written++;
    }
    if (context.notes) {
      final mine = (at >= 0 ? notes.substring(0, at) : notes).trim();
      if (mine.isNotEmpty) {
        await File('${folder.path}/notes.md').writeAsString('$mine\n');
        written++;
      }
    }
    if (context.transcripts) {
      final transcript = await store.readCurrentTranscript(t.meetingId);
      if (transcript != null && transcript.segments.isNotEmpty) {
        final out = StringBuffer('# ${t.meetingTitle}, transcript\n\n');
        for (final s in transcript.segments) {
          final m = s.start.inMinutes;
          final sec = (s.start.inSeconds % 60).toString().padLeft(2, '0');
          out.writeln('[$m:$sec] ${s.speaker ?? 'Speaker'}: ${s.text}');
        }
        await File('${folder.path}/transcript.md')
            .writeAsString(out.toString());
        written++;
      }
    }
  } catch (_) {
    // A meeting that cannot be read still leaves its commitments in place.
  }
  return written;
}

String _slug(String title) {
  final s = title
      .toLowerCase()
      .replaceAll(RegExp(r'[^a-z0-9]+'), '-')
      .replaceAll(RegExp(r'^-+|-+$'), '');
  return s.isEmpty ? 'meeting' : (s.length > 40 ? s.substring(0, 40) : s);
}

String _day(DateTime d) => d.toLocal().toIso8601String().substring(0, 10);

String _ago(DateTime d) {
  final n = DateTime.now().difference(d).inDays;
  return n <= 0
      ? 'today'
      : n == 1
      ? 'yesterday'
      : '$n days ago';
}

String _quote(String value) => "'${value.replaceAll("'", "'\\''")}'";
