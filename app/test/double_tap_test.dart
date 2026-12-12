// A second tap on an action button while the first is in flight writes
// nothing more and sends nothing more.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:splitz_app/src/bills/bill_book.dart';
import 'package:splitz_app/src/connect/controller.dart';
import 'package:splitz_app/src/connect/mailbox.dart';
import 'package:splitz_app/src/connect/native.dart';
import 'package:splitz_app/ui/bills.dart';
import 'package:splitz_app/ui/home.dart';
import 'package:splitz_host/splitz_host.dart';

import 'bill_book_test.dart' show seeded;
import 'bill_ui_test.dart' show settle, tall, unpaired;
import 'fixtures.dart';
import 'test_wallet.dart';
import 'fault_mailbox.dart';
import 'local_mailbox.dart';

const port = int.fromEnvironment('SPLITZ_DOUBLE_TAP_PORT', defaultValue: 18821);

Future<(BillBook, String)> aBill() async {
  final book = BillBook(storage: InMemoryBillStorage(), secrets: await seeded());
  await book.load();
  final id = await book.createBill(
    name: 'Dinner',
    myName: 'Ann',
    currency: 'USD',
    people: [('Bob', orchardUa2)],
  );
  await book.setRate(billId: id, typed: '1391.88');
  return (book, id);
}

void main() {
  for (final taps in [1, 2]) {
    testWidgets('Add expense tapped $taps time(s) records one expense', (t) async {
      tall(t);
      final (book, id) = (await t.runAsync(aBill))!;
      await t.pumpWidget(MaterialApp(
          home: BillScreen(book: book, controller: unpaired(), billId: id)));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const Key('openAddExpense')));
      await t.pumpAndSettle();
      await t.enterText(find.byKey(const Key('expenseAmount')), '10');
      for (var i = 0; i < taps; i++) {
        await t.tap(find.byKey(const Key('addExpense')));
      }
      await settle(t);
      final n = book.view(id)!.bill.expenses.length;
      expect(n, 1);
    });

    testWidgets('Create bill tapped $taps time(s) creates one bill', (t) async {
      tall(t);
      final book = BillBook(
          storage: InMemoryBillStorage(),
          secrets: (await t.runAsync(seeded))!);
      await t.runAsync(book.load);
      await t.pumpWidget(MaterialApp(home: NewBillScreen(book: book)));
      await t.enterText(find.byKey(const Key('billName')), 'Dinner');
      await t.enterText(find.byKey(const Key('myName')), 'Ann');
      await t.enterText(find.byKey(const Key('personName0')), 'Bob');
      await t.enterText(find.byKey(const Key('personAddress0')), orchardUa2);
      for (var i = 0; i < taps; i++) {
        await t.tap(find.byKey(const Key('createBill')));
      }
      await settle(t);
      expect(book.bills.length, 1);
    });
  }

  for (final taps in [1, 2]) {
    testWidgets('New bill from the list, Create tapped $taps time(s): the list is still there', (t) async {
      tall(t);
      final book = BillBook(
          storage: InMemoryBillStorage(),
          secrets: (await t.runAsync(seeded))!);
      await t.runAsync(book.load);
      await t.pumpWidget(MaterialApp(
          home: Scaffold(body: BillsPanel(book: book, controller: unpaired()))));
      await t.tap(find.byKey(const Key('newBill')));
      await t.pumpAndSettle();
      await t.enterText(find.byKey(const Key('billName')), 'Dinner');
      await t.enterText(find.byKey(const Key('myName')), 'Ann');
      await t.enterText(find.byKey(const Key('personName0')), 'Bob');
      await t.enterText(find.byKey(const Key('personAddress0')), orchardUa2);
      for (var i = 0; i < taps; i++) {
        await t.tap(find.byKey(const Key('createBill')));
      }
      await settle(t);
      final listShown = find.byKey(const Key('newBill')).evaluate().length;
      expect(listShown, 1);
    });
  }

  for (final taps in [1, 2]) {
    testWidgets('Record it (cash) tapped $taps time(s) records one payment', (t) async {
      tall(t);
      final (book, id) = (await t.runAsync(aBill))!;
      await t.pumpWidget(MaterialApp(
          home: SettleScreen(book: book, controller: unpaired(), billId: id)));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const Key('openReceived')));
      await t.pumpAndSettle();
      await t.enterText(find.byKey(const Key('receivedAmount')), '5');
      await t.tap(find.byKey(const Key('receivedHow-cash')));
      await t.pumpAndSettle();
      for (var i = 0; i < taps; i++) {
        await t.tap(find.byKey(const Key('recordReceived')));
      }
      await settle(t);
      final n = book.view(id)!.bill.payments.length;
      expect(n, 1);
    });
  }

  group('paired', () {
    late LocalMailbox server;
    setUpAll(() async {
      loadConnectLibrary();
      const bin = String.fromEnvironment('SPLITZ_MAILBOX_BIN');
      server = await startLocalMailbox(bin, port);
    });
    tearDownAll(() => server.kill());


    test('a second startPairing while one starts sends one offer; cancel then start works', () async {
      HttpOverrides.global = null;
      const now = 1800000000;
      final client = FaultMailbox(server.route);
      final c = ConnectController(
        route: server.route,
        store: MemorySessionStore(),
        mailbox: client,
        clock: () => now,
        pollEvery: const Duration(hours: 1),
      );
      await c.open();
      final first = c.startPairing();
      final second = c.startPairing();
      await Future.wait([first, second]);
      expect(c.error, isNull);
      expect(client.puts.length, 1, reason: 'two offers stored');
      expect(c.phase, Phase.offering);
      final offer = c.offerText;
      await c.startPairing(); // offered: does nothing
      expect(c.offerText, offer);
      c.cancelPairing();
      expect(c.phase, Phase.unpaired);
      await c.startPairing();
      expect(c.phase, Phase.offering);
      expect(c.offerText, isNot(offer));
      final w = TestWallet(multi: true, now: () => now);
      await w.pair(c.offerText!, () => c.poll());
      await c.confirmCodes();
      expect(c.phase, Phase.paired);
      c.dispose();
    });

    for (final taps in [1, 2]) {
      testWidgets('Direct pay tapped $taps time(s) sends one request', (t) async {
        HttpOverrides.global = null;
        tall(t);
        const now = 1800000000;
        late ConnectController c;
        late BillBook book;
        final storage = InMemoryBillStorage();
        await t.runAsync(() async {
          c = ConnectController(
            route: server.route,
            store: MemorySessionStore(),
            mailbox: Mailbox(server.route),
            clock: () => now,
            pollEvery: const Duration(hours: 1),
          );
          book = BillBook(storage: storage, secrets: await seeded(5));
          book.attach(c);
          await book.load();
          await c.open();
          await c.startPairing();
          final w = TestWallet(multi: true, maxPayments: 5, now: () => now);
          await w.pair(c.offerText!, () => c.poll());
          await c.confirmCodes();
        });
        await t.pumpWidget(MaterialApp(
            home: Scaffold(body: DirectPayPanel(controller: c, book: book))));
        await t.enterText(find.byKey(const Key('address0')), orchardUa2);
        await t.enterText(find.byKey(const Key('amount0')), '0.5');
        for (var i = 0; i < taps; i++) {
          await t.tap(find.byKey(const Key('request')));
        }
        await settle(t);
        final n = c.requests.length;
        final kept = book.directPays;
        final stored = await t.runAsync(() => storage.keys('direct_pay/'));
        c.dispose();
        expect(n, 1);
        expect(kept, hasLength(1), reason: 'one request kept as a direct payment');
        expect([for (final p in kept.single.payments) (p.address, p.amountZat)],
            [(orchardUa2, 50000000)]);
        expect(stored, hasLength(1));
      });
    }

    /// A paired controller over the local mailbox, with the direct pay
    /// panel on screen.
    Future<ConnectController> pairedPanel(WidgetTester t) async {
      HttpOverrides.global = null;
      tall(t);
      const now = 1800000000;
      late ConnectController c;
      await t.runAsync(() async {
        c = ConnectController(
          route: server.route,
          store: MemorySessionStore(),
          mailbox: Mailbox(server.route),
          clock: () => now,
          pollEvery: const Duration(hours: 1),
        );
        await c.open();
        await c.startPairing();
        final w = TestWallet(multi: true, maxPayments: 5, now: () => now);
        await w.pair(c.offerText!, () => c.poll());
        await c.confirmCodes();
      });
      await t.pumpWidget(MaterialApp(
          home: Scaffold(body: DirectPayPanel(controller: c))));
      return c;
    }

    String fieldText(WidgetTester t, String key) =>
        t.widget<TextField>(find.byKey(Key(key))).controller!.text;

    testWidgets('a request that went out empties the form; a later tap sends nothing', (t) async {
      final c = await pairedPanel(t);
      await t.enterText(find.byKey(const Key('address0')), orchardUa2);
      await t.enterText(find.byKey(const Key('amount0')), '0.5');
      await t.tap(find.byKey(const Key('request')));
      await settle(t);
      expect(c.requests.length, 1);
      expect(fieldText(t, 'address0'), '');
      expect(fieldText(t, 'amount0'), '');
      // The tap after the first send completed: the case a double tap
      // spread over two frames, or a second tap a moment later, reaches.
      await t.tap(find.byKey(const Key('request')));
      await settle(t);
      final n = c.requests.length;
      final refusal = t.widget<Text>(find.byKey(const Key('refusal'))).data;
      c.dispose();
      expect(n, 1);
      expect(refusal, 'Payee 1 has no address.');
    });

    testWidgets('two payees sent: back to one empty row', (t) async {
      final c = await pairedPanel(t);
      await t.enterText(find.byKey(const Key('address0')), orchardUa2);
      await t.enterText(find.byKey(const Key('amount0')), '0.5');
      await t.tap(find.byKey(const Key('addPayee')));
      await t.pump();
      await t.enterText(find.byKey(const Key('address1')), sapling4);
      await t.enterText(find.byKey(const Key('amount1')), '0.25');
      await t.tap(find.byKey(const Key('request')));
      await settle(t);
      final n = c.requests.length;
      final payments = c.requests.single.payments.length;
      c.dispose();
      expect(n, 1);
      expect(payments, 2);
      expect(find.byKey(const Key('address1')), findsNothing);
      expect(fieldText(t, 'address0'), '');
    });

    testWidgets('a refused request keeps the form for correction', (t) async {
      final c = await pairedPanel(t);
      await t.enterText(find.byKey(const Key('address0')), transparent7);
      await t.enterText(find.byKey(const Key('amount0')), '0.5');
      await t.tap(find.byKey(const Key('request')));
      await settle(t);
      final n = c.requests.length;
      c.dispose();
      expect(n, 0);
      expect(find.byKey(const Key('refusal')), findsOneWidget);
      expect(fieldText(t, 'address0'), transparent7);
      expect(fieldText(t, 'amount0'), '0.5');
    });

    testWidgets('the same payment typed again is a second request', (t) async {
      final c = await pairedPanel(t);
      for (var i = 0; i < 2; i++) {
        await t.enterText(find.byKey(const Key('address0')), orchardUa2);
        await t.enterText(find.byKey(const Key('amount0')), '0.5');
        await t.tap(find.byKey(const Key('request')));
        await settle(t);
      }
      final n = c.requests.length;
      c.dispose();
      expect(n, 2);
    });
  });
}
