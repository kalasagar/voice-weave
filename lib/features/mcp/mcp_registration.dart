import 'dart:convert';
import 'dart:io';

import 'mcp_host.dart';

/// How the Copilot CLI's own config refers to this server.
enum McpRegistration {
  /// No `voiceweave` entry.
  none,

  /// Points at the bundled shim and the stable socket.
  current,

  /// Points at the shim and the socket name earlier releases used. Works,
  /// but Add to Copilot again to move to the stable name.
  legacySocket,

  /// An entry exists but runs a different command or socket.
  outdated,

  /// The config file exists but could not be read as JSON.
  unreadable,
}

/// Reads ~/.copilot/mcp-config.json (or $COPILOT_HOME). This shows what is
/// written for Copilot to start; it cannot prove a running session loaded it.
Future<McpRegistration> readMcpRegistration() async {
  try {
    final home =
        Platform.environment['COPILOT_HOME'] ??
        '${Platform.environment['HOME']}/.copilot';
    final file = File('$home/mcp-config.json');
    if (!await file.exists()) return McpRegistration.none;
    final raw = jsonDecode(await file.readAsString());
    final servers = raw is Map ? raw['mcpServers'] : null;
    final entry = servers is Map ? servers['voiceweave'] : null;
    if (entry is! Map) return McpRegistration.none;
    final reg = await McpHost.instance.registration();
    if (entry['command'] != reg.command) return McpRegistration.outdated;
    final args = entry['args'];
    final first = args is List && args.isNotEmpty ? '${args.first}' : null;
    if (first == McpHost.socketPath) return McpRegistration.current;
    if (first == McpHost.legacySocketPath) return McpRegistration.legacySocket;
    return McpRegistration.outdated;
  } catch (_) {
    return McpRegistration.unreadable;
  }
}
