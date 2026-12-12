// A mailbox call whose connection fails before an answer is made again, up
// to Mailbox.attempts calls; an answer or a timeout is final. Faults are put
// in front of the real relay and directory (SPLITZ_MAILBOX_BIN), so every
// status here is the server's own (CONNECT §3, §3.1). Every operation is a
// sealed POST to the relay; the key fetch is a GET to the directory. The
// timeout case is in
// mailbox_timeout_test.dart: its fake clock answers real requests with 400.
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:splitz_app/src/bills/prices.dart';
import 'package:splitz_host/splitz_host.dart' show ZecPriceException;
import 'package:splitz_app/src/connect/controller.dart';
import 'package:splitz_app/src/connect/mailbox.dart';
import 'package:splitz_app/src/connect/native.dart';
import 'package:splitz_app/src/retry.dart';

import 'test_wallet.dart';
import 'local_mailbox.dart';

const port = int.fromEnvironment('SPLITZ_RETRY_PORT', defaultValue: 18831);

/// Counts calls per method. The next [resetBefore] calls of method
/// [faulted] fail before they reach the server; the next [resetAfter] reach
/// it and lose the answer. [badPath] sends calls to a path the server
/// refuses.
class FaultClient extends http.BaseClient {
  FaultClient({this.faulted = 'POST'});
  final String faulted;
  final _inner = http.Client();
  int resetBefore = 0;
  int resetAfter = 0;
  bool badPath = false;
  final calls = <String, int>{};

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    calls.update(request.method, (n) => n + 1, ifAbsent: () => 1);
    if (request.method != faulted) return _inner.send(request);
    if (resetBefore > 0) {
      resetBefore--;
      throw http.ClientException('Connection reset by peer', request.url);
    }
    var req = request;
    if (badPath) {
      final r = http.Request(request.method, request.url.replace(path: '/zz'))
        ..headers.addAll(request.headers);
      r.bodyBytes = await request.finalize().toBytes();
      req = r;
    }
    final resp = await _inner.send(req);
    if (resetAfter > 0) {
      resetAfter--;
      await resp.stream.drain<void>();
      throw const SocketException('Connection reset by peer');
    }
    return resp;
  }
}

var _next = 0;
Uint8List freshId() {
  _next++;
  final id = Uint8List(16);
  final t = DateTime.now().microsecondsSinceEpoch;
  for (var i = 0; i < 8; i++) {
    id[i] = (t >> (8 * i)) & 0xff;
  }
  id[15] = _next;
  return id;
}

Uint8List frameOf(int b) => Uint8List(frameLen)..fillRange(0, frameLen, b);

void main() {
  late LocalMailbox server;
  const now = 1800000000;

  setUpAll(() async {
    loadConnectLibrary();
    const bin = String.fromEnvironment('SPLITZ_MAILBOX_BIN');
    server = await startLocalMailbox(bin, port);
  });
  tearDownAll(() => server.kill());

  late final plain = Mailbox(server.route);

  group('Mailbox', () {
    test('a PUT reset before it arrives is sent again and stored', () async {
      final f = FaultClient()..resetBefore = 1;
      final id = freshId();
      await Mailbox(server.route, client: f).put(id, frameOf(7));
      expect(f.calls['POST'], 2);
      expect(await plain.get(id), frameOf(7));
    });

    test('a PUT that landed but lost its answer reads the 409 as stored', () async {
      final f = FaultClient()..resetAfter = 1;
      final id = freshId();
      await Mailbox(server.route, client: f).put(id, frameOf(8));
      expect(f.calls['POST'], 3, reason: 'PUT, PUT answered 409, GET reading it back');
      expect(await plain.get(id), frameOf(8));
    });

    test('a PUT answered 409 over another sender\'s frame is refused, and that '
        'frame stays', () async {
      final id = freshId();
      await plain.put(id, frameOf(1));
      await expectLater(
          plain.put(id, frameOf(2)),
          throwsA(isA<MailboxException>()
              .having((e) => e.status, 'status', 409)
              .having((e) => e.toString(), 'words', contains('another frame'))));
      expect(await plain.get(id), frameOf(1));
      // the same bytes again are the earlier attempt: stored
      await plain.put(id, frameOf(1));
    });

    test('a PUT answered 409 whose id was read and deleted before the GET is '
        'stored', () async {
      final raced = _ReadBeforeGet(server.route);
      await raced.put(freshId(), frameOf(3));
      expect(raced.gets, 1);
    });

    test('GET and DELETE are made again after resets, up to the last attempt', () async {
      final id = freshId();
      await plain.put(id, frameOf(9));
      final f = FaultClient()..resetBefore = 2;
      final mb = Mailbox(server.route, client: f);
      expect(await mb.get(id), frameOf(9));
      expect(f.calls['POST'], 3);
      f.resetBefore = 1;
      await mb.delete(id);
      expect(f.calls['POST'], 5);
      expect(await plain.get(id), isNull);
    });

    test('a connection that fails every attempt is refused after exactly that many calls', () async {
      for (final verb in ['PUT', 'GET', 'DELETE']) {
        final f = FaultClient()..resetBefore = Mailbox.attempts;
        final mb = Mailbox(server.route, client: f);
        final id = freshId();
        final call = switch (verb) {
          'PUT' => mb.put(id, frameOf(1)),
          'GET' => mb.get(id),
          _ => mb.delete(id),
        };
        await expectLater(
            call, throwsA(isA<MailboxException>().having((e) => e.status, 'status', 0)));
        expect(f.calls['POST'], Mailbox.attempts, reason: verb);
        expect(f.resetBefore, 0, reason: verb);
      }
      // the PUT never reached the directory
    });

    test('an answer that is not a mailbox answer is final and not repeated', () async {
      final f = FaultClient()..badPath = true;
      await expectLater(Mailbox(server.route, client: f).put(freshId(), frameOf(2)),
          throwsA(isA<MailboxException>().having((e) => e.status, 'status', 0)));
      expect(f.calls['POST'], 1);
    });

    test('a key fetch reset before it arrives is sent again', () async {
      final f = FaultClient(faulted: 'GET')..resetBefore = 2;
      final mb = Mailbox(server.route, client: f);
      expect(await mb.get(freshId()), isNull);
      expect(f.calls, {'GET': 3, 'POST': 1});
      expect(await mb.get(freshId()), isNull);
      expect(f.calls, {'GET': 3, 'POST': 2}, reason: 'keys are fetched once');
    });

    test('a healthy call is made once', () async {
      final f = FaultClient();
      final id = freshId();
      final mb = Mailbox(server.route, client: f);
      await mb.put(id, frameOf(3));
      expect(await mb.get(id), frameOf(3));
      expect(f.calls, {'GET': 1, 'POST': 2});
    });
  });

  group('pairing', () {
    ConnectController controller(FaultClient f) => ConnectController(
          route: server.route,
          store: MemorySessionStore(),
          mailbox: Mailbox(server.route, client: f),
          clock: () => now,
          pollEvery: const Duration(hours: 1),
        );

    test('one reset of the offer PUT does not stop the pairing', () async {
      final f = FaultClient()..resetBefore = 1;
      final c = controller(f);
      await c.startPairing();
      expect(c.error, isNull);
      expect(c.offerText, startsWith('zeconnect1:'));
      expect(f.calls['POST'], 2);
      final w = TestWallet(multi: true, now: () => now);
      await w.pair(c.offerText!, () => c.poll());
      await c.confirmCodes();
      expect(c.phase, Phase.paired);
      c.dispose();
    });

    test('a mailbox down for every attempt shows the error, and pairing again works', () async {
      final f = FaultClient()..resetBefore = Mailbox.attempts;
      final c = controller(f);
      await c.startPairing();
      expect(c.offerText, isNull);
      expect(c.phase, Phase.unpaired);
      expect(c.error, 'Could not reach the mailbox. Try again. (PUT: no connection)');
      await c.startPairing();
      expect(c.error, isNull);
      expect(c.offerText, startsWith('zeconnect1:'));
      c.dispose();
    });
  });

  group('price fetch (httpJsonGet), same rule', () {
    // A local price source: /p answers 200 with JSON, any other path 404.
    late HttpServer prices;
    setUpAll(() async {
      prices = await HttpServer.bind('127.0.0.1', 0);
      prices.listen((r) {
        r.response.statusCode = r.uri.path == '/p' ? 200 : 404;
        if (r.uri.path == '/p') r.response.write('{"ZEC":"1"}');
        r.response.close();
      });
    });
    tearDownAll(() => prices.close(force: true));
    Uri ok() => Uri.parse('http://127.0.0.1:${prices.port}/p');
    Uri missing() => Uri.parse('http://127.0.0.1:${prices.port}/q');

    test('a reset GET is made again and its body returned', () async {
      final f = FaultClient(faulted: 'GET')..resetBefore = 2;
      final body = await httpJsonGet(f)(ok());
      expect(body, '{"ZEC":"1"}');
      expect(f.calls['GET'], 3);
    });

    test('a connection that fails every attempt raises after exactly that many calls', () async {
      final f = FaultClient(faulted: 'GET')..resetBefore = connectAttempts;
      await expectLater(httpJsonGet(f)(missing()), throwsA(isA<ZecPriceException>()));
      expect(f.calls['GET'], connectAttempts);
    });

    test('a status answer is final and not repeated', () async {
      final f = FaultClient(faulted: 'GET');
      await expectLater(httpJsonGet(f)(missing()),
          throwsA(isA<ZecPriceException>().having((e) => '$e', 'text', contains('404'))));
      expect(f.calls['GET'], 1);
    });
  });
}

/// A directory that answers 409 to the PUT, and whose frame the peer read
/// and deleted before the client's GET.
class _ReadBeforeGet extends Mailbox {
  _ReadBeforeGet(super.route);
  int gets = 0;
  @override
  Future<int> putStatus(Uint8List id, Uint8List frame) async => 409;
  @override
  Future<Uint8List?> get(Uint8List id) async {
    gets++;
    return null;
  }
}
