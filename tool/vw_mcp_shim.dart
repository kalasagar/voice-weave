// The Copilot-side half of the Voice Weave MCP server. Copilot starts this as
// a stdio server; it forwards every line to the running Voice Weave app over a
// Unix socket and back. It reads nothing itself and holds no data.
//
// The server may be registered permanently, so Copilot can start this while
// the app is closed. It then answers the handshake and tool list itself and
// returns a tool error for every call, and it connects as soon as the app is
// running again, without a restart.
//
// The tool list comes from lib/features/mcp/mcp_tool_defs.dart, the same file
// the app serves from, so the two cannot drift. Rebuild the bundled copy with
// tool/build_shim.sh after changing it.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:voiceweave/features/mcp/mcp_tool_defs.dart';

const _notRunning =
    'Voice Weave is not running. Open the Voice Weave app, then try again.';

/// Answers one request without the app, or null for a notification.
Map<String, Object?>? _offlineReply(String line) {
  Map<String, Object?> msg;
  try {
    msg = jsonDecode(line) as Map<String, Object?>;
  } catch (_) {
    return {
      'jsonrpc': '2.0',
      'id': null,
      'error': {'code': -32700, 'message': 'That was not valid JSON.'},
    };
  }
  final id = msg['id'];
  if (id == null) return null;
  Map<String, Object?> ok(Object? result) => {
    'jsonrpc': '2.0',
    'id': id,
    'result': result,
  };
  switch (msg['method']) {
    case 'initialize':
      final params = (msg['params'] as Map?) ?? const {};
      return ok({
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
      return ok({});
    case 'tools/list':
      return ok({'tools': mcpToolsJson()});
    case 'tools/call':
      return ok({
        'isError': true,
        'content': [
          {'type': 'text', 'text': _notRunning},
        ],
      });
    default:
      return {
        'jsonrpc': '2.0',
        'id': id,
        'error': {
          'code': -32601,
          'message': 'Voice Weave does not support "${msg['method']}".',
        },
      };
  }
}

Future<void> main(List<String> args) async {
  if (args.isEmpty) {
    stderr.writeln('Usage: vw-mcp-shim <socket-path>');
    exit(2);
  }
  final address = InternetAddress(args.first, type: InternetAddressType.unix);
  Socket? socket;

  Future<Socket?> connect() async {
    if (socket != null) return socket;
    try {
      final s = await Socket.connect(address, 0);
      socket = s;
      s.listen(
        stdout.add,
        onDone: () {
          if (identical(socket, s)) socket = null;
        },
        onError: (_) {
          if (identical(socket, s)) socket = null;
        },
        cancelOnError: true,
      );
      return s;
    } on SocketException {
      return null;
    }
  }

  // Requests are handled one at a time so replies keep their order.
  var queue = Future<void>.value();
  final done = Completer<void>();
  stdin
      .cast<List<int>>()
      .transform(utf8.decoder)
      .transform(const LineSplitter())
      .listen(
        (line) {
          if (line.trim().isEmpty) return;
          queue = queue.then((_) async {
            final s = await connect();
            if (s != null) {
              try {
                s.write('$line\n');
                return;
              } catch (_) {
                socket = null;
              }
            }
            final reply = _offlineReply(line);
            if (reply != null) stdout.writeln(jsonEncode(reply));
          });
        },
        onDone: () => queue.whenComplete(() {
          socket?.destroy();
          done.complete();
        }),
      );
  await done.future;
  await stdout.flush();
  exit(0);
}
