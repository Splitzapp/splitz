// TorRoute and tor_http through the real native library (tool/test.sh sets
// SPLITZ_LIBRARY), with no network: every request here is one the library
// refuses before Tor is used, or one sent before Tor started. A fake cannot
// show that the binding carries a request body across the boundary; this
// does.
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:splitz_app/src/connect/native.dart';
import 'package:splitz_app/src/ffi/splitz_native.dart';
import 'package:splitz_app/src/tor_route.dart';

void main() {
  setUpAll(loadConnectLibrary);

  Future<Object?> call(String method, String url, Uint8List body, [List<TorHeader> headers = const []]) async {
    try {
      await torHttp(TorRequest(method: method, url: url, headers: headers, body: body, circuit: ''));
      return null;
    } catch (e) {
      return e;
    }
  }

  test('requests cross the binding and meet the native rules', () async {
    for (final body in [Uint8List(0), Uint8List.fromList([1, 2, 3]), Uint8List(70000)]) {
      expect(await call('GET', 'http://example.org/', body),
          isA<TorErrorExceptionRefused>().having((e) => e.detail, 'detail', 'https only'), reason: '${body.length}');
      expect(await call('PATCH', 'https://example.org/', body),
          isA<TorErrorExceptionRefused>().having((e) => e.detail, 'detail', 'method'));
      expect(await call('GET', 'https://example.org/', body, const [TorHeader(name: 'Host', value: 'x')]),
          isA<TorErrorExceptionRefused>().having((e) => e.detail, 'detail', 'header'));
    }
    // honest shape: passes the checks, then finds Tor not started
    expect(torIsOff(), isTrue);
    expect(await call('POST', 'https://example.org/p', Uint8List.fromList([7])), isA<TorErrorExceptionNotStarted>());
  });

  test('TorRoute maps a refusal to ArgumentError through the real library', () async {
    final route = TorRoute(dataDir: () async => '/nonexistent', start: (_) async => TorStatus.ready, status: () => TorStatus.ready);
    await expectLater(route.get(Uri.parse('http://example.org/')), throwsArgumentError);
    // not started for real: a ClientException, which callRetrying repeats
    await expectLater(route.post(Uri.parse('https://example.org/'), body: 'x'), throwsA(isA<http.ClientException>()));
  });
}

bool torIsOff() => torStatus() == TorStatus.off;
