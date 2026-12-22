// The app's mailbox over Oblivious HTTP (CONNECT §3.1) against the real
// gateway and relay: what it accepts and what it treats as a lost answer.
// Run with tool/test.sh.
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:splitz_app/src/connect/controller.dart';
import 'package:splitz_app/src/connect/mailbox.dart';
import 'package:splitz_app/src/connect/native.dart';
import 'package:splitz_app/src/ffi/zeconnect_ffi.dart';

import 'local_mailbox.dart';

const port = int.fromEnvironment('SPLITZ_OHTTP_PORT', defaultValue: 18776);

void main() {
  late LocalMailbox server;
  setUpAll(() async {
    loadConnectLibrary();
    server = await startLocalMailbox(const String.fromEnvironment('SPLITZ_MAILBOX_BIN'), port);
  });
  tearDownAll(() => server.kill());

  Matcher lost(String what, String cause) => throwsA(isA<MailboxException>()
      .having((e) => e.status, 'status', 0)
      .having((e) => e.what, 'what', what)
      .having((e) => e.cause, 'cause', cause));

  test('put, get, delete through the relay; a repeated PUT reads as stored', () async {
    final m = Mailbox(server.route);
    final id = Uint8List(16)..[0] = 9;
    final frame = Uint8List(frameLen)..fillRange(0, frameLen, 3);
    expect(await m.putStatus(id, frame), 201);
    expect(await m.putStatus(id, frame), 409);
    await m.put(id, frame);
    expect(await m.get(id), frame);
    await m.delete(id);
    expect(await m.get(id), isNull);
    m.close();
  });

  test('operations that start together fetch the keys once; a failed fetch is tried again', () async {
    final keys = await http.get(Uri.parse('${server.route.relay}$gatewayPath'));
    var gets = 0, up = false;
    final m = Mailbox(server.route, client: MockClient((req) async {
      if (req.method != 'GET') return http.Response('', 502);
      gets++;
      await Future<void>.delayed(const Duration(milliseconds: 20));
      return up ? http.Response.bytes(keys.bodyBytes, 200) : http.Response('', 502);
    }));
    Future<void> eight(String what) => Future.wait([
          for (var i = 0; i < 8; i++) expectLater(m.get(Uint8List(16)..[0] = i), throwsA(isA<MailboxException>().having((e) => '$e', 'what', contains(what)))),
        ]);
    await eight('keys');
    expect(gets, 1);
    up = true;
    await eight('GET');
    expect(gets, 2);
    await eight('GET');
    expect(gets, 2, reason: 'held once fetched');
  });

  test('keys whose hash is not the offer\'s are never used', () async {
    for (final i in [0, 31]) {
      final h = Uint8List.fromList(server.route.keysHash)..[i] ^= 1;
      final m = Mailbox(MailboxRoute(relay: server.route.relay, ohttpRelay: server.route.ohttpRelay, keysHash: h));
      await expectLater(m.get(Uint8List(16)), lost('GET keys', 'keys do not match the offer'), reason: 'byte $i');
      m.close();
    }
  });

  test('an answer that is not an encapsulated response is a lost answer', () async {
    final keys = await http.get(Uri.parse('${server.route.relay}$gatewayPath'));
    for (final (status, body) in [
      (200, Uint8List(4208)),
      (200, Uint8List(4207)),
      (400, Uint8List(0)),
      (502, Uint8List(4208)),
    ]) {
      final client = MockClient((req) async {
        // the key and the operations alike go to the relay, none to the directory
        expect(req.url.toString(), server.route.ohttpRelay);
        if (req.method == 'GET') return http.Response.bytes(keys.bodyBytes, 200);
        expect(req.headers['Content-Type'], 'message/ohttp-req');
        return http.Response.bytes(body, status);
      });
      final m = Mailbox(server.route, client: client);
      await expectLater(m.get(Uint8List(16)), lost('GET', 'answer did not open (relay $status)'),
          reason: '$status ${body.length}');
      m.close();
    }
    final noKeys = Mailbox(server.route, client: MockClient((_) async => http.Response('', 404)));
    await expectLater(noKeys.get(Uint8List(16)), lost('GET keys', 'relay answered 404'));
    final refused = Mailbox(server.route, client: MockClient((_) async => throw http.ClientException('refused')));
    await expectLater(refused.get(Uint8List(16)), lost('GET keys', 'no connection'));
    expect(describeConnectError(MailboxException(0, 'PUT', cause: 'answer did not open (relay 502)')),
        'Could not reach the mailbox. Try again. (PUT: answer did not open (relay 502))');
  });

  group('closing', () {
    Uint8List frame(int b) => Uint8List(frameLen)..fillRange(0, frameLen, b);

    test('a borrowed client stays open for the others sharing it', () async {
      final shared = http.Client();
      final a = Mailbox(server.route, client: shared);
      final b = Mailbox(server.route, client: shared);
      final id = Uint8List(16)..[0] = 21;
      await a.put(id, frame(4));
      a.close();
      expect(await b.get(id), frame(4));
      // The owner closes it; after that nothing goes out on it.
      shared.close();
      await expectLater(
        Mailbox(server.route, client: shared).get(id),
        lost('GET keys', 'no connection'),
      );
    });

    test('a controller disposed leaves the app\'s route open', () async {
      final shared = http.Client();
      final c = ConnectController(
        route: server.route,
        store: MemorySessionStore(),
        mailbox: Mailbox(server.route, client: shared),
        pollEvery: const Duration(hours: 1),
      );
      c.dispose();
      final id = Uint8List(16)..[0] = 22;
      final next = Mailbox(server.route, client: shared);
      await next.put(id, frame(5));
      expect(await next.get(id), frame(5));
      shared.close();
    });

    test('a mailbox closes the client it created', () async {
      final m = Mailbox(server.route);
      final id = Uint8List(16)..[0] = 23;
      await m.put(id, frame(6));
      m.close();
      await expectLater(m.put(Uint8List(16)..[0] = 24, frame(6)), lost('PUT', 'no connection'));
    });
  });

  test('ids and frames of the wrong size are refused before sending', () async {
    final m = Mailbox(server.route);
    expect(() => m.get(Uint8List(15)), throwsArgumentError);
    expect(() => m.put(Uint8List(16), Uint8List(frameLen - 1)), throwsArgumentError);
    m.close();
  });
}
