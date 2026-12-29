// The settle screen's rules around a connected wallet: a settle-up in ZEC
// is paid only from a paired wallet, so without one the screen offers to
// connect and records nothing; paying waits for the creator's close; cash
// and swap rows; and the address rules (zeconnect's own `check_payee`, so
// the native library is loaded).

import 'dart:async' show unawaited;
import 'dart:io' show FileSystemException, HttpOverrides;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:splitz_app/src/bills/bill_book.dart';
import 'package:splitz_app/src/connect/controller.dart';
import 'package:splitz_app/src/connect/mailbox.dart';
import 'package:splitz_app/src/connect/native.dart';
import 'package:splitz_app/src/connect/payee.dart';
import 'package:splitz_app/src/ffi/zeconnect_ffi.dart';
import 'package:splitz_app/ui/bills.dart';
import 'package:splitz_core/host.dart' as splitz;
import 'package:splitz_core/splitz_core.dart' as protocol;
import 'package:splitz_host/splitz_host.dart';

import 'bill_book_test.dart' show AddedPerson, seeded;
import 'counting_pairing.dart';
import 'bill_sync_test.dart' show CountingRelay;
import 'bill_ui_test.dart' show settle, tall, textOf, unpaired;
import 'fixtures.dart';
import 'swap_test.dart' show annOwesBob;
import 'test_wallet.dart';
import 'local_mailbox.dart';

/// [AddedPerson] writing a minute ahead: its rejoin orders after the
/// record the bill was opened with (§10.2 orders by `at` first), never in a
/// tie broken by entry id.
class _LaterPerson extends AddedPerson {
  _LaterPerson(super.me);
  @override
  splitz.Clock get now =>
      () => DateTime.now().add(const Duration(minutes: 1));
}

/// A USD bill at 1391.88 where Ann (this device) owes Bob (Orchard UA) and
/// Cat (Sapling) 10.00 each, Dan [danAddress].
Future<(BillBook, String)> annOwes({
  Network? network = Network.test,
  String danAddress = orchardUa5,
  bool dan = false,
  InMemoryBillStorage? storage,
}) async {
  storage ??= InMemoryBillStorage();
  final book = BillBook(
    storage: storage,
    secrets: await seeded(),
    network: network,
  );
  await book.load();
  final id = await book.createBill(
    name: 'Dinner',
    myName: 'Ann',
    currency: 'USD',
    people: [
      ('Bob', network == Network.main ? mainOrchardUa2 : orchardUa2),
      ('Cat', network == Network.main ? mainOrchardUa4 : orchardUa4),
      if (dan) ('Dan', network == Network.main ? mainOrchardUa4 : orchardUa5),
    ],
  );
  if (dan) {
    // Dan's address as another device may have written it: this device
    // refuses an address it cannot pay at entry, a peer's may not.
    await BillStore(storage).merge(id, [
      splitz.joinBill(host: _LaterPerson('dan'), name: 'Dan', payTo: danAddress),
    ]);
    await book.refresh();
    expect(book.view(id)!.bill.participant('dan')!.payTo, danAddress);
  }
  await book.setRate(billId: id, typed: '1391.88');
  for (final who in ['bob', 'cat', if (dan) 'dan']) {
    await book.addExpense(
      billId: id,
      paidBy: who,
      amount: '10',
      among: {book.me, who},
    );
  }
  return (book, id);
}

void main() {
  setUpAll(loadConnectLibrary);

  // A record written under a fresh id has landed when the bill listing
  // fails after it: the call returns, the failure is in error, and the
  // record is there once the listing works again. Thrown, it would read as
  // not recorded and invite a second record of the same money.
  group('the bill listing fails after a payment record is written', () {
    Future<void> landed(BillBook book, ListingFails storage, String id,
        Future<void> Function() record, bool Function(protocol.PaymentRecord) wanted) async {
      storage.failing = true;
      await record();
      expect(book.error, startsWith('The bills could not be listed:'));
      storage.failing = false;
      await book.refresh();
      expect(book.view(id)!.payments.where(wanted), hasLength(1));
    }

    test('a cash payment received from someone added by hand', () async {
      final storage = ListingFails();
      final (book, id) = await annOwes(storage: storage);
      await landed(book, storage, id,
          () => book.recordReceived(billId: id, from: 'cat', amount: '3', how: PaidHow.cash),
          (p) => p.method == 'cash' && p.to == book.me);
    });

    test('cash paid to someone who asked for cash', () async {
      final storage = ListingFails();
      final (book, id) = await annOwesBob(bob: const protocol.Payout(type: 'cash'), storage: storage);
      await landed(book, storage, id, () => book.recordCash(billId: id, to: 'bob'),
          (p) => p.method == 'cash' && p.to == 'bob');
    });

  });

  Future<(BillBook, BillBook, String)> bobJoinsAnnsOpenBill() async {
    final relay = CountingRelay();
    final ann = BillBook(
        storage: InMemoryBillStorage(), secrets: InMemorySecretStore(), relay: relay, network: Network.test);
    final bob = BillBook(
        storage: InMemoryBillStorage(), secrets: InMemorySecretStore(), relay: relay, network: Network.test);
    await ann.load();
    await bob.load();
    final id = await ann.createBill(name: 'D', myName: 'Ann', currency: 'USD', people: const []);
    await ann.setPayout(billId: id, id: ann.me, payout: const protocol.Payout(type: 'zec', address: orchardUa5));
    await ann.setRate(billId: id, typed: '1391.88');
    final invite = (await ann.shareBill(id)).invite;
    await ann.syncAll();
    await bob.joinScanned(invite, myName: 'Bob', payTo: orchardUa4);
    await bob.syncAll();
    await ann.syncAll();
    await ann.addExpense(billId: id, paidBy: ann.me, amount: '20', among: {ann.me, bob.me});
    await ann.syncAll();
    await bob.syncAll();
    return (ann, bob, id);
  }

  group('a settle-up through a paired wallet', () {
    late LocalMailbox server;
    setUpAll(() async {
      const bin = String.fromEnvironment('SPLITZ_MAILBOX_BIN');
      server = await startLocalMailbox(
          bin, const int.fromEnvironment('SPLITZ_PAY_OUTSIDE_PORT', defaultValue: 18877));
    });
    tearDownAll(() => server.kill());

    test('by a payer who did not create the open bill, is refused before the '
        'wallet, in words that say it waits for the close', () async {
      HttpOverrides.global = null; // this file's testWidgets answer every request 400
      final (_, bob, id) = await bobJoinsAnnsOpenBill();
      final c = ConnectController(
        route: server.route,
        store: MemorySessionStore(),
        mailbox: Mailbox(server.route),
        pollEvery: const Duration(hours: 1),
      );
      bob.attach(c);
      await c.open();
      await c.startPairing();
      final w = TestWallet(multi: true, now: () => DateTime.now().millisecondsSinceEpoch ~/ 1000);
      await w.pair(c.offerText!, () => c.poll());
      await c.confirmCodes();
      expect(c.phase, Phase.paired);
      final v = bob.view(id)!;
      expect(await bob.settleUp(id, c, reviewedUri: v.owed?.uri),
          'The bill isn\'t closed for settling yet.');
      expect(bob.view(id)!.closed, isFalse);
      expect(await w.tryEvent(), isNull, reason: 'nothing reached the wallet');
      c.dispose();
    });
  });

  testWidgets('the settle screen tells a payer who did not create an open bill '
      'that paying waits for the close', (t) async {
    tall(t);
    late BillBook bob;
    late String id;
    await t.runAsync(() async {
      final r = await bobJoinsAnnsOpenBill();
      bob = r.$2;
      id = r.$3;
    });
    await t.pumpWidget(MaterialApp(home: SettleScreen(book: bob, controller: unpaired(), billId: id)));
    await settle(t);
    expect(textOf(t, const Key('waitsForClose')), 'Paying waits for Ann to close the bill.');
  });

  for (final (lane, payout, rowKey) in [
    ('cash', const protocol.Payout(type: 'cash'), 'payCash0'),
    ('a swap', const protocol.Payout(type: 'swap', asset: 'USDC', chain: 'base', address: '0x1111111111111111111111111111111111111111'), 'paySwap0'),
  ]) {
    testWidgets('a creditor paid by $lane: no row to act on before the close, '
        'and one after it', (t) async {
      tall(t);
      late BillBook ann, bob;
      late String id;
      await t.runAsync(() async {
        (ann, bob, id) = await bobJoinsAnnsOpenBill();
        await ann.setPayout(billId: id, id: ann.me, payout: payout);
        await ann.syncAll();
        await bob.syncAll();
      });
      expect(bob.view(id)!.toPay, isEmpty);
      await t.pumpWidget(MaterialApp(home: SettleScreen(book: bob, controller: unpaired(), billId: id)));
      await settle(t);
      expect(find.byKey(Key(rowKey)), findsNothing);
      expect(textOf(t, const Key('waitsForClose')), 'Paying waits for Ann to close the bill.');
      await t.runAsync(() async {
        await ann.close(id);
        await ann.syncAll();
        await bob.syncAll();
      });
      expect(bob.view(id)!.closed, isTrue);
      await t.pumpWidget(MaterialApp(home: SettleScreen(book: bob, controller: unpaired(), billId: id, key: UniqueKey())));
      await settle(t);
      expect(find.byKey(Key(rowKey)), findsOneWidget);
      expect(find.byKey(const Key('waitsForClose')), findsNothing);
    });
  }

  test('before a wallet is paired, a TEX, Sapling, Sapling-only Unified or '
      'other-network address is not shown as payable; a transparent one and an '
      'Orchard one on the network are, the latter alone or beside Sapling', () async {
    for (final (address, network) in [
      (transparent7, Network.main),
      (publicMainP2pkh, Network.test),
      (tex9, Network.test),
      (sapling4, Network.test),
      (mainSapling4, Network.main),
      (saplingOnlyUa4, Network.test),
      (p2pkhSaplingUa4, Network.test),
      (mainOrchardUa4, Network.test),
      (orchardUa5, Network.main),
    ]) {
      final (book, id) = await annOwes(network: network, dan: true, danAddress: address);
      final v = book.view(id)!;
      expect(v.toPay.any((l) => l.id == 'dan'), isFalse, reason: address);
      expect(v.unpayable.map((u) => u.$1), contains('Dan'), reason: address);
    }
    final (book, id) = await annOwes(network: Network.main, dan: true, danAddress: mainOrchardUa4);
    expect(book.view(id)!.toPay.any((l) => l.id == 'dan'), isTrue);
    final (both, tid) = await annOwes(dan: true, danAddress: saplingOrchardUa8);
    expect(both.view(tid)!.toPay.any((l) => l.id == 'dan'), isTrue);
    final (t, pid) = await annOwes(dan: true, danAddress: transparent7);
    expect(t.view(pid)!.toPay.any((l) => l.id == 'dan'), isTrue);
    // A bill holding a Sapling-only payee still pays everyone else.
    final (s, sid) = await annOwes(dan: true, danAddress: saplingOnlyUa4);
    expect(s.view(sid)!.toPay.map((l) => l.id), unorderedEquals(['bob', 'cat']));
    expect(s.view(sid)!.unpayable, [('Dan', unpayableWords['bad_address'])]);
  });

  group('with no wallet paired', () {
    testWidgets('the settle screen lists who is owed, offers no way to pay '
        'them, and its button connects a wallet', (t) async {
      tall(t);
      late BillBook book;
      late String id;
      await t.runAsync(() async => (book, id) = await annOwes());
      final c = CountingPairing();
      await t.pumpWidget(MaterialApp(home: const Text('home', key: Key('homeRoot'))));
      final nav = t.state<NavigatorState>(find.byType(Navigator));
      unawaited(nav.push(MaterialPageRoute<void>(builder: (_) => SettleScreen(book: book, controller: c, billId: id))));
      unawaited(nav.push(MaterialPageRoute<void>(builder: (_) => SettleScreen(book: book, controller: c, billId: id))));
      await settle(t);
      expect(book.view(id)!.toPay.map((l) => l.id), unorderedEquals(['bob', 'cat']));
      expect(textOf(t, const Key('toPay0')), contains('ZEC'));
      for (final gone in ['payOutside0', 'payOutside1', 'payAnyHint', 'connectHint', 'outsideQr', 'paidOutside']) {
        expect(find.byKey(Key(gone)), findsNothing, reason: gone);
      }
      final button = t.widget<FilledButton>(find.byKey(const Key('settleUp')));
      expect(button.onPressed, isNotNull);
      expect(find.descendant(of: find.byKey(const Key('settleUp')), matching: find.text('Connect Zcash wallet')), findsOneWidget);
      expect(textOf(t, const Key('connectToSettle')), startsWith('Connect a Zcash wallet to settle up.'));
      await t.tap(find.byKey(const Key('settleUp')));
      await settle(t);
      expect(c.starts, 1);
      expect(find.byType(SettleScreen), findsNothing, reason: 'both screens popped to home');
      expect(find.byKey(const Key('homeRoot')), findsOneWidget);
      expect(book.view(id)!.payments, isEmpty);
      expect(book.view(id)!.closed, isFalse, reason: 'connecting writes nothing');
    });

    test('cash is still recorded: it needs no wallet', () async {
      final (book, id) = await annOwesBob(bob: const protocol.Payout(type: 'cash'));
      await book.recordCash(billId: id, to: 'bob');
      expect(book.view(id)!.payments.single.method, 'cash');
    });
  });

  group('an address this device cannot pay is refused where it is typed', () {
    const words = notPayableHereWords;
    Future<String?> refusal(Future<Object?> Function() f) async {
      try {
        await f();
        return null;
      } on BillRefusal catch (e) {
        return e.words;
      }
    }

    test('creating a bill: TEX, Sapling and another network refused, and a transparent address nobody chose; Orchard taken', () async {
      final book = BillBook(storage: InMemoryBillStorage(), secrets: await seeded(), network: Network.test);
      await book.load();
      expect(
          await refusal(() => book.createBill(name: 'D', myName: 'Ann', currency: 'USD', people: [('Bob', transparent7)])),
          publicUnchosenWords);
      for (final bad in [
        publicMainP2pkh,
        tex9,
        mainOrchardUa4,
        'not an address',
        sapling4,
        mainSapling4,
        saplingOnlyUa4,
        p2pkhSaplingUa4,
      ]) {
        expect(
            await refusal(() => book.createBill(name: 'D', myName: 'Ann', currency: 'USD', people: [('Bob', bad)])),
            words,
            reason: bad);
      }
      // A Sapling payee second among two refuses the whole bill.
      expect(
          await refusal(() => book.createBill(
              name: 'D', myName: 'Ann', currency: 'USD', people: [('Bob', orchardUa2), ('Cat', saplingOnlyUa4)])),
          words);
      expect(book.bills, isEmpty);
      expect(await refusal(() => book.createBill(name: 'D', myName: 'Ann', currency: 'USD', people: [('Bob', orchardUa2)])),
          isNull);
      expect(
          await refusal(() => book.createBill(name: 'E', myName: 'Ann', currency: 'USD', people: [('Bob', saplingOrchardUa8)])),
          isNull);
    });

    test('setting an address and joining: the same rule', () async {
      final (book, id) = await annOwes();
      expect(await refusal(() => book.setAddress(billId: id, id: 'bob', address: transparent7)), publicUnchosenWords);
      expect(await refusal(() => book.setAddress(billId: id, id: 'bob', address: saplingOnlyUa4)), words);
      expect(await refusal(() => book.setAddress(billId: id, id: 'bob', address: sapling4)), words);
      expect(book.view(id)!.bill.participant('bob')!.payTo, orchardUa2, reason: 'unchanged');
      expect(await refusal(() => book.setAddress(billId: id, id: 'bob', address: orchardUa3)), isNull);

      final relay = CountingRelay();
      final ann = BillBook(storage: InMemoryBillStorage(), secrets: InMemorySecretStore(), relay: relay, network: Network.test);
      final bob = BillBook(storage: InMemoryBillStorage(), secrets: InMemorySecretStore(), relay: relay, network: Network.test);
      await ann.load();
      await bob.load();
      final bill = await ann.createBill(name: 'D', myName: 'Ann', currency: 'USD', people: const []);
      final invite = (await ann.shareBill(bill)).invite;
      await ann.syncAll();
      expect(await refusal(() => bob.joinScanned(invite, myName: 'Bob', payTo: tex9)), words);
      expect(await refusal(() => bob.joinScanned(invite, myName: 'Bob', payTo: sapling4)), words);
      expect(bob.view(bill), isNull, reason: 'nothing joined');
      expect(await refusal(() => bob.joinScanned(invite, myName: 'Bob', payTo: orchardUa4)), isNull);
    });

    test('a book with no network takes a payable address of any network, and no other', () async {
      final book = BillBook(storage: InMemoryBillStorage(), secrets: await seeded(), network: null);
      await book.load();
      expect(await refusal(() => book.createBill(name: 'D', myName: 'Ann', currency: 'USD', people: [('Bob', orchardUa4)])),
          isNull);
      expect(
          await refusal(() => book.createBill(name: 'D', myName: 'Ann', currency: 'USD', people: [('Bob', transparent7)])),
          publicUnchosenWords);
      for (final no in [tex9, sapling4]) {
        expect(await refusal(() => book.createBill(name: 'D', myName: 'Ann', currency: 'USD', people: [('Bob', no)])),
            words);
      }
    });
  });
}

/// Storage whose bill listing throws while [failing] is set.
class ListingFails extends InMemoryBillStorage {
  bool failing = false;
  @override
  Future<List<String>> keys(String prefix) async {
    if (failing) throw const FileSystemException('listing failed');
    return super.keys(prefix);
  }
}

