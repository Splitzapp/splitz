// Home lists a kept direct payment with no wallet paired: what the bill
// book loads reaches the screen.
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:splitz_app/src/bills/bill_book.dart';
import 'package:splitz_app/src/bills/direct_pays.dart';
import 'package:splitz_app/src/connect/controller.dart';
import 'package:splitz_app/src/ffi/zeconnect_ffi.dart';
import 'package:splitz_host/splitz_host.dart' show InMemoryBillStorage;

import 'bill_book_test.dart' show seeded;
import 'bill_ui_test.dart' show settle, tall, unpaired;
import 'fixtures.dart';
import 'home_test.dart' show app;

void main() {
  const specs = [
    PaymentSpec(address: orchardUa2, amountZat: 150000, label: 'Bob'),
    PaymentSpec(address: orchardUa4, amountZat: 250000, label: null),
  ];
  final txid = Uint8List.fromList(List.generate(32, (i) => 0xb0 + (i % 16)));

  testWidgets('with no wallet paired, home lists a kept direct payment',
      (t) async {
    tall(t);
    final kept = DirectPay(
      id: '5a' * 16,
      at: 1800000000,
      payments: specs,
      state: RequestPhase.broadcast,
      txid: hexOf(txid),
    );
    final c = unpaired();
    late BillBook book;
    await t.runAsync(() async {
      final store = InMemoryBillStorage();
      await store.write('direct_pay/${kept.id}', kept.encode());
      book = BillBook(storage: store, secrets: await seeded(4));
      book.attach(c);
      await book.load();
      await c.restore();
    });
    await t.pumpWidget(app(book, c));
    await settle(t);
    expect(c.phase, Phase.unpaired);
    expect(find.byKey(Key('request-${kept.id}')), findsOneWidget);
    expect(find.byKey(const Key('state-broadcast')), findsOneWidget);
    expect(find.text('Direct payments'), findsOneWidget);
  });


  testWidgets('a request never answered before the disconnect reads No answer',
      (t) async {
    tall(t);
    final kept = DirectPay(
      id: '6b' * 16,
      at: 1800000000,
      payments: specs,
      session: 'an-ended-pairing',
    );
    final c = unpaired();
    late BillBook book;
    await t.runAsync(() async {
      final store = InMemoryBillStorage();
      await store.write('direct_pay/${kept.id}', kept.encode());
      book = BillBook(storage: store, secrets: await seeded(4));
      book.attach(c);
      await book.load();
      await c.restore();
    });
    await t.pumpWidget(app(book, c));
    await settle(t);
    expect(find.byKey(const Key('state-unanswered')), findsOneWidget);
    expect(find.text('No answer'), findsOneWidget);
    expect(find.byKey(const Key('state-waiting')), findsNothing);
  });
}
