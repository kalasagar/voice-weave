import 'package:material_ui/material_ui.dart';

import 'personalization_controller.dart';
import '../../storage/encrypted_meeting_store.dart'
    show AppStyle, VocabularyTerm;

const _ink = Color(0xFF1F2933);
const _mutedInk = Color(0xFF4A5560); // 7.3:1 on white
const _accent = Color(0xFF1F5F64); // 7.4:1 on white
const _errorInk = Color(0xFF9B1C1C);
const _borderColor = Color(0xFFD5DADD);
const _minTarget = 44.0;

/// Renders personal vocabulary and per-app style preferences from
/// [controller]. Presentation-only: all storage access goes through the
/// controller, which the caller constructs and owns. Personalization only
/// ever produces a suggested rendering; it never alters dictated source
/// text in place.
class PersonalizationView extends StatefulWidget {
  const PersonalizationView({super.key, required this.controller});

  final PersonalizationController controller;

  @override
  State<PersonalizationView> createState() => _PersonalizationViewState();
}

class _PersonalizationViewState extends State<PersonalizationView>
    with SingleTickerProviderStateMixin {
  late final TabController _tab = TabController(length: 2, vsync: this);

  @override
  void initState() {
    super.initState();
    widget.controller.loadVocabularyFirstPage();
    widget.controller.loadAppStylesFirstPage();
    widget.controller.loadVocabularyFirstPage().then(
      (_) => widget.controller.loadSuggestions(),
    );
  }

  @override
  void dispose() {
    _tab.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: widget.controller,
      builder: (context, _) {
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Semantics(
              header: true,
              child: Text(
                'Words and styles',
                style: Theme.of(context).textTheme.headlineMedium
                    ?.copyWith(fontWeight: FontWeight.w600),
              ),
            ),
            const SizedBox(height: 4),
            const SizedBox(height: 12),
            TabBar(
              controller: _tab,
              isScrollable: false,
              labelColor: _accent,
              unselectedLabelColor: _mutedInk,
              indicatorColor: _accent,
              tabs: const [
                Tab(text: 'Vocabulary'),
                Tab(text: 'App styles'),
              ],
            ),
            const SizedBox(height: 12),
            SizedBox(
              height: 560,
              child: TabBarView(
                controller: _tab,
                children: [
                  _VocabularyTab(controller: widget.controller),
                  _AppStyleTab(controller: widget.controller),
                ],
              ),
            ),
          ],
        );
      },
    );
  }
}

/// Pull-to-refresh is unavailable on macOS desktop scroll views in this
/// theme, so refresh is an explicit, labelled action rather than a gesture.
class _RefreshRow extends StatelessWidget {
  const _RefreshRow({required this.onRefresh});

  final Future<void> Function() onRefresh;

  @override
  Widget build(BuildContext context) {
    return Align(
      alignment: Alignment.centerRight,
      child: SizedBox(
        height: _minTarget,
        child: TextButton.icon(
          onPressed: onRefresh,
          icon: const Icon(Icons.refresh),
          label: const Text('Refresh'),
        ),
      ),
    );
  }
}

class _VocabularyTab extends StatefulWidget {
  const _VocabularyTab({required this.controller});

  final PersonalizationController controller;

  @override
  State<_VocabularyTab> createState() => _VocabularyTabState();
}

class _VocabularyTabState extends State<_VocabularyTab> {
  final _termController = TextEditingController();
  final _spokenController = TextEditingController();
  bool _composing = false;

  @override
  void dispose() {
    _termController.dispose();
    _spokenController.dispose();
    super.dispose();
  }

  Future<void> _submitNew() async {
    final ok = await widget.controller.addVocabularyTerm(
      term: _termController.text,
      spokenForm: _spokenController.text,
    );
    if (ok) {
      _termController.clear();
      _spokenController.clear();
      setState(() => _composing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = widget.controller.vocabulary;
    final creating = widget.controller.isCreatingTerm;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _RefreshRow(onRefresh: widget.controller.refreshVocabulary),
        Expanded(
          child: ListView(
            children: [
              if (widget.controller.suggestedTerms.isNotEmpty) ...[
                _Panel(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'From your meetings',
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                      const SizedBox(height: 4),
                      const Text(
                        'Names and terms that keep coming up. Tap to add.',
                      ),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 8,
                        runSpacing: 4,
                        children: [
                          for (final term in widget.controller.suggestedTerms)
                            ActionChip(
                              label: Text(term),
                              onPressed: () async {
                                await widget.controller.addVocabularyTerm(
                                  term: term,
                                );
                                await widget.controller.loadSuggestions();
                              },
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
              ],
              _Panel(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Semantics(
                      header: true,
                      child: Text(
                        'New term',
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Semantics(
                      textField: true,
                      label: 'New vocabulary term',
                      child: TextField(
                        controller: _termController,
                        onChanged: (v) =>
                            setState(() => _composing = v.trim().isNotEmpty),
                        decoration: const InputDecoration(
                          labelText: 'Term',
                          hintText: 'e.g. a name, product, or acronym',
                          border: OutlineInputBorder(),
                        ),
                      ),
                    ),
                    const SizedBox(height: 8),
                    Semantics(
                      textField: true,
                      label: 'Spoken form hint, optional',
                      child: TextField(
                        controller: _spokenController,
                        decoration: const InputDecoration(
                          labelText: 'Often heard as (optional)',
                          hintText: 'e.g. how it sounds when said aloud',
                          border: OutlineInputBorder(),
                        ),
                      ),
                    ),
                    const SizedBox(height: 8),
                    Align(
                      alignment: Alignment.centerRight,
                      child: SizedBox(
                        height: _minTarget,
                        child: FilledButton(
                          onPressed: (!creating && _composing)
                              ? _submitNew
                              : null,
                          child: creating
                              ? const SizedBox(
                                  width: 18,
                                  height: 18,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    color: Colors.white,
                                    semanticsLabel: 'Saving',
                                  ),
                                )
                              : const Text('Add term'),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
              if (state.error != null)
                _Panel(
                  child: Text(
                    state.error!,
                    style: const TextStyle(color: _errorInk),
                  ),
                ),
              if (state.loading)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 24),
                  child: Center(
                    child: CircularProgressIndicator(
                      semanticsLabel: 'Loading vocabulary',
                    ),
                  ),
                )
              else if (state.isEmpty)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 24),
                  child: Text(
                    'No vocabulary terms yet. Add one above.',
                    style: TextStyle(color: _mutedInk),
                  ),
                )
              else
                for (final term in state.terms) ...[
                  const SizedBox(height: 12),
                  _VocabularyTile(controller: widget.controller, term: term),
                ],
              if (state.hasMore && !state.loading) ...[
                const SizedBox(height: 12),
                Center(
                  child: SizedBox(
                    height: _minTarget,
                    child: OutlinedButton(
                      onPressed: state.loadingMore
                          ? null
                          : widget.controller.loadMoreVocabulary,
                      child: state.loadingMore
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Text('Load more'),
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }
}

class _VocabularyTile extends StatefulWidget {
  const _VocabularyTile({required this.controller, required this.term});

  final PersonalizationController controller;
  final VocabularyTerm term;

  @override
  State<_VocabularyTile> createState() => _VocabularyTileState();
}

class _VocabularyTileState extends State<_VocabularyTile> {
  late TextEditingController _termController = TextEditingController(
    text: widget.term.term,
  );
  late TextEditingController _spokenController = TextEditingController(
    text: widget.term.spokenForm ?? '',
  );

  @override
  void didUpdateWidget(_VocabularyTile old) {
    super.didUpdateWidget(old);
    // A successful save from this same tile updates widget.term with the
    // text this tile just sent; re-syncing then is harmless. A version
    // conflict from elsewhere does not update widget.term at all, so the
    // user's in-progress edit here is left untouched.
    if (old.term.id != widget.term.id ||
        (old.term.version != widget.term.version &&
            _termController.text == old.term.term)) {
      _termController = TextEditingController(text: widget.term.term);
      _spokenController = TextEditingController(
        text: widget.term.spokenForm ?? '',
      );
    }
  }

  @override
  void dispose() {
    _termController.dispose();
    _spokenController.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    await widget.controller.saveVocabularyTerm(
      widget.term,
      term: _termController.text,
      spokenForm: _spokenController.text,
    );
  }

  Future<void> _remove() async {
    await widget.controller.removeVocabularyTerm(widget.term);
  }

  @override
  Widget build(BuildContext context) {
    final term = widget.term;
    final saving = widget.controller.isSavingTerm(term.id);
    final error = widget.controller.termErrorFor(term.id);
    return _Panel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(
            textField: true,
            label: 'Term text',
            child: TextField(
              controller: _termController,
              decoration: const InputDecoration(border: OutlineInputBorder()),
            ),
          ),
          const SizedBox(height: 8),
          Semantics(
            textField: true,
            label: 'Spoken form hint, optional',
            child: TextField(
              controller: _spokenController,
              decoration: const InputDecoration(
                labelText: 'Often heard as (optional)',
                border: OutlineInputBorder(),
                isDense: true,
              ),
            ),
          ),
          const SizedBox(height: 8),
          if (error != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text(error, style: const TextStyle(color: _errorInk)),
            ),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              SizedBox(
                height: _minTarget,
                width: _minTarget,
                child: IconButton(
                  tooltip: 'Remove term "${term.term}"',
                  onPressed: saving ? null : _remove,
                  icon: const Icon(Icons.delete_outline),
                ),
              ),
              const SizedBox(width: 8),
              SizedBox(
                height: _minTarget,
                child: FilledButton(
                  onPressed: saving ? null : _save,
                  child: saving
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Colors.white,
                            semanticsLabel: 'Saving',
                          ),
                        )
                      : const Text('Save'),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _AppStyleTab extends StatefulWidget {
  const _AppStyleTab({required this.controller});

  final PersonalizationController controller;

  @override
  State<_AppStyleTab> createState() => _AppStyleTabState();
}

class _AppStyleTabState extends State<_AppStyleTab> {
  final _appKeyController = TextEditingController();
  final _noteController = TextEditingController();
  String _style = appStyleChoices.first;
  bool _composing = false;

  @override
  void dispose() {
    _appKeyController.dispose();
    _noteController.dispose();
    super.dispose();
  }

  Future<void> _submitNew() async {
    final ok = await widget.controller.addAppStyle(
      appKey: _appKeyController.text,
      style: _style,
      note: _noteController.text,
    );
    if (ok) {
      _appKeyController.clear();
      _noteController.clear();
      setState(() {
        _style = appStyleChoices.first;
        _composing = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = widget.controller.appStyles;
    final creating = widget.controller.isCreatingStyle;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _RefreshRow(onRefresh: widget.controller.refreshAppStyles),
        Expanded(
          child: ListView(
            children: [
              _Panel(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Semantics(
                      header: true,
                      child: Text(
                        'New app style',
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Semantics(
                      textField: true,
                      label: 'App bundle ID or name',
                      child: TextField(
                        controller: _appKeyController,
                        onChanged: (v) =>
                            setState(() => _composing = v.trim().isNotEmpty),
                        decoration: const InputDecoration(
                          labelText: 'App (bundle ID or name)',
                          border: OutlineInputBorder(),
                        ),
                      ),
                    ),
                    const SizedBox(height: 8),
                    Semantics(
                      label: 'Style',
                      child: DropdownButton<String>(
                        value: _style,
                        items: [
                          for (final s in appStyleChoices)
                            DropdownMenuItem(
                              value: s,
                              child: Text(_styleLabel(s)),
                            ),
                        ],
                        onChanged: (v) {
                          if (v != null) setState(() => _style = v);
                        },
                      ),
                    ),
                    const SizedBox(height: 8),
                    Semantics(
                      textField: true,
                      label: 'Note, optional',
                      child: TextField(
                        controller: _noteController,
                        decoration: const InputDecoration(
                          labelText: 'Note (optional)',
                          border: OutlineInputBorder(),
                        ),
                      ),
                    ),
                    const SizedBox(height: 8),
                    Align(
                      alignment: Alignment.centerRight,
                      child: SizedBox(
                        height: _minTarget,
                        child: FilledButton(
                          onPressed: (!creating && _composing)
                              ? _submitNew
                              : null,
                          child: creating
                              ? const SizedBox(
                                  width: 18,
                                  height: 18,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    color: Colors.white,
                                    semanticsLabel: 'Saving',
                                  ),
                                )
                              : const Text('Add app style'),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
              if (state.error != null)
                _Panel(
                  child: Text(
                    state.error!,
                    style: const TextStyle(color: _errorInk),
                  ),
                ),
              if (state.loading)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 24),
                  child: Center(
                    child: CircularProgressIndicator(
                      semanticsLabel: 'Loading app styles',
                    ),
                  ),
                )
              else if (state.isEmpty)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 24),
                  child: Text(
                    'No app styles yet. Add one above.',
                    style: TextStyle(color: _mutedInk),
                  ),
                )
              else
                for (final style in state.styles) ...[
                  const SizedBox(height: 12),
                  _AppStyleTile(controller: widget.controller, style: style),
                ],
              if (state.hasMore && !state.loading) ...[
                const SizedBox(height: 12),
                Center(
                  child: SizedBox(
                    height: _minTarget,
                    child: OutlinedButton(
                      onPressed: state.loadingMore
                          ? null
                          : widget.controller.loadMoreAppStyles,
                      child: state.loadingMore
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Text('Load more'),
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }
}

class _AppStyleTile extends StatefulWidget {
  const _AppStyleTile({required this.controller, required this.style});

  final PersonalizationController controller;
  final AppStyle style;

  @override
  State<_AppStyleTile> createState() => _AppStyleTileState();
}

class _AppStyleTileState extends State<_AppStyleTile> {
  late String _style = widget.style.style;
  late TextEditingController _noteController = TextEditingController(
    text: widget.style.note ?? '',
  );

  @override
  void didUpdateWidget(_AppStyleTile old) {
    super.didUpdateWidget(old);
    if (old.style.id != widget.style.id ||
        (old.style.version != widget.style.version &&
            _style == old.style.style)) {
      _style = widget.style.style;
      _noteController = TextEditingController(text: widget.style.note ?? '');
    }
  }

  @override
  void dispose() {
    _noteController.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    await widget.controller.saveAppStyle(
      widget.style,
      style: _style,
      note: _noteController.text,
    );
  }

  Future<void> _remove() async {
    await widget.controller.removeAppStyle(widget.style);
  }

  @override
  Widget build(BuildContext context) {
    final style = widget.style;
    final saving = widget.controller.isSavingStyle(style.id);
    final error = widget.controller.styleErrorFor(style.id);
    return _Panel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(
            header: true,
            child: Text(
              style.appKey,
              style: const TextStyle(color: _ink, fontWeight: FontWeight.w600),
            ),
          ),
          const SizedBox(height: 8),
          Semantics(
            label: 'Style',
            child: DropdownButton<String>(
              value: _style,
              items: [
                for (final s in appStyleChoices)
                  DropdownMenuItem(value: s, child: Text(_styleLabel(s))),
              ],
              onChanged: (v) {
                if (v != null) setState(() => _style = v);
              },
            ),
          ),
          const SizedBox(height: 8),
          Semantics(
            textField: true,
            label: 'Note, optional',
            child: TextField(
              controller: _noteController,
              decoration: const InputDecoration(
                labelText: 'Note (optional)',
                border: OutlineInputBorder(),
                isDense: true,
              ),
            ),
          ),
          const SizedBox(height: 8),
          if (error != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text(error, style: const TextStyle(color: _errorInk)),
            ),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              SizedBox(
                height: _minTarget,
                width: _minTarget,
                child: IconButton(
                  tooltip: 'Remove app style for "${style.appKey}"',
                  onPressed: saving ? null : _remove,
                  icon: const Icon(Icons.delete_outline),
                ),
              ),
              const SizedBox(width: 8),
              SizedBox(
                height: _minTarget,
                child: FilledButton(
                  onPressed: saving ? null : _save,
                  child: saving
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Colors.white,
                            semanticsLabel: 'Saving',
                          ),
                        )
                      : const Text('Save'),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

String _styleLabel(String style) => switch (style) {
  'verbatim' => 'Verbatim',
  'clean-up' => 'Clean-up',
  'rewrite' => 'Rewrite',
  _ => style,
};

class _Panel extends StatelessWidget {
  const _Panel({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: _borderColor),
      ),
      child: child,
    );
  }
}

/// The per-app style list on its own, for screens that give vocabulary its
/// own page.
class AppStylesPanel extends StatelessWidget {
  const AppStylesPanel({super.key, required this.controller});

  final PersonalizationController controller;

  @override
  Widget build(BuildContext context) => _AppStyleTab(controller: controller);
}
