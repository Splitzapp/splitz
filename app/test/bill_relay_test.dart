// The bill relay a build names (SPEC §15.5): which origins each build takes,
// and the calls over the app's client against tools/relay/server.py.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:splitz_app/src/bills/bill_relay.dart';
import 'package:splitz_host/splitz_host.dart';

void main() {
  final client = http.Client();
  SplitsRelay? pick(String d, {bool debug = false}) =>
      chooseBillRelay(defined: d, client: client, debug: debug);

  group('origins', () {
    test('none named: no relay, in either build', () {
      expect(pick(''), isNull);
      expect(pick('   ', debug: true), isNull);
    });

    test('release takes https only', () {
      expect(pick('https://bills.example'), isA<HttpSplitsRelay>());
      for (final bad in ['http://bills.example', 'ftp://bills.example', 'https://', 'bills.example']) {
        expect(() => pick(bad), throwsStateError, reason: bad);
      }
    });

    test('debug also takes http, and still refuses the rest', () {
      expect(pick('http://127.0.0.1:1', debug: true), isA<HttpSplitsRelay>());
      expect(pick('https://bills.example', debug: true), isA<HttpSplitsRelay>());
      for (final bad in ['ftp://bills.example', 'http://', 'bills.example']) {
        expect(() => pick(bad, debug: true), throwsStateError, reason: bad);
      }
    });

    test('release: an upper-case https scheme is still https', () {
      expect(pick('HTTPS://bills.example'), isA<HttpSplitsRelay>());
    });

    test('release: padding around an https origin is trimmed, not refused', () {
      expect(pick('  https://bills.example \n'), isA<HttpSplitsRelay>());
    });

    test('release: padding does not let http through', () {
      expect(() => pick(' http://bills.example '), throwsStateError);
      expect(() => pick('\thttp://127.0.0.1:39300'), throwsStateError);
    });

    test('an origin with a query is refused by the relay itself', () {
      expect(() => pick('https://bills.example/?x=1'), throwsA(isA<SplitsRelayException>()));
    });
  });

  group('over the client, against tools/relay/server.py', () {
    late Process server;
    late int port;
    setUpAll(() async {
      final script = '${Directory.current.path}/../protocol/tools/relay/server.py';
      server = await Process.start('python3', [script, '--port', '0']);
      final bound = Completer<int>();
      for (final s in [server.stdout, server.stderr]) {
        s.transform(utf8.decoder).transform(const LineSplitter()).listen((line) {
          final m = RegExp(r'http://127\.0\.0\.1:(\d+)').firstMatch(line);
          if (m != null && !bound.isCompleted) bound.complete(int.parse(m.group(1)!));
        });
      }
      port = await bound.future.timeout(const Duration(seconds: 10));
    });
    tearDownAll(() => server.kill());

    test('push then fetch', () async {
      final r = pick('http://127.0.0.1:$port', debug: true)!;
      final ch = 'b' * 64;
      // The shortest blobs a relay takes (SPEC §15.5).
      final one = 'one'.padRight(HttpSplitsRelay.minBlobChars, '_');
      final two = 'two'.padRight(HttpSplitsRelay.minBlobChars, '_');
      await r.push(ch, [one, two]);
      expect(await r.fetch(ch), [one, two]);
    });

    test('a refusal is read from the body whatever its status', () async {
      // Not a channel: the relay answers 404 with an error body.
      final r = pick('http://127.0.0.1:$port/nowhere', debug: true)!;
      await expectLater(r.fetch('c' * 64), throwsA(isA<SplitsRelayException>()));
    });

    test('nothing listening: raised, and retryable', () async {
      final dead = await ServerSocket.bind('127.0.0.1', 0);
      final p = dead.port;
      await dead.close();
      final r = pick('http://127.0.0.1:$p', debug: true)!;
      await expectLater(
        r.fetch('d' * 64),
        throwsA(isA<SplitsRelayException>().having((e) => e.isTransient, 'isTransient', isTrue)),
      );
    });
  });
}
