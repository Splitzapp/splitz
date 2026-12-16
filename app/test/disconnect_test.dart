// "Disconnect wallet" asks first, and says so when a send still waits on
// the wallet's answer (BillBook.answersAwaited). Real core and mailbox, the
// test playing the wallet.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:splitz_app/src/bills/bill_book.dart';
import 'package:splitz_app/src/connect/controller.dart';
import 'package:splitz_app/src/connect/mailbox.dart';
import 'package:splitz_app/src/connect/native.dart';
import 'package:splitz_app/src/connect/wallet_handoff.dart';
import 'package:splitz_app/src/ffi/zeconnect_ffi.dart';
import 'package:splitz_app/ui/home.dart';
import 'package:splitz_host/splitz_host.dart';

import 'bill_book_test.dart' show seeded;
import 'bill_ui_test.dart' show settle, tall;
import 'fixtures.dart';
import 'local_mailbox.dart';
import 'test_wallet.dart';

const port = int.fromEnvironment('SPLITZ_DISCONNECT_PORT', defaultValue: 18899);

void main() {
  late LocalMailbox server;
  const now = 1800000000;

  setUpAll(() async {
    loadConnectLibrary();
    const bin = String.fromEnvironment('SPLITZ_MAILBOX_BIN');
    server = await startLocalMailbox(bin, port);
  });
  tearDownAll(() => server.kill());

  /// A book paired with a test wallet.
  Future<(ConnectController, BillBook, TestWallet)> paired() async {
    // The widget binding answers every HTTP request 400; the mailbox is real.
    HttpOverrides.global = null;
    final c = ConnectController(
      route: server.route,
      store: MemorySessionStore(),
      mailbox: Mailbox(server.route),
      clock: () => now,
      pollEvery: const Duration(hours: 1),
    );
    final book = BillBook(storage: InMemoryBillStorage(), secrets: await seeded(5));
    book.attach(c);
    await book.load();
    await c.open();
    await c.startPairing();
    final w = TestWallet(multi: true, now: () => now);
    await w.pair(c.offerText!, () => c.poll());
    await c.confirmCodes();
    expect(c.phase, Phase.paired);
    return (c, book, w);
  }

  Future<String> annOwesBob(BillBook book) async {
    final id = await book.createBill(
        name: 'Dinner', myName: 'Ann', currency: 'USD', people: [('Bob', orchardUa2)]);
    await book.setRate(billId: id, typed: '1391.88');
    await book.addExpense(billId: id, paidBy: 'bob', amount: '10', among: {book.me, 'bob'});
    return id;
  }

  Future<void> home(WidgetTester t, ConnectController c, BillBook book) async {
    await t.pumpWidget(MaterialApp(
        home: Home(
            controller: c,
            book: book,
            handoff: WalletHandoff(platform: HandoffPlatform.none))));
    await settle(t);
    await t.ensureVisible(find.byKey(const Key('disconnect')));
    await t.tap(find.byKey(const Key('disconnect')));
    await t.pumpAndSettle();
  }

  String words(WidgetTester t) =>
      (t.widget(find.byKey(const Key('disconnectWords'))) as Text).data!;

  group('BillBook.answersAwaited', () {
    test('a settle-up out until the wallet answers it', () async {
      final (c, book, w) = await paired();
      final id = await annOwesBob(book);
      expect(book.answersAwaited, isFalse);
      expect(await book.settleUp(id, c), isNull);
      expect(book.answersAwaited, isTrue);
      final req = await w.nextRequest();
      await w.answer(req.requestId, ResultStatus.declined, reason: 'no');
      for (var i = 0; i < 100 && book.answersAwaited; i++) {
        await c.poll();
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(book.answersAwaited, isFalse);
      c.dispose();
    });

    test('a direct payment open until the wallet answers it', () async {
      final (c, book, w) = await paired();
      expect(await book.requestDirectPay(c, const [
        PaymentSpec(address: orchardUa2, amountZat: 150000, label: 'Bob'),
      ]), isNull);
      expect(book.answersAwaited, isTrue);
      final req = await w.nextRequest();
      await w.answer(req.requestId, ResultStatus.notBuilt, reason: 'no funds');
      for (var i = 0; i < 100 && book.answersAwaited; i++) {
        await c.poll();
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(book.answersAwaited, isFalse);
      c.dispose();
    });
  });

  testWidgets('nothing out: asks first, and Cancel keeps the pairing', (t) async {
    tall(t);
    final (c, book, _) = (await t.runAsync(paired))!;
    await home(t, c, book);
    expect(words(t), startsWith('Splitz forgets this pairing'));
    await t.tap(find.text('Cancel'));
    await t.pumpAndSettle();
    expect(c.phase, Phase.paired);
    c.dispose();
  });

  testWidgets('a settle-up out: the words say its answer is lost; Disconnect '
      'disconnects', (t) async {
    tall(t);
    late ConnectController c;
    late BillBook book;
    await t.runAsync(() async {
      final (c0, b0, _) = await paired();
      (c, book) = (c0, b0);
      final id = await annOwesBob(book);
      expect(await book.settleUp(id, c), isNull);
    });
    await home(t, c, book);
    expect(words(t), startsWith('A payment from Splitz is still waiting'));
    await t.tap(find.byKey(const Key('disconnectYes')));
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 200)));
    await settle(t);
    expect(c.phase, Phase.unpaired);
    c.dispose();
  });
}
