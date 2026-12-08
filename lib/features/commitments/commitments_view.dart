import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:material_ui/material_ui.dart';

import '../../core/follow_up.dart';
import 'commitments_controller.dart';

const _ink = Color(0xFF1F2933);
const _mutedInk = Color(0xFF4A5560); // 7.3:1 on white
const _accent = Color(0xFF1F5F64); // 7.4:1 on white
const _errorInk = Color(0xFF9B1C1C);
const _borderColor = Color(0xFFD5DADD);
const _minTarget = 44.0;

/// Renders commitments and drafts from [controller]. Presentation-only: all
/// storage access goes through the controller, which the shell constructs
/// and owns.
class CommitmentsView extends StatefulWidget {
  const CommitmentsView({super.key, required this.controller});

  final CommitmentsController controller;

  @override
  State<CommitmentsView> createState() => _CommitmentsViewState();
}

class _CommitmentsViewState extends State<CommitmentsView>
    with SingleTickerProviderStateMixin {
  late final TabController _tab = TabController(length: 2, vsync: this);

  @override
  void initState() {
    super.initState();
    widget.controller.loadFirstPage(FollowUpKind.commitment);
    widget.controller.loadFirstPage(FollowUpKind.draft);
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
                'Commitments & drafts',
                style: Theme.of(context).textTheme.headlineMedium
                    ?.copyWith(fontWeight: FontWeight.w600),
              ),
            ),
            const SizedBox(height: 12),
            TabBar(
              controller: _tab,
              isScrollable: false,
              labelColor: _accent,
              unselectedLabelColor: _mutedInk,
              indicatorColor: _accent,
              tabs: const [
                Tab(text: 'Commitments'),
                Tab(text: 'Drafts'),
              ],
            ),
            const SizedBox(height: 12),
            SizedBox(
              height: 560,
              child: TabBarView(
                controller: _tab,
                children: [
                  _FollowUpList(
                    controller: widget.controller,
                    kind: FollowUpKind.commitment,
                  ),
                  _FollowUpList(
                    controller: widget.controller,
                    kind: FollowUpKind.draft,
                  ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }
}

class _FollowUpList extends StatefulWidget {
  const _FollowUpList({required this.controller, required this.kind});

  final CommitmentsController controller;
  final FollowUpKind kind;

  @override
  State<_FollowUpList> createState() => _FollowUpListState();
}

class _FollowUpListState extends State<_FollowUpList> {
  final _newTextController = TextEditingController();
  bool _composing = false;

  @override
  void dispose() {
    _newTextController.dispose();
    super.dispose();
  }

  Future<void> _submitNew() async {
    final text = _newTextController.text;
    final ok = await widget.controller.create(widget.kind, text: text);
    if (ok) {
      _newTextController.clear();
      setState(() => _composing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = widget.controller.stateFor(widget.kind);
    final creating = widget.controller.isCreating(widget.kind);
    final label = widget.kind == FollowUpKind.commitment
        ? 'commitment'
        : 'draft';
    return RefreshIndicatorStub(
      onRefresh: () => widget.controller.refresh(widget.kind),
      child: ListView(
        children: [
          _Panel(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Semantics(
                  header: true,
                  child: Text(
                    'New $label',
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                ),
                const SizedBox(height: 8),
                Semantics(
                  textField: true,
                  label: 'New $label text',
                  child: TextField(
                    controller: _newTextController,
                    minLines: 1,
                    maxLines: 4,
                    onChanged: (v) =>
                        setState(() => _composing = v.trim().isNotEmpty),
                    decoration: InputDecoration(
                      hintText: 'Describe the $label',
                      border: const OutlineInputBorder(),
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                Align(
                  alignment: Alignment.centerRight,
                  child: SizedBox(
                    height: _minTarget,
                    child: FilledButton(
                      onPressed: (!creating && _composing) ? _submitNew : null,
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
                          : Text('Add $label'),
                    ),
                  ),
                ),
              ],
            ),
          ),
          if (widget.kind == FollowUpKind.commitment &&
              widget.controller.selectedIds.isNotEmpty) ...[
            const SizedBox(height: 12),
            _Panel(
              child: Row(
                children: [
                  Text('${widget.controller.selectedIds.length} selected'),
                  const Spacer(),
                  TextButton(
                    onPressed: widget.controller.clearSelection,
                    child: const Text('Clear'),
                  ),
                  const SizedBox(width: 8),
                  FilledButton.icon(
                    icon: const Icon(Icons.terminal),
                    label: const Text('Work on these with Copilot'),
                    onPressed: () async {
                      final messenger = ScaffoldMessenger.of(context);
                      final error = await widget.controller
                          .openCopilotSession();
                      if (error != null) {
                        messenger.showSnackBar(SnackBar(content: Text(error)));
                      }
                    },
                  ),
                ],
              ),
            ),
          ],
          const SizedBox(height: 12),
          if (state.error != null)
            _Panel(
              child: Semantics(
                liveRegion: true,
                child: Text(
                  state.error!,
                  style: const TextStyle(color: _errorInk),
                ),
              ),
            ),
          if (state.loading)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 24),
              child: Center(
                child: CircularProgressIndicator(
                  semanticsLabel: 'Loading items',
                ),
              ),
            )
          else if (state.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 24),
              child: Text(
                'No ${label}s yet. Add one above.',
                style: const TextStyle(color: _mutedInk),
              ),
            )
          else
            for (final item in [
              ...state.items.where((i) => i.status == 'proposed'),
              ...state.items.where((i) => i.status != 'proposed'),
            ]) ...[
              const SizedBox(height: 12),
              _FollowUpTile(controller: widget.controller, item: item),
            ],
          if (state.hasMore && !state.loading) ...[
            const SizedBox(height: 12),
            Center(
              child: SizedBox(
                height: _minTarget,
                child: OutlinedButton(
                  onPressed: state.loadingMore
                      ? null
                      : () => widget.controller.loadMore(widget.kind),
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
    );
  }
}

/// Pull-to-refresh is unavailable on macOS desktop scroll views in this
/// theme, so refresh is an explicit, labelled action rather than a gesture.
class RefreshIndicatorStub extends StatelessWidget {
  const RefreshIndicatorStub({
    super.key,
    required this.onRefresh,
    required this.child,
  });

  final Future<void> Function() onRefresh;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Align(
          alignment: Alignment.centerRight,
          child: SizedBox(
            height: _minTarget,
            child: TextButton.icon(
              onPressed: onRefresh,
              icon: const Icon(Icons.refresh),
              label: const Text('Refresh'),
            ),
          ),
        ),
        Expanded(child: child),
      ],
    );
  }
}

class _FollowUpTile extends StatefulWidget {
  const _FollowUpTile({required this.controller, required this.item});

  final CommitmentsController controller;
  final FollowUpItem item;

  @override
  State<_FollowUpTile> createState() => _FollowUpTileState();
}

class _FollowUpTileState extends State<_FollowUpTile> {
  late TextEditingController _textController = TextEditingController(
    text: widget.item.text,
  );
  late TextEditingController _ownerController = TextEditingController(
    text: widget.item.owner ?? '',
  );
  late String _status = widget.item.status;
  late DateTime? _dueAt = widget.item.dueAt;
  bool _expanded = false;

  @override
  void didUpdateWidget(_FollowUpTile old) {
    super.didUpdateWidget(old);
    // A successful save from this same tile updates widget.item with the
    // text this tile just sent; re-syncing then is harmless. A version
    // conflict from elsewhere does not update widget.item at all, so the
    // user's in-progress edit in these controllers is left untouched.
    if (old.item.id != widget.item.id) {
      _textController = TextEditingController(text: widget.item.text);
      _ownerController = TextEditingController(text: widget.item.owner ?? '');
      _status = widget.item.status;
      _dueAt = widget.item.dueAt;
    } else if (old.item.version != widget.item.version &&
        _textController.text == old.item.text) {
      _textController.text = widget.item.text;
      _ownerController.text = widget.item.owner ?? '';
      _status = widget.item.status;
      _dueAt = widget.item.dueAt;
    }
  }

  @override
  void dispose() {
    _textController.dispose();
    _ownerController.dispose();
    super.dispose();
  }

  Future<void> _pickDueDate() async {
    final now = DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: _dueAt ?? now,
      firstDate: DateTime(now.year - 1),
      lastDate: DateTime(now.year + 5),
    );
    if (picked != null) setState(() => _dueAt = picked);
  }

  Future<void> _save() async {
    await widget.controller.save(
      widget.item,
      text: _textController.text,
      status: _status,
      owner: _ownerController.text.trim().isEmpty
          ? null
          : _ownerController.text.trim(),
      dueAt: _dueAt,
    );
  }

  void _acceptSuggestion(FollowUpSuggestion suggestion) {
    final draft = widget.controller.acceptSuggestion(suggestion);
    setState(() {
      _textController.text = draft.text;
      if (draft.owner != null) _ownerController.text = draft.owner!;
      if (draft.dueAt != null) _dueAt = draft.dueAt;
    });
  }

  @override
  Widget build(BuildContext context) {
    final item = widget.item;
    final saving = widget.controller.isSaving(item.id);
    final error = widget.controller.errorFor(item.id);
    final statuses = statusesFor(item.kind);
    final isCommitment = item.kind == FollowUpKind.commitment;
    final selected = widget.controller.selectedIds.contains(item.id);
    return _Panel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (isCommitment)
            Row(
              children: [
                Checkbox(
                  value: selected,
                  onChanged: (_) => widget.controller.toggleSelected(item.id),
                ),
                const Text('Select for a Copilot session'),
                const Spacer(),
                if (item.status == 'proposed') ...[
                  const Text(
                    'Proposed',
                    style: TextStyle(
                      color: _accent,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(width: 12),
                  OutlinedButton(
                    onPressed: saving
                        ? null
                        : () => widget.controller.review(item, accept: false),
                    child: const Text('Reject'),
                  ),
                  const SizedBox(width: 8),
                  FilledButton(
                    onPressed: saving
                        ? null
                        : () async {
                            await _save();
                            await widget.controller.review(
                              widget.controller
                                  .stateFor(item.kind)
                                  .items
                                  .firstWhere((i) => i.id == item.id),
                              accept: true,
                            );
                          },
                    child: const Text('Accept'),
                  ),
                ],
              ],
            ),
          Semantics(
            textField: true,
            label:
                '${item.kind == FollowUpKind.commitment ? 'Commitment' : 'Draft'} text',
            child: TextField(
              controller: _textController,
              minLines: 1,
              maxLines: 6,
              decoration: const InputDecoration(border: OutlineInputBorder()),
            ),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 12,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Semantics(
                label: 'Status',
                child: DropdownButton<String>(
                  value: _status,
                  items: [
                    for (final s in statuses)
                      DropdownMenuItem(value: s, child: Text(_statusLabel(s))),
                  ],
                  onChanged: (v) {
                    if (v != null) setState(() => _status = v);
                  },
                ),
              ),
              SizedBox(
                width: 160,
                child: Semantics(
                  textField: true,
                  label: 'Owner',
                  child: TextField(
                    controller: _ownerController,
                    decoration: const InputDecoration(
                      labelText: 'Owner',
                      isDense: true,
                    ),
                  ),
                ),
              ),
              SizedBox(
                height: _minTarget,
                child: OutlinedButton.icon(
                  onPressed: _pickDueDate,
                  icon: const Icon(Icons.event_outlined),
                  label: Text(
                    _dueAt == null ? 'Set due date' : _formatDate(_dueAt!),
                  ),
                ),
              ),
              if (_dueAt != null)
                SizedBox(
                  height: _minTarget,
                  child: TextButton(
                    onPressed: () => setState(() => _dueAt = null),
                    child: const Text('Clear due date'),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            children: [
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
              const SizedBox(width: 8),
              if (error != null)
                SizedBox(
                  height: _minTarget,
                  child: TextButton(
                    onPressed: () async {
                      widget.controller.clearItemError(item.id);
                      await widget.controller.refresh(item.kind);
                    },
                    child: const Text('Refresh'),
                  ),
                ),
              const Spacer(),
              if (item.kind == FollowUpKind.draft)
                SizedBox(
                  height: _minTarget,
                  child: OutlinedButton.icon(
                    onPressed: () async {
                      await Clipboard.setData(
                        ClipboardData(text: _textController.text),
                      );
                      if (context.mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(content: Text('Copied text')),
                        );
                      }
                    },
                    icon: const Icon(Icons.copy_outlined),
                    label: const Text('Copy text'),
                  ),
                ),
            ],
          ),
          if (error != null) ...[
            const SizedBox(height: 8),
            Semantics(
              liveRegion: true,
              child: Text(error, style: const TextStyle(color: _errorInk)),
            ),
          ],
          const SizedBox(height: 4),
          Semantics(
            button: true,
            label: _expanded
                ? 'Hide sources and suggestions'
                : 'Show sources and suggestions',
            child: SizedBox(
              height: _minTarget,
              child: TextButton.icon(
                onPressed: () {
                  setState(() => _expanded = !_expanded);
                  if (_expanded) {
                    widget.controller.loadSources(item.id);
                    widget.controller.loadSuggestions(item.id);
                  }
                },
                icon: Icon(_expanded ? Icons.expand_less : Icons.expand_more),
                label: Text(
                  _expanded ? 'Hide details' : 'Sources & suggestions',
                ),
              ),
            ),
          ),
          if (_expanded) ...[
            const Divider(),
            _SourcesSection(controller: widget.controller, itemId: item.id),
            const SizedBox(height: 12),
            _SuggestionsSection(
              controller: widget.controller,
              itemId: item.id,
              onAccept: _acceptSuggestion,
            ),
          ],
        ],
      ),
    );
  }

  String _statusLabel(String status) {
    switch (status) {
      case 'proposed':
        return 'Proposed';
      case 'open':
        return 'Open';
      case 'done':
        return 'Done';
      case 'dropped':
        return 'Dropped';
      case 'draft':
        return 'Draft';
      case 'reviewed':
        return 'Reviewed';
      case 'copied':
        return 'Copied';
      default:
        return status;
    }
  }

  String _formatDate(DateTime date) {
    final local = date.toLocal();
    final month = local.month.toString().padLeft(2, '0');
    final day = local.day.toString().padLeft(2, '0');
    return '${local.year}-$month-$day';
  }
}

class _SourcesSection extends StatelessWidget {
  const _SourcesSection({required this.controller, required this.itemId});

  final CommitmentsController controller;
  final String itemId;

  @override
  Widget build(BuildContext context) {
    final state = controller.sourcesFor(itemId);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Semantics(
          header: true,
          child: Text('Sources', style: Theme.of(context).textTheme.titleSmall),
        ),
        const SizedBox(height: 4),
        if (state.loading)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 8),
            child: CircularProgressIndicator(
              strokeWidth: 2,
              semanticsLabel: 'Loading sources',
            ),
          )
        else if (state.error != null)
          Text(state.error!, style: const TextStyle(color: _errorInk))
        else if (state.sources.isEmpty)
          const Text('No linked sources.', style: TextStyle(color: _mutedInk))
        else
          for (final entry in state.sources) _SourceTile(entry: entry),
        if (state.hasMore)
          SizedBox(
            height: _minTarget,
            child: TextButton(
              onPressed: state.loadingMore
                  ? null
                  : () => controller.loadMoreSources(itemId),
              child: const Text('More sources'),
            ),
          ),
      ],
    );
  }
}

class _SourceTile extends StatelessWidget {
  const _SourceTile({required this.entry});

  final FollowUpSourceEntry entry;

  @override
  Widget build(BuildContext context) {
    final source = entry.source;
    if (source.detached || source.reference == null) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 4),
        child: Text(
          'Source changed or unavailable.',
          style: TextStyle(color: _errorInk),
        ),
      );
    }
    final reference = source.reference!;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Meeting ${reference.meetingId}',
            style: const TextStyle(fontWeight: FontWeight.w600, color: _ink),
          ),
          Text(
            '"${reference.quote}"',
            style: const TextStyle(color: _mutedInk),
          ),
        ],
      ),
    );
  }
}

class _SuggestionsSection extends StatelessWidget {
  const _SuggestionsSection({
    required this.controller,
    required this.itemId,
    required this.onAccept,
  });

  final CommitmentsController controller;
  final String itemId;
  final void Function(FollowUpSuggestion) onAccept;

  @override
  Widget build(BuildContext context) {
    final state = controller.suggestionsFor(itemId);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Semantics(
          header: true,
          child: Text(
            'Suggestions',
            style: Theme.of(context).textTheme.titleSmall,
          ),
        ),
        const SizedBox(height: 4),
        if (state.loading)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 8),
            child: CircularProgressIndicator(
              strokeWidth: 2,
              semanticsLabel: 'Loading suggestions',
            ),
          )
        else if (state.error != null)
          Text(state.error!, style: const TextStyle(color: _errorInk))
        else if (state.suggestions.isEmpty)
          const Text(
            'No model suggestions yet.',
            style: TextStyle(color: _mutedInk),
          )
        else
          for (final suggestion in state.suggestions)
            _SuggestionTile(suggestion: suggestion, onAccept: onAccept),
        if (state.hasMore)
          SizedBox(
            height: _minTarget,
            child: TextButton(
              onPressed: state.loadingMore
                  ? null
                  : () => controller.loadMoreSuggestions(itemId),
              child: const Text('More suggestions'),
            ),
          ),
      ],
    );
  }
}

class _SuggestionTile extends StatelessWidget {
  const _SuggestionTile({required this.suggestion, required this.onAccept});

  final FollowUpSuggestion suggestion;
  final void Function(FollowUpSuggestion) onAccept;

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.symmetric(vertical: 4),
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: const Color(0xFFF7F8F8),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: _borderColor),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(suggestion.text, style: const TextStyle(color: _ink)),
          const SizedBox(height: 4),
          Text(
            'Model: ${suggestion.modelId} - ${suggestion.sources.length} source(s)',
            style: const TextStyle(color: _mutedInk, fontSize: 12),
          ),
          const SizedBox(height: 4),
          Align(
            alignment: Alignment.centerRight,
            child: SizedBox(
              height: _minTarget,
              child: OutlinedButton(
                onPressed: () => onAccept(suggestion),
                child: const Text('Copy into edit'),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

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
