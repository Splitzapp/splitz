// Joining a bill from a scanned code (SPEC §11): the scanner's text fills
// the code field and joins through the same path as a paste. The camera is
// replaced by a function that returns the scanned string.
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:splitz_app/src/bills/bill_book.dart';
import 'package:splitz_app/src/connect/controller.dart';
import 'package:splitz_app/src/ffi/zeconnect_ffi.dart';
import 'package:splitz_app/ui/bills.dart';
import 'package:splitz_app/ui/sharing.dart';
import 'package:splitz_core/host.dart' as splitz;
import 'package:splitz_core/splitz_core.dart' as protocol;
import 'package:splitz_host/splitz_host.dart';

import 'fixtures.dart';

Future<void> settle(WidgetTester t) async {
  for (var i = 0; i < 20; i++) {
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    await t.pump();
  }
  await t.pumpAndSettle();
}

void tall(WidgetTester t) {
  t.view.physicalSize = const Size(1200, 4000);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
}

Future<BillBook> device(WidgetTester t) async {
  final b = BillBook(storage: InMemoryBillStorage(), secrets: InMemorySecretStore());
  await t.runAsync(b.load);
  return b;
}

ConnectController _unpaired() => ConnectController(
      route: MailboxRoute(
        relay: 'http://127.0.0.1:1',
        ohttpRelay: 'http://127.0.0.1:1/',
        keysHash: Uint8List(32),
      ),
      store: MemorySessionStore(),
    );

/// A launcher that pushes the join screen, so its pop on success has a
/// route to return to. [joined] records what the screen passes on.
Widget launcher(BillBook book, Future<String?> Function(BuildContext) scan,
        List<(String, String?)> joined) =>
    MaterialApp(
      home: Builder(
        builder: (context) => Scaffold(
          body: TextButton(
            key: const Key('openJoin'),
            onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(
              builder: (_) => JoinBillScreen(
                book: book,
                scan: scan,
                opened: (id, answer) => joined.add((id, answer)),
              ),
            )),
            child: const Text('join'),
          ),
        ),
      ),
    );

String fieldText(WidgetTester t, String key) =>
    t.widget<TextField>(find.byKey(Key(key))).controller!.text;

Future<String> annShares(WidgetTester t, BillBook ann) async => (await t.runAsync(() async {
      final id = await ann.createBill(name: 'Dinner', myName: 'Ann', currency: 'USD', people: const []);
      return (await ann.shareBill(id)).whole!;
    }))!;

void main() {
  testWidgets('a scanned whole-bill code joins the bill', (t) async {
    tall(t);
    final ann = await device(t);
    final bob = await device(t);
    final code = await annShares(t, ann);
    final joined = <(String, String?)>[];
    var scans = 0;
    await t.pumpWidget(launcher(bob, (_) async {
      scans++;
      return code;
    }, joined));
    await t.tap(find.byKey(const Key('openJoin')));
    await settle(t);
    await t.tap(find.byKey(const Key('scanJoinCode')));
    await settle(t);
    expect(scans, 1);
    expect(fieldText(t, 'joinCode'), code);
    await t.enterText(find.byKey(const Key('joinName')), 'Bob');
    await t.enterText(find.byKey(const Key('joinAddress')), orchardUa4);
    await t.tap(find.byKey(const Key('joinScanned')));
    await settle(t);
    expect(joined, hasLength(1));
    expect(joined.single.$2, startsWith('splitzd1:'), reason: 'a whole-bill join answers the sharer');
    expect([for (final p in bob.view(joined.single.$1)!.bill.participants) p.name],
        containsAll(['Ann', 'Bob']));
    expect(find.byKey(const Key('openJoin')), findsOneWidget, reason: 'the join screen closed');
  });

  testWidgets('a join without an address: others see none on the bill, and '
      'an address, USDC or cash is set from the person\'s own chip', (t) async {
    tall(t);
    final ann = await device(t);
    final bob = await device(t);
    final code = await annShares(t, ann);
    final joined = <(String, String?)>[];
    await t.pumpWidget(launcher(bob, (_) async => code, joined));
    await t.tap(find.byKey(const Key('openJoin')));
    await settle(t);
    expect(find.byKey(const Key('joinAddressLater')), findsOneWidget);
    await t.tap(find.byKey(const Key('scanJoinCode')));
    await settle(t);
    await t.enterText(find.byKey(const Key('joinName')), 'Bob');
    await t.tap(find.byKey(const Key('joinScanned')));
    await settle(t);
    expect(find.byKey(const Key('joinRefusal')), findsNothing);
    final (id, answer) = joined.single;
    expect(bob.view(id)!.bill.participant(bob.me)!.payTo, isNull);
    expect(bob.view(id)!.noWayToBePaid, isTrue);

    // Ann owes Bob and cannot pay him in ZEC yet.
    await t.runAsync(() async {
      await ann.takeAnswer(id, answer!);
      await ann.setRate(billId: id, typed: '1391.88');
      await ann.addExpense(billId: id, paidBy: bob.me, amount: '10', among: {ann.me, bob.me});
    });
    expect(ann.view(id)!.unpayable, [('Bob', 'no address on this bill yet')]);

    // The route from Bob's own screen.
    await t.pumpWidget(MaterialApp(home: BillScreen(book: bob, billId: id, controller: _unpaired())));
    await settle(t);
    expect(find.byKey(const Key('noWayToBePaid')), findsOneWidget);
    await t.tap(find.byKey(Key('person-${bob.me}')));
    await settle(t);
    await t.tap(find.byKey(const Key('payKind-cash')));
    await settle(t);
    await t.tap(find.byKey(const Key('saveAddress')));
    await settle(t);
    expect(splitz.laneFor(bob.view(id)!.bill.participant(bob.me)!), splitz.SettleLane.cash);
    expect(find.byKey(const Key('noWayToBePaid')), findsNothing);
    await t.runAsync(() => bob.setPayout(
        billId: id, id: bob.me, payout: const protocol.Payout(type: 'zec', address: orchardUa4)));
    expect(bob.view(id)!.bill.participant(bob.me)!.payTo, orchardUa4);
  });

  for (final (what, address) in [
    ('Sapling', sapling4),
    ('Sapling-only Unified', saplingOnlyUa4),
    ('transparent', transparent7),
  ]) {
    testWidgets('a $what address typed at join is refused and nothing is kept', (t) async {
      tall(t);
      final ann = await device(t);
      final bob = await device(t);
      final code = await annShares(t, ann);
      final joined = <(String, String?)>[];
      await t.pumpWidget(launcher(bob, (_) async => code, joined));
      await t.tap(find.byKey(const Key('openJoin')));
      await settle(t);
      await t.tap(find.byKey(const Key('scanJoinCode')));
      await settle(t);
      await t.enterText(find.byKey(const Key('joinName')), 'Bob');
      await t.enterText(find.byKey(const Key('joinAddress')), address);
      await t.tap(find.byKey(const Key('joinScanned')));
      await settle(t);
      expect(find.byKey(const Key('joinRefusal')), findsOneWidget);
      expect(joined, isEmpty);
      expect(bob.bills, isEmpty);
    });
  }

  testWidgets('closing the scanner leaves the code field as it was', (t) async {
    tall(t);
    final bob = await device(t);
    await t.pumpWidget(launcher(bob, (_) async => null, []));
    await t.tap(find.byKey(const Key('openJoin')));
    await settle(t);
    await t.enterText(find.byKey(const Key('joinCode')), 'typed before');
    await t.tap(find.byKey(const Key('scanJoinCode')));
    await settle(t);
    expect(fieldText(t, 'joinCode'), 'typed before');
    expect(bob.bills, isEmpty);
  });

  testWidgets('a scanned code that is not a bill is refused like a pasted one', (t) async {
    tall(t);
    final bob = await device(t);
    final joined = <(String, String?)>[];
    await t.pumpWidget(launcher(bob, (_) async => 'zcash:t1abc', joined));
    await t.tap(find.byKey(const Key('openJoin')));
    await settle(t);
    await t.tap(find.byKey(const Key('scanJoinCode')));
    await settle(t);
    await t.enterText(find.byKey(const Key('joinName')), 'Bob');
    await t.enterText(find.byKey(const Key('joinAddress')), orchardUa4);
    await t.tap(find.byKey(const Key('joinScanned')));
    await settle(t);
    expect(find.byKey(const Key('joinRefusal')), findsOneWidget);
    expect(joined, isEmpty);
    expect(bob.bills, isEmpty);
  });

  testWidgets('paste still fills the code field beside the scan button', (t) async {
    tall(t);
    final ann = await device(t);
    final bob = await device(t);
    final code = await annShares(t, ann);
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.getData') return {'text': code};
      return null;
    });
    addTearDown(() => t.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
    var scans = 0;
    await t.pumpWidget(launcher(bob, (_) async {
      scans++;
      return null;
    }, []));
    await t.tap(find.byKey(const Key('openJoin')));
    await settle(t);
    expect(find.byKey(const Key('scanJoinCode')), findsOneWidget);
    await t.tap(find.byKey(const Key('pasteJoinCode')));
    await settle(t);
    expect(fieldText(t, 'joinCode'), code);
    expect(scans, 0);
  });
}
