// What the person is told while a request or a swap waits. The wallet learns
// of it only when it next reads the mailbox (CONNECT §3), so the words ask
// for the wallet to be opened, but only once the request is there to read.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:splitz_app/src/bills/bill_book.dart';
import 'package:splitz_app/src/connect/controller.dart';
import 'package:splitz_app/src/connect/native.dart';
import 'package:splitz_app/src/connect/wallet_handoff.dart';
import 'package:splitz_app/src/ffi/zeconnect_ffi.dart';
import 'package:splitz_app/ui/home.dart';
import 'package:splitz_app/ui/settle.dart';
import 'package:splitz_core/splitz_core.dart' as protocol;
import 'package:splitz_host/splitz_host.dart';

import 'bill_ui_test.dart' show textOf;
import 'fault_mailbox.dart';
import 'fixtures.dart';
import 'local_mailbox.dart';
import 'swap_test.dart' show usdcBase;
import 'test_wallet.dart';

const port = int.fromEnvironment('SPLITZ_WAITING_WORDS_PORT', defaultValue: 18853);

const linked = WalletEntry(
  name: 'Linked',
  androidPackage: 'org.example.linked',
  iosLinkPrefix: 'https://wallet.example/zeconnect/pair',
  iosLinkConfirmed: true,
  takesTurns: true,
);

void main() {
  late LocalMailbox server;
  const now = 1800000000;

  setUpAll(() async {
    loadConnectLibrary();
    server = await startLocalMailbox(const String.fromEnvironment('SPLITZ_MAILBOX_BIN'), port);
  });
  tearDownAll(() => server.kill());

  /// Ann owing Bob, with a wallet paired by scanning or, with [here], handed
  /// the offer on this phone.
  Future<(ConnectController, BillBook, String, FaultMailbox)> owing(
    WidgetTester t, {
    required bool here,
    protocol.Payout? payout,
  }) async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel(WalletHandoff.channelName), (_) async => 'opened');
    addTearDown(() => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel(WalletHandoff.channelName), null));
    return (await t.runAsync(() async {
      HttpOverrides.global = null;
      final m = FaultMailbox(server.route);
      final c = ConnectController(
        route: server.route,
        store: MemorySessionStore(),
        mailbox: m,
        clock: () => now,
        pollEvery: const Duration(hours: 1),
        handoff: WalletHandoff(platform: HandoffPlatform.android, registry: const [linked]),
      );
      final book = BillBook(
          storage: InMemoryBillStorage(), secrets: InMemorySecretStore(), network: Network.main);
      book.attach(c);
      await book.load();
      await c.open();
      await c.startPairing();
      if (here) c.noteHandoff(linked);
      final w = TestWallet(
          multi: true, now: () => now, name: 'Linked', network: Network.main, swaps: true);
      await w.pair(c.offerText!, () => c.poll());
      await c.confirmCodes();
      final id = await book.createBill(
        name: 'Dinner',
        myName: 'Ann',
        currency: 'USD',
        people: [('Bob', payout == null ? mainOrchardUa2 : '')],
        payoutAt: {0: ?payout},
      );
      await book.setRate(billId: id, typed: '1391.88');
      await book.addExpense(billId: id, paidBy: 'bob', amount: '10', among: {'bob', book.me});
      await book.close(id);
      return (c, book, id, m);
    }))!;
  }

  Future<void> settleScreen(WidgetTester t, ConnectController c, BillBook book, String id) async {
    await t.pumpWidget(MaterialApp(home: SettleScreen(book: book, controller: c, billId: id)));
    await t.pump();
  }

  for (final (here, words) in [
    (false, 'Open your wallet to approve it. Splitz is waiting for its answer.'),
    (true, 'Open Linked to approve it. Splitz is waiting for its answer.'),
  ]) {
    testWidgets(
        'a request at the mailbox, wallet ${here ? 'on this phone' : 'on another device'}: open it',
        (t) async {
      final (c, book, id, m) = await owing(t, here: here);
      m.putsDown = true;
      await t.runAsync(() async => expect(await book.settleUp(id, c), isNull));
      expect(book.statusOf(id, c), SendStatus.waiting);
      await settleScreen(t, c, book, id);
      expect(textOf(t, const Key('settleWaiting')), 'Not sent — could not reach the mailbox.');

      m.putsDown = false;
      await t.runAsync(() => c.poll());
      await t.pump();
      expect(textOf(t, const Key('settleWaiting')), words);
      expect(find.byKey(const Key('openWallet')), here ? findsOneWidget : findsNothing);

      await t.pumpWidget(MaterialApp(
          home: Scaffold(body: RequestDetails(request: c.requests.single, controller: c))));
      expect(textOf(t, const Key('detail-waiting')), words);
      await t.runAsync(c.disconnect);
    });
  }

  testWidgets('a swap at the wallet: open it; once the pairing ended, nothing to open', (t) async {
    final (c, book, id, _) = await owing(t,
        here: false, payout: usdcBase);
    await t.runAsync(
        () async => expect(await book.swapThroughWallet(billId: id, to: 'bob', connect: c), isNull));
    final code = book.swapSendOf(id)!.code;
    await settleScreen(t, c, book, id);
    expect(textOf(t, const Key('swapHeld')),
        'Open your wallet to approve the swap (code $code). Splitz is waiting for its answer.');
    await t.runAsync(c.disconnect);
    await t.pump();
    expect(textOf(t, const Key('swapHeld')),
        'Waiting for your wallet to answer the swap (code $code).');
  });
}
