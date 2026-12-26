// An answer of the wallet that the bill does not take: the bill's creator took
// the payer off it, or its log will not read on this device. The answer is
// kept with the bill and the wallet's later answers are still read, over the
// real core and mailbox.
import 'dart:io' show HttpOverrides;
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:splitz_app/src/bills/bill_book.dart';
import 'package:splitz_app/src/connect/controller.dart';
import 'package:splitz_app/src/connect/mailbox.dart';
import 'package:splitz_app/src/connect/native.dart';
import 'package:splitz_app/src/ffi/zeconnect_ffi.dart';
import 'package:splitz_app/ui/settle.dart' show SettleScreen;
import 'package:splitz_core/host.dart' as splitz;
import 'package:splitz_core/splitz_core.dart' as protocol;
import 'package:splitz_host/splitz_host.dart';

import 'bill_sync_test.dart' show CountingRelay, Planter;
import 'bill_ui_test.dart' show settle, tall, textOf;
import 'fixtures.dart';
import 'local_mailbox.dart';
import 'swap_test.dart' show usdcBase;
import 'test_wallet.dart';

const port = int.fromEnvironment('SPLITZ_SWAP_REFUSED_PORT', defaultValue: 18903);
const deposit = 't1ZGyMmS4GN1CmUixCXrKgpfB7RuUDGsrRe';
const now = 1800000000;
Uint8List tx(int b) => Uint8List.fromList(List.filled(32, b));

/// A creator who writes entries the app offers no button for.
class Signing extends Planter {
  Signing(super.me, this.seed);
  final List<int> seed;
  @override
  splitz.SignEntry? get sign => SplitsSigner().signerFor(seed);
}

/// Ann owes Mallory on Mallory's bill, and both read it from one relay.
class Bill {
  final relay = CountingRelay();
  final malStorage = InMemoryBillStorage(), malSecrets = InMemorySecretStore();
  final annStorage = InMemoryBillStorage(), annSecrets = InMemorySecretStore();
  late final mal = BillBook(storage: malStorage, secrets: malSecrets, relay: relay);
  late BillBook ann = annAgain();
  late final String id;

  BillBook annAgain() => BillBook(storage: annStorage, secrets: annSecrets, relay: relay, network: Network.main);

  Future<void> make({required bool swap}) async {
    await mal.load();
    await ann.load();
    id = await mal.createBill(name: 'Dinner', myName: 'Mallory', currency: 'USD', people: const []);
    await mal.setPayout(
        billId: id, id: mal.me, payout: swap ? usdcBase : const protocol.Payout(type: 'zec', address: mainOrchardUa4));
    await mal.setRate(billId: id, typed: '1391.88');
    final invite = (await mal.shareBill(id)).invite;
    await mal.syncAll();
    await ann.joinScanned(invite, myName: 'Ann');
    await ann.syncAll();
    await mal.syncAll();
    await mal.addExpense(billId: id, paidBy: mal.me, amount: '100', among: {ann.me, mal.me});
    await mal.close(id);
    await mal.syncAll();
    await ann.syncAll();
  }

  Future<List<String>> _withdraw(Iterable<String> targets) async {
    final host = Signing(mal.me, await SplitsKeys(store: malSecrets).ensureIdentitySeed(const WalletAccount(id: 'splitz-app')));
    final voids = <String>[];
    for (final t in targets) {
      final e = await splitz.signEntry(host: host, entry: splitz.voidEntry(host: host, targetId: t), billId: id);
      await BillStore(malStorage).merge(id, [e]);
      voids.add(e['id'] as String);
    }
    await mal.syncAll();
    return voids;
  }

  /// Mallory withdraws her expense and Ann's join (SPEC §10.8); the ids of
  /// the withdrawals.
  Future<List<String>> takeAnnOff() async => _withdraw([
        for (final e in await BillStore(malStorage).read(id))
          if (e['kind'] == 'addExpense' || (e['kind'] == 'joinBill' && e['author'] == ann.me)) e['id'] as String,
      ]);

  /// Withdraws those withdrawals.
  Future<void> putAnnBack(List<String> voids) => _withdraw(voids);

  /// Ann's copy of the log is damaged on her device.
  Future<String> damage() async {
    final key = (await annStorage.keys('splitz_bill_')).single;
    final good = (await annStorage.read(key))!;
    await annStorage.write(key, '{damaged');
    return good;
  }

  Future<void> repair(String good) async => annStorage.write((await annStorage.keys('splitz_bill_')).single, good);
}

void main() {
  setUpAll(loadConnectLibrary);
  setUp(() => HttpOverrides.global = null);
  late LocalMailbox server;
  setUpAll(() async => server = await startLocalMailbox(const String.fromEnvironment('SPLITZ_MAILBOX_BIN'), port));
  tearDownAll(() => server.kill());

  ConnectController controller(MemorySessionStore store) => ConnectController(
      route: server.route,
      store: store,
      mailbox: Mailbox(server.route),
      clock: () => now,
      pollEvery: const Duration(hours: 1));

  /// Ann's wallet with a payment to somebody else out, then the one from the bill.
  Future<(Bill, ConnectController, MemorySessionStore, TestWallet, Uint8List, Uint8List)> sent({required bool swap}) async {
    final b = Bill();
    await b.make(swap: swap);
    final store = MemorySessionStore();
    final c = controller(store);
    b.ann.attach(c);
    await c.open();
    await c.startPairing();
    final w = TestWallet(multi: true, now: () => now, network: Network.main, swaps: true, queries: true);
    await w.pair(c.offerText!, () => c.poll());
    await c.confirmCodes();
    const spec = PaymentSpec(address: mainOrchardUa4, amountZat: 1000, label: null);
    expect(await b.ann.requestDirectPay(c, const [spec]), isNull);
    final other = (await w.nextRequest()).requestId;
    final Uint8List req;
    if (swap) {
      expect(await b.ann.swapThroughWallet(billId: b.id, to: b.mal.me, connect: c), isNull);
      req = (await w.nextSwapRequest()).requestId;
    } else {
      expect(await b.ann.settleUp(b.id, c, reviewedUri: b.ann.view(b.id)!.owed!.uri), isNull);
      req = (await w.nextRequest()).requestId;
    }
    return (b, c, store, w, req, other);
  }

  Future<void> broadcast(TestWallet w, Uint8List req, {required bool swap, String quoted = ''}) => swap
      ? w.answerSwap(req, ResultStatus.broadcast,
          txid: tx(7), provider: 'near-intents', depositAddress: deposit, reference: 'corr-1')
      : w.answer(req, ResultStatus.broadcast, txid: tx(7));

  Future<void> polls(ConnectController c) async {
    for (var i = 0; i < 30; i++) {
      await c.poll();
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
  }

  test('taken off the bill with a swap out: the answer is kept, the next one is read, '
      'and the record goes in when the bill takes it again', () async {
    final (b, c, store, w, req, other) = await sent(swap: true);
    final voids = await b.takeAnnOff();
    await b.ann.syncAll();
    await broadcast(w, req, swap: true);
    await w.answer(other, ResultStatus.broadcast, txid: tx(9));
    await polls(c);
    expect(c.error, isNull);
    expect(b.ann.directPays.single.state, RequestPhase.broadcast);
    final held = b.ann.swapSendOf(b.id)!;
    expect((held.txid, held.depositAddress, held.reference), (hexOf(tx(7)), deposit, 'corr-1'));
    expect(held.refusedWords, allOf(contains('Your wallet sent this swap'), contains("Don't pay this again")));
    expect(b.ann.sendOut(b.id), isTrue);
    // Nothing else is paid from the bill meanwhile.
    expect(await b.ann.swapThroughWallet(billId: b.id, to: b.mal.me, connect: c), isNotNull);
    // A sync in which nothing changed keeps it.
    await b.ann.syncAll();
    expect(b.ann.swapSendOf(b.id)!.encode(), held.encode());

    // The app restarts; the bill is as it was, then takes her back.
    c.dispose();
    b.ann = b.annAgain();
    await b.ann.load();
    final c2 = controller(store);
    b.ann.attach(c2);
    await c2.open();
    await polls(c2);
    expect(b.ann.swapSendOf(b.id)!.encode(), held.encode());
    // A status that says less than the answer did changes nothing.
    expect(await b.ann.checkSwapWithWallet(b.id, c2), isNull);
    await w.answerRequestStatus(await w.nextRequestStatusQuery(), RequestState.builtUnsent, txid: tx(7));
    await polls(c2);
    expect(b.ann.swapSendOf(b.id)!.encode(), held.encode());
    expect(b.ann.heardFor(b.id), isNull);
    await b.putAnnBack(voids);
    await b.ann.syncAll();
    expect(b.ann.swapSendHeld(b.id), isFalse);
    final p = b.ann.view(b.id)!.payments.single;
    expect((p.method, p.reference, p.zatoshi), ('swap', 'corr-1', held.zatoshi));
    // It went out with the same sync.
    await b.mal.syncAll();
    expect(b.mal.view(b.id)!.payments.single.id, p.id);
    c2.dispose();
  }, timeout: const Timeout(Duration(minutes: 2)));

  test('control: still on the bill, the swap is recorded and nothing is held', () async {
    final (b, c, _, w, req, other) = await sent(swap: true);
    await broadcast(w, req, swap: true);
    await w.answer(other, ResultStatus.broadcast, txid: tx(9));
    await polls(c);
    expect(b.ann.swapSendHeld(b.id), isFalse);
    expect(b.ann.view(b.id)!.payments.single.reference, 'corr-1');
    expect(b.ann.directPays.single.state, RequestPhase.broadcast);
    c.dispose();
  }, timeout: const Timeout(Duration(minutes: 2)));

  for (final swap in [true, false]) {
    test('a bill whose log will not read holds its own ${swap ? 'swap' : 'payment'} and no other answer', () async {
      final (b, c, _, w, req, other) = await sent(swap: swap);
      final good = await b.damage();
      await broadcast(w, req, swap: swap);
      await w.answer(other, ResultStatus.broadcast, txid: tx(9));
      await polls(c);
      expect(b.ann.directPays.single.state, RequestPhase.broadcast);
      if (swap) {
        expect(b.ann.swapSendOf(b.id)!.refused, isNotNull);
      } else {
        expect(b.ann.heardFor(b.id), allOf(contains('Your wallet sent this payment'), contains("Don't pay this again")));
      }
      await b.repair(good);
      if (swap) {
        await b.ann.syncAll();
      } else {
        // The wallet is asked where the transaction it named stands.
        await b.ann.refresh();
        expect(b.ann.heldTxid(b.id), hexOf(tx(7)));
        expect(await b.ann.checkWithWallet(b.id, c), isNull);
        final asked = await w.nextRequestStatusQuery();
        await w.answerRequestStatus(asked, RequestState.mined, txid: tx(7), height: 5);
        await polls(c);
      }
      expect(b.ann.sendOut(b.id), isFalse);
      expect(b.ann.view(b.id)!.payments, hasLength(1));
      c.dispose();
    }, timeout: const Timeout(Duration(minutes: 2)));
  }

  testWidgets('the settle screen says the wallet sent it, and the person can give the record up', (t) async {
    tall(t);
    late Bill b;
    late ConnectController c;
    await t.runAsync(() async {
      final (bill, conn, _, w, req, _) = await sent(swap: true);
      (b, c) = (bill, conn);
      await b.takeAnnOff();
      await b.ann.syncAll();
      await broadcast(w, req, swap: true);
      await polls(c);
    });
    await t.pumpWidget(MaterialApp(home: SettleScreen(book: b.ann, controller: c, billId: b.id)));
    await settle(t);
    expect(textOf(t, const Key('swapHeld')), b.ann.swapSendOf(b.id)!.refusedWords);
    expect(find.text('It was not sent'), findsNothing);
    await t.tap(find.text('Forget this swap'));
    await settle(t);
    expect(find.textContaining('Your wallet sent it.'), findsOneWidget);
    await t.tap(find.text('Keep'));
    await settle(t);
    expect(b.ann.swapSendHeld(b.id), isTrue);
    await t.tap(find.text('Forget this swap'));
    await settle(t);
    await t.tap(find.byKey(const Key('swapHeldClearYes')));
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
    await settle(t);
    expect(b.ann.swapSendHeld(b.id), isFalse);
    expect(find.byKey(const Key('swapHeld')), findsNothing);
    await t.pumpWidget(const SizedBox());
    await t.runAsync(() async => c.dispose());
  }, timeout: const Timeout(Duration(minutes: 2)));
}
