// What this device owes on a bill, as BillView decides it and the settle
// screen and the bills list show it (BillView.owesNothing, hasToPay).
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:splitz_app/src/bills/bill_book.dart';
import 'package:splitz_app/src/connect/native.dart';
import 'package:splitz_app/ui/bills.dart';
import 'package:splitz_core/splitz_core.dart' as protocol;
import 'package:splitz_host/splitz_host.dart';

import 'bill_book_test.dart' show seeded;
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
}
