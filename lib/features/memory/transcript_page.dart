import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:material_ui/material_ui.dart';

import '../../core/meeting.dart';

String _clock(Duration d) {
  final m = d.inMinutes.toString().padLeft(2, '0');
  final s = (d.inSeconds % 60).toString().padLeft(2, '0');
  return '$m:$s';
}

/// Plain-text form used for copying.
String transcriptAsText(List<TranscriptSegment> segments) => segments
    .map((s) => '[${_clock(s.start)}] ${s.speaker ?? 'Speaker'}: ${s.text}')
    .join('\n');

/// One transcript line: time, who spoke, and wrapped, selectable text.
class TranscriptLine extends StatelessWidget {
  const TranscriptLine(this.segment, {super.key, this.committed = false});

  final TranscriptSegment segment;

  /// True when a commitment was taken from this line; it is highlighted.
  final bool committed;

  @override
  Widget build(BuildContext context) {
    final mine = (segment.speaker ?? '').toLowerCase() == 'you';
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 48,
            child: Text(
              _clock(segment.start),
              style: const TextStyle(color: Color(0xFF6B7780), fontSize: 12),
            ),
          ),
          SizedBox(
            width: 96,
            child: Text(
              segment.speaker ?? 'Speaker',
              style: TextStyle(
                fontWeight: FontWeight.w600,
                fontSize: 13,
                color: mine ? const Color(0xFF0F6B6B) : const Color(0xFF4A5560),
              ),
            ),
          ),
          Expanded(
            child: committed
                ? Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: const Color(0xFFFBE9B8),
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: SelectableText(segment.text),
                  )
                : SelectableText(segment.text),
          ),
          if (committed)
            const Padding(
              padding: EdgeInsets.only(left: 8, top: 2),
              child: Text(
                'commitment',
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w700,
                  color: Color(0xFF1B7A43),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// Full-page transcript, opened from the meeting's Transcript tab.
class TranscriptPage extends StatelessWidget {
  const TranscriptPage({
    super.key,
    required this.title,
    required this.segments,
  });

  final String title;
  final List<TranscriptSegment> segments;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text('$title: transcript'),
        actions: [
          TextButton.icon(
            icon: const Icon(Icons.copy, size: 16),
            label: const Text('Copy all'),
            onPressed: () => Clipboard.setData(
              ClipboardData(text: transcriptAsText(segments)),
            ),
          ),
        ],
      ),
      body: segments.isEmpty
          ? const Center(child: Text('No transcript yet.'))
          : ListView.separated(
              padding: const EdgeInsets.all(24),
              itemCount: segments.length,
              separatorBuilder: (_, _) => const Divider(height: 1),
              itemBuilder: (_, i) => TranscriptLine(segments[i]),
            ),
    );
  }
}
