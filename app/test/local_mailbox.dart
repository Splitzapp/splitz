// A local mailbox directory with its Oblivious HTTP gateway and a
// development relay in front of it (CONNECT §3.1), for host tests.
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:splitz_app/src/connect/mailbox.dart';
import 'package:splitz_app/src/ffi/zeconnect_ffi.dart';

class LocalMailbox {
  LocalMailbox._(this._mailbox, this._relay, this.route, this.port);
  final Process _mailbox;
  final Process _relay;

  /// The directory's port; the relay is on [port] + 1000.
  final int port;

  /// The route an offer names for this mailbox: the directory on the port,
  /// the relay on the port + 1000, and the gateway key hash it printed.
  final MailboxRoute route;

  void kill() {
    _relay.kill();
    _mailbox.kill();
  }
}

/// Starts `zeconnect-mailbox` ([bin]) on 127.0.0.1 with a key for this run,
/// and `zeconnect-ohttp-relay` from the same directory 1000 ports above it;
/// waits until both accept connections. [port] is tried first (test files
/// use neighbouring ports); when it or its relay port is taken, a random
/// free pair in 20000-28999 is used, up to five tries. [LocalMailbox.port]
/// is the port in use.
Future<LocalMailbox> startLocalMailbox(String bin, int port) async {
  final random = Random();
  Object? last;
  for (var attempt = 0; attempt < 5; attempt++) {
    final p = attempt == 0 ? port : 20000 + random.nextInt(9000);
    if (!await _free(p) || !await _free(p + 1000)) {
      last = StateError('port $p or ${p + 1000} is taken');
      continue;
    }
    try {
      return await _start(bin, p);
    } on _PortTaken catch (e) {
      last = e;
    }
  }
  throw StateError('no free port pair for the mailbox: $last');
}

/// Whether 127.0.0.1:[port] can be bound now.
Future<bool> _free(int port) async {
  try {
    await (await ServerSocket.bind(InternetAddress.loopbackIPv4, port)).close();
    return true;
  } on SocketException {
    return false;
  }
}

/// A port taken between the check and the bind.
class _PortTaken implements Exception {
  _PortTaken(this.detail);
  final String detail;
  @override
  String toString() => detail;
}

Future<LocalMailbox> _start(String bin, int port) async {
  final mb = await Process.start(bin, ['127.0.0.1:$port']);
  final stderr = StringBuffer();
  final stderrDone = mb.stderr.transform(const SystemEncoding().decoder).forEach(stderr.write);
  final String line;
  try {
    line = await mb.stdout.transform(const SystemEncoding().decoder).transform(const LineSplitter()).first;
  } catch (_) {
    mb.kill();
    await stderrDone.timeout(const Duration(seconds: 2), onTimeout: () {});
    final code = await mb.exitCode.timeout(const Duration(seconds: 2), onTimeout: () => -1);
    final said = stderr.toString().trim();
    final detail = 'mailbox on port $port exited (code $code) before printing its key hash: '
        '${said.isEmpty ? 'no stderr' : said}';
    if (said.contains('Address already in use')) throw _PortTaken(detail);
    throw StateError(detail);
  }
  if (!line.startsWith('keys_hash ')) {
    mb.kill();
    throw StateError('mailbox printed $line');
  }
  final hex = line.substring('keys_hash '.length);
  final hash = Uint8List.fromList(
      [for (var i = 0; i < hex.length; i += 2) int.parse(hex.substring(i, i + 2), radix: 16)]);
  final Process rl;
  try {
    rl = await Process.start('${File(bin).parent.path}/zeconnect-ohttp-relay',
        ['127.0.0.1:${port + 1000}', 'http://127.0.0.1:$port$gatewayPath']);
  } catch (_) {
    // The mailbox is already running: a relay that does not start must not
    // leave it holding its port for the next run.
    mb.kill();
    rethrow;
  }
  final route = MailboxRoute(
      relay: 'http://127.0.0.1:$port', ohttpRelay: 'http://127.0.0.1:${port + 1000}/', keysHash: hash);
  try {
    // The mailbox has bound once it prints its hash. The relay is waited
    // for on its socket: widget tests answer every HTTP request with 400
    // until a test clears HttpOverrides, and sockets are not overridden.
    for (var i = 0; i < 100; i++) {
      try {
        (await Socket.connect('127.0.0.1', port + 1000)).destroy();
        return LocalMailbox._(mb, rl, route, port);
      } on SocketException {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
    }
    throw StateError('relay did not start on ${port + 1000}');
  } catch (_) {
    rl.kill();
    mb.kill();
    rethrow;
  }
}
