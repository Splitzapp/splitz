// Every error the connect binding can raise has words of its own: none
// reaches the person as a class name.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:splitz_app/src/connect/controller.dart';
import 'package:splitz_app/src/ffi/zeconnect_ffi.dart';

const fallback = 'Something went wrong';

final every = <ConnectErrorException>[
  const ConnectErrorExceptionMalformed(detail: 'd'),
  const ConnectErrorExceptionCrypto(),
  const ConnectErrorExceptionBadKey(),
  const ConnectErrorExceptionCommitMismatch(),
  const ConnectErrorExceptionExpired(),
  const ConnectErrorExceptionTooLarge(),
  const ConnectErrorExceptionAmount(detail: 'd'),
  const ConnectErrorExceptionState(detail: 'too many pending requests'),
  const ConnectErrorExceptionRevoked(),
  const ConnectErrorExceptionNotShielded(),
  const ConnectErrorExceptionWrongNetwork(),
  const ConnectErrorExceptionMultiRecipientUnsupported(),
  const ConnectErrorExceptionUnknownRequest(),
  const ConnectErrorExceptionWrongDirection(),
  const ConnectErrorExceptionOrchardNeedsNu63(),
  const ConnectErrorExceptionLabel(detail: 'd'),
  const ConnectErrorExceptionQueriesUnsupported(),
  const ConnectErrorExceptionUnknownQuery(),
  const ConnectErrorExceptionTooManyPayments(max: 3),
  const ConnectErrorExceptionSwapsUnsupported(),
  const ConnectErrorExceptionSwap(detail: 'd'),
  const ConnectErrorExceptionAccessUnsupported(),
  const ConnectErrorExceptionAccess(detail: 'd'),
  const ConnectErrorExceptionLifecycleUnsupported(),
  const ConnectErrorExceptionMemo(detail: 'd'),
];

void main() {
  test('every connect error has its own words, with no class name in them', () {
    for (final e in every) {
      final words = describeConnectError(e);
      expect(words, isNot(startsWith(fallback)), reason: '${e.runtimeType}');
      expect(words, isNot(contains('ConnectErrorException')), reason: '${e.runtimeType}');
    }
  });

  test('the list above names every variant the binding declares', () {
    final source = File('lib/src/ffi/zeconnect_ffi.dart').readAsStringSync();
    final declared = RegExp(r'final class (ConnectErrorException\w+) extends ConnectErrorException')
        .allMatches(source)
        .map((m) => m.group(1)!)
        .toSet();
    expect(declared, hasLength(greaterThan(10)), reason: 'the scan found no variants');
    expect(every.map((e) => e.runtimeType.toString()).toSet(), declared);
  });

  test('anything else still falls back', () {
    expect(describeConnectError(StateError('x')), startsWith(fallback));
  });
}
