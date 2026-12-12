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
        const accent = Color(0xFF0F6B6B);
        const muted = Color(0xFF6B7780);
        final templateName = _template.name;
        return SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(22, 12, 22, 22),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  if (working) ...[
                    const SizedBox(
                      width: 12,
                      height: 12,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                    const SizedBox(width: 8),
                    Flexible(
                      child: Text(
                        autopilot.status.message ?? 'Working…',
                        style: const TextStyle(fontSize: 12.5, color: muted),
                      ),
                    ),
                  ],
                  const Spacer(),
                  if (memory.segments.isEmpty)
                    TextButton(
                      onPressed: working ? null : _retryAll,
                      child: const Text('Retry transcript'),
                    ),
                  PopupMenuButton<String>(
                    enabled: !working,
                    tooltip: 'Summary template',
                    onSelected: (id) async {
                      setState(() => _templateId = id);
                      await MeetingPrefs.setTemplate(meetingId, id);
                    },
                    itemBuilder: (_) => [
                      for (final t in settings.templates)
                        PopupMenuItem(value: t.id, child: Text(t.name)),
                    ],
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 11,
                        vertical: 5,
                      ),
                      decoration: BoxDecoration(
                        color: const Color(0xFFDDEDEB),
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            'Template: $templateName',
                            style: const TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w600,
                              color: accent,
                            ),
                          ),
                          const SizedBox(width: 2),
                          const Icon(
                            Icons.expand_more,
                            size: 16,
                            color: accent,
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  OutlinedButton(
                    onPressed: working ? null : () => _redo(),
                    child: Text(summary == null ? 'Write summary' : 'Redo'),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              if (summary == null && memory.segments.isEmpty && !working)
                FutureBuilder<String>(
                  future: _whyNoTranscript(),
                  builder: (_, snap) => Text(
                    snap.data ?? 'Checking…',
                    style: const TextStyle(color: Color(0xFFB3261E)),
                  ),
                )
              else if (summary == null)
                _noSummary(working)
              else
                _SummaryText(summary),
              if (summary != null) ...[
                const SizedBox(height: 18),
                Container(
                  padding: const EdgeInsets.only(left: 14, right: 4),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: const Color(0xFFE6E9EC)),
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _instruction,
                          enabled: !working,
                          style: const TextStyle(fontSize: 14),
                          decoration: const InputDecoration(
                            hintText: 'Tell it what to change, e.g. “shorter, only decisions”',
                            border: InputBorder.none,
                            enabledBorder: InputBorder.none,
                            focusedBorder: InputBorder.none,
                            isDense: true,
                            contentPadding: EdgeInsets.symmetric(vertical: 13),
                          ),
                          onChanged: (_) => setState(() {}),
                          onSubmitted: (v) =>
                              v.trim().isEmpty ? null : _redo(instruction: v),
                        ),
                      ),
                      IconButton(
                        icon: const Icon(Icons.arrow_upward, size: 18),
                        tooltip: 'Refine the summary',
                        onPressed: working || _instruction.text.trim().isEmpty
                            ? null
                            : () => _redo(instruction: _instruction.text),
                      ),
                    ],
                  ),
                ),
              ],
            ],
          ),
        );
      },
    );
  }

  /// No summary yet: explain, and offer the one action.
  Widget _noSummary(bool working) => Container(
    width: double.infinity,
    margin: const EdgeInsets.only(top: 18),
    padding: const EdgeInsets.all(26),
    decoration: BoxDecoration(
      color: Colors.white,
      borderRadius: BorderRadius.circular(12),
      border: Border.all(color: const Color(0xFFE6E9EC)),
    ),
    child: Column(
      children: [
        const Icon(Icons.auto_awesome, size: 30, color: Color(0xFF0F6B6B)),
        const SizedBox(height: 10),
        Text(
          working ? 'Writing the summary…' : 'No summary yet',
          style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
        ),
        const SizedBox(height: 4),
        const Text(
          'A short summary with decisions and action items is written from the transcript.',
          textAlign: TextAlign.center,
          style: TextStyle(color: Color(0xFF6B7780), height: 1.4),
        ),
        if (!working) ...[
          const SizedBox(height: 14),
          FilledButton(
            onPressed: () => _redo(),
            child: const Text('Write summary'),
          ),
        ],
      ],
    ),
  );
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
    var inBrief = false;
    for (final line in lines.skip(1)) {
      if (line.trim().isEmpty) {
        children.add(const SizedBox(height: 4));
      } else if (inBrief && line.startsWith('- ')) {
        var body = line.substring(2);
        final m = stamp.firstMatch(body);
        if (m != null) body = body.substring(0, m.start);
        children.add(
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: SelectableText(
              body,
              style: const TextStyle(fontSize: 15, height: 1.55),
            ),
          ),
        );
      } else if (line.startsWith('- ')) {
        var body = line.substring(2);
        final m = stamp.firstMatch(body);
        if (m != null) body = body.substring(0, m.start);
        body = body.replaceFirst(RegExp(r'^(- )?\[[ xX]\]\s*'), '');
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
                              color: Color(0xFF0F6B6B),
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
        inBrief = title.toLowerCase() == 'in brief';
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
