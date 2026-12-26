// A swap from a bill whose payee writes on their own device: what they change
// while the payer reviews it or while it is out (protocol/SPEC.md §14.2, §14.8).
import 'dart:io' show HttpOverrides;
import 'dart:typed_data';

import 'package:flutter/material.dart' hide Visibility;
import 'package:flutter_test/flutter_test.dart';
import 'package:splitz_app/src/bills/bill_book.dart';
import 'package:splitz_app/src/connect/controller.dart';
import 'package:splitz_app/src/connect/mailbox.dart';
import 'package:splitz_app/src/connect/native.dart';
import 'package:splitz_app/src/ffi/zeconnect_ffi.dart';
import 'package:splitz_app/ui/settle.dart' show SettleScreen, SwapSheet;
import 'package:splitz_core/splitz_core.dart' as protocol;

import 'bill_sync_test.dart' show CountingRelay, device;
import 'bill_ui_test.dart' show tall, textOf;
import 'fixtures.dart';
import 'local_mailbox.dart';
import 'swap_test.dart' show refusal, usdcBase;
import 'test_wallet.dart';

const deposit = 't1ZGyMmS4GN1CmUixCXrKgpfB7RuUDGsrRe';
const zec = protocol.Payout(type: 'zec', address: mainOrchardUa4);
const cash = protocol.Payout(type: 'cash');
const changed = 'The bill changed. Check the amounts.';
const unresolved = 'An earlier send from this bill is not resolved yet.';
Uint8List tx(int b) => Uint8List.fromList(List.filled(32, b));

void main() {
  setUpAll(loadConnectLibrary);
  setUp(() => HttpOverrides.global = null);
  const now = 1800000000;
  late LocalMailbox server;
  setUpAll(
    () async => server = await startLocalMailbox(
      const String.fromEnvironment('SPLITZ_MAILBOX_BIN'),
      29417,
    ),
  );
  tearDownAll(() => server.kill());

  Future<(ConnectController, TestWallet)> pairUp(BillBook book) async {
    final c = ConnectController(
      route: server.route,
      store: MemorySessionStore(),
      mailbox: Mailbox(server.route),
      clock: () => now,
      pollEvery: const Duration(hours: 1),
    );
    book.attach(c);
    await c.open();
    await c.startPairing();
    final w = TestWallet(
      multi: true,
      now: () => now,
      network: Network.main,
      swaps: true,
      queries: true,
      lifecycle: true,
    );
    await w.pair(c.offerText!, () => c.poll());
    await c.confirmCodes();
    await w.confirm();
    for (var i = 0; i < 5; i++) {
      await c.poll();
    }
    expect(c.phase, Phase.paired);
    return (c, w);
  }

  Future<void> polls(ConnectController c) async {
    for (var i = 0; i < 30; i++) {
      await c.poll();
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
  }

  /// Mal's closed bill at 1391.88, on which Ann owes Mal 50.00 in [payout].
  Future<(BillBook, BillBook, String)> shared(protocol.Payout payout) async {
    final relay = CountingRelay();
    final mal = await device(relay), ann = await device(relay);
    final id = await mal.createBill(
      name: 'Dinner',
      myName: 'Mal',
      currency: 'USD',
      people: const [],
    );
    await mal.setPayout(billId: id, id: mal.me, payout: payout);
    await mal.setRate(billId: id, typed: '1391.88');
    final invite = (await mal.shareBill(id)).invite;
    await mal.syncAll();
    await ann.joinScanned(invite, myName: 'Ann');
    await ann.syncAll();
    await mal.syncAll();
    await mal.addExpense(
      billId: id,
      paidBy: mal.me,
      amount: '100',
      among: {ann.me, mal.me},
    );
    await mal.close(id);
    await mal.syncAll();
    await ann.syncAll();
    return (mal, ann, id);
  }

  Future<String?> swap(
    BillBook ann,
    String id,
    ConnectController c, [
    OtherLaneLine? shown,
  ]) {
    final d = shown ?? ann.view(id)!.swapsToPay.single;
    return ann.swapThroughWallet(billId: id, to: d.id, connect: c, shown: d);
  }

  Future<void> moveTo(
    BillBook mal,
    BillBook ann,
    String id,
    protocol.Payout p,
  ) async {
    await mal.setPayout(billId: id, id: mal.me, payout: p);
    await mal.syncAll();
    await ann.syncAll();
  }

  for (final typed in ['13.91', '1391.87', '139188']) {
    test('a rate of $typed set after the swap was shown is refused', () async {
      final (mal, ann, id) = await shared(usdcBase);
      final (c, w) = await pairUp(ann);
      final shown = ann.view(id)!.swapsToPay.single;
      expect((shown.minor, shown.zat), (5000, 3592264));
      await mal.setRate(billId: id, typed: typed);
      await mal.syncAll();
      expect(await swap(ann, id, c, shown), changed);
      expect(await w.tryEvent(), isNull);
      expect(ann.swapSendHeld(id), isFalse);
      // The line as it now stands is shown, and is sent when asked again.
      final next = ann.view(id)!.swapsToPay.single;
      expect(next.zat, isNot(shown.zat));
      expect(await swap(ann, id, c, next), isNull);
      expect((await w.nextSwapRequest()).payment.zat, next.zat);
      c.dispose();
    });
  }

  test('the same rate set again leaves the shown swap standing', () async {
    final (mal, ann, id) = await shared(usdcBase);
    final (c, w) = await pairUp(ann);
    final shown = ann.view(id)!.swapsToPay.single;
    await mal.setRate(billId: id, typed: '1391.88');
    await mal.syncAll();
    expect(await swap(ann, id, c, shown), isNull);
    expect((await w.nextSwapRequest()).payment.zat, 3592264);
    c.dispose();
  });

  test(
    'a swap that is out holds a ZEC settle-up; its answer lets go',
    () async {
      final (mal, ann, id) = await shared(usdcBase);
      final (c, w) = await pairUp(ann);
      expect(await swap(ann, id, c), isNull);
      final out = await w.nextSwapRequest();
      await moveTo(mal, ann, id, zec);
      final uri = ann.view(id)!.owed!.uri;
      expect(ann.view(id)!.toPay.single.minor, 5000);
      expect(await ann.settleUp(id, c, reviewedUri: uri), unresolved);
      expect(await ann.settleUp(id, c), unresolved);
      expect(await w.tryEvent(), isNull);

      await w.answerSwap(
        out.requestId,
        ResultStatus.broadcast,
        txid: tx(7),
        provider: 'p',
        depositAddress: deposit,
        reference: 'r',
        quoted: '50',
      );
      await polls(c);
      expect(ann.view(id)!.payments.single.method, 'swap');
      expect(
        ann.view(id)!.toPay,
        isEmpty,
        reason: 'recorded, so it waits on Mal',
      );
      c.dispose();
    },
  );

  test(
    'a swap built and not sent holds a ZEC settle-up; one declined does not',
    () async {
      for (final status in [ResultStatus.builtUnsent, ResultStatus.declined]) {
        final (mal, ann, id) = await shared(usdcBase);
        final (c, w) = await pairUp(ann);
        expect(await swap(ann, id, c), isNull);
        final out = await w.nextSwapRequest();
        if (status == ResultStatus.declined) {
          await w.answerSwap(out.requestId, status, reason: 'no');
        } else {
          await w.answerSwap(
            out.requestId,
            status,
            txid: tx(7),
            provider: 'p',
            depositAddress: deposit,
            reference: 'r',
            quoted: '50',
          );
        }
        await polls(c);
        await moveTo(mal, ann, id, zec);
        final why = await ann.settleUp(
          id,
          c,
          reviewedUri: ann.view(id)!.owed!.uri,
        );
        if (status == ResultStatus.declined) {
          expect(why, isNull);
          expect((await w.nextRequest()).payments.single.amountZat, 3592264);
        } else {
          expect(why, unresolved);
          expect(await w.tryEvent(), isNull);
        }
        c.dispose();
      }
    },
  );

  test('a swap out on one bill holds nothing on another', () async {
    final (_, ann, id) = await shared(usdcBase);
    final (c, w) = await pairUp(ann);
    expect(await swap(ann, id, c), isNull);
    await w.nextSwapRequest();
    final other = await ann.createBill(
      name: 'Taxi',
      myName: 'Ann',
      currency: 'USD',
      people: const [],
    );
    final bob = await ann.addPerson(billId: other, name: 'Bob', payout: zec);
    await ann.setRate(billId: other, typed: '1391.88');
    await ann.addExpense(
      billId: other,
      paidBy: bob,
      amount: '10',
      among: {ann.me, bob},
    );
    expect(
      await ann.settleUp(other, c, reviewedUri: ann.view(other)!.owed!.uri),
      isNull,
    );
    expect((await w.nextRequest()).payments.length, 1);
    c.dispose();
  });

  testWidgets('beside a held swap the screen offers no other payment', (
    t,
  ) async {
    tall(t);
    for (final (payout, row) in [(zec, 'toPay0'), (cash, 'cashTo0')]) {
      late BillBook ann;
      late ConnectController c;
      late String id;
      await t.runAsync(() async {
        HttpOverrides.global = null;
        final (mal, a, i) = await shared(usdcBase);
        ann = a;
        id = i;
        final (cc, w) = await pairUp(ann);
        c = cc;
        expect(await swap(ann, id, c), isNull);
        await w.nextSwapRequest();
        await moveTo(mal, ann, id, payout);
        expect(
          await refusal(() => ann.recordCash(billId: id, to: mal.me)),
          isNotNull,
        );
      });
      await t.pumpWidget(
        MaterialApp(
          home: SettleScreen(
            key: Key(id),
            book: ann,
            controller: c,
            billId: id,
          ),
        ),
      );
      await t.pump();
      expect(find.byKey(const Key('swapHeld')), findsOneWidget);
      expect(
        find.byKey(Key(row)),
        findsOneWidget,
        reason: 'the debt is listed',
      );
      expect(find.byKey(const Key('settleUp')), findsNothing);
      expect(find.byKey(const Key('payCash0')), findsNothing);
      await t.pumpWidget(const SizedBox());
      c.dispose();
    }
  });

  testWidgets('the swap sheet shows the ZEC, the rate and its warning, and '
      'follows a new rate', (t) async {
    tall(t);
    late BillBook mal, ann;
    late ConnectController c;
    late String id;
    await t.runAsync(() async {
      HttpOverrides.global = null;
      (mal, ann, id) = await shared(usdcBase);
      c = (await pairUp(ann)).$1;
    });
    final v = ann.view(id)!;
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SwapSheet(
            book: ann,
            bill: v,
            line: v.swapsToPay.single,
            controller: c,
          ),
        ),
      ),
    );
    await t.pump();
    expect(
      textOf(t, const Key('swapZec')),
      '0.03592264 ZEC at 1 ZEC = 1391.88 USD',
    );
    expect(
      textOf(t, const Key('swapRateWarning0')),
      'No live price to compare the rate with.',
    );
    await t.runAsync(() async {
      await mal.setRate(billId: id, typed: '13.91');
      await mal.syncAll();
      await ann.syncAll();
    });
    await t.pump();
    expect(
      textOf(t, const Key('swapZec')),
      '3.59453631 ZEC at 1 ZEC = 13.91 USD',
    );
    await t.pumpWidget(const SizedBox());
    c.dispose();
  });
}
