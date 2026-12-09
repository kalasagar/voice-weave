import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../memory/memory_controller.dart';
import 'ai_settings.dart';
import 'local_model_client.dart';
import 'meeting_intelligence.dart';
import '../../storage/encrypted_meeting_store.dart';

/// Summarize or ask about the meeting open in [MemoryController], using a local model.
class IntelligencePanel extends StatefulWidget {
  const IntelligencePanel({
    super.key,
    required this.store,
    required this.memory,
    required this.settings,
  });

  final EncryptedMeetingStore store;
  final MemoryController memory;
  final AiSettings settings;

  @override
  State<IntelligencePanel> createState() => _IntelligencePanelState();
}

class _IntelligencePanelState extends State<IntelligencePanel> {
  static const _channel = MethodChannel('voiceweave/dictation');
  final _question = TextEditingController();
  final _cancellation = LocalModelCancellation();
  bool _working = false;
  String? _error;
  IntelligenceResult? _result;

  @override
  void dispose() {
    _cancellation.cancel();
    _question.dispose();
    super.dispose();
  }

  /// Reads the real macOS pressure level once before a request, so a stale
  /// heuristic never decides whether a model may load.
  Future<bool> _memoryNormal() async {
    try {
      return await _channel.invokeMethod<bool>('memoryPressureNormal') ?? false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  Future<void> _run(
    Future<IntelligenceResult> Function(MeetingIntelligence) action,
  ) async {
    if (_working) return;
    setState(() {
      _working = true;
      _error = null;
      _result = null;
    });
    try {
      final allowed =
          await _channel.invokeMethod<bool>('privateProcessingAvailable') ??
          false;
      if (!allowed) {
        throw const _Blocked(
          'Agree to the recording terms in Settings > Privacy & data before using a local model.',
        );
      }
      final healthy = await _memoryNormal();
      final client = widget.settings.newClient(isMemoryHealthy: () => healthy);
      try {
        final intelligence = MeetingIntelligence(
          store: widget.store,
          modelClient: client,
        );
        final result = await action(intelligence);
        if (mounted) setState(() => _result = result);
      } finally {
        client.dispose();
      }
    } on _Blocked catch (error) {
      if (mounted) setState(() => _error = error.message);
    } on LocalModelFailure catch (error) {
      if (mounted) setState(() => _error = _describe(error));
    } on MeetingIntelligenceFailure catch (error) {
      if (mounted) setState(() => _error = error.message);
    } catch (_) {
      if (mounted) {
        setState(
          () => _error = 'The local model could not finish. Try again later.',
        );
      }
    } finally {
      if (mounted) setState(() => _working = false);
    }
  }

  String _describe(LocalModelFailure failure) => switch (failure.kind) {
    LocalModelFailureKind.memoryPressure =>
      'Your Mac is low on memory. Close apps, then try again.',
    LocalModelFailureKind.unavailable =>
      'The local model service is not reachable. Start Ollama and check the '
          'selected model is installed.',
    LocalModelFailureKind.timeout => 'The model took too long. Try again, or choose a local model in Settings.',
    LocalModelFailureKind.busy => 'A request is already running.',
    LocalModelFailureKind.cancelled => 'The request was cancelled.',
    LocalModelFailureKind.notLoopback =>
      'Only on-device model endpoints are allowed.',
    LocalModelFailureKind.badResponse =>
      'The model returned an unusable answer. Try again.',
  };

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.memory,
      builder: (context, _) {
        final open = widget.memory.open;
        if (open == null) {
          return const Padding(
            padding: EdgeInsets.all(12),
            child: Text('Open a meeting to summarize it or ask about it.'),
          );
        }
        final result = _result;
        return Card(
          margin: const EdgeInsets.symmetric(vertical: 8),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Semantics(
                  header: true,
                  child: Text(
                    'AI for "${open.title}"',
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  'Using: ${widget.settings.explainProvider}. Answers show only '
                  'claims whose quotes match the transcript; unsupported claims '
                  'are dropped.',
                ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 12,
                  runSpacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    FilledButton(
                      onPressed: _working
                          ? null
                          : () =>
                                unawaited(_run((ai) => ai.summarize(open.id))),
                      child: const Text('Summarize'),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: _question,
                  enabled: !_working,
                  decoration: const InputDecoration(
                    labelText: 'Ask about this meeting',
                    border: OutlineInputBorder(),
                  ),
                  onSubmitted: (_) => _ask(open.id),
                ),
                const SizedBox(height: 8),
                OutlinedButton(
                  onPressed: _working ? null : () => _ask(open.id),
                  child: const Text('Ask'),
                ),
                if (_working)
                  const Padding(
                    padding: EdgeInsets.only(top: 12),
                    child: LinearProgressIndicator(
                      semanticsLabel: 'The model is working',
                    ),
                  ),
                if (_error != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: Semantics(
                      liveRegion: true,
                      child: Text(
                        _error!,
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.error,
                        ),
                      ),
                    ),
                  ),
                if (result != null) ...[
                  const Divider(height: 24),
                  SelectableText(result.text),
                  const SizedBox(height: 8),
                  Text(
                    'Model: ${result.modelId} · ${result.sources.length} '
                    'cited source(s) · ${result.unsupportedClaimCount} '
                    'unsupported claim(s) dropped'
                    '${result.windowed ? ' · long meeting processed in windows' : ''}',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ],
              ],
            ),
          ),
        );
      },
    );
  }

  void _ask(String meetingId) {
    final text = _question.text.trim();
    if (text.isEmpty) {
      setState(() => _error = 'Type a question first.');
      return;
    }
    unawaited(_run((ai) => ai.answer(meetingId, text)));
  }
}

class _Blocked implements Exception {
  const _Blocked(this.message);

  final String message;
}
