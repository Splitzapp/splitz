// A call that gets no answer within 15 s is made once more on a fresh
// connection; a second timeout fails it with status 0, 30 s in.
import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:splitz_app/src/bills/prices.dart';
import 'package:splitz_host/splitz_host.dart' show ZecPriceException;
import 'package:splitz_app/src/connect/mailbox.dart';
import 'package:splitz_app/src/ffi/zeconnect_ffi.dart' show MailboxRoute;

/// Calls listed in [answer] (1-based) answer 200 with `{}` at once; every
/// other call never answers. Counts calls.
class SilentClient extends http.BaseClient {
  SilentClient([this.answer = const {}]);
  final Set<int> answer;
  int calls = 0;
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    calls++;
    if (answer.contains(calls)) {
      return Future.value(http.StreamedResponse(Stream.value('{}'.codeUnits), 200));
    }
    return Completer<http.StreamedResponse>().future;
  }
}

Future<void> Function() callFor(String verb, http.Client c) {
  // The first call of a mailbox operation fetches the gateway's keys
  // (CONNECT §3.1); it times out the same way.
  final mb = Mailbox(MailboxRoute(relay: 'http://127.0.0.1:1', ohttpRelay: 'http://127.0.0.1:1/', keysHash: Uint8List(32)), client: c);
  final id = Uint8List.fromList(List<int>.filled(16, 1));
  return switch (verb) {
    'PUT' => () => mb.put(id, Uint8List(frameLen)),
    'GET' => () => mb.get(id),
    'DELETE' => () => mb.delete(id),
    _ => () => httpJsonGet(c)(Uri.parse('http://127.0.0.1:1/p')),
  };
}

void main() {
  for (final verb in ['PUT', 'GET', 'DELETE', 'price']) {
    testWidgets('$verb: two timeouts fail at 30 s after two calls, never a third', (t) async {
      final c = SilentClient();
      Object? err;
      unawaited(callFor(verb, c)().then((_) {}, onError: (Object e) => err = e));
      await t.pump(const Duration(seconds: 15, milliseconds: 400));
      expect(c.calls, 2, reason: 'the first timeout is tried again');
      expect(err, isNull);
      await t.pump(const Duration(seconds: 15));
      expect(err, verb == 'price' ? isA<ZecPriceException>() : isA<MailboxException>().having((e) => e.status, 'status', 0).having((e) => e.cause, 'cause', 'no answer in 15 s'));
      await t.pump(const Duration(seconds: 60));
      expect(c.calls, 2);
    });
  }

  testWidgets('a call answered after one timeout succeeds', (t) async {
    final c = SilentClient({2});
    Object? err;
    var done = false;
    unawaited(callFor('price', c)().then((_) => done = true, onError: (Object e) => err = e));
    await t.pump(const Duration(seconds: 16));
    expect(err, isNull);
    expect(done, isTrue);
    expect(c.calls, 2);
  });
}
