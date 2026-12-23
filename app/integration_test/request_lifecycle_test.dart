// On a simulator or emulator: how a request to the wallet starts and ends
// (CONNECT §6.7). The app waits for the wallet to confirm the pairing; a
// request is cancelled on screen and is payable again only after the wallet's
// answer; one past its end time stays pending over a restart that reads the
// device's secure storage; a swap whose deposit the wallet cannot name is
// told as one that may have been sent (SWAP §2). The test plays the wallet
// with the same binding (test/test_wallet.dart).
//
//   (cd ../../zeconnect/mailbox && cargo run --bin zeconnect-mailbox -- 0.0.0.0:8787)
//   (cd ../../zeconnect/mailbox && cargo run --bin zeconnect-ohttp-relay -- \
//      0.0.0.0:8788 http://127.0.0.1:8787/.well-known/ohttp-gateway)
//   flutter test integration_test/request_lifecycle_test.dart -d <device> \
//     --dart-define=SPLITZ_KEYS_HASH=<keys_hash the mailbox printed>
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:splitz_app/main.dart' show mailboxRoute;
import 'package:splitz_app/src/bills/bill_book.dart';
import 'package:splitz_app/src/connect/controller.dart';
import 'package:splitz_app/src/connect/mailbox.dart';
import 'package:splitz_app/src/connect/native.dart';
import 'package:splitz_app/src/connect/wallet_handoff.dart';
import 'package:splitz_app/src/ffi/zeconnect_ffi.dart';
import 'package:splitz_app/ui/home.dart';
import 'package:splitz_app/ui/settle.dart';
import 'package:splitz_core/splitz_core.dart' as protocol;
import 'package:splitz_host/splitz_host.dart';

import '../test/fixtures.dart';
import '../test/test_wallet.dart';
import 'pair_settle_test.dart'
    show pumpUntil, pumpUntilTrue, tapShown, textOf, unixNow, waitForMailbox;
import 'swap_cash_test.dart' show shot, wait;

const bobUsdc = '0x1111111111111111111111111111111111111111';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadConnectLibrary);
  setUpAll(waitForMailbox);

  /// Added to the device's clock, for the app and the wallet alike.
  var ahead = 0;
  int clock() => unixNow() + ahead;
  final store = SecureSessionStore();
  final live = <ConnectController>{};
  void kill(ConnectController c) {
    if (live.remove(c)) c.dispose();
  }

  setUp(() async {
    ahead = 0;
    await store.delete();
  });
  tearDown(() async {
    live.toList().forEach(kill);
    await store.delete();
  });

  Future<(ConnectController, BillBook)> open(
      InMemoryBillStorage storage, InMemorySecretStore secrets) async {
    final book = BillBook(storage: storage, secrets: secrets, network: Network.main);
    final c = ConnectController(
      route: mailboxRoute(),
      store: store,
      mailbox: Mailbox(mailboxRoute()),
      clock: clock,
      pollEvery: const Duration(milliseconds: 300),
    );
    live.add(c);
    book.attach(c);
    await book.load();
    await c.open();
    return (c, book);
  }

  Future<TestWallet> pair(WidgetTester t, ConnectController c) async {
    await t.runAsync(c.startPairing);
    final w = TestWallet(
      multi: true,
      now: clock,
      network: Network.main,
      queries: true,
      swaps: true,
      lifecycle: true,
    );
    await t.runAsync(() => w.pair(c.offerText!, () => c.poll()));
    await t.runAsync(c.confirmCodes);
    expect(c.phase, Phase.paired);
    return w;
  }

  /// This device owing Bob 10 USD, on a closed bill.
  Future<String> bill(BillBook book, {protocol.Payout? payout}) async {
    final id = await book.createBill(
      name: 'Dinner',
      myName: 'Ann',
      currency: 'USD',
      people: [('Bob', payout == null ? mainOrchardUa2 : '')],
      payoutAt: {0: ?payout},
    );
    await book.setRate(billId: id, typed: '1391.88');
    final bob = book.view(id)!.bill.participants.firstWhere((p) => p.id != book.me).id;
    await book.addExpense(billId: id, paidBy: bob, amount: '10', among: {book.me});
    await book.close(id);
    return id;
  }

  Future<void> settleScreen(
      WidgetTester t, ConnectController c, BillBook book, String id) async {
    await t.pumpWidget(MaterialApp(
        home: SettleScreen(key: ObjectKey(book), book: book, controller: c, billId: id)));
    await wait(t);
  }

  Future<void> payable(WidgetTester t) async {
    await pumpUntil(t, find.byKey(const Key('settleUp')), scroll: true);
    final b = t.widget<FilledButton>(find.byKey(const Key('settleUp')));
    expect(b.onPressed, isNotNull);
    expect(find.byKey(const Key('settleWaiting')), findsNothing);
  }

  testWidgets('waits for the wallet to confirm; a cancelled request is payable '
      'again once the wallet says nothing was built', (t) async {
    final (c, book) =
        (await t.runAsync(() => open(InMemoryBillStorage(), InMemorySecretStore())))!;
    final w = await pair(t, c);
    final id = (await t.runAsync(() => bill(book)))!;

    await t.pumpWidget(MaterialApp(
        home: Home(
            controller: c,
            book: book,
            handoff: WalletHandoff(platform: HandoffPlatform.none))));
    await pumpUntil(t, find.byKey(const Key('walletName')), scroll: true);
    expect(textOf(t, const Key('walletName')),
        'Waiting for Test Wallet to confirm the connection');
    await shot(t, '30-wallet-unconfirmed');
    await t.runAsync(w.confirm);
    await pumpUntilTrue(t, 'the wallet confirmed', () => !c.awaitingWallet);
    await wait(t);
    expect(textOf(t, const Key('walletName')), contains('Test Wallet connected'));

    await settleScreen(t, c, book, id);
    await tapShown(t, find.byKey(const Key('settleUp')));
    await pumpUntil(t, find.byKey(const Key('settleWaiting')), scroll: true);
    final req = (await t.runAsync(w.nextRequest))!;
    await tapShown(t, find.byKey(const Key('cancelRequest')));
    await pumpUntilTrue(t, 'the screen says it is cancelling',
        () => textOf(t, const Key('settleWaiting')).startsWith('Cancelling.'));
    expect(find.byKey(const Key('settleUp')), findsNothing);
    await shot(t, '31-cancelling');
    final taken = (await t.runAsync(w.nextWithdrawal))!;
    expect(hexOf(taken.requestId), hexOf(req.requestId));
    await t.runAsync(() => w.answer(req.requestId, ResultStatus.notBuilt, reason: 'withdrawn'));
    await pumpUntilTrue(t, 'the cancel is answered', () => book.statusOf(id, c) == SendStatus.none);
    await payable(t);
    expect(book.view(id)!.payments, isEmpty);
  });

  testWidgets('past its end time a request stays pending over a restart, until '
      'the wallet answers', (t) async {
    final storage = InMemoryBillStorage();
    final secrets = InMemorySecretStore();
    final (c, book) = (await t.runAsync(() => open(storage, secrets)))!;
    final w = await pair(t, c);
    await t.runAsync(w.confirm);
    await pumpUntilTrue(t, 'the wallet confirmed', () => !c.awaitingWallet);
    final id = (await t.runAsync(() => bill(book)))!;
    await settleScreen(t, c, book, id);
    await tapShown(t, find.byKey(const Key('settleUp')));
    await pumpUntil(t, find.byKey(const Key('settleWaiting')), scroll: true);
    final req = (await t.runAsync(w.nextRequest))!;

    await t.pumpWidget(const SizedBox());
    kill(c);
    ahead = const Duration(hours: 24, seconds: 60).inSeconds;
    final (c2, book2) = (await t.runAsync(() => open(storage, secrets)))!;
    expect(c2.phase, Phase.paired, reason: 'read from secure storage');
    await settleScreen(t, c2, book2, id);
    await pumpUntil(t, find.byKey(const Key('settleWaiting')), scroll: true);
    expect(textOf(t, const Key('settleWaiting')), startsWith('This request is too old to approve now.'));
    expect(find.byKey(const Key('settleUp')), findsNothing);
    await shot(t, '32-expired');

    await t.runAsync(() => w.answer(req.requestId, ResultStatus.notBuilt, reason: 'expired'));
    await pumpUntilTrue(t, 'the expiry is answered', () => book2.statusOf(id, c2) == SendStatus.none);
    await payable(t);
  });

  testWidgets('a swap whose deposit the wallet cannot name may have been sent',
      (t) async {
    final (c, book) =
        (await t.runAsync(() => open(InMemoryBillStorage(), InMemorySecretStore())))!;
    final w = await pair(t, c);
    await t.runAsync(w.confirm);
    await pumpUntilTrue(t, 'the wallet confirmed', () => !c.awaitingWallet);
    final id = (await t.runAsync(() => bill(book,
        payout: const protocol.Payout(
            type: 'swap', asset: 'USDC', chain: 'base', address: bobUsdc))))!;
    await settleScreen(t, c, book, id);
    await tapShown(t, find.byKey(const Key('paySwap0')));
    await wait(t);
    await tapShown(t, find.byKey(const Key('swapWithWallet')));
    await wait(t);
    final req = (await t.runAsync(w.nextSwapRequest))!;
    expect(req.payment.owed, '10.00');
    await t.runAsync(() => w.answerSwap(req.requestId, ResultStatus.builtUnsent,
        provider: 'unknown', depositAddress: 'unknown', reason: 'disconnected'));
    await t.runAsync(w.revoke);
    await pumpUntilTrue(t, 'the wallet ended the pairing', () => c.phase == Phase.unpaired);
    await pumpUntil(t, find.byKey(const Key('swapHeld')), scroll: true);
    expect(textOf(t, const Key('swapHeld')), contains('It may have.'));
    expect(book.view(id)!.payments, isEmpty);
    await shot(t, '33-swap-in-doubt');
    expect(find.byKey(const Key('swapHeldClear')), findsOneWidget);
    expect(book.swapSendHeld(id), isTrue);
  });
}
