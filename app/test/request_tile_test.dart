// A request on the home screen is one row: icon, status word, payee, amount,
// date. The status sentence, request code, the wallet's reason, the txid and
// "Try again" open on a tap.

import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:splitz_app/src/connect/controller.dart';
import 'package:splitz_app/src/ffi/zeconnect_ffi.dart';
import 'package:splitz_app/ui/home.dart';

import 'bill_ui_test.dart' show textOf, unpaired, visibleText;
import 'fixtures.dart';

Uint8List bytes(int b) => Uint8List.fromList(List.filled(32, b));

Future<void> show(WidgetTester t, TrackedRequest r) => t.pumpWidget(
  MaterialApp(
    home: Scaffold(
      body: RequestTile(request: r, controller: unpaired()),
    ),
  ),
);

Future<void> open(WidgetTester t, TrackedRequest r) async {
  await t.tap(find.byKey(Key('request-${hexOf(r.id)}')));
  await t.pumpAndSettle();
}

void main() {
  test('totalZat: payments summed, a swap its zat, a restored one null', () {
    expect(
      TrackedRequest(bytes(1), const [
        PaymentSpec(address: orchardUa2, amountZat: 100000, label: null),
        PaymentSpec(address: orchardUa4, amountZat: 250000, label: 'Bo'),
      ]).totalZat,
      350000,
    );
    expect(
      TrackedRequest(
        bytes(2),
        const [],
        swap: const SwapPaymentSpec(
          zat: 42,
          asset: 'eip155:8453/erc20:0x833589fcd6edb6e08f4c7c32d4f71b54bda02913',
          recipient: '0xabc',
          label: 'x', expires: 0
        ),
      ).totalZat,
      42,
    );
    expect(TrackedRequest(bytes(3), const []).totalZat, isNull);
  });

  testWidgets('a sent request is one row; its details open on a tap', (
    t,
  ) async {
    final r =
        TrackedRequest(bytes(7), const [
            PaymentSpec(address: orchardUa2, amountZat: 100000, label: 'Ana'),
          ])
          ..state = RequestPhase.broadcast
          ..txid = bytes(0x51)
          ..reason = 'paid'
          ..code = '7KQ3'
          ..sentAt = DateTime(2026, 11, 24, 19, 27);
    await show(t, r);
    expect(visibleText(t), ['Sent', 'Ana', '0.001 ZEC', 'Nov 24, 19:27']);
    expect(find.byKey(const Key('txid')), findsNothing);

    await open(t, r);
    expect(textOf(t, const Key('detail-broadcast')), 'Sent by the wallet.');
    expect(find.byKey(Key('code-${hexOf(r.id)}')), findsNothing);
    expect(find.textContaining('7KQ3'), findsNothing,
        reason: 'the request code is not shown');
    expect(find.textContaining('code'), findsNothing);
    expect(textOf(t, const Key('reason')), 'paid');
    expect(find.text('txid ${hexOf(bytes(0x51))}'), findsOneWidget);
    expect(find.text('0.001 ZEC → $orchardUa2'), findsOneWidget);
  });

  testWidgets('a swap request\'s details name the recipient as the wallet pays it', (t) async {
    final r = TrackedRequest(
      bytes(9),
      const [],
      swap: const SwapPaymentSpec(
        zat: 100000,
        asset: 'near:mainnet/nep141:17208628f84f5d6ad33f0da3bbbeb27ffcb398eac501a31bd6ad2011e36133a1',
        recipient: 'alice%5Fbob.near',
        label: 'Bo', expires: 0
      ),
    )..state = RequestPhase.waiting;
    await show(t, r);
    await open(t, r);
    expect(find.text('0.001 ZEC → USDC on NEAR, alice_bob.near'), findsOneWidget);
  });

  testWidgets('two payees: the total, the first payee and +1', (t) async {
    final r = TrackedRequest(bytes(8), const [
      PaymentSpec(address: orchardUa2, amountZat: 150000, label: null),
      PaymentSpec(address: orchardUa4, amountZat: 250000, label: 'Bo'),
    ])..state = RequestPhase.waiting;
    await show(t, r);
    final row = visibleText(t);
    expect(row.first, 'Waiting');
    expect(row[1], endsWith(' +1'));
    expect(row[1], isNot(orchardUa2));
    expect(row[2], '0.004 ZEC');
    expect(row, hasLength(3), reason: 'no date: sentAt unset');
  });

  testWidgets('a restored request shows only its status word', (t) async {
    final r = TrackedRequest(bytes(9), const [])..state = RequestPhase.waiting;
    await show(t, r);
    expect(visibleText(t), ['Waiting']);
  });

  testWidgets('not sent: no button on the row, Try again in the details', (
    t,
  ) async {
    final r = TrackedRequest(bytes(10), const [
      PaymentSpec(address: orchardUa4, amountZat: 1, label: 'Bo'),
    ])..state = RequestPhase.sendFailed;
    await show(t, r);
    expect(textOf(t, const Key('state-sendFailed')), 'Not sent');
    expect(find.byKey(const Key('retry')), findsNothing);
    await open(t, r);
    expect(find.byKey(const Key('retry')), findsOneWidget);
    expect(
      textOf(t, const Key('detail-sendFailed')),
      'Not sent — could not reach the mailbox.',
    );
  });

  test('every phase has its own word, at most two words long', () {
    final words = [for (final p in RequestPhase.values) requestStatusWord(p).$1];
    expect(words.toSet(), hasLength(RequestPhase.values.length));
    for (final w in words) {
      expect(w.split(' ').length, lessThanOrEqualTo(2), reason: w);
    }
  });
}
