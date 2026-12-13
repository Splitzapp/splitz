// Paying from a wallet Splitz is not connected to: each person by a QR code
// of a URI paying them alone, then "I've paid", which records the payment
// for the payee to confirm. The address rules are zeconnect's own
// (`check_payee`), so the native library is loaded.

import 'dart:io' show FileSystemException, HttpOverrides;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:splitz_app/src/bills/bill_book.dart';
import 'package:splitz_app/src/connect/controller.dart';
import 'package:splitz_app/src/connect/mailbox.dart';
import 'package:splitz_app/src/connect/native.dart';
import 'package:splitz_app/src/ffi/zeconnect_ffi.dart';
import 'package:splitz_app/ui/bills.dart';
import 'package:splitz_core/host.dart' as splitz;
import 'package:splitz_core/splitz_core.dart' as protocol;
import 'package:splitz_host/splitz_host.dart';

import 'bill_book_test.dart' show AddedPerson, seeded;
import 'bill_sync_test.dart' show CountingRelay;
import 'bill_ui_test.dart' show settle, tall, textOf, unpaired;
import 'fixtures.dart';
import 'swap_test.dart' show annOwesBob;
import 'test_wallet.dart';
import 'local_mailbox.dart';

final txA = 'ab' * 32;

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
  String danAddress = sapling5,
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
      ('Cat', network == Network.main ? mainSapling4 : sapling4),
      if (dan) ('Dan', network == Network.main ? mainSapling4 : sapling5),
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

PayLine lineTo(BillView v, String id) => v.toPay.firstWhere((l) => l.id == id);

Future<String?> pay(BillBook book, String id, PayLine l, {String txid = '', bool asShown = false}) async {
  try {
    await book.paidOutside(
      billId: id,
      to: l.id,
      shownZat: l.zat,
      shownAddress: l.address,
      txid: txid,
      sentAsShown: asShown ? l : null,
    );
    return null;
  } on BillRefusal catch (e) {
    return e.words;
  }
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

    test('"I already sent what was shown"', () async {
      final storage = ListingFails();
      final (book, id) = await annOwes(storage: storage);
      final shown = lineTo(book.view(id)!, 'bob');
      await book.setAddress(billId: id, id: 'bob', address: orchardUa3);
      await landed(book, storage, id, () => book.paidOutside(
            billId: id, to: 'bob', shownZat: shown.zat, shownAddress: shown.address, sentAsShown: shown),
          (p) => p.to == 'bob' && p.zatoshi == shown.zat);
    });

    test('"I\'ve paid" with no transaction id', () async {
      final storage = ListingFails();
      final (book, id) = await annOwes(storage: storage);
      final l = lineTo(book.view(id)!, 'cat');
      await landed(book, storage, id, () => book.paidOutside(
            billId: id, to: 'cat', shownZat: l.zat, shownAddress: l.address),
          (p) => p.to == 'cat');
    });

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

    test('a refusal before anything is written is still thrown', () async {
      final storage = ListingFails();
      final (book, id) = await annOwes(storage: storage);
      final l = lineTo(book.view(id)!, 'bob');
      storage.failing = true;
      expect(await pay(book, id, l, txid: 'nope'), 'A transaction id is 64 hex digits.');
      storage.failing = false;
      await book.refresh();
      expect(book.view(id)!.payments, isEmpty);
    });
  });

  test('the creator\'s bill is closed before the code is shown, so what was '
      'shown is what is recorded', () async {
    final (book, id) = await annOwes();
    expect(book.view(id)!.closed, isFalse);
    await book.prepareOutside(id);
    expect(book.view(id)!.closed, isTrue);
    final shown = lineTo(book.view(id)!, 'bob');
    // an expense while the code is open is refused: the bill is closed
    String? why;
    try {
      await book.addExpense(billId: id, paidBy: 'bob', amount: '4', among: {book.me, 'bob'});
    } on BillRefusal catch (e) {
      why = e.words;
    }
    expect(why, isNotNull);
    expect(await pay(book, id, shown, txid: 'cd' * 32), isNull);
    final p = book.view(id)!.payments.single;
    expect((p.to, p.zatoshi, p.amount), ('bob', shown.zat, shown.minor));
  });

  test('on a closed bill readying the code writes nothing', () async {
    final (book, id) = await annOwes();
    await book.prepareOutside(id);
    final entries = book.view(id)!.folded.bill.payments.length;
    final closed = book.view(id)!.closed;
    await book.prepareOutside(id);
    expect((book.view(id)!.closed, book.view(id)!.folded.bill.payments.length), (closed, entries));
    expect(await pay(book, id, lineTo(book.view(id)!, 'cat')), isNull);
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
    await ann.setPayout(billId: id, id: ann.me, payout: const protocol.Payout(type: 'zec', address: sapling5));
    await ann.setRate(billId: id, typed: '1391.88');
    final invite = (await ann.shareBill(id)).invite;
    await ann.syncAll();
    await bob.joinScanned(invite, myName: 'Bob', payTo: sapling4);
    await bob.syncAll();
    await ann.syncAll();
    await ann.addExpense(billId: id, paidBy: ann.me, amount: '20', among: {ann.me, bob.me});
    await ann.syncAll();
    await bob.syncAll();
    return (ann, bob, id);
  }

  test('a payer who did not create an open bill is refused before any code, '
      'and nothing is written', () async {
    final (ann, bob, id) = await bobJoinsAnnsOpenBill();
    final v = bob.view(id)!;
    expect((v.closed, v.iCreated, v.toPay.length), (false, false, 1));
    String? why;
    try {
      await bob.prepareOutside(id);
    } on BillRefusal catch (e) {
      why = e.words;
    }
    expect(why, isNotNull);
    expect(bob.view(id)!.closed, isFalse);
    // once Ann closes it, Bob readies and pays what he was shown
    await ann.prepareOutside(id);
    await ann.syncAll();
    await bob.syncAll();
    expect(bob.view(id)!.closed, isTrue);
    await bob.prepareOutside(id);
    final line = bob.view(id)!.toPay.single;
    expect(await pay(bob, id, line, txid: 'ef' * 32), isNull);
    expect(bob.view(id)!.payments.single.amount, line.minor);
  });

  test('a payer who did not create the bill, sent before Ann reopened it: '
      '"I already sent" is refused until she closes it again', () async {
    final (ann, bob, id) = await bobJoinsAnnsOpenBill();
    await ann.prepareOutside(id);
    await ann.syncAll();
    await bob.syncAll();
    final shown = bob.view(id)!.toPay.single;
    await ann.reopen(id);
    await ann.addExpense(billId: id, paidBy: ann.me, amount: '4', among: {ann.me, bob.me});
    await ann.syncAll();
    await bob.syncAll();
    expect(bob.view(id)!.closed, isFalse);
    expect(await pay(bob, id, shown, asShown: true), 'The bill isn\'t closed for settling yet.');
    expect(bob.view(id)!.payments, isEmpty);
    // Closed again, what Bob sent is recorded as it was shown.
    await ann.prepareOutside(id);
    await ann.syncAll();
    await bob.syncAll();
    expect(await pay(bob, id, shown, asShown: true), isNull);
    final p = bob.view(id)!.payments.single;
    expect((p.amount, p.zatoshi), (shown.carried, shown.zat));
  });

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

  testWidgets('the settle screen offers a payer who did not create an open bill '
      'no code, and says it waits for the close', (t) async {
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
    expect(find.byKey(const Key('payOutside0')), findsNothing);
    expect(find.byKey(const Key('payAnyHint')), findsNothing);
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
        await ann.prepareOutside(id);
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

  test('each person gets a URI paying them alone', () async {
    final (book, id) = await annOwes();
    final v = book.view(id)!;
    expect([for (final l in v.toPay) l.id], ['bob', 'cat']);
    for (final l in v.toPay) {
      final read = protocol.readRequest(l.uri);
      expect(read.length, 1, reason: l.uri);
      expect(read.single.address, l.address);
      expect(read.single.zatoshi, l.zat);
      expect(l.uri, isNot(contains('address.1')), reason: 'one payment, no index');
    }
  });

  test("I've paid with a txid records it as a claim; that debt is held, the other still owed", () async {
    final (book, id) = await annOwes();
    final before = book.view(id)!;
    final bob = lineTo(before, 'bob');
    expect(before.closed, isFalse);

    expect(await pay(book, id, bob, txid: txA.toUpperCase()), isNull);

    final v = book.view(id)!;
    expect(v.closed, isTrue, reason: 'recording a payment closes the bill (SPEC §14.9)');
    final p = v.payments.single;
    expect(p.from, book.me);
    expect(p.to, 'bob');
    expect(p.method, 'shieldedZec');
    expect(p.reference, txA);
    expect(p.zatoshi, bob.zat);
    expect(p.amount, bob.minor);
    expect(p.paidAtRate!.minorUnitsPerZec, 139188);
    expect(v.bill.confirmedPayments, isEmpty, reason: 'a claim until Bob confirms');
    expect([for (final l in v.toPay) l.id], ['cat']);
    expect([for (final a in v.awaiting) a.to], ['bob']);

    // Bob is no longer offered, so a second "I've paid" is refused.
    expect(await pay(book, id, bob, txid: txA), 'The bill changed. Check the amounts.');
    expect(book.view(id)!.payments.length, 1);
  });

  test('without a txid the record has no reference; the creator confirms for Bob and it settles', () async {
    final (book, id) = await annOwes();
    final bob = lineTo(book.view(id)!, 'bob');
    expect(await pay(book, id, bob), isNull);
    var v = book.view(id)!;
    expect(v.payments.single.reference, isNull);

    final line = v.toConfirm.single;
    expect(line.confirmer, 'bob');
    await book.confirmReceived(
      billId: id,
      paymentId: line.payment.id,
      reviewedDigest: line.digest,
      confirmer: line.confirmer,
    );
    v = book.view(id)!;
    expect(v.bill.confirmedPayments, contains(line.payment.id));
    expect([for (final l in v.toPay) l.id], ['cat']);
    expect(v.awaiting, isEmpty);
  });

  test('a txid that is not 64 hex digits is refused and nothing is written', () async {
    final (book, id) = await annOwes();
    final bob = lineTo(book.view(id)!, 'bob');
    for (final bad in ['ab' * 31, '${'ab' * 31}zz', '${'ab' * 32}0', 'tx $txA']) {
      expect(await pay(book, id, bob, txid: bad), 'A transaction id is 64 hex digits.', reason: bad);
    }
    final v = book.view(id)!;
    expect(v.payments, isEmpty);
    expect(v.closed, isFalse, reason: 'a refusal leaves the bill open');
  });

  test('an amount or address other than the one shown is refused', () async {
    final (book, id) = await annOwes();
    final bob = lineTo(book.view(id)!, 'bob');
    final cat = lineTo(book.view(id)!, 'cat');
    for (final (zat, address) in [
      (bob.zat + 1, bob.address),
      (bob.zat - 1, bob.address),
      (bob.zat, cat.address),
    ]) {
      final why = await pay(book, id, PayLine(bob.to, bob.minor, zat, address, id: 'bob'));
      expect(why, 'The bill changed. Check the amounts.');
    }
    // Somebody not in the settle-up.
    expect(await pay(book, id, PayLine('Ann', 1, bob.zat, bob.address, id: book.me)),
        'The bill changed. Check the amounts.');
    // The bill changed after it was shown: a new expense moves Bob's debt.
    await book.addExpense(billId: id, paidBy: 'bob', amount: '4', among: {book.me, 'bob'});
    expect(await pay(book, id, bob), 'The bill changed. Check the amounts.');
    expect(await pay(book, id, lineTo(book.view(id)!, 'bob')), isNull);
    expect(book.view(id)!.payments.length, 1);
  });

  group('sent as shown, before the bill changed', () {
    for (final (what, change) in <(String, Future<void> Function(BillBook, String))>[
      ('address', (book, id) => book.setAddress(billId: id, id: 'bob', address: orchardUa3)),
      ('amount', (book, id) async {
        await book.reopen(id);
        await book.addExpense(billId: id, paidBy: 'bob', amount: '4', among: {book.me, 'bob'});
      }),
    ]) {
      test('Bob\'s $what changed: recorded as it was shown, and the rest waits', () async {
        final (book, id) = await annOwes();
        await book.prepareOutside(id);
        final bob = lineTo(book.view(id)!, 'bob');
        expect(bob.carried, bob.minor);
        await change(book, id);
        final now = lineTo(book.view(id)!, 'bob');
        expect((now.zat, now.address), isNot((bob.zat, bob.address)));
        expect(await pay(book, id, bob), 'The bill changed. Check the amounts.');
        expect(book.view(id)!.payments, isEmpty);

        expect(await pay(book, id, bob, txid: txA, asShown: true), isNull);
        final v = book.view(id)!;
        expect(v.closed, isTrue);
        final p = v.payments.single;
        expect((p.to, p.method, p.reference), ('bob', 'shieldedZec', txA));
        expect(p.amount, bob.carried);
        expect(p.zatoshi, bob.zat);
        expect(p.paidAtRate!.minorUnitsPerZec, 139188);
        expect([for (final l in v.toPay) l.id], ['cat'], reason: 'what Bob is owed waits for his confirmation (§14.4)');
      });
    }

    test('a line that does not match what is recorded is refused', () async {
      final (book, id) = await annOwes();
      await book.prepareOutside(id);
      final bob = lineTo(book.view(id)!, 'bob');
      await book.setAddress(billId: id, id: 'bob', address: orchardUa3);
      Future<String?> as(PayLine l, {int? zat, String? address}) async {
        try {
          await book.paidOutside(
            billId: id,
            to: 'bob',
            shownZat: zat ?? l.zat,
            shownAddress: address ?? l.address,
            sentAsShown: l,
          );
          return null;
        } on BillRefusal catch (e) {
          return e.words;
        }
      }
      expect(await as(bob, zat: bob.zat + 1), 'The bill changed. Check the amounts.');
      expect(await as(bob, address: lineTo(book.view(id)!, 'cat').address), 'The bill changed. Check the amounts.');
      expect(await as(PayLine(bob.to, bob.minor, bob.zat, bob.address, id: 'cat', carried: bob.minor, rate: bob.rate)),
          'The bill changed. Check the amounts.');
      expect(await as(PayLine(bob.to, bob.minor, bob.zat, bob.address, id: 'bob', rate: bob.rate)),
          'That line carries no debt to record.');
      expect(await as(PayLine(bob.to, bob.minor, bob.zat, bob.address, id: 'bob', carried: 0, rate: bob.rate)),
          'That line carries no debt to record.');
      expect(await as(PayLine(bob.to, bob.minor, bob.zat, bob.address, id: 'bob', carried: bob.minor)),
          'That line carries no debt to record.');
      expect(book.view(id)!.payments, isEmpty);
    });

    test('somebody who is not in the bill is refused', () async {
      final (book, id) = await annOwes();
      await book.prepareOutside(id);
      final bob = lineTo(book.view(id)!, 'bob');
      final zed = PayLine('Zed', bob.minor, bob.zat, bob.address, id: 'zed', carried: bob.minor, rate: bob.rate);
      expect(await pay(book, id, zed, asShown: true), 'They are no longer in the bill.');
      expect(book.view(id)!.payments, isEmpty);
    });

    test('a line still asked for records what is asked', () async {
      final (book, id) = await annOwes();
      final bob = lineTo(book.view(id)!, 'bob');
      expect(await pay(book, id, bob, asShown: true), isNull);
      final p = book.view(id)!.payments.single;
      expect((p.amount, p.zatoshi), (bob.carried, bob.zat));
    });
  });

  test('a transparent, TEX or other-network address is not offered and cannot be recorded', () async {
    for (final (address, network) in [
      (transparent7, Network.test),
      (tex9, Network.test),
      (mainSapling4, Network.test),
      (sapling5, Network.main),
    ]) {
      final (book, id) = await annOwes(network: network, dan: true, danAddress: address);
      final v = book.view(id)!;
      expect(v.toPay.any((l) => l.id == 'dan'), isFalse, reason: address);
      expect(v.unpayable.map((u) => u.$1), contains('Dan'), reason: address);
      final why = await pay(book, id, PayLine('Dan', 1000, 71844, address, id: 'dan'));
      expect(why, 'The bill changed. Check the amounts.', reason: address);
    }
    // Mainnet takes a mainnet Sapling address.
    final (book, id) = await annOwes(network: Network.main, dan: true, danAddress: mainSapling4);
    expect(book.view(id)!.toPay.any((l) => l.id == 'dan'), isTrue);
  });

  test('two taps at once record one payment', () async {
    final (book, id) = await annOwes();
    final bob = lineTo(book.view(id)!, 'bob');
    final both = await Future.wait([pay(book, id, bob), pay(book, id, bob)]);
    expect(both.where((w) => w == null).length, 1, reason: '$both');
    expect(both, contains('A send from this bill is under way.'));
    expect(book.view(id)!.payments.length, 1);
    // Cat is still paid after.
    expect(await pay(book, id, lineTo(book.view(id)!, 'cat')), isNull);
    expect(book.view(id)!.payments.length, 2);
  });

  test('a build with no pay network records nothing outside a connected wallet', () async {
    final (book, id) = await annOwes(network: null);
    final bob = lineTo(book.view(id)!, 'bob');
    expect(await pay(book, id, bob), 'This build pays only from a connected wallet.');
    expect(book.view(id)!.payments, isEmpty);
  });

  testWidgets('Settle up: Pay Bob, the QR code, then I\'ve paid', (t) async {
    tall(t);
    final (book, id) = (await t.runAsync(annOwes))!;
    await t.pumpWidget(MaterialApp(
      home: SettleScreen(book: book, controller: unpaired(), billId: id),
    ));
    await settle(t);
    expect(find.byKey(const Key('settleUp')), findsNothing);
    expect(find.byKey(const Key('payAnyHint')), findsOneWidget);
    expect(find.text('You → Bob'), findsOneWidget);
    expect(find.text('You → Cat'), findsOneWidget);

    await t.tap(find.text('You → Bob'));
    await t.pumpAndSettle();
    final bob = lineTo(book.view(id)!, 'bob');
    expect(find.byKey(const Key('outsideQr')), findsOneWidget);
    expect((t.widget(find.byKey(const Key('outsideAddress'))) as SelectableText).data, orchardUa2);
    expect(textOf(t, const Key('outsideAmount')), startsWith('${protocol.renderAmount(bob.zat)} ZEC'));

    await t.enterText(find.byKey(const Key('outsideTxid')), 'nope');
    await t.tap(find.byKey(const Key('paidOutside')));
    await settle(t);
    expect(textOf(t, const Key('outsideRefusal')), 'A transaction id is 64 hex digits.');

    await t.enterText(find.byKey(const Key('outsideTxid')), txA);
    await t.tap(find.byKey(const Key('paidOutside')));
    await settle(t);
    expect(find.byKey(const Key('outsideQr')), findsNothing, reason: 'the sheet closes');
    // Bob leaves the rows still to pay; Cat is the only one left.
    expect(find.byKey(const Key('payOutside1')), findsNothing);
    expect(find.byKey(const Key('toPay1')), findsNothing);
    expect(find.text('You → Cat'), findsOneWidget);
    expect(textOf(t, const Key('awaiting0')), 'Waiting for Bob to confirm');
  });

  for (final (what, change) in <(String, Future<void> Function(BillBook, String))>[
    // The creator reopens and adds an expense, as a sync from their other
    // device would bring in.
    ('amount', (book, id) async {
      await book.reopen(id);
      await book.addExpense(billId: id, paidBy: 'bob', amount: '4', among: {book.me, 'bob'});
    }),
    ('address', (book, id) => book.setAddress(billId: id, id: 'bob', address: orchardUa3)),
  ]) {
    testWidgets('the code is taken away when Bob\'s $what changes while it is open', (t) async {
      tall(t);
      final (book, id) = (await t.runAsync(annOwes))!;
      await t.pumpWidget(MaterialApp(
        home: SettleScreen(book: book, controller: unpaired(), billId: id),
      ));
      await settle(t);
      await t.tap(find.text('You → Bob'));
      await t.pumpAndSettle();
      expect(find.byKey(const Key('outsideQr')), findsOneWidget);
      expect(find.byKey(const Key('outsideChanged')), findsNothing);

      await t.runAsync(() => change(book, id));
      await t.pumpAndSettle();
      expect(find.byKey(const Key('outsideQr')), findsNothing);
      expect(find.byKey(const Key('outsideAddress')), findsNothing);
      expect(find.byKey(const Key('copyAmount')), findsNothing);
      expect(find.byKey(const Key('paidOutside')), findsNothing);
      expect(textOf(t, const Key('outsideChanged')), startsWith('The bill changed while this was open.'));
      expect(find.byKey(const Key('outsideSentAsShown')), findsOneWidget);

      await t.tap(find.byKey(const Key('outsideClose')));
      await t.pumpAndSettle();
      expect(find.byKey(const Key('outsideChanged')), findsNothing);
      // Opened again, it shows what is owed now.
      await t.tap(find.text('You → Bob'));
      await t.pumpAndSettle();
      final bob = lineTo(book.view(id)!, 'bob');
      expect(find.byKey(const Key('outsideQr')), findsOneWidget);
      expect((t.widget(find.byKey(const Key('outsideAddress'))) as SelectableText).data, bob.address);
      expect(textOf(t, const Key('outsideAmount')), startsWith('${protocol.renderAmount(bob.zat)} ZEC'));
      expect(book.view(id)!.payments, isEmpty);
    });
  }

  testWidgets('sent before the change: "I already sent" records what was shown', (t) async {
    tall(t);
    final (book, id) = (await t.runAsync(annOwes))!;
    await t.pumpWidget(MaterialApp(
      home: SettleScreen(book: book, controller: unpaired(), billId: id),
    ));
    await settle(t);
    await t.tap(find.text('You → Bob'));
    await t.pumpAndSettle();
    final shown = lineTo(book.view(id)!, 'bob');
    await t.runAsync(() => book.setAddress(billId: id, id: 'bob', address: orchardUa3));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const Key('outsideSentAsShown')));
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 200)));
    await t.pumpAndSettle();
    expect(find.byKey(const Key('outsideChanged')), findsNothing, reason: 'the sheet closes once recorded');
    final p = book.view(id)!.payments.single;
    expect((p.to, p.amount, p.zatoshi), ('bob', shown.carried, shown.zat));
  });

  testWidgets('a change to someone else\'s line leaves Bob\'s code shown', (t) async {
    tall(t);
    final (book, id) = (await t.runAsync(annOwes))!;
    await t.pumpWidget(MaterialApp(
      home: SettleScreen(book: book, controller: unpaired(), billId: id),
    ));
    await settle(t);
    await t.tap(find.text('You → Bob'));
    await t.pumpAndSettle();
    await t.runAsync(() => book.setAddress(billId: id, id: 'cat', address: orchardUa3));
    await t.pumpAndSettle();
    expect(find.byKey(const Key('outsideQr')), findsOneWidget);
    expect(find.byKey(const Key('outsideChanged')), findsNothing);
  });

  group('an address this device cannot pay is refused where it is typed', () {
    const words = 'That is not a shielded Zcash address on this network. '
        'Paste a Unified, Orchard or Sapling address.';
    Future<String?> refusal(Future<Object?> Function() f) async {
      try {
        await f();
        return null;
      } on BillRefusal catch (e) {
        return e.words;
      }
    }

    test('creating a bill: transparent, TEX and another network refused; shielded taken', () async {
      final book = BillBook(storage: InMemoryBillStorage(), secrets: await seeded(), network: Network.test);
      await book.load();
      for (final bad in [transparent7, tex9, mainSapling4, 'not an address']) {
        expect(
            await refusal(() => book.createBill(name: 'D', myName: 'Ann', currency: 'USD', people: [('Bob', bad)])),
            words,
            reason: bad);
      }
      expect(book.bills, isEmpty);
      expect(await refusal(() => book.createBill(name: 'D', myName: 'Ann', currency: 'USD', people: [('Bob', orchardUa2)])),
          isNull);
    });

    test('setting an address and joining: the same rule', () async {
      final (book, id) = await annOwes();
      expect(await refusal(() => book.setAddress(billId: id, id: 'bob', address: transparent7)), words);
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
      expect(bob.view(bill), isNull, reason: 'nothing joined');
      expect(await refusal(() => bob.joinScanned(invite, myName: 'Bob', payTo: sapling4)), isNull);
    });

    test('a book with no network checks only that an address is there', () async {
      final book = BillBook(storage: InMemoryBillStorage(), secrets: await seeded(), network: null);
      await book.load();
      expect(await refusal(() => book.createBill(name: 'D', myName: 'Ann', currency: 'USD', people: [('Bob', transparent7)])),
          isNull);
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
