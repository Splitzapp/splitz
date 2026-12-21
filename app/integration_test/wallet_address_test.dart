// On a simulator or emulator: the person on this device is paid at an
// address the connected wallet gives this pairing (ACCESS §4). Their own
// chip on the bill offers it; the wallet grants the `address` module and
// answers; the field fills and the payout is saved. The test plays the
// wallet with the same binding (test/test_wallet.dart) over the mailbox on
// the development machine.
//
//   flutter test integration_test/wallet_address_test.dart -d <device> \
//     --dart-define=SPLITZ_KEYS_HASH=<keys_hash the mailbox printed>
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
import 'package:splitz_host/splitz_host.dart';

import '../test/fixtures.dart' show mainOrchardUa2, mainOrchardUa4;
import '../test/test_wallet.dart';
import 'pair_settle_test.dart' show tapShown, unixNow, waitForMailbox;
import 'swap_cash_test.dart' show shot, wait;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadConnectLibrary);
  setUpAll(waitForMailbox);

  testWidgets('my own payout is filled from the connected wallet', (t) async {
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
    final wallet = TestWallet(multi: true, now: unixNow, network: Network.main, access: true);
    await t.runAsync(() => wallet.pair(c.offerText!, () => c.poll()));
    await t.runAsync(() => c.confirmCodes());
    expect(c.phase, Phase.paired);
    expect(c.wallet?.access, isTrue, reason: 'the wallet declared access');
    expect(c.givesAddress, isTrue);

    final id = await book.createBill(
      name: 'Goa trip',
      myName: 'Ann',
      currency: 'USD',
      people: [('Bob', mainOrchardUa4)],
    );

    await t.pumpWidget(MaterialApp(
      theme: splitzLight(),
      darkTheme: splitzDark(),
      home: Scaffold(body: SafeArea(child: BillsPanel(book: book, controller: c))),
    ));
    await t.pumpAndSettle();
    await t.tap(find.text('Goa trip'));
    await wait(t);
    await tapShown(t, find.byKey(Key('person-${book.me}')));
    await wait(t);
    await t.runAsync(() async {
      await t.tap(find.byKey(const Key('walletAddress')));
      final req = await wallet.nextEvent() as EventAccessRequest;
      await wallet.grant(req, accessAddressBit);
    });
    await wait(t);
    await shot(t, '23-address-waiting');
    final q = (await t.runAsync(() async {
      for (var i = 0; i < 40; i++) {
        await c.poll();
        final ev = await wallet.tryEvent();
        if (ev is EventAddressQuery) return ev;
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      throw StateError('no address query');
    }))!;
    await t.runAsync(() => wallet.answerAddress(q, mainOrchardUa2));
    for (var i = 0; i < 40 && c.walletAddress == null; i++) {
      await t.runAsync(() => c.poll());
      await wait(t);
    }
    expect(c.walletAddress, mainOrchardUa2);
    await wait(t);
    await shot(t, '24-address-filled');
    final field = t.widget<TextField>(find.byKey(const Key('editAddress')));
    expect(field.controller!.text, mainOrchardUa2, reason: 'the field is filled');
    await tapShown(t, find.byKey(const Key('saveAddress')));
    // One Zcash payout is kept as the signed join's payTo (BillBook.setPayout).
    String? payTo() => book.view(id)!.bill.participant(book.me)!.payTo;
    for (var i = 0; i < 40 && payTo() != mainOrchardUa2; i++) {
      await wait(t);
    }
    expect(find.byKey(const Key('saveAddress')), findsNothing, reason: 'the dialog closed');
    expect(payTo(), mainOrchardUa2);
  });
}
