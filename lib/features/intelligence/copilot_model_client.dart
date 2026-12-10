import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'local_model_client.dart';
import 'usage_ledger.dart';

/// Runs one prompt through the GitHub Copilot CLI in non-interactive mode.
///
/// Only prompt text is sent (never audio). The CLI is started with no tools,
/// no MCP servers and no custom instructions, from an empty scratch
/// directory, so the model can only return text. Output is still untrusted:
/// the caller verifies every citation against the stored transcript.
class CopilotModelClient implements ChatModelClient {
  CopilotModelClient({
    this.model = 'claude-sonnet-5',
    this.timeout = const Duration(seconds: 240),
    this.maxOutputChars = 16000,
    String? executableOverride,
  }) : _executableOverride = executableOverride;

  final String model;

  /// CLI start-up alone measured about 25 s warm and over 2 minutes cold.
  final Duration timeout;
  final int maxOutputChars;
  final String? _executableOverride;
  bool _inFlight = false;
  Process? _process;

  static const _candidates = [
    '/opt/homebrew/bin/copilot',
    '/usr/local/bin/copilot',
    '.local/bin/copilot',
    '.copilot/bin/copilot',
  ];

  /// First executable Copilot CLI found at a well-known location, or null.
  static String? findExecutable() {
    final home = Platform.environment['HOME'] ?? '';
    for (final candidate in _candidates) {
      final path = candidate.startsWith('/') ? candidate : '$home/$candidate';
      if (File(path).existsSync()) return path;
    }
    return null;
  }

  @override
  Future<LocalModelChatResult> chat({
    required String systemPrompt,
    required String userPrompt,
    LocalModelCancellation? cancellation,
  }) async {
    final executable = _executableOverride ?? findExecutable();
    if (executable == null) {
      throw const LocalModelFailure(
        LocalModelFailureKind.unavailable,
        'The Copilot CLI is not installed.',
      );
    }
    if (_inFlight) {
      throw const LocalModelFailure(
        LocalModelFailureKind.busy,
        'Another Copilot request is already in flight.',
      );
    }
    _inFlight = true;
    Directory? scratch;
    try {
      scratch = await Directory.systemTemp.createTemp('voiceweave-copilot-');
      final process = await Process.start(executable, [
        '-p',
        '$systemPrompt\n\n$userPrompt',
        '-s',
        '--no-custom-instructions',
        '--disable-builtin-mcps',
        '--available-tools=none',
        '--no-ask-user',
        '--no-experimental',
        '--model',
        model,
      ], workingDirectory: scratch.path);
      _process = process;
      unawaited(
        UsageLedger.instance.recordCopilot(
          systemPrompt.length + userPrompt.length,
        ),
      );
      var cancelled = false;
      cancellation?.listen(() {
        cancelled = true;
        process.kill();
      });
      final stdoutText = process.stdout
          .transform(utf8.decoder)
          .fold<String>(
            '',
            (a, b) => a.length > maxOutputChars * 2 ? a : a + b,
          );
      unawaited(process.stderr.drain<void>());
      final exitCode = await process.exitCode.timeout(
        timeout,
        onTimeout: () {
          process.kill();
          throw const LocalModelFailure(
            LocalModelFailureKind.timeout,
            'Copilot did not answer in time.',
          );
        },
      );
      if (cancelled) {
        throw const LocalModelFailure(
          LocalModelFailureKind.cancelled,
          'The request was cancelled.',
        );
      }
      final text = await stdoutText;
      if (exitCode != 0 || text.trim().isEmpty) {
        throw const LocalModelFailure(
          LocalModelFailureKind.unavailable,
          'Copilot could not answer. Check that the Copilot CLI is signed in.',
        );
      }
      var content = _stripFence(text.trim());
      final truncated = content.length > maxOutputChars;
      if (truncated) content = content.substring(0, maxOutputChars);
      return LocalModelChatResult(
        content: content,
        modelId: 'copilot:$model',
        outputTruncated: truncated,
      );
    } on LocalModelFailure {
      rethrow;
    } catch (_) {
      throw const LocalModelFailure(
        LocalModelFailureKind.unavailable,
        'Could not run the Copilot CLI.',
      );
    } finally {
      _process = null;
      _inFlight = false;
      if (scratch != null) {
        unawaited(scratch.delete(recursive: true).catchError((_) => scratch!));
      }
    }
  }

  /// Models sometimes wrap JSON in a Markdown code fence despite instructions.
  static String _stripFence(String text) {
    final match = RegExp(r'^```[a-zA-Z]*\s*\n([\s\S]*?)\n```\s*$')
        .firstMatch(text);
    return match != null ? match.group(1)!.trim() : text;
  }

  @override
  void dispose() {
    _process?.kill();
  }
}
