// The person's own payout address from the paired wallet (ACCESS §4),
// through the real core and the real mailbox, the test playing the wallet
// (test_wallet.dart).
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:splitz_app/src/connect/controller.dart';
import 'package:splitz_app/src/connect/mailbox.dart';
import 'package:splitz_app/src/connect/native.dart';
import 'package:splitz_app/src/ffi/zeconnect_ffi.dart';
import 'package:splitz_app/ui/payouts.dart';
import 'package:splitz_core/splitz_core.dart' as protocol;

import 'fixtures.dart';
import 'local_mailbox.dart';
import 'swap_ui_test.dart' show tripOnScreen;
import 'test_wallet.dart';

const port = int.fromEnvironment('SPLITZ_ADDRESS_PORT', defaultValue: 18841);

void main() {
  late LocalMailbox server;
  const now = 1800000000;

  setUpAll(() async {
    loadConnectLibrary();
    const bin = String.fromEnvironment('SPLITZ_MAILBOX_BIN');
    server = await startLocalMailbox(bin, port);
  });
  // testWidgets answers every request 400; these tests use the real mailbox.
  setUp(() => HttpOverrides.global = null);
  tearDownAll(() => server.kill());

  Future<(ConnectController, TestWallet)> paired({required bool access}) async {
    final c = ConnectController(
      route: server.route,
      store: MemorySessionStore(),
      mailbox: Mailbox(server.route),
      clock: () => now,
      pollEvery: const Duration(hours: 1),
    );
    await c.open();
    await c.startPairing();
    expect(c.error, isNull);
    expect(c.phase, Phase.offering);
    final w = TestWallet(multi: true, now: () => now, access: access);
    await w.pair(c.offerText!, () => c.poll());
    await c.confirmCodes();
    expect(c.phase, Phase.paired);
    return (c, w);
  }

  /// Polls the app until [done] holds.
  Future<void> until(ConnectController c, bool Function() done) async {
    for (var i = 0; i < 200 && !done(); i++) {
      await c.poll();
      if (!done()) await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(done(), isTrue);
  }

  test('asked once, the wallet grants address and answers it', () async {
    final (c, w) = await paired(access: true);
    expect(c.givesAddress, isTrue);
    expect(await c.askAddress(), isNull);
    expect(c.addressAsked, isTrue);

    final req = await w.nextEvent();
    expect(req, isA<EventAccessRequest>());
    expect((req as EventAccessRequest).modules, accessAddressBit);
    await w.grant(req, accessAddressBit);

    // The grant arrives; the app asks for the address in the same step.
    await until(c, () => w.session != null);
    await c.poll();
    final q = await w.nextEvent();
    expect(q, isA<EventAddressQuery>());
    await w.answerAddress(q as EventAddressQuery, orchardUa2);

    await until(c, () => c.walletAddress != null);
    expect(c.walletAddress, orchardUa2);
    expect(c.addressAsked, isFalse);
    expect(c.addressRefused, isFalse);
  });

  test('a second ask, with address granted, sends only an address query', () async {
    final (c, w) = await paired(access: true);
    await c.askAddress();
    await w.grant(await w.nextEvent() as EventAccessRequest, accessAddressBit);
    await c.poll();
    await w.answerAddress(await w.nextEvent() as EventAddressQuery, orchardUa2);
    await until(c, () => c.walletAddress != null);

    c.walletAddress = null;
    expect(await c.askAddress(), isNull);
    final again = await w.nextEvent();
    expect(again, isA<EventAddressQuery>(),
        reason: 'no second approval screen for a module already granted');
    await w.answerAddress(again as EventAddressQuery, orchardUa2);
    await until(c, () => c.walletAddress == orchardUa2);
  });

  test('declined in the wallet: refused is shown and no address is asked for', () async {
    final (c, w) = await paired(access: true);
    await c.askAddress();
    await w.grant(await w.nextEvent() as EventAccessRequest, 0);
    await until(c, () => c.addressRefused);
    expect(c.addressAsked, isFalse);
    expect(c.walletAddress, isNull);
    expect(await w.tryEvent(), isNull, reason: 'no query after a refusal');
  });

  test('a wallet that did not declare access is never asked', () async {
    final (c, w) = await paired(access: false);
    expect(c.givesAddress, isFalse);
    expect(await c.askAddress(), 'This wallet does not give apps an address.');
    expect(c.addressAsked, isFalse);
    expect(await w.tryEvent(), isNull);
  });

  test('unpaired: nothing is asked', () async {
    final c = ConnectController(
      route: server.route,
      store: MemorySessionStore(),
      mailbox: Mailbox(server.route),
      clock: () => now,
      pollEvery: const Duration(hours: 1),
    );
    await c.open();
    expect(c.givesAddress, isFalse);
    expect(await c.askAddress(), 'No wallet is paired.');
  });

  test('the wallet cannot answer with a transparent address', () async {
    final (c, w) = await paired(access: true);
    await c.askAddress();
    await w.grant(await w.nextEvent() as EventAccessRequest, accessAddressBit);
    await c.poll();
    final q = await w.nextEvent() as EventAddressQuery;
    await expectLater(w.answerAddress(q, transparent7), throwsA(isA<ConnectErrorException>()));
    await expectLater(w.answerAddress(q, tex9), throwsA(isA<ConnectErrorException>()));
    await c.poll();
    expect(c.walletAddress, isNull);
  });

  test('withdrawn in the wallet: the address is forgotten', () async {
    final (c, w) = await paired(access: true);
    await c.askAddress();
    await w.grant(await w.nextEvent() as EventAccessRequest, accessAddressBit);
    await c.poll();
    await w.answerAddress(await w.nextEvent() as EventAddressQuery, orchardUa2);
    await until(c, () => c.walletAddress != null);

    final out = w.session!.grantAccess(AccessDecision(
      requestId: null,
      supported: 1,
      granted: 0,
      since: 0,
    ));
    await Mailbox(server.route).put(out.id, out.frame);
    await until(c, () => c.walletAddress == null);
    expect(c.addressRefused, isFalse, reason: 'a withdrawal is not an answer to an ask');
  });

  testWidgets('own payout: the button fills the Zcash field with the wallet address',
      (tester) async {
    final (c, w) = await tester.runAsync(() => paired(access: true)) ??
        (throw StateError('not paired'));
    (protocol.Payout, bool)? saved;
    await tester.pumpWidget(MaterialApp(
      home: Builder(
        builder: (ctx) => TextButton(
          onPressed: () async => saved = await askPayout(ctx,
              name: 'Me',
              initial: const protocol.Payout(type: 'zec', address: ''),
              wallet: c),
          child: const Text('edit'),
        ),
      ),
    ));
    await tester.tap(find.text('edit'));
    await tester.pumpAndSettle();
    await tester.runAsync(() async {
      // Tapped here so the button's send runs over the real mailbox, not in
      // the fake-async zone where no socket answers.
      await tester.tap(find.byKey(const Key('walletAddress')));
      await until(c, () => c.addressAsked);
      await w.grant(await w.nextEvent() as EventAccessRequest, accessAddressBit);
      await c.poll();
      await w.answerAddress(await w.nextEvent() as EventAddressQuery, orchardUa2);
      await until(c, () => c.walletAddress != null);
    });
    await tester.pump();
    expect(find.byKey(const Key('walletAddressWaiting')), findsNothing);
    await tester.tap(find.byKey(const Key('saveAddress')));
    await tester.pumpAndSettle();
    expect(saved?.$1.address, orchardUa2);
  });

  testWidgets('on the bill: offered on this person\'s own chip, not on Bob\'s',
      (tester) async {
    final (c, _) = await tester.runAsync(() => paired(access: true)) ??
        (throw StateError('not paired'));
    final (book, _) = await tripOnScreen(tester, controller: c);
    await tester.tap(find.byKey(Key('person-${book.me}')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('walletAddress')), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('editAddress-bob')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('payKind-zec')));
    await tester.pump();
    expect(find.byKey(const Key('editAddress')), findsOneWidget);
    expect(find.byKey(const Key('walletAddress')), findsNothing);
  });

  testWidgets('somebody else\'s payout, or a wallet without access: no button',
      (tester) async {
    final (c, _) = await tester.runAsync(() => paired(access: false)) ??
        (throw StateError('not paired'));
    for (final wallet in [null, c]) {
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: PayoutPicker(draft: PayoutDraft(), wallet: wallet),
        ),
      ));
      expect(find.byKey(const Key('walletAddress')), findsNothing);
    }
  });
}
