import 'package:material_ui/material_ui.dart';

import '../../storage/encrypted_meeting_store.dart';

import '../../core_app/commitments_board.dart';
import '../automation/meeting_autopilot.dart';
import 'meeting_prefs.dart';
import '../memory/memory_controller.dart';
import 'ai_settings.dart';
import 'summary_templates.dart';

const _marker = 'AI summary';

/// The latest AI summary block stored in a meeting's notes, or null.
String? latestSummary(String notes) {
  final start = notes.lastIndexOf(_marker);
  return start < 0 ? null : notes.substring(start).trim();
}

/// The Summary tab: the summary, a quiet redo control, and this meeting's
/// commitments with accept/reject right where they are read.
class MeetingSummaryTab extends StatefulWidget {
  const MeetingSummaryTab({
    super.key,
    required this.meetingId,
    required this.store,
    required this.memory,
    required this.settings,
    required this.autopilot,
    required this.board,
  });

  final String meetingId;
  final EncryptedMeetingStore store;
  final MemoryController memory;
  final AiSettings settings;
  final MeetingAutopilot autopilot;
  final CommitmentsBoard board;

  @override
  State<MeetingSummaryTab> createState() => _MeetingSummaryTabState();
}

class _MeetingSummaryTabState extends State<MeetingSummaryTab> {
  String get meetingId => widget.meetingId;
  EncryptedMeetingStore get store => widget.store;
  MemoryController get memory => widget.memory;
  AiSettings get settings => widget.settings;
  MeetingAutopilot get autopilot => widget.autopilot;
  CommitmentsBoard get board => widget.board;

  String? _templateId;
  final _instruction = TextEditingController();

  @override
  void initState() {
    super.initState();
    MeetingPrefs.templateFor(meetingId).then((t) {
      if (mounted) setState(() => _templateId = t);
    });
  }

  @override
  void dispose() {
    _instruction.dispose();
    super.dispose();
  }

  SummaryTemplate get _template =>
      resolveTemplate(_templateId ?? settings.templateId, settings.templates);

  Future<void> _redo({String? instruction}) async {
    final meeting = memory.open;
    if (meeting == null) return;
    await settings.reloadTemplates();
    await autopilot.rerun(
      meetingId: meeting.id,
      title: meeting.title,
      startedAt: meeting.startedAt,
      template: _template,
      newInstruction: instruction,
    );
    _instruction.clear();
    await board.load();
  }

  Future<void> _retryAll() async {
    final meeting = memory.open;
    if (meeting == null) return;
    await autopilot.run(
      meetingId: meeting.id,
      title: meeting.title,
      startedAt: meeting.startedAt,
    );
    await board.load();
  }

  /// Why a meeting has no transcript: no audio was captured, or it was
  /// captured but transcription did not produce text.
  Future<String> _whyNoTranscript() async {
    try {
      var frames = 0;
      var rate = 16000;
      final page = await store.listAudioAssets(meetingId, limit: 10);
      for (final reg in page.assets) {
        final asset = await store.inspectAudioAsset(reg.id);
        frames += asset.frameCount;
        rate = asset.format.sampleRateHz;
      }
      if (page.assets.isEmpty || frames == 0) {
        return 'No audio was captured, so there is nothing to transcribe.';
      }
      final seconds = frames ~/ rate;
      return 'Audio was saved ($seconds s) but no transcript was produced.';
    } catch (_) {
      return 'No transcript was produced.';
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([memory, autopilot, board]),
      builder: (context, _) {
        final summary = latestSummary(memory.draftNotes);
        final stage = autopilot.status.stage;
        final working =
            stage == AutopilotStage.summarizing ||
            stage == AutopilotStage.transcribing;
        return SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  if (working)
                    Text(
                      autopilot.status.message ?? 'Working…',
                      style: const TextStyle(
                        fontSize: 12,
                        color: Color(0xFF6B7780),
                      ),
                    ),
                  const Spacer(),
                  if (memory.segments.isEmpty)
                    TextButton(
                      onPressed: working ? null : _retryAll,
                      child: const Text('Retry transcript'),
                    ),
                  DropdownButton<String>(
                    value: settings.templates.any((t) => t.id == _template.id)
                        ? _template.id
                        : settings.templates.first.id,
                    isDense: true,
                    underline: const SizedBox.shrink(),
                    style: const TextStyle(
                      fontSize: 12.5,
                      color: Color(0xFF1F5F64),
                    ),
                    items: [
                      for (final t in settings.templates)
                        DropdownMenuItem(value: t.id, child: Text(t.name)),
                    ],
                    onChanged: working
                        ? null
                        : (id) async {
                            if (id == null) return;
                            setState(() => _templateId = id);
                            await MeetingPrefs.setTemplate(meetingId, id);
                          },
                  ),
                  TextButton(
                    onPressed: working ? null : () => _redo(),
                    child: Text(summary == null ? 'Retry' : 'Redo'),
                  ),
                ],
              ),
              if (summary == null && memory.segments.isEmpty && !working)
                FutureBuilder<String>(
                  future: _whyNoTranscript(),
                  builder: (_, snap) => Text(
                    snap.data ?? 'Checking…',
                    style: const TextStyle(color: Color(0xFFB3261E)),
                  ),
                )
              else if (summary == null)
                Text(
                  working ? 'Writing the summary…' : 'No summary yet.',
                  style: const TextStyle(color: Color(0xFF6B7780)),
                )
              else
                _SummaryText(summary),
              if (summary != null) ...[
                const SizedBox(height: 14),
                SizedBox(
                  height: 34,
                  child: TextField(
                    controller: _instruction,
                    enabled: !working,
                    style: const TextStyle(fontSize: 13),
                    decoration: InputDecoration(
                      hintText: 'Tell it what to change, e.g. "shorter, only decisions"',
                      isDense: true,
                      suffixIcon: IconButton(
                        icon: const Icon(Icons.arrow_upward, size: 16),
                        tooltip: 'Refine the summary',
                        onPressed: working || _instruction.text.trim().isEmpty
                            ? null
                            : () => _redo(instruction: _instruction.text),
                      ),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(6),
                      ),
                    ),
                    onChanged: (_) => setState(() {}),
                    onSubmitted: (v) =>
                        v.trim().isEmpty ? null : _redo(instruction: v),
                  ),
                ),
              ],
            ],
          ),
        );
      },
    );
  }
}

/// Renders a stored summary block without its raw header: a small muted
/// line (template, time, provider), then bold section titles with bullets.
class _SummaryText extends StatelessWidget {
  const _SummaryText(this.raw);

  final String raw;

  @override
  Widget build(BuildContext context) {
    final lines = raw.split('\n');
    final header = lines.first;
    final match = RegExp(
      r'AI summary — (.*?) \((\d{4}-\d\d-\d\dT(\d\d:\d\d)) · (.*?)\)',
    ).firstMatch(header);
    var provider = match?.group(4) ?? '';
    provider = provider.startsWith('copilot')
        ? 'Copilot'
        : provider.split(' ').first;
    final meta = match == null
        ? header
        : '${match.group(1)} · ${match.group(3)} · $provider';
    final children = <Widget>[
      Text(
        meta,
        style: const TextStyle(fontSize: 11, color: Color(0xFF6B7780)),
      ),
      const SizedBox(height: 8),
    ];
    final stamp = RegExp(r'\s*\[(\d\d:\d\d)\]\s*$');
    for (final line in lines.skip(1)) {
      if (line.trim().isEmpty) {
        children.add(const SizedBox(height: 4));
      } else if (line.startsWith('- ')) {
        var body = line.substring(2);
        final m = stamp.firstMatch(body);
        if (m != null) body = body.substring(0, m.start);
        children.add(
          Padding(
            padding: const EdgeInsets.only(bottom: 7),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Padding(
                  padding: EdgeInsets.only(top: 1, right: 10, left: 4),
                  child: Text('•', style: TextStyle(fontSize: 14.5)),
                ),
                Expanded(
                  child: SelectableText.rich(
                    TextSpan(
                      style: const TextStyle(fontSize: 14.5, height: 1.5),
                      children: [
                        TextSpan(text: body),
                        if (m != null)
                          TextSpan(
                            text: '   ${m.group(1)}',
                            style: const TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w600,
                              color: Color(0xFF1F5F64),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      } else if (line.endsWith(':')) {
        final title = line.substring(0, line.length - 1).replaceAll('_', ' ');
        children.add(
          Padding(
            padding: const EdgeInsets.only(top: 14, bottom: 8),
            child: Text(
              title.toUpperCase(),
              style: const TextStyle(
                fontSize: 11,
                letterSpacing: .8,
                fontWeight: FontWeight.w600,
                color: Color(0xFF6B7780),
              ),
            ),
          ),
        );
      } else {
        children.add(
          SelectableText(
            line,
            style: const TextStyle(fontSize: 14.5, height: 1.55),
          ),
        );
      }
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: children,
    );
  }
}
