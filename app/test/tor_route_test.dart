// TorRoute against a fake of the native binding. The fake has the
// signatures of the generated functions (lib/src/ffi/splitz_native.dart):
// the constants below fail to compile if the binding's shape changes. It
// refuses what tor_http refuses for scheme, method and body size
// (check_request in native/src/tor.rs) and answers NotStarted before a
// start, as the library does.
import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:splitz_app/src/bills/bill_relay.dart';
import 'package:splitz_app/src/ffi/splitz_native.dart' as native;
import 'package:splitz_app/src/ffi/splitz_native.dart'
    show
        TorErrorExceptionBootstrap,
        TorErrorExceptionConnect,
        TorErrorExceptionHttp,
        TorErrorExceptionNotStarted,
        TorErrorExceptionRefused,
        TorErrorExceptionTooLarge,
        TorHeader,
        TorRequest,
        TorResponse,
        TorStatus;
import 'package:splitz_app/src/retry.dart';
import 'package:splitz_app/src/tor_route.dart';
import 'package:splitz_host/splitz_host.dart' show HttpSplitsRelay;

const TorHttp bindingHttp = native.torHttp;
const TorStart bindingStart = native.torStart;
const TorStatusOf bindingStatus = native.torStatus;

/// The largest request body tor_http sends (`MAX_BODY` in native/src/tor.rs).
const torMaxBody = 16 * 1024 * 1024;

class Sent {
  Sent(this.method, this.url, this.headers, this.body, [this.circuit = '']);
  final String method;
  final String url;
  final List<TorHeader> headers;
  final Uint8List body;
  final String circuit;
}

class FakeTor {
  TorStatus status = TorStatus.off;
  final sent = <Sent>[];
  final starts = <String>[];
  Completer<TorStatus>? startGate;
  Object? startError;
  final answers = <Object>[];

  Future<TorResponse> http(TorRequest r) async {
    final (method, url, headers, body) = (r.method, r.url, r.headers, r.body);
    if (!const ['GET', 'POST', 'PUT', 'DELETE'].contains(method)) {
      throw const TorErrorExceptionRefused(detail: 'method');
    }
    if (!url.startsWith('https://')) {
      throw const TorErrorExceptionRefused(detail: 'https only');
    }
    if (body.length > torMaxBody) throw const TorErrorExceptionTooLarge();
    if (status != TorStatus.ready) throw const TorErrorExceptionNotStarted();
    sent.add(Sent(method, url, headers, body, r.circuit));
    final a = answers.isEmpty ? ok('') : answers.removeAt(0);
    if (a is TorResponse) return a;
    throw a;
  }

  Future<TorStatus> start(String dir) async {
    starts.add(dir);
    status = TorStatus.bootstrapping;
    final gate = startGate;
    final s = gate == null ? TorStatus.ready : await gate.future;
    final e = startError;
    if (e != null) {
      status = TorStatus.failed;
      throw e;
    }
    status = s;
    return s;
  }

  TorRoute route() => TorRoute(
        dataDir: () async => '/data/tor',
        send: http,
        start: start,
        status: () => status,
      );
}

TorResponse ok(String body,
        {int status = 200, List<TorHeader> headers = const []}) =>
    TorResponse(
        status: status,
        headers: headers,
        body: Uint8List.fromList(utf8.encode(body)));

void main() {
  final url = Uri.parse('https://example.org/p?x=1');

  group('circuits', () {
    test('the route uses the host default; an isolated client names its circuit', () async {
      final tor = FakeTor()..status = TorStatus.ready;
      final route = tor.route();
      await route.get(url);
      await route.isolated('/c/a').get(url);
      await route.isolated('/c/b').post(url, body: 'x');
      await route.isolated('/c/a').get(url);
      expect([for (final s in tor.sent) s.circuit], ['', '/c/a', '/c/b', '/c/a']);
    });

    test('the bill relay over Tor gives each channel its own circuit, push and fetch alike', () async {
      final tor = FakeTor()..status = TorStatus.ready;
      final relay = chooseBillRelay(defined: 'https://bills.example', client: tor.route(), debug: false)!;
      // the fake answers every call with an empty body, which the relay cannot
      // parse; the circuit each call went out on is what is checked
      Future<void> attempt(Future<void> Function() f) async {
        try {
          await f();
        } on Object {
          // the answer is not a relay page
        }
      }
      final one = '1' * 64, two = '2' * 64;
      await attempt(() => relay.fetch(one));
      await attempt(() => relay.fetch(two));
      await attempt(() => relay.push(one, ['b' * HttpSplitsRelay.minBlobChars]));
      final byChannel = <String, Set<String>>{};
      for (final s in tor.sent) {
        final channel = Uri.parse(s.url).pathSegments.last;
        (byChannel[channel] ??= {}).add(s.circuit);
      }
      expect(byChannel.keys, containsAll([one, two]));
      expect(byChannel[one], {'/c/$one'});
      expect(byChannel[two], {'/c/$two'});
      expect([for (final s in tor.sent) if (s.circuit == '/c/$one') s.method], containsAll(['GET', 'POST']));
    });

    test('every push body the bill relay builds is one the route carries', () async {
      final tor = FakeTor()..status = TorStatus.ready;
      final route = tor.route();
      final url = Uri.parse('https://bills.example/c/${'1' * 64}');
      // A log of about 39 MB at the blob ceiling: several bodies, each with
      // the longest stamp a push carries.
      final blobs = [
        for (var i = 0; i < 600; i++)
          '${i.toString().padLeft(5, '0')}${'b' * (HttpSplitsRelay.maxBlobChars - 5)}',
      ];
      for (final body in HttpSplitsRelay.pushBodies(blobs)) {
        final batch = (jsonDecode(body) as Map)['blobs'] as List;
        final stamped = jsonEncode({'blobs': batch, 'work': '9' * 20});
        await route.post(url, body: stamped);
      }
      expect(tor.sent, hasLength(greaterThan(2)));
      // One byte past the route's cap is refused, so the check above is live.
      await expectLater(
        route.post(url, body: 'x' * (torMaxBody + 1)),
        throwsA(isA<http.ClientException>().having((e) => e.message, 'message', contains('TooLarge'))),
      );
    });

    test('over a plain client the bill relay sends as before', () async {
      final calls = <Uri>[];
      final plain = MockClient((r) async {
        calls.add(r.url);
        return http.Response('', 200);
      });
      final relay = chooseBillRelay(defined: 'https://bills.example', client: plain, debug: false)!;
      try {
        await relay.fetch('1' * 64);
      } on Object {
        // empty answer
      }
      expect(calls.single.path, '/c/${'1' * 64}');
    });
  });

  test('a GET goes through tor_http and its answer comes back', () async {
    final tor = FakeTor()..status = TorStatus.ready;
    tor.answers.add(ok('{"a":1}', status: 201, headers: const [
      TorHeader(name: 'Content-Type', value: 'application/json'),
      TorHeader(name: 'set-cookie', value: 'a=1'),
      TorHeader(name: 'Set-Cookie', value: 'b=2'),
    ]));
    final r = await tor.route().get(url, headers: {'Accept': 'x/y'});
    expect(r.statusCode, 201);
    expect(r.body, '{"a":1}');
    expect(r.headers['content-type'], 'application/json');
    expect(r.headers['set-cookie'], 'a=1,b=2');
    final s = tor.sent.single;
    expect(s.method, 'GET');
    expect(s.url, url.toString());
    expect(s.headers, contains(const TorHeader(name: 'Accept', value: 'x/y')));
    expect(s.body, isEmpty);
    expect(tor.starts, isEmpty);
  });

  test('a POST carries its body and headers', () async {
    final tor = FakeTor()..status = TorStatus.ready;
    await tor.route().post(url,
        headers: const {'Content-Type': 'application/json'}, body: '{"q":2}');
    final s = tor.sent.single;
    expect(s.method, 'POST');
    expect(utf8.decode(s.body), '{"q":2}');
    expect(s.headers.map((h) => h.name.toLowerCase()), contains('content-type'));
  });

  test('requests made before Tor is ready wait for one start', () async {
    final tor = FakeTor()..startGate = Completer<TorStatus>();
    final route = tor.route();
    final a = route.get(url);
    final b = route.get(url);
    await pumpEventQueue();
    expect(tor.starts, ['/data/tor']);
    expect(tor.sent, isEmpty, reason: 'nothing is sent while Tor starts');
    tor.startGate!.complete(TorStatus.ready);
    await Future.wait([a, b]);
    expect(tor.sent, hasLength(2));
    expect(tor.starts, hasLength(1));
  });

  test('a failed start sends nothing and the next request starts again',
      () async {
    final tor = FakeTor()
      ..startError = const TorErrorExceptionBootstrap(detail: 'timed out');
    final route = tor.route();
    await expectLater(route.get(url), throwsA(isA<http.ClientException>()));
    expect(tor.sent, isEmpty);
    tor.startError = null;
    await route.get(url);
    expect(tor.starts, hasLength(2));
    expect(tor.sent, hasLength(1));
  });

  test('a start that reports a status other than ready is a failure',
      () async {
    final tor = FakeTor()
      ..startGate = (Completer<TorStatus>()..complete(TorStatus.failed));
    await expectLater(
        tor.route().get(url), throwsA(isA<http.ClientException>()));
    expect(tor.sent, isEmpty);
  });

  test('a connect failure is an Exception that callRetrying repeats',
      () async {
    final tor = FakeTor()..status = TorStatus.ready;
    tor.answers.add(const TorErrorExceptionConnect(detail: 'no circuit'));
    final route = tor.route();
    final r = await callRetrying(() => route.get(url), delay: Duration.zero);
    expect(r.statusCode, 200);
    expect(tor.sent, hasLength(2));
  });

  test('connect failures on every call end as a ClientException', () async {
    final tor = FakeTor()..status = TorStatus.ready;
    for (var i = 0; i < connectAttempts; i++) {
      tor.answers.add(const TorErrorExceptionConnect(detail: 'no circuit'));
    }
    final route = tor.route();
    await expectLater(
        callRetrying(() => route.get(url), delay: Duration.zero),
        throwsA(isA<http.ClientException>()));
    expect(tor.sent, hasLength(connectAttempts));
  });

  test('an http failure is a ClientException naming the url', () async {
    final tor = FakeTor()..status = TorStatus.ready;
    tor.answers.add(const TorErrorExceptionHttp(detail: 'reset'));
    await expectLater(
        tor.route().get(url),
        throwsA(isA<http.ClientException>().having((e) => e.uri, 'uri', url)));
  });

  test('an http:// request is an Error that callRetrying does not repeat',
      () async {
    final tor = FakeTor()..status = TorStatus.ready;
    final route = tor.route();
    var calls = 0;
    await expectLater(
        callRetrying(() {
          calls++;
          return route.get(Uri.parse('http://example.org/'));
        }, delay: Duration.zero),
        throwsA(isA<ArgumentError>()));
    expect(calls, 1);
    expect(tor.sent, isEmpty);
  });

  test('a method tor_http does not take is refused, an honest one is sent',
      () async {
    final tor = FakeTor()..status = TorStatus.ready;
    final route = tor.route();
    await expectLater(
        route.send(http.Request('PATCH', url)), throwsA(isA<ArgumentError>()));
    expect(tor.sent, isEmpty);
    await route.send(http.Request('DELETE', url));
    expect(tor.sent.single.method, 'DELETE');
  });

  test('readyHolding keeps starting until Tor is ready', () async {
    var calls = 0;
    var status = TorStatus.off;
    final route = TorRoute(
      dataDir: () async => '/d',
      send: (_) async => ok(''),
      start: (d) async {
        calls++;
        if (calls < 3) {
          throw const TorErrorExceptionBootstrap(detail: 'no network');
        }
        status = TorStatus.ready;
        return status;
      },
      status: () => status,
    );
    await route.readyHolding(delay: Duration.zero);
    expect(calls, 3);
  });

  test('joinHeaders lower-cases names and joins repeats', () {
    expect(
        joinHeaders(const [
          TorHeader(name: 'A', value: '1'),
          TorHeader(name: 'a', value: '2'),
          TorHeader(name: 'B', value: '3'),
        ]),
        {'a': '1,2', 'b': '3'});
  });
}
