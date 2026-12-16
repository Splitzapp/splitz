// What this device owes on a bill, as BillView decides it and the settle
// screen and the bills list show it (BillView.owesNothing, hasToPay).
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:splitz_app/src/bills/bill_book.dart';
import 'package:splitz_app/src/connect/native.dart';
import 'package:splitz_app/ui/bills.dart';
import 'package:splitz_core/host.dart' as splitz;
import 'package:splitz_core/splitz_core.dart' as protocol;
import 'package:splitz_host/splitz_host.dart';

import 'bill_book_test.dart' show AddedPerson, seeded;
import 'bill_ui_test.dart' show settle, tall, unpaired;
import 'fixtures.dart';

const _usdc = protocol.Payout(
  type: 'swap',
  asset: 'USDC',
  chain: 'base',
  address: '0x1111111111111111111111111111111111111111',
);

/// Ann and Bob share a 91 USD expense at 100 USD per ZEC. Bob is paid by
/// [payout] (none when null). When [annPays], Ann paid and Bob owes her;
/// otherwise Bob paid and Ann owes him. Closed when [close].
Future<(BillBook, String)> _bill(
  WidgetTester t, {
  protocol.Payout? payout,
  bool annPays = false,
  bool close = true,
}) async {
  tall(t);
  final book = BillBook(
    storage: InMemoryBillStorage(),
    secrets: await t.runAsync(seeded) as SecretStore,
  );
  await t.runAsync(book.load);
  late String id;
  await t.runAsync(() async {
    id = await book.createBill(
        name: 'Trip', myName: 'Ann', currency: 'USD', people: const []);
    final bob = await book.addPerson(billId: id, name: 'Bob', payout: payout);
    await book.setRate(billId: id, typed: '100');
    await book.addExpense(
        billId: id,
        paidBy: annPays ? book.me : bob,
        amount: '91',
        among: {book.me, bob});
    if (close) await book.close(id);
  });
  return (book, id);
}

Future<void> _settleScreen(WidgetTester t, BillBook book, String id) async {
  await t.pumpWidget(MaterialApp(
      home: SettleScreen(book: book, controller: unpaired(), billId: id)));
  await settle(t);
}

Future<void> _list(WidgetTester t, BillBook book) async {
  await t.pumpWidget(MaterialApp(
      home: Scaffold(body: BillsPanel(book: book, controller: unpaired()))));
  await settle(t);
}

void main() {
  setUpAll(loadConnectLibrary);

  testWidgets('a payee with no payout: Ann owes and the screen does not say '
      'she owes nothing', (t) async {
    final (book, id) = await _bill(t);
    final v = book.view(id)!;
    expect(v.unpayable, isNotEmpty);
    expect(v.hasToPay, isFalse);
    expect(v.owesNothing, isFalse);
    await _settleScreen(t, book, id);
    expect(find.byKey(const Key('owesNothing')), findsNothing);
    expect(find.byKey(const Key('unpayable0')), findsOneWidget);
    await _list(t, book);
    expect(find.byKey(Key('settleBill-$id')), findsNothing,
        reason: 'nothing Settle up can pay');
  });

  for (final (name, payout, row) in [
    ('a Zcash address', const protocol.Payout(type: 'zec', address: orchardUa2), 'toPay0'),
    ('USDC by a swap', _usdc, 'swapTo0'),
    ('cash', const protocol.Payout(type: 'cash'), 'cashTo0'),
  ]) {
    testWidgets('a payee paid by $name: Ann owes, and the closed bill reads '
        'ready to settle', (t) async {
      final (book, id) = await _bill(t, payout: payout);
      final v = book.view(id)!;
      expect(v.hasToPay, isTrue);
      expect(v.owesNothing, isFalse);
      await _settleScreen(t, book, id);
      expect(find.byKey(const Key('owesNothing')), findsNothing);
      expect(find.byKey(Key(row)), findsOneWidget);
      await _list(t, book);
      expect(find.byKey(Key('settleBill-$id')), findsOneWidget);
      expect(find.textContaining('ready to settle'), findsOneWidget);
    });
  }

  testWidgets('a bill still open does not read ready to settle', (t) async {
    final (book, id) =
        await _bill(t, payout: const protocol.Payout(type: 'cash'), close: false);
    expect(book.view(id)!.hasToPay, isTrue);
    await _list(t, book);
    expect(find.byKey(Key('settleBill-$id')), findsNothing);
  });

  testWidgets('Ann paid and is owed: she owes nothing, and it says so',
      (t) async {
    final (book, id) = await _bill(
        t, payout: const protocol.Payout(type: 'cash'), annPays: true);
    final v = book.view(id)!;
    expect(v.hasToPay, isFalse);
    expect(v.owesNothing, isTrue);
    await _settleScreen(t, book, id);
    expect(find.byKey(const Key('owesNothing')), findsOneWidget);
    await _list(t, book);
    expect(find.byKey(Key('settleBill-$id')), findsNothing);
  });

  group('"Paid outside" names the close only to the creator', () {
    /// Bob's bill, open, read by [creator] or by Dee's device, which joined
    /// it; Ann, added by hand, owes.
    Future<(BillBook, String)> openBill(WidgetTester t, {required bool creator}) async {
      tall(t);
      final storage = InMemoryBillStorage();
      final bob = BillBook(
          storage: storage, secrets: await t.runAsync(seeded) as SecretStore);
      await t.runAsync(bob.load);
      late String id;
      late BillBook dee;
      await t.runAsync(() async {
        id = await bob.createBill(
            name: 'Lunch', myName: 'Bob', currency: 'USD', people: const [('Ann', orchardUa2)]);
        await bob.setRate(billId: id, typed: '100');
        await bob.addExpense(
            billId: id, paidBy: bob.me, amount: '10', among: {bob.me, 'ann'});
        dee = BillBook(storage: storage, secrets: await seeded(3));
        await dee.load();
        await BillStore(storage).merge(id, [
          splitz.joinBill(host: AddedPerson(dee.me), name: 'Dee'),
        ]);
        await dee.refresh();
      });
      final book = creator ? bob : dee;
      await t.pumpWidget(MaterialApp(
          home: ReceivedScreen(book: book, controller: unpaired(), billId: id)));
      await settle(t);
      return (book, id);
    }

    testWidgets('the creator of an open bill closes it and records', (t) async {
      final (book, id) = await openBill(t, creator: true);
      expect(book.view(id)!.closed, isFalse);
      expect(find.text('Close bill and record it'), findsOneWidget);
    });

    testWidgets('anyone else reads "Record it", and the open bill refuses it',
        (t) async {
      final (book, id) = await openBill(t, creator: false);
      final v = book.view(id)!;
      expect((v.closed, v.iCreated), (false, false));
      expect(v.canRecordFrom, contains('ann'));
      expect(find.text('Close bill and record it'), findsNothing);
      expect(find.text('Record it'), findsOneWidget);
      await t.enterText(find.byKey(const Key('receivedAmount')), '5');
      await t.tap(find.byKey(const Key('recordReceived')));
      await settle(t);
      expect(find.byKey(const Key('billRefusal')), findsOneWidget);
      expect(book.view(id)!.payments, isEmpty);
    });

    testWidgets('on a closed bill everyone reads "Record it"', (t) async {
      final (book, id) = await openBill(t, creator: true);
      await t.runAsync(() => book.close(id));
      await settle(t);
      expect(book.view(id)!.closed, isTrue);
      expect(find.text('Record it'), findsOneWidget);
    });
  });
}
