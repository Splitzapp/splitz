// The screens for people paid in USDC or cash (SPEC §9.1): picking how a
// person is paid on a new bill and on the bill, the swap sheet with no
// wallet that swaps, and cash. No wallet is paired; the swap through a
// connected wallet is swap_wallet_test.dart's.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:splitz_app/src/bills/bill_book.dart';
import 'package:splitz_app/src/connect/controller.dart';
import 'package:splitz_app/src/connect/native.dart';
import 'package:splitz_app/src/ffi/zeconnect_ffi.dart' show Network;
import 'package:splitz_app/ui/bills.dart';
import 'package:splitz_app/ui/payouts.dart' show usdcChains;
import 'package:splitz_host/splitz_host.dart';

import 'bill_book_test.dart' show seeded;
import 'counting_pairing.dart';
import 'bill_ui_test.dart' show settle, tall, textOf, unpaired;
import 'fixtures.dart';
import 'new_bill_flow.dart';

const bobUsdc = '0x1111111111111111111111111111111111111111';

/// The bills list over a mainnet book.
Future<BillBook> billsOnScreen(WidgetTester t, {ConnectController? controller}) async {
  tall(t);
  final book = BillBook(
    storage: InMemoryBillStorage(),
    secrets: await t.runAsync(seeded) as SecretStore,
    network: Network.main,
  );
  await t.runAsync(book.load);
  await t.pumpWidget(
    MaterialApp(
      home: Scaffold(body: BillsPanel(book: book, controller: controller ?? unpaired())),
    ),
  );
  return book;
}

/// Creates "Trip" on screen: Bob paid in USDC on Base, Cat in cash. Ann
/// (this device) owes each 10.00 at 1391.88, and the bill's screen is open.
Future<(BillBook, String)> tripOnScreen(WidgetTester t, {ConnectController? controller}) async {
  final book = await billsOnScreen(t, controller: controller);
  await t.tap(find.byKey(const Key('newBill')));
  await t.pumpAndSettle();
  await newBillOnScreen(
    t,
    name: 'Trip',
    me: 'Ann',
    people: [
      ('Bob', const PaidUsdc('USDC on Base', bobUsdc)),
      ('Cat', const PaidCash()),
    ],
  );
  final id = book.bills.single.id;
  await t.runAsync(() async {
    await book.setRate(billId: id, typed: '1391.88');
    for (final who in ['bob', 'cat']) {
      await book.addExpense(
        billId: id,
        paidBy: who,
        amount: '20',
        among: {book.me, who},
      );
    }
  });
  await t.tap(find.text('Trip'));
  await settle(t);
  return (book, id);
}

/// Settle up, closing the bill first from its menu as its creator does:
/// Settle up waits for the close (SPEC §10.9).
Future<void> openSettle(WidgetTester t) async {
  if (find.byKey(const Key('closedNotice')).evaluate().isEmpty) {
    await t.tap(find.byKey(const Key('billMenu')));
    await settle(t);
    await t.tap(find.byKey(const Key('closeBill')));
    await settle(t);
  }
  await t.tap(find.byKey(const Key('openSettle')));
  await settle(t);
}

void main() {
  setUpAll(loadConnectLibrary);

  testWidgets('a new bill pays Bob in USDC on Base and Cat in cash', (t) async {
    final (book, id) = await tripOnScreen(t);
    final bill = book.view(id)!.bill;
    final bob = bill.participant('bob')!.payouts.single;
    expect((bob.type, bob.asset, bob.chain, bob.address), (
      'swap',
      'USDC',
      'base',
      bobUsdc,
    ));
    expect(bill.participant('cat')!.payouts.single.type, 'cash');
    expect(textOf(t, const Key('payout-bob')), 'Bob');
    expect(textOf(t, const Key('payout-cat')), 'Cat');
    expect((t.widget(find.byKey(const Key('editAddress-bob'))) as ActionChip).tooltip, startsWith('USDC on Base to '));
    expect((t.widget(find.byKey(const Key('editAddress-cat'))) as ActionChip).tooltip, 'Cash');

    await openSettle(t);
    expect(
      textOf(t, const Key('swapTo0')),
      'In USDC on Base, by a swap from ZEC',
    );
    expect(textOf(t, const Key('cashTo0')), 'Cat asked for cash');
    expect(find.byKey(const Key('unpayable0')), findsNothing);
    expect(find.byKey(const Key('owesNothing')), findsNothing);
  });

  testWidgets('the bill screen moves Bob from USDC to a Zcash address', (
    t,
  ) async {
    final (book, id) = await tripOnScreen(t);
    await t.tap(find.byKey(const Key('editAddress-bob')));
    await settle(t);
    expect(find.text('How Bob is paid'), findsOneWidget);
    await t.tap(find.byKey(const Key('payKind-zec')));
    await t.pump();
    await t.enterText(find.byKey(const Key('editAddress')), mainOrchardUa4);
    await t.tap(find.byKey(const Key('saveAddress')));
    await settle(t);
    final types = [
      for (final p in book.view(id)!.bill.participant('bob')!.payouts) p.type,
    ];
    expect(types, ['zec', 'swap']);
    expect(textOf(t, const Key('payout-bob')), 'Bob');
    expect((t.widget(find.byKey(const Key('editAddress-bob'))) as ActionChip).tooltip, startsWith('ZEC to '));
    expect(
      book.view(id)!.bill.participant('bob')!.payTo,
      mainOrchardUa4,
    );
  });

  testWidgets('the picker offers the shipped USDC chains, asking nobody', (t) async {
    await billsOnScreen(t);
    await t.tap(find.byKey(const Key('newBill')));
    await t.pumpAndSettle();
    await fillNewBill(t, name: 'Trip', me: 'Ann');
    await t.tap(find.byKey(const Key('addSomeone')));
    await t.pumpAndSettle();
    await t.enterText(find.byKey(const Key('someoneName')), 'Bob');
    await t.tap(find.byKey(const Key('someoneAdd')));
    await settle(t);
    await t.tap(find.byKey(const Key('payKind-usdc')));
    await t.pump();
    await t.tap(find.byKey(const Key('payChain')));
    await t.pumpAndSettle();
    for (final c in usdcChains) {
      expect(find.byKey(Key('payChain-$c')), findsWidgets, reason: c);
    }
    expect(find.text('USDC on Base'), findsWidgets);
  });

  testWidgets('without a wallet that swaps, the swap sheet says how else Bob '
      'is paid and offers no quote', (t) async {
    final (book, id) = await tripOnScreen(t);
    await openSettle(t);
    await t.tap(find.byKey(const Key('paySwap0')));
    await settle(t);
    expect(
      textOf(t, const Key('swapFor')),
      '10.00 USD as USDC on Base to ${shortForm(bobUsdc)}',
    );
    expect(
      textOf(t, const Key('swapNoWallet')),
      'Paying in USDC needs a connected wallet that swaps.',
    );
    expect(find.byKey(const Key('swapConnect')), findsOneWidget);
    expect(find.byKey(const Key('swapWithWallet')), findsNothing);
    expect(find.byKey(const Key('swapQuote')), findsNothing);
    expect(find.byKey(const Key('swapRefund')), findsNothing);
    expect(book.view(id)!.payments, isEmpty);
  });

  testWidgets('owing only USDC and cash with no wallet: the foot of the '
      'screen and the swap sheet each connect one', (t) async {
    final c = CountingPairing();
    final (book, id) = await tripOnScreen(t, controller: c);
    await openSettle(t);
    expect(book.view(id)!.toPay, isEmpty, reason: 'nobody is owed ZEC');
    expect(find.descendant(of: find.byKey(const Key('settleUp')), matching: find.text('Connect Zcash wallet')), findsOneWidget);
    expect(textOf(t, const Key('connectToSettle')), startsWith('Connect a Zcash wallet to settle up.'));
    await t.tap(find.byKey(const Key('paySwap0')));
    await settle(t);
    await t.tap(find.byKey(const Key('swapConnect')));
    await settle(t);
    expect(c.starts, 1);
    expect(find.byType(SettleScreen), findsNothing, reason: 'back to the first screen');
    expect(find.byType(BillsPanel), findsOneWidget);
    expect(book.view(id)!.payments, isEmpty);
  });

  testWidgets('a paired wallet that does not swap: the sheet says to ask for '
      'ZEC or cash, offers no connect, and the foot has no button', (t) async {
    final c = CountingPairing()..phase = Phase.paired;
    expect(c.takesSwaps, isFalse);
    final (book, id) = await tripOnScreen(t, controller: c);
    await openSettle(t);
    expect(find.byKey(const Key('settleUp')), findsNothing);
    await t.tap(find.byKey(const Key('paySwap0')));
    await settle(t);
    expect(
      textOf(t, const Key('swapNoWallet')),
      'Paying in USDC needs a connected wallet that swaps, and this one does '
      'not. Ask Bob to be paid in ZEC or cash instead.',
    );
    expect(find.byKey(const Key('swapConnect')), findsNothing);
    expect(c.starts, 0);
    expect(book.view(id)!.payments, isEmpty);
  });

  testWidgets('paying Cat in cash records it once confirmed on screen', (
    t,
  ) async {
    final (book, id) = await tripOnScreen(t);
    await openSettle(t);
    await t.tap(find.byKey(const Key('payCash0')));
    await t.pumpAndSettle();
    expect(find.textContaining('Nothing on chain backs it'), findsOneWidget);
    await t.tap(find.byKey(const Key('cashYes')));
    await settle(t);
    final p = book.view(id)!.payments.single;
    expect((p.method, p.to, p.amount), ('cash', 'cat', 1000));
    expect(find.byKey(const Key('payCash0')), findsNothing);
  });
}
