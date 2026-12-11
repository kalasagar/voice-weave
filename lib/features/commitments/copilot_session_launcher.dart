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
  const CopilotContext({this.meetings = const [], this.prompt});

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
    'Help me work on these commitments from my meetings. Read commitments.md '
    'and the meeting files in the context folder first, then work only on the '
    'commitments listed there.';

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

  final meetingFolders = <String, String>{};
  for (final m in context.meetings) {
    meetingFolders[m.id] =
        'meetings/${(meetingFolders.length + 1).toString().padLeft(2, '0')}-'
        '${_slug(m.title)}';
  }

  final commitments = StringBuffer()
    ..writeln('# Commitments to work on')
    ..writeln()
    ..writeln('Quotes are verbatim from the meeting transcripts.')
    ..writeln();
  for (final t in targets) {
    final folder = meetingFolders[t.meetingId];
    commitments
      ..writeln('## ${t.item.text}')
      ..writeln('- Status: ${t.item.status}')
      ..writeln(
        '- Promised: ${_day(t.item.createdAt)} (${_ago(t.item.createdAt)})',
      )
      ..writeln(
        '- Meeting: ${t.meetingTitle}, ${_day(t.meetingStart)}'
        '${folder == null ? '' : ' ($folder)'}',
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

  final written = <String>['commitments.md'];
  for (final m in context.meetings) {
    final rel = meetingFolders[m.id]!;
    await Directory('${dir.path}/$rel').create(recursive: true);
    for (final name in await _writeMeeting(store, m, '${dir.path}/$rel')) {
      written.add('$rel/$name');
    }
  }

  final prompt = (context.prompt ?? '').trim().isEmpty
      ? defaultCopilotPrompt
      : context.prompt!.trim();
  await File('${dir.path}/prompt.txt').writeAsString(
    '$prompt\n\nContext folder: ${dir.path}\nFiles in it:\n'
    '${written.map((f) => '- $f').join('\n')}',
  );
  final script = File('${dir.path}/start.command');
  await script.writeAsString(
    '#!/bin/zsh\n'
    'cd "\$HOME"\n'
    'exec ${_quote(copilot)} --add-dir ${_quote(dir.path)} '
    '-i "\$(cat ${_quote('${dir.path}/prompt.txt')})"\n',
  );
  await Process.run('chmod', ['700', script.path]);
  final result = await Process.run('open', ['-a', 'Terminal', script.path]);
  if (result.exitCode != 0) {
    throw const CopilotLaunchFailure('Terminal could not be opened.');
  }
  return written.length;
}

/// Writes the files the user ticked for one meeting; returns their names.
Future<List<String>> _writeMeeting(
  EncryptedMeetingStore store,
  CopilotMeeting m,
  String folder,
) async {
  final written = <String>[];
  try {
    final notes = await store.readMeetingNotes(m.id);
    final at = notes.lastIndexOf(_summaryMarker);
    if (m.summary && at >= 0) {
      await File('$folder/summary.md')
          .writeAsString('# ${m.title}\n\n${notes.substring(at).trim()}\n');
      written.add('summary.md');
    }
    if (m.notes) {
      final mine = (at >= 0 ? notes.substring(0, at) : notes).trim();
      if (mine.isNotEmpty) {
        await File('$folder/notes.md').writeAsString('$mine\n');
        written.add('notes.md');
      }
    }
    if (m.transcript) {
      final transcript = await store.readCurrentTranscript(m.id);
      if (transcript != null && transcript.segments.isNotEmpty) {
        final out = StringBuffer('# ${m.title}, transcript\n\n');
        for (final s in transcript.segments) {
          final min = s.start.inMinutes;
          final sec = (s.start.inSeconds % 60).toString().padLeft(2, '0');
          out.writeln('[$min:$sec] ${s.speaker ?? 'Speaker'}: ${s.text}');
        }
        await File('$folder/transcript.md').writeAsString(out.toString());
        written.add('transcript.md');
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
