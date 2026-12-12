// On a simulator or emulator: a bill where Bob is paid in USDC on Base and
// Cat in cash, on screen — the swap sheet with no wallet that swaps, which
// offers no quote, and the cash record. The swap through a connected wallet
// is swap_wallet_test.dart's.
//
//   flutter test integration_test/swap_cash_test.dart -d <device>
//
// Each screen prints `SHOT <name>`, and holds for a screenshot when built
// with --dart-define=SPLITZ_SHOTS=true.
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:splitz_app/src/bills/bill_book.dart';
import 'package:splitz_app/src/connect/controller.dart';
import 'package:splitz_app/src/connect/native.dart';
import 'package:splitz_app/src/ffi/zeconnect_ffi.dart' show MailboxRoute, Network;
import 'package:splitz_app/ui/bills.dart';
import 'package:splitz_app/ui/theme.dart';
import 'package:splitz_host/splitz_host.dart';

import 'pair_settle_test.dart' show enterShown, holdShots, pumpUntil, tapShown, textOf;

const bobUsdc = '0x1111111111111111111111111111111111111111';

Future<void> shot(WidgetTester t, String name) async {
  FocusManager.instance.primaryFocus?.unfocus();
  await t.pumpAndSettle();
  // ignore: avoid_print
  print('SHOT $name');
  if (!holdShots) return;
  await t.runAsync(() => Future<void>.delayed(const Duration(seconds: 3)));
  await t.pump();
}

Future<void> wait(WidgetTester t) async {
  for (var i = 0; i < 10; i++) {
    await t.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await t.pump();
  }
  await t.pumpAndSettle();
}

Future<BillBook> onScreen(WidgetTester t) async {
  final book = BillBook(
    storage: InMemoryBillStorage(),
    secrets: InMemorySecretStore(),
    network: Network.main,
  );
  await book.load();
  await t.pumpWidget(
    MaterialApp(
      theme: splitzLight(),
      darkTheme: splitzDark(),
      home: Scaffold(
        body: SafeArea(
          child: BillsPanel(
            book: book,
            controller: ConnectController(
              route: MailboxRoute(relay: 'http://127.0.0.1:1', ohttpRelay: 'http://127.0.0.1:1/', keysHash: Uint8List(32)),
              store: MemorySessionStore(),
            ),
          ),
        ),
      ),
    ),
  );
  return book;
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadConnectLibrary);

  testWidgets('Bob, paid in USDC, needs a wallet that swaps; Cat is paid in cash', (t) async {
    final book = await onScreen(t);
    await t.tap(find.byKey(const Key('newBill')));
    await t.pumpAndSettle();
    await enterShown(t, find.byKey(const Key('billName')), 'Goa trip');
    await enterShown(t, find.byKey(const Key('myName')), 'Ann');
    await enterShown(t, find.byKey(const Key('billCurrency')), 'USD');
    await enterShown(t, find.byKey(const Key('personName0')), 'Bob');
    await tapShown(t, find.byKey(const Key('payKind-usdc0')));
    await pumpUntil(t, find.byKey(const Key('payChain0')));
    await tapShown(t, find.byKey(const Key('payChain0')));
    await t.pumpAndSettle();
    await t.tap(find.text('USDC on Base').last);
    await t.pumpAndSettle();
    await enterShown(t, find.byKey(const Key('payUsdc0')), bobUsdc);
    await tapShown(t, find.byKey(const Key('addPerson')));
    await t.pump();
    await enterShown(t, find.byKey(const Key('personName1')), 'Cat');
    await tapShown(t, find.byKey(const Key('payKind-cash1')));
    await t.scrollUntilVisible(
      find.byKey(const Key('payChain0')),
      -200,
      scrollable: find.byType(Scrollable).first,
    );
    await shot(t, '10-new-bill-usdc-cash');
    await tapShown(t, find.byKey(const Key('createBill')));
    await pumpUntil(t, find.text('Goa trip'));
    final id = book.bills.single.id;
    await book.setRate(billId: id, typed: '1391.88');
    for (final who in ['bob', 'cat']) {
      await book.addExpense(
        billId: id,
        paidBy: who,
        amount: '20',
        among: {book.me, who},
      );
    }
    await t.pumpAndSettle();
    await t.tap(find.text('Goa trip'));
    await wait(t);
    expect(textOf(t, const Key('payout-bob')), startsWith('Bob: USDC on Base'));
    expect(textOf(t, const Key('payout-cat')), 'Cat: Cash');
    await shot(t, '11-bill-payouts');

    await tapShown(t, find.byKey(const Key('openSettle')));
    await wait(t);
    expect(
      textOf(t, const Key('swapTo0')),
      'In USDC on Base, by a swap from ZEC',
    );
    expect(textOf(t, const Key('cashTo0')), 'Cat asked for cash');
    await shot(t, '12-settle-usdc-cash');

    await tapShown(t, find.byKey(const Key('paySwap0')));
    await wait(t);
    expect(find.byKey(const Key('swapNoWallet')), findsOneWidget);
    expect(find.byKey(const Key('swapQuote')), findsNothing);
    await shot(t, '13-swap-no-wallet');
    Navigator.of(t.element(find.byKey(const Key('swapNoWallet')))).pop();
    await wait(t);

    await tapShown(t, find.byKey(const Key('payCash0')));
    await t.pumpAndSettle();
    await shot(t, '15-cash-confirm');
    await t.tap(find.byKey(const Key('cashYes')));
    await wait(t);
    expect([for (final p in book.view(id)!.payments) p.method], ['cash']);
    await shot(t, '16-settle-after');
  });
}
