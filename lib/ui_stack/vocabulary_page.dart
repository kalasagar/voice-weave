import 'package:material_ui/material_ui.dart';

import '../core_app/toaster.dart';

import '../core_app/app_services.dart';
import '../core_app/debug_hooks.dart';
import '../features/personalization/personalization_controller.dart';
import '../features/personalization/personalization_view.dart';
import '../features/personalization/vocabulary_apply.dart';
import '../storage/encrypted_meeting_store.dart';
import '../ui_kit/ds.dart';

/// Teach Voice Weave how you say things. Whatever it hears, it writes your
/// way: in dictation, in transcripts and in summaries.
class VocabularyPage extends StatefulWidget {
  const VocabularyPage({super.key, required this.services});

  final AppServices services;

  @override
  State<VocabularyPage> createState() => _VocabularyPageState();
}

class _VocabularyPageState extends State<VocabularyPage> {
  final _heard = TextEditingController();
  final _write = TextEditingController();
  final _try = TextEditingController();
  bool _styles = false;
  String? _open;
  final _dismissed = <String>{};
  final _sugHeard = TextEditingController();
  final _sugWrite = TextEditingController();

  @override
  void initState() {
    super.initState();
    final c = widget.services.personalization;
    c.loadVocabularyFirstPage();
    c.loadSuggestions();
    debugOpenSuggestion.addListener(_fromHarness);
  }

  void _fromHarness() {
    final groups = widget.services.personalization.suggestionGroups;
    final i = debugOpenSuggestion.value;
    if (i < 0 || i >= groups.length) return;
    final g = groups[i];
    setState(() {
      _open = g.key;
      _sugWrite.text = g.primary;
      _sugHeard.text = g.variants.skip(1).map((e) => e.key).join(', ');
    });
  }

  @override
  void dispose() {
    debugOpenSuggestion.removeListener(_fromHarness);
    _heard.dispose();
    _write.dispose();
    _try.dispose();
    _sugHeard.dispose();
    _sugWrite.dispose();
    super.dispose();
  }

  Future<void> _add() async {
    final c = widget.services.personalization;
    final ok = await c.addVocabularyTerm(
      term: _write.text,
      spokenForm: _heard.text,
    );
    if (ok) {
      _heard.clear();
      _write.clear();
      unawaited_(c.loadSuggestions());
    }
  }

  void unawaited_(Future<void> f) {}

  @override
  Widget build(BuildContext context) {
    final c = widget.services.personalization;
    return ListenableBuilder(
      listenable: c,
      builder: (context, _) {
        final terms = c.vocabulary.terms;
        return ListView(
          padding: const EdgeInsets.fromLTRB(26, 18, 26, 24),
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.baseline,
              textBaseline: TextBaseline.alphabetic,
              children: [
                const Text(
                  'Vocabulary',
                  style: TextStyle(fontSize: 22, fontWeight: FontWeight.w700),
                ),
                const SizedBox(width: 14),
                const Expanded(
                  child: Text(
                    'Say it however it comes out. It is always written your way.',
                    style: TextStyle(fontSize: 12.5, color: muted),
                  ),
                ),
                SegmentedButton<bool>(
                  showSelectedIcon: false,
                  segments: const [
                    ButtonSegment(value: false, label: Text('Words')),
                    ButtonSegment(value: true, label: Text('App styles')),
                  ],
                  selected: {_styles},
                  onSelectionChanged: (v) => setState(() => _styles = v.first),
                ),
              ],
            ),
            const SizedBox(height: 14),
            if (_styles)
              SizedBox(height: 640, child: AppStylesPanel(controller: c))
            else ...[
              _addRow(c),
              if (c.vocabulary.error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(
                    c.vocabulary.error!,
                    style: const TextStyle(color: red, fontSize: 12.5),
                  ),
                ),
              const SizedBox(height: 16),
              LayoutBuilder(
                builder: (context, box) {
                  final list = _list(c, terms);
                  final side = Column(
                    children: [
                      _tryIt(terms),
                      const SizedBox(height: 16),
                      _suggest(c),
                    ],
                  );
                  return box.maxWidth > 900
                      ? Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Expanded(flex: 16, child: list),
                            const SizedBox(width: 20),
                            Expanded(flex: 10, child: side),
                          ],
                        )
                      : Column(
                          children: [list, const SizedBox(height: 16), side],
                        );
                },
              ),
            ],
          ],
        );
      },
    );
  }

  Widget _box({String? title, required Widget child, double pad = 16}) =>
      Container(
        width: double.infinity,
        padding: EdgeInsets.all(pad),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: line),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (title != null) ...[
              Text(
                title.toUpperCase(),
                style: const TextStyle(
                  fontSize: 11,
                  letterSpacing: .8,
                  color: muted,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 10),
            ],
            child,
          ],
        ),
      );

  Widget _addRow(controller) => _box(
    child: Row(
      children: [
        Expanded(
          flex: 6,
          child: _labelled('When it hears', _heard, 'pria, prea'),
        ),
        const Padding(
          padding: EdgeInsets.symmetric(horizontal: 12),
          child: Icon(Icons.arrow_forward, color: muted),
        ),
        Expanded(flex: 5, child: _labelled('write', _write, 'Priya Raman')),
        const SizedBox(width: 12),
        FilledButton.icon(
          icon: const Icon(Icons.add, size: 16),
          label: const Text('Add'),
          onPressed: controller.isCreatingTerm ? null : _add,
        ),
      ],
    ),
  );

  /// A bordered field with its label inside: "When it hears  pria, prea".
  Widget _labelled(String label, TextEditingController c, String hint) =>
      Container(
        padding: const EdgeInsets.symmetric(horizontal: 12),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(9),
          border: Border.all(color: line, width: 1.2),
        ),
        child: Row(
          children: [
            Text(label, style: const TextStyle(color: muted)),
            const SizedBox(width: 10),
            Expanded(
              child: TextField(
                controller: c,
                onSubmitted: (_) => _add(),
                decoration: InputDecoration(
                  hintText: hint,
                  isDense: true,
                  border: InputBorder.none,
                  enabledBorder: InputBorder.none,
                  focusedBorder: InputBorder.none,
                ),
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
            ),
          ],
        ),
      );

  List<String> _spellings(VocabularyTerm t) => [
    for (final s in (t.spokenForm ?? '').split(RegExp(r'[,;]')))
      if (s.trim().isNotEmpty) s.trim(),
  ];

  Widget _list(controller, List<VocabularyTerm> terms) => Container(
    decoration: BoxDecoration(
      color: Colors.white,
      borderRadius: BorderRadius.circular(12),
      border: Border.all(color: line),
    ),
    child: Column(
      children: [
        const Padding(
          padding: EdgeInsets.fromLTRB(16, 12, 16, 8),
          child: Row(
            children: [
              Expanded(
                flex: 2,
                child: Text(
                  'WRITE AS',
                  style: TextStyle(
                    fontSize: 11,
                    letterSpacing: .8,
                    color: muted,
                  ),
                ),
              ),
              Expanded(
                flex: 3,
                child: Text(
                  'HEARD AS',
                  style: TextStyle(
                    fontSize: 11,
                    letterSpacing: .8,
                    color: muted,
                  ),
                ),
              ),
              SizedBox(width: 40),
            ],
          ),
        ),
        if (terms.isEmpty)
          const Padding(
            padding: EdgeInsets.fromLTRB(16, 6, 16, 18),
            child: Text(
              'No words yet. Add one above, or pick a suggestion.',
              style: TextStyle(color: muted),
            ),
          ),
        for (final t in terms)
          Container(
            decoration: const BoxDecoration(
              border: Border(top: BorderSide(color: line)),
            ),
            padding: const EdgeInsets.fromLTRB(16, 10, 8, 10),
            child: Row(
              children: [
                Expanded(
                  flex: 2,
                  child: Text(
                    t.term,
                    style: const TextStyle(
                      fontSize: 14.5,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                Expanded(
                  flex: 3,
                  child: Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final s in _spellings(t))
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 9,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: const Color(0xFFF1F3F5),
                            border: Border.all(color: line),
                            borderRadius: BorderRadius.circular(7),
                          ),
                          child: Text(
                            s,
                            style: const TextStyle(fontSize: 12.5),
                          ),
                        ),
                      if (_spellings(t).isEmpty)
                        const Text(
                          'as written (fixes capitals)',
                          style: TextStyle(fontSize: 12.5, color: muted),
                        ),
                    ],
                  ),
                ),
                IconButton(
                  tooltip: 'Remove',
                  icon: const Icon(Icons.delete_outline, size: 18),
                  onPressed: () async {
                    final removed = await controller.removeVocabularyTerm(t);
                    if (!removed) return;
                    Toaster.instance.show(
                      'Removed "${t.term}"',
                      actionLabel: 'Undo',
                      onAction: () => controller.addVocabularyTerm(
                        term: t.term,
                        spokenForm: t.spokenForm,
                      ),
                    );
                  },
                ),
              ],
            ),
          ),
        if (controller.vocabulary.hasMore)
          TextButton(
            onPressed: controller.loadMoreVocabulary,
            child: const Text('Load more'),
          ),
      ],
    ),
  );

  Widget _tryIt(List<VocabularyTerm> terms) {
    final text = _try.text;
    var spans = <InlineSpan>[TextSpan(text: text)];
    try {
      final found = applyVocabulary(text, terms);
      spans = [];
      var at = 0;
      for (final f in found) {
        if (f.start < at) continue;
        spans.add(TextSpan(text: text.substring(at, f.start)));
        spans.add(
          TextSpan(
            text: f.suggestedText,
            style: const TextStyle(backgroundColor: Color(0x3312D9C0)),
          ),
        );
        at = f.end;
      }
      spans.add(TextSpan(text: text.substring(at)));
    } catch (_) {}
    return _box(
      title: 'Try it live',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          TextField(
            controller: _try,
            maxLines: 2,
            decoration: const InputDecoration(
              hintText: 'e.g. pria asked about sequel cipher',
              isDense: true,
              border: OutlineInputBorder(),
            ),
            onChanged: (_) => setState(() {}),
          ),
          const SizedBox(height: 10),
          const Text('Becomes', style: TextStyle(fontSize: 12, color: muted)),
          const SizedBox(height: 4),
          if (text.trim().isEmpty)
            const Text(
              'Type or paste a sentence above to see your words applied.',
              style: TextStyle(fontSize: 13.5, color: muted),
            )
          else
            Text.rich(
              TextSpan(
                style: const TextStyle(fontSize: 14.5, height: 1.5, color: ink),
                children: spans,
              ),
            ),
        ],
      ),
    );
  }

  Widget _suggest(controller) {
    final groups = [
      for (final g in controller.suggestionGroups as List<SuggestionGroup>)
        if (!_dismissed.contains(g.key)) g,
    ];
    return _box(
      title: 'Suggested from your meetings',
      child: groups.isEmpty
          ? const Text(
              'When a name or term keeps coming up, or is heard in more than '
              'one way, it shows here for you to confirm.',
              style: TextStyle(color: muted, fontSize: 13, height: 1.4),
            )
          : Column(
              children: [
                for (final g in groups.take(6)) _suggestion(controller, g),
              ],
            ),
    );
  }

  Widget _suggestion(controller, SuggestionGroup g) {
    final open = _open == g.key;
    return Container(
      decoration: const BoxDecoration(
        border: Border(top: BorderSide(color: line)),
      ),
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          InkWell(
            onTap: () => setState(() {
              if (open) {
                _open = null;
                return;
              }
              _open = g.key;
              _sugWrite.text = g.primary;
              _sugHeard.text = g.variants.skip(1).map((e) => e.key).join(', ');
            }),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        g.isSameThing
                            ? g.variants.map((v) => v.key).join('  ·  ')
                            : g.primary,
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                      Text(
                        g.isSameThing
                            ? 'Heard ${g.variants.length} ways, ${g.total} times. Same one?'
                            : 'Heard ${g.total} times in your meetings',
                        style: const TextStyle(fontSize: 12, color: muted),
                      ),
                    ],
                  ),
                ),
                Icon(
                  open ? Icons.expand_less : Icons.chevron_right,
                  size: 20,
                  color: muted,
                ),
              ],
            ),
          ),
          if (open) ...[
            const SizedBox(height: 10),
            if (g.quote.isNotEmpty)
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: const Color(0xFFF1F3F5),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  '“${g.quote}”  ·  ${g.meeting == 'Meeting' ? 'Untitled meeting' : g.meeting}',
                  style: const TextStyle(
                    fontSize: 12.5,
                    fontStyle: FontStyle.italic,
                    color: muted,
                    height: 1.4,
                  ),
                ),
              ),
            const SizedBox(height: 10),
            TextField(
              controller: _sugHeard,
              decoration: const InputDecoration(
                labelText: 'When it hears',
                hintText: 'pria, prea',
                isDense: true,
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _sugWrite,
              decoration: const InputDecoration(
                labelText: 'Always write',
                isDense: true,
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                FilledButton(
                  onPressed: () async {
                    final ok = await controller.addVocabularyTerm(
                      term: _sugWrite.text,
                      spokenForm: _sugHeard.text,
                    );
                    if (ok) {
                      setState(() => _open = null);
                      await controller.loadSuggestions();
                    }
                  },
                  child: const Text('Save'),
                ),
                const SizedBox(width: 8),
                TextButton(
                  onPressed: () => setState(() {
                    _dismissed.add(g.key);
                    _open = null;
                  }),
                  child: Text(g.isSameThing ? 'Not the same' : 'Skip'),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}
