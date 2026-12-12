import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import 'mcp_data.dart';
import 'mcp_tool_defs.dart';
import 'mcp_tools_read.dart';
import 'mcp_tools_write.dart';
import 'mcp_views.dart';

export 'mcp_data.dart'
    show McpPickedCommitment, McpPickedMeeting, McpSelection, McpServices;

/// Whether the socket is up, for the Settings row.
@immutable
class McpServerState {
  const McpServerState(this.listening, [this.problem]);

  final bool listening;
  final String? problem;
}

/// The app-wide Voice Weave MCP server. One stable Unix socket, served from
/// app start; Copilot reaches it through the bundled stdio shim. See
/// docs/adr/002-app-wide-mcp.md.
///
/// This file is transport, protocol and logging. The tools live in
/// mcp_tools_read.dart and mcp_tools_write.dart; their definitions, shared
/// with the shim, in mcp_tool_defs.dart.
class McpHost {
  McpHost._();

  static final instance = McpHost._();

  final state = ValueNotifier<McpServerState>(const McpServerState(false));

  McpServices? _services;
  McpData? _data;
  McpReadTools? _read;
  McpWriteTools? _write;
  McpSelection? _selection;
  String? _lastNote;
  final _servers = <ServerSocket>[];

  /// Short on purpose: Unix socket paths are limited to 104 bytes.
  static String get _root => '${Platform.environment['HOME']}/.voiceweave-mcp';

  /// The stable socket every registration and session points at.
  static String get socketPath => '$_root/server.sock';

  /// Earlier releases registered this name; it keeps serving the same
  /// server, so an existing `copilot mcp add` keeps working.
  static String get legacySocketPath => '$_root/current.sock';

  /// Hands the host what the tools need. Call once the store is open; the
  /// controllers it reaches may be created later.
  void configure(McpServices services) {
    _services = services;
    final data = _data = McpData(services.store);
    _read = McpReadTools(services, data, () => _selection, () => _lastNote);
    _write = McpWriteTools(services, data, (n) => _lastNote = n);
  }

  /// Records what the user pointed a new Copilot session at, so GetSelection
  /// can report it. Context only: it never limits what the tools return.
  void setSelection(McpSelection selection) => _selection = selection;

  /// Id of the current selection, for the activity log.
  String? get selectionId => _selection?.id;

  /// Forget cached reads, e.g. after the app itself changed data.
  void invalidate() => _data?.invalidate();

  // -------------------------------------------------------------- serving

  /// Starts serving. Safe to call again; it does nothing once serving.
  Future<void> start() async {
    if (_servers.isNotEmpty) return;
    try {
      await sweepStale();
      await installShim();
      final root = Directory(_root);
      await root.create(recursive: true);
      await Process.run('chmod', ['700', root.path]);
      for (final path in [socketPath, legacySocketPath]) {
        try {
          File(path).deleteSync();
        } catch (_) {
          // Nothing stale to remove.
        }
        final server = await ServerSocket.bind(
          InternetAddress(path, type: InternetAddressType.unix),
          0,
        );
        await Process.run('chmod', ['600', path]);
        _listen(server);
        _servers.add(server);
      }
      state.value = const McpServerState(true);
    } catch (e) {
      for (final s in _servers) {
        await s.close();
      }
      _servers.clear();
      state.value = McpServerState(
        false,
        'The local socket could not be opened ($e). Restart Voice Weave; if '
        'it persists, check that ~/.voiceweave-mcp is writable.',
      );
    }
  }

  void _listen(ServerSocket server) {
    server.listen((client) {
      client
          .cast<List<int>>()
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .listen(
            (line) async {
              if (line.trim().isEmpty) return;
              final reply = await _handle(line);
              if (reply == null) return;
              try {
                client.write('${jsonEncode(reply)}\n');
              } catch (_) {
                // The shim already disconnected; nothing left to answer.
              }
            },
            onError: (_) => client.destroy(),
            cancelOnError: true,
          );
    });
  }

  // ------------------------------------------------------------- protocol

  Future<Map<String, Object?>?> _handle(String line) async {
    Map<String, Object?> msg;
    try {
      msg = jsonDecode(line) as Map<String, Object?>;
    } catch (_) {
      return _error(null, -32700, 'That was not valid JSON.');
    }
    final id = msg['id'];
    if (id == null) return null; // Notifications need no reply.
    switch (msg['method']) {
      case 'initialize':
        final params = (msg['params'] as Map?) ?? const {};
        return _ok(id, {
          'protocolVersion': params['protocolVersion'] ?? '2024-11-05',
          'capabilities': {'tools': {}},
          'serverInfo': {
            'name': mcpServerName,
            'title': mcpServerTitle,
            'version': mcpServerVersion,
          },
          'instructions': mcpInstructions,
        });
      case 'ping':
        return _ok(id, {});
      case 'tools/list':
        return _ok(id, {'tools': mcpToolsJson()});
      case 'tools/call':
        final params = (msg['params'] as Map?) ?? const {};
        final name = '${params['name']}';
        final args = ((params['arguments'] as Map?) ?? const {})
            .cast<String, Object?>();
        return _ok(id, await _call(name, args));
      default:
        return _error(
          id,
          -32601,
          'Voice Weave does not support "${msg['method']}".',
        );
    }
  }

  Future<Map<String, Object?>> _call(
    String name,
    Map<String, Object?> args,
  ) async {
    final watch = Stopwatch()..start();
    Map<String, Object?> fail(String text) {
      _log(name, args, watch, 0, ok: false);
      return {
        'isError': true,
        'content': [
          {'type': 'text', 'text': text},
        ],
      };
    }

    final services = _services;
    if (services == null) {
      return fail(
        'Voice Weave is still opening its store. Try again in a few seconds.',
      );
    }
    if (!services.enabled) {
      return fail(
        'The local MCP server is switched off. Ask the user to turn on '
        '"Local MCP server" in Voice Weave, Settings, General, then retry.',
      );
    }
    try {
      final read = _read!, write = _write!;
      final String text;
      if (read.handles(name)) {
        text = await read.call(name, args);
      } else if (write.handles(name)) {
        text = await write.call(name, args);
      } else {
        return fail(
          'Voice Weave has no tool called "$name". Call tools/list for the '
          'tools it offers.',
        );
      }
      _log(name, args, watch, text.length, ok: true);
      return {
        'content': [
          {'type': 'text', 'text': text},
        ],
      };
    } on McpToolError catch (e) {
      return fail(e.message);
    } catch (_) {
      return fail(
        'Voice Weave could not complete that call because of an internal '
        'error. Nothing was returned. Try again, or ask the user to check '
        'the meeting in the app.',
      );
    }
  }

  static Map<String, Object?> _ok(Object? id, Object? result) => {
    'jsonrpc': '2.0',
    'id': id,
    'result': result,
  };

  static Map<String, Object?> _error(Object? id, int code, String message) => {
    'jsonrpc': '2.0',
    'id': id,
    'error': {'code': code, 'message': message},
  };

  // -------------------------------------------------------------- logging

  static const _logLimit = 5 * 1024 * 1024;

  /// Tool, ids and timing only, never content, so the log is safe to share.
  /// A debugging aid; it is rotated once to mcp.log.1 at about 5 MB.
  void _log(
    String tool,
    Map<String, Object?> args,
    Stopwatch watch,
    int bytes, {
    required bool ok,
  }) {
    try {
      final dir = Directory(
        '${Platform.environment['HOME']}/Library/Logs/VoiceWeave',
      )..createSync(recursive: true);
      final file = File('${dir.path}/mcp.log');
      if (file.existsSync() && file.lengthSync() > _logLimit) {
        file.renameSync('${dir.path}/mcp.log.1');
      }
      final ids = [
        for (final k in const ['meeting_id', 'id'])
          if (args[k] != null && '${args[k]}'.length <= 64) '$k=${args[k]}',
        if (tool == 'SetCommitmentStatus' && args['status'] != null)
          'status=${args['status']}',
      ].join(' ');
      file.writeAsStringSync(
        '${DateTime.now().toIso8601String()} tool=$tool $ids '
        'ms=${watch.elapsedMilliseconds} bytes=$bytes '
        '${ok ? 'ok' : 'error'}\n',
        mode: FileMode.append,
      );
    } catch (_) {
      // Logging must never break a call.
    }
  }

  // --------------------------------------------------------- registration

  /// The exact pieces of `copilot mcp add VoiceWeave -- <command> <args>`.
  Future<({String name, String command, List<String> args})>
  registration() async =>
      (name: mcpServerName, command: await installShim(), args: [socketPath]);

  /// Removes sockets left by earlier releases (one per Copilot session) and
  /// session folders older than a day.
  static Future<void> sweepStale() async {
    try {
      final root = Directory(_root);
      if (await root.exists()) {
        final keep = {socketPath, legacySocketPath};
        for (final e in root.listSync()) {
          if (e.path.endsWith('.sock') && !keep.contains(e.path)) {
            e.deleteSync();
          }
        }
      }
      final support = await getApplicationSupportDirectory();
      final sessions = Directory('${support.path}/VoiceWeave/copilot-sessions');
      if (await sessions.exists()) {
        final cutoff = DateTime.now().subtract(const Duration(days: 1));
        for (final e in sessions.listSync()) {
          if (e.statSync().modified.isBefore(cutoff)) {
            e.deleteSync(recursive: true);
          }
        }
      }
    } catch (_) {
      // A failed sweep leaves old files; the next launch tries again.
    }
  }

  /// Installs the bundled shim at a version-independent path under Application
  /// Support, so a registration made once keeps working across app updates.
  Future<String> installShim() async {
    final support = await getApplicationSupportDirectory();
    final dir = Directory('${support.path}/VoiceWeave/bin');
    await dir.create(recursive: true);
    final file = File('${dir.path}/vw-mcp-shim');
    final data = await rootBundle.load('assets/helpers/vw-mcp-shim');
    final bundled = data.buffer.asUint8List(
      data.offsetInBytes,
      data.lengthInBytes,
    );
    // Compare content, not just size: a rebuilt shim can keep the same size.
    if (!await file.exists() ||
        !listEquals(await file.readAsBytes(), bundled)) {
      // Write a new file and rename it over the old one. Overwriting a running
      // or cached signed binary in place makes macOS kill it (signal 9).
      final tmp = File('${file.path}.new');
      await tmp.writeAsBytes(bundled, flush: true);
      await Process.run('chmod', ['755', tmp.path]);
      await tmp.rename(file.path);
    }
    return file.path;
  }

  /// The app version from the running bundle's Info.plist, so it is never a
  /// second copy of pubspec.yaml. Null when it cannot be read.
  static Future<String?> readAppVersion() async {
    try {
      final exe = Platform.resolvedExecutable; // .../X.app/Contents/MacOS/X
      final plist = File('${File(exe).parent.parent.path}/Info.plist');
      final text = await plist.readAsString();
      final m = RegExp(
        r'<key>CFBundleShortVersionString</key>\s*<string>([^<]+)</string>',
      ).firstMatch(text);
      return m?.group(1);
    } catch (_) {
      return null;
    }
  }
}
