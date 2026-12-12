// The screens for people paid in USDC or cash (SPEC §9.1): picking how a
// person is paid on a new bill and on the bill, the swap sheet with no
// wallet that swaps, and cash. No wallet is paired; the swap through a
// connected wallet is swap_wallet_test.dart's.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:splitz_app/src/bills/bill_book.dart';
import 'package:splitz_app/src/connect/native.dart';
import 'package:splitz_app/src/ffi/zeconnect_ffi.dart' show Network;
import 'package:splitz_app/ui/bills.dart';
import 'package:splitz_app/ui/payouts.dart' show usdcChains;
import 'package:splitz_host/splitz_host.dart';

import 'bill_book_test.dart' show seeded;
import 'bill_ui_test.dart' show settle, tall, textOf, unpaired;
import 'fixtures.dart';

const bobUsdc = '0x1111111111111111111111111111111111111111';

/// The bills list over a mainnet book.
Future<BillBook> billsOnScreen(WidgetTester t) async {
  tall(t);
  final book = BillBook(
    storage: InMemoryBillStorage(),
    secrets: await t.runAsync(seeded) as SecretStore,
    network: Network.main,
  );
  await t.runAsync(book.load);
  await t.pumpWidget(
    MaterialApp(
      home: Scaffold(body: BillsPanel(book: book, controller: unpaired())),
    ),
  );
  return book;
}

/// Creates "Trip" on screen: Bob paid in USDC on Base, Cat in cash. Ann
/// (this device) owes each 10.00 at 1391.88, and the bill's screen is open.
Future<(BillBook, String)> tripOnScreen(WidgetTester t) async {
  final book = await billsOnScreen(t);
  await t.tap(find.byKey(const Key('newBill')));
  await t.pumpAndSettle();
  await t.enterText(find.byKey(const Key('billName')), 'Trip');
  await t.enterText(find.byKey(const Key('myName')), 'Ann');
  await t.enterText(find.byKey(const Key('personName0')), 'Bob');
  await t.tap(find.byKey(const Key('payKind-usdc0')));
  await settle(t);
  await t.tap(find.byKey(const Key('payChain0')));
  await t.pumpAndSettle();
  await t.tap(find.text('USDC on Base').last);
  await t.pumpAndSettle();
  await t.enterText(find.byKey(const Key('payUsdc0')), bobUsdc);
  await t.tap(find.byKey(const Key('addPerson')));
  await t.pump();
  await t.enterText(find.byKey(const Key('personName1')), 'Cat');
  await t.tap(find.byKey(const Key('payKind-cash1')));
  await t.pump();
  await t.tap(find.byKey(const Key('createBill')));
  await settle(t);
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

Future<void> openSettle(WidgetTester t) async {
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
    expect(
      textOf(t, const Key('payout-bob')),
      'Bob: USDC on Base to ${shortForm(bobUsdc)}',
    );
    expect(textOf(t, const Key('payout-cat')), 'Cat: Cash');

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
    await t.enterText(find.byKey(const Key('editAddress')), mainSapling4);
    await t.tap(find.byKey(const Key('saveAddress')));
    await settle(t);
    final types = [
      for (final p in book.view(id)!.bill.participant('bob')!.payouts) p.type,
    ];
    expect(types, ['zec', 'swap']);
    expect(
      textOf(t, const Key('payout-bob')),
      'Bob: ZEC to ${shortForm(mainSapling4)}',
    );
  });

  testWidgets('the picker offers the shipped USDC chains, asking nobody', (t) async {
    await billsOnScreen(t);
    await t.tap(find.byKey(const Key('newBill')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const Key('payKind-usdc0')));
    await t.pump();
    await t.tap(find.byKey(const Key('payChain0')));
    await t.pumpAndSettle();
    for (final c in usdcChains) {
      expect(find.byKey(Key('payChain-${c}0')), findsWidgets, reason: c);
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
      'Paying in USDC needs a connected wallet that swaps. Connect one, or '
      'ask Bob to be paid in ZEC or cash first.',
    );
    expect(find.byKey(const Key('swapWithWallet')), findsNothing);
    expect(find.byKey(const Key('swapQuote')), findsNothing);
    expect(find.byKey(const Key('swapRefund')), findsNothing);
    expect(book.view(id)!.payments, isEmpty);
    expect(book.view(id)!.closed, isFalse, reason: 'nothing closed the bill');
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
