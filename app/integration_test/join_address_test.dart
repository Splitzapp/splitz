// On a simulator or emulator: Bob joins a bill without an address, sees that
// nobody can pay him, and sets one from his own name on the bill. The host
// suite runs the same route (test/join_scan_test.dart); this runs it on the
// device's own keyboard, dialogs and libraries.
//
//   flutter test integration_test/join_address_test.dart -d <device>
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:splitz_app/src/bills/bill_book.dart';
import 'package:splitz_app/src/connect/controller.dart';
import 'package:splitz_app/src/connect/native.dart';
import 'package:splitz_app/src/ffi/zeconnect_ffi.dart';
import 'package:splitz_app/ui/bills.dart';
import 'package:splitz_app/ui/sharing.dart';
import 'package:splitz_host/splitz_host.dart';

import '../test/fixtures.dart' show orchardUa4, sapling4;
import 'pair_settle_test.dart' show enterShown, tapShown;
import 'swap_cash_test.dart' show shot, wait;

Future<BillBook> device() async {
  final b = BillBook(storage: InMemoryBillStorage(), secrets: InMemorySecretStore());
  await b.load();
  return b;
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadConnectLibrary);

  testWidgets('a join without an address, then one set from my own name', (t) async {
    final (ann, bob, code, id) = (await t.runAsync(() async {
      final ann = await device();
      final id = await ann.createBill(name: 'Dinner', myName: 'Ann', currency: 'USD', people: const []);
      return (ann, await device(), (await ann.shareBill(id)).whole!, id);
    }))!;
    String? answer;
    await t.pumpWidget(MaterialApp(
      home: Builder(
        builder: (context) => Scaffold(
          body: TextButton(
            key: const Key('openJoin'),
            onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(
              builder: (_) => JoinBillScreen(book: bob, opened: (_, a) => answer = a),
            )),
            child: const Text('join'),
          ),
        ),
      ),
    ));
    await tapShown(t, find.byKey(const Key('openJoin')));
    await wait(t);
    await enterShown(t, find.byKey(const Key('joinCode')), code);
    await enterShown(t, find.byKey(const Key('joinName')), 'Bob');
    await tapShown(t, find.byKey(const Key('joinScanned')));
    for (var i = 0; i < 20 && answer == null; i++) {
      await wait(t);
    }
    expect(find.byKey(const Key('joinRefusal')), findsNothing);
    expect(answer, isNotNull, reason: 'the join answers the sharer');
    String? payTo() => bob.view(id)!.bill.participant(bob.me)!.payTo;
    expect(payTo(), isNull);

    await t.runAsync(() async {
      await ann.takeAnswer(id, answer!);
      await ann.setRate(billId: id, typed: '1391.88');
      await ann.addExpense(billId: id, paidBy: bob.me, amount: '10', among: {ann.me, bob.me});
    });
    expect(ann.view(id)!.unpayable, [('Bob', 'no address on this bill yet')]);

    await t.pumpWidget(MaterialApp(
      home: BillScreen(
        key: const Key('bobsBill'),
        book: bob,
        billId: id,
        controller: ConnectController(
          route: MailboxRoute(
            relay: 'http://127.0.0.1:1',
            ohttpRelay: 'http://127.0.0.1:1/',
            keysHash: Uint8List(32),
          ),
          store: MemorySessionStore(),
        ),
      ),
    ));
    await wait(t);
    expect(find.byKey(const Key('noWayToBePaid')), findsOneWidget);
    await shot(t, '25-no-way-to-be-paid');

    Future<void> setMine(String address) async {
      await tapShown(t, find.byKey(Key('person-${bob.me}')));
      await wait(t);
      await enterShown(t, find.byKey(const Key('editAddress')), address);
      await tapShown(t, find.byKey(const Key('saveAddress')));
      await wait(t);
    }

    // An address nobody can pay is refused and leaves Bob as he was.
    await setMine(sapling4);
    expect(payTo(), isNull);
    expect(find.byKey(const Key('noWayToBePaid')), findsOneWidget);

    await setMine(orchardUa4);
    for (var i = 0; i < 20 && payTo() == null; i++) {
      await wait(t);
    }
    expect(payTo(), orchardUa4);
    expect(find.byKey(const Key('noWayToBePaid')), findsNothing);
    await shot(t, '26-address-set');
  });
}
