// On a simulator or emulator: Bob is owed in USDC on Base and the connected
// wallet declared `swaps` (SWAP §2). The settle screen's swap sheet
// asks the wallet to run the swap; the test plays the wallet with the same
// binding (test/test_wallet.dart) over the mailbox on the development
// machine, answers broadcast, and the swap payment is recorded on screen.
//
//   (cd ../../zeconnect/mailbox && cargo run --bin zeconnect-mailbox -- 0.0.0.0:8787)
//   (cd ../../zeconnect/mailbox && cargo run --bin zeconnect-ohttp-relay -- \
//      0.0.0.0:8788 http://127.0.0.1:8787/.well-known/ohttp-gateway)
//   flutter test integration_test/swap_wallet_test.dart -d <device> \
//     --dart-define=SPLITZ_KEYS_HASH=<keys_hash the mailbox printed>
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:splitz_app/main.dart' show mailboxRoute;
import 'package:splitz_app/src/bills/bill_book.dart';
import 'package:splitz_app/src/connect/controller.dart';
import 'package:splitz_app/src/connect/mailbox.dart';
import 'package:splitz_app/src/connect/native.dart';
import 'package:splitz_app/src/ffi/zeconnect_ffi.dart';
import 'package:splitz_app/ui/bills.dart';
import 'package:splitz_app/ui/theme.dart';
import 'package:splitz_core/splitz_core.dart' as protocol;
import 'package:splitz_host/splitz_host.dart';

import '../test/test_wallet.dart';
import 'pair_settle_test.dart' show closeShown, pumpUntil, tapShown, unixNow, waitForMailbox;
import 'swap_cash_test.dart' show shot, wait;

const bobUsdc = '0x1111111111111111111111111111111111111111';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadConnectLibrary);
  setUpAll(waitForMailbox);

  testWidgets('the connected wallet runs the swap and its answer is recorded', (t) async {
    final book = BillBook(
      storage: InMemoryBillStorage(),
      secrets: InMemorySecretStore(),
      network: Network.main,
    );
    await book.load();
    final c = ConnectController(
      route: mailboxRoute(),
      store: MemorySessionStore(),
      mailbox: Mailbox(mailboxRoute()),
      pollEvery: const Duration(milliseconds: 300),
    );
    book.attach(c);
    await c.open();
    await c.startPairing();
    final wallet = TestWallet(multi: true, now: unixNow, network: Network.main, swaps: true);
    await t.runAsync(() => wallet.pair(c.offerText!, () => c.poll()));
    await t.runAsync(() => c.confirmCodes());
    expect(c.phase, Phase.paired);
    expect(c.takesSwaps, isTrue);

    final id = await book.createBill(
      name: 'Goa trip',
      myName: 'Ann',
      currency: 'USD',
      people: [('Bob', '')],
      payoutAt: {
        0: const protocol.Payout(type: 'swap', asset: 'USDC', chain: 'base', address: bobUsdc),
      },
    );
    await book.setRate(billId: id, typed: '1391.88');
    await book.addExpense(billId: id, paidBy: 'bob', amount: '20', among: {book.me, 'bob'});

    await t.pumpWidget(MaterialApp(
      theme: splitzLight(),
      darkTheme: splitzDark(),
      home: Scaffold(body: SafeArea(child: BillsPanel(book: book, controller: c))),
    ));
    await t.pumpAndSettle();
    await t.tap(find.text('Goa trip'));
    await wait(t);
    await closeShown(t);
    await tapShown(t, find.byKey(const Key('openSettle')));
    await wait(t);
    await tapShown(t, find.byKey(const Key('paySwap0')));
    await wait(t);
    expect(find.byKey(const Key('swapWithWallet')), findsOneWidget);
    expect(find.byKey(const Key('swapQuote')), findsNothing);
    expect(find.byKey(const Key('swapWalletPublic')), findsOneWidget);
    await shot(t, '20-swap-with-wallet');
    await tapShown(t, find.byKey(const Key('swapWithWallet')));
    await wait(t);

    final req = (await t.runAsync(() => wallet.nextSwapRequest()))!;
    expect(req.payment.zat, 718453);
    expect((req.payment.asset, req.payment.recipient), ('eip155:8453/erc20:0x833589fcd6edb6e08f4c7c32d4f71b54bda02913', bobUsdc));
    expect(find.byKey(const Key('swapHeld')), findsOneWidget);
    await shot(t, '21-swap-waiting');
    await t.runAsync(() => wallet.answerSwap(req.requestId, ResultStatus.broadcast,
        txid: Uint8List.fromList(List.filled(32, 7)),
        provider: 'near-intents', depositAddress: 't1ZGyMmS4GN1CmUixCXrKgpfB7RuUDGsrRe', reference: 'corr-device'));
    for (var i = 0; i < 40 && book.swapSendHeld(id); i++) {
      await t.runAsync(() => c.poll());
      await wait(t);
    }
    expect(book.swapSendHeld(id), isFalse);
    final p = book.view(id)!.payments.single;
    expect((p.method, p.reference, p.zatoshi), (swapMethod, 'corr-device', 718453));
    await pumpUntil(t, find.byKey(const Key('withdrawSwap0')), scroll: true);
    await shot(t, '22-swap-recorded');
  });
}
