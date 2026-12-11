// The Copilot-side half of the Voice Weave MCP server. Copilot starts this as
// a stdio server; it forwards every line to the running Voice Weave app over a
// Unix socket and back. It reads nothing itself and holds no data.
//
// Rebuild the bundled copy with tool/build_shim.sh.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

Future<void> main(List<String> args) async {
  if (args.isEmpty) {
    stderr.writeln('Usage: vw-mcp-shim <socket-path>');
    exit(2);
  }
  Socket socket;
  try {
    socket = await Socket.connect(
      InternetAddress(args.first, type: InternetAddressType.unix),
      0,
    );
  } on SocketException {
    stderr.writeln(
      'Voice Weave is not running, or this session has ended. '
      'Open Voice Weave and start the session again from Focus.',
    );
    exit(1);
  }
  final done = Completer<void>();
  // Copilot -> app.
  stdin.listen(
    socket.add,
    onDone: () => socket.destroy(),
    cancelOnError: true,
  );
  // App -> Copilot.
  socket.listen(
    stdout.add,
    onDone: () => done.complete(),
    onError: (_) => done.complete(),
    cancelOnError: true,
  );
  await done.future;
  await stdout.flush();
  exit(0);
}
