// Settling a bill through the real core and the real mailbox, the test
// playing the wallet (test_wallet.dart). What I owe, as splitz_host computes
// it, goes to the wallet as one request; the wallet's answer decides whether
// the bill records a payment.
//
//   flutter test test/bill_settle_test.dart \
//     --dart-define=SPLITZ_LIBRARY=$PWD/../../zeconnect/ffi/target/debug/libzeconnect_ffi.dylib \
//     --dart-define=SPLITZ_MAILBOX_BIN=$PWD/../../zeconnect/mailbox/target/debug/zeconnect-mailbox
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:splitz_app/src/bills/bill_book.dart';
import 'package:splitz_app/src/connect/controller.dart';
import 'package:splitz_app/src/connect/mailbox.dart';
import 'package:splitz_app/src/connect/native.dart';
import 'package:splitz_app/src/ffi/zeconnect_ffi.dart';
import 'package:splitz_app/src/bills/prices.dart';
import 'package:splitz_app/ui/settle.dart' show clearWords;
import 'package:splitz_core/host.dart' as splitz;
import 'package:splitz_core/splitz_core.dart' as protocol;
import 'package:splitz_host/splitz_host.dart';

import 'bill_book_test.dart' show AddedPerson;
import 'fake_prices.dart';
import 'fixtures.dart';
import 'test_wallet.dart';
import 'local_mailbox.dart';

const port = int.fromEnvironment('SPLITZ_BILLS_PORT', defaultValue: 18802);

void main() {
  late LocalMailbox server;
  var now = 1800000000;

  setUpAll(() async {
    loadConnectLibrary();
    const bin = String.fromEnvironment('SPLITZ_MAILBOX_BIN');
    server = await startLocalMailbox(bin, port);
  });
  tearDownAll(() => server.kill());

  ConnectController controller(SessionStore store) => ConnectController(
    route: server.route,
    store: store,
    mailbox: Mailbox(server.route),
    clock: () => now,
    pollEvery: const Duration(hours: 1),
  );

  /// One app install: its session store, bill storage and keychain.
  late MemorySessionStore sessions;
  late InMemoryBillStorage storage;
  late InMemorySecretStore secrets;

  Future<(ConnectController, BillBook)> open({LivePrices? prices}) async {
    final c = controller(sessions);
    final book = BillBook(storage: storage, secrets: secrets, prices: prices);
    book.attach(c);
    await book.load();
    await c.open();
    return (c, book);
  }

  Future<(ConnectController, BillBook, TestWallet)> paired({
    bool multi = true,
    bool nu63 = true,
    InMemoryBillStorage? bills,
    LivePrices? prices,
  }) async {
    sessions = MemorySessionStore();
    storage = bills ?? InMemoryBillStorage();
    secrets = InMemorySecretStore();
    final (c, book) = await open(prices: prices);
    await c.startPairing();
    final w = TestWallet(multi: multi, nu63: nu63, now: () => now);
    await w.pair(c.offerText!, () => c.poll());
    await c.confirmCodes();
    expect(c.phase, Phase.paired);
    return (c, book, w);
  }

  /// A USD bill where I owe Bob (Orchard UA) and Cat (Sapling), priced at
  /// the live price when [book] has one, else at a typed 1391.88.
  Future<String> annOwesTwo(BillBook book) async {
    final id = await book.createBill(
      name: 'Dinner',
      myName: 'Ann',
      currency: 'USD',
      people: [('Bob', orchardUa2), ('Cat', orchardUa4)],
    );
    if (book.view(id)!.rate == null) {
      await book.setRate(billId: id, typed: '1391.88');
    }
    await book.addExpense(
      billId: id,
      paidBy: 'bob',
      amount: '10',
      among: {book.me, 'bob', 'cat'},
    );
    await book.addExpense(
      billId: id,
      paidBy: 'cat',
      amount: '10',
      among: {book.me, 'cat'},
    );
    return id;
  }

  Future<void> until(ConnectController c, bool Function() done) async {
    for (var i = 0; i < 100 && !done(); i++) {
      await c.poll();
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(done(), isTrue);
  }

  final txid = Uint8List.fromList(List.generate(32, (i) => 0xa0 + (i % 16)));

  test(
    'settle up sends both debts in one request; broadcast records them',
    () async {
      final (c, book, w) = await paired();
      final id = await annOwesTwo(book);
      expect(book.sendOut(id), isFalse, reason: 'nothing sent yet');
      final before = book.view(id)!;
      final owed = {
        for (final p in before.owed!.request.payments) p.address: p.zatoshi,
      };
      expect(owed.length, 2);
      expect(owed.values.every((z) => z > 0), isTrue);

      expect(await book.settleUp(id, c, reviewedUri: before.owed!.uri), isNull);
      expect(book.view(id)!.closed, isTrue, reason: 'settling closes the bill');
      expect(book.statusOf(id, c), SendStatus.waiting);
      expect(book.sendOut(id), isTrue, reason: 'a held settle-up is a send out');
      expect(
        await book.settleUp(id, c),
        contains('not resolved'),
        reason: 'no second send while one is out',
      );

      final req = await w.nextRequest();
      expect({for (final p in req.payments) p.address: p.amountZat}, owed);
      expect(req.payments.length, 2, reason: 'one request, every creditor');
      expect(
        book.view(id)!.payments,
        isEmpty,
        reason: 'nothing recorded on send',
      );

      await w.answer(req.requestId, ResultStatus.broadcast, txid: txid);
      await until(c, () => book.view(id)!.pending == null);

      final after = book.view(id)!;
      expect(book.statusOf(id, c), SendStatus.none);
      expect(book.sendOut(id), isFalse, reason: 'broadcast: nothing left to recover');
      expect(after.toPay, isEmpty);
      expect(after.owed!.settlements, isEmpty);
      // In the bill's currency, what the request carried for each debt
      // (which person takes §3's remainder cent depends on this install's
      // random id), and the zatoshi it carried at 139188 (§9.2).
      final carried = before.owed!.carriedTo;
      expect(carried.keys.toSet(), {'bob', 'cat'});
      // What vizor_settle_test checks on the device: each payment as the
      // settle screen's line showed it before the send.
      expect({for (final p in after.payments) p.to: (p.amount, p.zatoshi)},
          {for (final l in before.toPay) l.id: (l.minor, l.zat)});
      expect(
        {for (final a in after.awaiting) a.to: a.paid},
        carried,
      );
      expect(
        {
          for (final p in after.payments)
            p.to: (p.amount, p.zatoshi, p.paidAtRate!.minorUnitsPerZec, p.reference),
        },
        {
          'bob': (carried['bob'], owed[orchardUa2], 139188, hexOf(txid)),
          'cat': (carried['cat'], owed[orchardUa4], 139188, hexOf(txid)),
        },
      );
      // §10.5: a payment record is a claim until the payee confirms it, so the
      // balances have not moved.
      expect(after.bill.confirmedPayments, isEmpty);
      expect(
        [for (final b in after.balances) b.minor],
        [for (final b in before.balances) b.minor],
      );
      expect(await book.settleUp(id, c), 'You owe nothing on this bill.');

      // The same answer delivered again records nothing more.
      await book.onResult(
        PaymentResult(
          requestId: req.requestId,
          status: ResultStatus.broadcast,
          txid: txid,
          reason: '',
        ),
      );
      expect(book.view(id)!.payments.length, 2);

      // A restart reads the same.
      final (_, again) = await open();
      expect(again.view(id)!.payments.length, 2);
      expect(again.view(id)!.toPay, isEmpty);
    },
  );

  test(
    'paid to two added people through the wallet, confirmed by the creator '
    'as each of them, the bill reaches zero',
    () async {
      final (c, book, w) = await paired();
      final id = await annOwesTwo(book);
      expect(await book.settleUp(id, c), isNull);
      final req = await w.nextRequest();
      await w.answer(req.requestId, ResultStatus.broadcast, txid: txid);
      await until(c, () => book.view(id)!.pending == null);

      var v = book.view(id)!;
      expect(v.iCreated, isTrue);
      expect({for (final l in v.toConfirm) l.payment.to: l.confirmer}, {
        'bob': 'bob',
        'cat': 'cat',
      });
      expect(v.toConfirm.every(v.vouching), isTrue);
      expect(protocol.netBalances(v.bill).values.any((n) => n != 0), isTrue);
      for (final line in v.toConfirm) {
        await book.confirmReceived(
          billId: id,
          paymentId: line.payment.id,
          reviewedDigest: line.digest,
          confirmer: line.confirmer,
        );
      }
      v = book.view(id)!;
      expect(v.toConfirm, isEmpty);
      expect(v.bill.confirmedPayments.length, 2);
      // splitz_core's numbers, not the app's.
      expect(protocol.netBalances(v.bill), {book.me: 0, 'bob': 0, 'cat': 0});
      expect(protocol.settleBill(v.bill).settlements, isEmpty);
      expect(v.awaiting, isEmpty);
      expect(v.owed!.settlements, isEmpty);
      expect(await book.settleUp(id, c), 'You owe nothing on this bill.');
    },
  );

  test('a not-built answer leaves the debt open and payable again', () async {
    final (c, book, w) = await paired();
    final id = await annOwesTwo(book);
    expect(await book.settleUp(id, c), isNull);
    final req = await w.nextRequest();
    await w.answer(req.requestId, ResultStatus.notBuilt, reason: 'no funds');
    await until(c, () => book.view(id)!.pending == null);
    final v = book.view(id)!;
    expect(v.payments, isEmpty);
    expect(v.toPay.length, 2);
    expect(book.statusOf(id, c), SendStatus.none);
    expect(
      book.unpaidFor(id),
      'The wallet did not build it. Nothing was sent. The wallet says: '
      '“no funds” What you owe is unchanged.',
    );
    expect(await book.settleUp(id, c), isNull);
    expect(book.unpaidFor(id), isNull, reason: 'a new payment is under way');
    final again = await w.nextRequest();
    expect(again.payments.length, 2);
    await w.answer(again.requestId, ResultStatus.broadcast, txid: txid);
    await until(c, () => book.view(id)!.pending == null);
    expect(book.unpaidFor(id), isNull);
  });

  test('an unpaid answer is told for its own bill only, without a reason the '
      'wallet did not give, and with its text made safe to show', () async {
    final (c, book, w) = await paired();
    final id = await annOwesTwo(book);
    final other = await annOwesTwo(book);
    expect(await book.settleUp(id, c), isNull);
    var req = await w.nextRequest();
    await w.answer(req.requestId, ResultStatus.declined);
    await until(c, () => book.view(id)!.pending == null);
    expect(book.unpaidFor(id), 'Declined in the wallet. What you owe is unchanged.');
    expect(book.unpaidFor(other), isNull);

    expect(await book.settleUp(id, c), isNull);
    req = await w.nextRequest();
    PaymentResult said(String reason) => PaymentResult(
      requestId: req.requestId,
      status: ResultStatus.notBuilt,
      txid: Uint8List(32),
      reason: reason,
    );
    await book.onResult(said('no\u202Efunds'));
    expect(book.unpaidFor(id), contains('The wallet says: “'));
    expect(book.unpaidFor(id), isNot(contains('\u202E')));
    // The same answer read again, after a new payment was started, says
    // nothing about the new one.
    expect(await book.settleUp(id, c), isNull);
    await book.onResult(said('late'));
    expect(book.unpaidFor(id), isNull);
  });

  test('a cash payment to somebody else clears the words: what is owed changed', () async {
    final (c, book, w) = await paired();
    final id = await annOwesTwo(book);
    await book.setPayout(
      billId: id,
      id: 'cat',
      payout: const protocol.Payout(type: 'cash'),
    );
    expect(await book.settleUp(id, c), isNull);
    final req = await w.nextRequest();
    expect(req.payments.length, 1);
    await w.answer(req.requestId, ResultStatus.declined);
    await until(c, () => book.view(id)!.pending == null);
    expect(book.unpaidFor(id), isNotNull);
    await book.recordCash(billId: id, to: 'cat');
    expect(book.unpaidFor(id), isNull);
    expect(book.view(id)!.toPay.length, 1, reason: 'Bob is still owed');
  });

  test('a declined answer leaves the debt open and payable again', () async {
    final (c, book, w) = await paired();
    final id = await annOwesTwo(book);
    final uri = book.view(id)!.owed!.uri;
    expect(await book.settleUp(id, c), isNull);
    final req = await w.nextRequest();
    await w.answer(req.requestId, ResultStatus.declined, reason: 'no');
    await until(c, () => book.view(id)!.pending == null);
    final v = book.view(id)!;
    expect(v.payments, isEmpty);
    expect(v.awaiting, isEmpty);
    expect(v.toPay.length, 2);
    expect(v.owed!.uri, uri);
    expect(book.statusOf(id, c), SendStatus.none);
    // honest: the same debt goes again
    expect(await book.settleUp(id, c), isNull);
    expect((await w.nextRequest()).payments.length, 2);
  });

  test(
    'built, not sent keeps the send pending: the wallet may still send it',
    () async {
      final (c, book, w) = await paired();
      final id = await annOwesTwo(book);
      expect(await book.settleUp(id, c), isNull);
      final req = await w.nextRequest();
      await w.answer(req.requestId, ResultStatus.builtUnsent, reason: 'broadcast timed out');
      await until(c, () => book.statusOf(id, c) == SendStatus.builtUnsent);
      var v = book.view(id)!;
      expect(v.pending, isNotNull, reason: 'the note stays (§14.3)');
      expect(v.payments, isEmpty, reason: 'nothing recorded');
      expect(
        await book.settleUp(id, c),
        contains('not resolved'),
        reason: 'no second send of a debt that may already be paid',
      );
      expect(await w.tryEvent(), isNull);
      await expectLater(
        book.clearInterrupted(id, c),
        throwsA(isA<BillRefusal>()),
        reason: 'built, not sent is not the wallet saying nothing was built',
      );
      expect(book.clearable(id), isFalse);
      await expectLater(
        book.setRate(billId: id, typed: '1400'),
        throwsA(isA<BillRefusal>()),
      );

      // The answer is kept across a restart.
      c.dispose();
      final (c2, book2) = await open();
      expect(book2.statusOf(id, c2), SendStatus.builtUnsent);
      expect(book2.view(id)!.pending, isNotNull);

      // The wallet's history shows it went out: recorded under that id.
      await book2.recordInterrupted(id, hexOf(txid), c2);
      v = book2.view(id)!;
      expect(v.pending, isNull);
      expect(book2.statusOf(id, c2), SendStatus.none);
      expect(v.payments.map((p) => p.reference).toSet(), {hexOf(txid)});
      expect(v.toPay, isEmpty);
    },
  );

  test(
    'a request out when the app stops gets its answer after a restart',
    () async {
      final (c, book, w) = await paired();
      final id = await annOwesTwo(book);
      expect(await book.settleUp(id, c), isNull);
      final req = await w.nextRequest();
      c.dispose();

      final (c2, book2) = await open();
      expect(book2.statusOf(id, c2), SendStatus.waiting);
      await w.answer(req.requestId, ResultStatus.broadcast, txid: txid);
      await until(c2, () => book2.view(id)!.pending == null);
      expect(book2.view(id)!.payments.length, 2);
      expect(book2.view(id)!.toPay, isEmpty);
    },
  );

  test(
    'a wallet that pays one person per request is sent one payment, not a '
    'combined request',
    () async {
      final (c, book, w) = await paired(multi: false);
      final id = await annOwesTwo(book);
      expect(await book.settleUp(id, c), isNull);
      final req = await w.nextRequest();
      expect(req.payments.length, 1);
      expect(book.view(id)!.pending!.carried.length, 1);
      expect(await w.tryEvent(), isNull, reason: 'the second waits for the first');
      c.dispose();
    },
  );

  test(
    'a wallet without nu63 pays nobody, and the words name the wallet, not '
    'the payees\' addresses',
    () async {
      final (c, book, w) = await paired(nu63: false);
      final id = await annOwesTwo(book);
      final v = book.view(id)!;
      expect(v.unpayable, [
        ('Bob', walletWithoutNu63Words),
        ('Cat', walletWithoutNu63Words),
      ]);
      expect(v.toPay, isEmpty);
      final refused = await book.settleUp(id, c);
      expect(refused, 'Cannot pay Bob, Cat: $walletWithoutNu63Words.');
      expect(refused, isNot(contains('ask them')));
      expect(await w.tryEvent(), isNull, reason: 'nothing reached the wallet');
      c.dispose();
    },
  );

  /// Returns once the clock is past every entry of [id]. A book dates its
  /// entries a millisecond apart, so its last one can be ahead of the clock.
  Future<void> pastEveryEntry(String id) async {
    final last = (await BillStore(storage).read(id))
        .map((e) => DateTime.parse(e['at'] as String))
        .reduce((a, b) => a.isAfter(b) ? a : b);
    while (DateTime.now().millisecondsSinceEpoch <= last.millisecondsSinceEpoch) {
      await Future<void>.delayed(const Duration(milliseconds: 1));
    }
  }

  /// Writes a new address for each named person already on [id], as a peer
  /// may write it. It is dated after every entry before it and before every
  /// entry after it: two joins of one person at one instant are ordered by
  /// id (SPEC §10.2), so either address could win.
  Future<void> writtenByPeer(String id, List<(String, String)> joins) async {
    await pastEveryEntry(id);
    await BillStore(storage).merge(id, [
      for (final (name, address) in joins)
        splitz.joinBill(
            host: AddedPerson(name.toLowerCase()), name: name, payTo: address),
    ]);
    await pastEveryEntry(id);
  }

  test('a payee whose address no wallet pays is asked for another one, also '
      'when the paired wallet lacks nu63', () async {
    final (c, book, w) = await paired(nu63: false);
    final id = await annOwesTwo(book);
    await writtenByPeer(id, [('Cat', sapling4)]);
    await book.refresh();
    expect(book.view(id)!.unpayable, [
      ('Bob', walletWithoutNu63Words),
      ('Cat', unpayableWords['bad_address']),
    ]);
    expect(
      await book.settleUp(id, c),
      'Cannot pay Bob: $walletWithoutNu63Words. '
      'Cannot pay Cat: ${unpayableWords['bad_address']}.',
    );
    expect(await w.tryEvent(), isNull);
    c.dispose();
  });

  test('a payee on another network than the paired wallet is put down to the '
      'wallet, and the others are paid', () async {
    final (c, book, w) = await paired();
    final id = await annOwesTwo(book);
    await writtenByPeer(id, [('Cat', mainOrchardUa4)]);
    await book.refresh();
    expect(book.view(id)!.unpayable, [('Cat', walletNetworkWords)]);
    expect(await book.settleUp(id, c), isNull);
    expect((await w.nextRequest()).payments.map((p) => p.address), [orchardUa2]);
    c.dispose();
  });

  test('settled in part, the bill closed: the payee left out corrects their '
      'address and a second settle-up pays them alone', () async {
    final (c, book, w) = await paired();
    final id = await annOwesTwo(book);
    await writtenByPeer(id, [('Cat', saplingOnlyUa4)]);
    await book.refresh();
    var v = book.view(id)!;
    expect(v.unpayable, [('Cat', unpayableWords['bad_address'])]);
    final owedCat = v.owed!.settlements.singleWhere((s) => s.to == 'cat').amount;

    expect(await book.settleUp(id, c, reviewedUri: v.owed!.uri), isNull);
    final first = await w.nextRequest();
    expect(first.payments.map((p) => p.address), [orchardUa2]);
    await w.answer(first.requestId, ResultStatus.broadcast, txid: txid);
    await until(c, () => book.view(id)!.pending == null);
    v = book.view(id)!;
    expect(v.closed, isTrue);
    expect([for (final p in v.payments) p.to], ['bob']);
    expect(v.owed!.settlements.where((s) => s.to == 'cat').single.amount, owedCat);
    expect(await book.settleUp(id, c),
        'Cannot pay Cat: ${unpayableWords['bad_address']}.');

    await book.setPayout(
      billId: id,
      id: 'cat',
      payout: const protocol.Payout(type: 'zec', address: orchardUa4),
    );
    v = book.view(id)!;
    expect(v.closed, isTrue, reason: 'a payout is no expense');
    expect(v.unpayable, isEmpty);
    expect(v.toPay.map((l) => l.to), ['Cat']);
    expect(await book.settleUp(id, c, reviewedUri: v.owed!.uri), isNull);
    final second = await w.nextRequest();
    expect(second.payments.map((p) => p.address), [orchardUa4]);
    final again = Uint8List.fromList(List.filled(32, 0x5c));
    await w.answer(second.requestId, ResultStatus.broadcast, txid: again);
    await until(c, () => book.view(id)!.pending == null);
    v = book.view(id)!;
    expect({for (final p in v.payments) p.to: p.reference},
        {'bob': hexOf(txid), 'cat': hexOf(again)});
    expect(v.payments.singleWhere((p) => p.to == 'cat').amount, owedCat);
    expect(v.toPay, isEmpty);
    c.dispose();
  });

  /// A bill where Ann owes Tia (transparent), Tex (TEX), Sid (a Sapling
  /// address), Sua (a Unified Address with Sapling only), Spa (P2PKH and
  /// Sapling), Ora (Orchard beside Sapling) and Sam (Orchard) 1.00 each, the
  /// first five written as a peer may write them.
  Future<String> annOwesSeven(BillBook book) async {
    final id = await book.createBill(
      name: 'Rules',
      myName: 'Ann',
      currency: 'USD',
      people: [
        for (final n in ['Tia', 'Tex', 'Sid', 'Sua', 'Spa']) (n, orchardUa5),
        ('Ora', saplingOrchardUa8),
        ('Sam', orchardUa4),
      ],
    );
    // This device refuses each of these where it is typed.
    await writtenByPeer(id, [
      ('Tia', transparent7),
      ('Tex', tex9),
      ('Sid', sapling4),
      ('Sua', saplingOnlyUa4),
      ('Spa', p2pkhSaplingUa4),
    ]);
    await book.refresh();
    expect(book.view(id)!.bill.participant('sid')!.payTo, sapling4);
    await book.setRate(billId: id, typed: '1391.88');
    for (final who in ['tia', 'tex', 'sid', 'sua', 'spa', 'ora', 'sam']) {
      await book.addExpense(billId: id, paidBy: who, amount: '1', among: {book.me});
    }
    return id;
  }

  test('TEX, Sapling and Sapling-only Unified payees are left out as '
      'bad_address; Orchard, alone or beside Sapling, and transparent ones '
      'are paid in one request', () async {
    final (c, book, w) = await paired(nu63: true);
    final id = await annOwesSeven(book);
    final v = book.view(id)!;
    expect(
      {for (final (n, why) in v.unpayable) n: why},
      {
        for (final n in ['Tex', 'Sid', 'Sua', 'Spa'])
          n: unpayableWords['bad_address'],
      },
    );
    expect(v.toPay.map((l) => l.to), unorderedEquals(['Tia', 'Ora', 'Sam']));
    expect(await book.settleUp(id, c, reviewedUri: v.owed!.uri), isNull);
    final req = await w.nextRequest();
    expect(
      req.payments.map((p) => (p.address, p.label, p.transparent)).toList(),
      unorderedEquals([
        (transparent7, 'Tia', true),
        (saplingOrchardUa8, 'Ora', false),
        (orchardUa4, 'Sam', false),
      ]),
    );
    c.dispose();
  });

  test('Orchard payees are payable under a wallet with nu63 and while no '
      'wallet is paired', () async {
    final (c, book, w) = await paired(nu63: true);
    final id = await annOwesTwo(book);
    final v = book.view(id)!;
    expect(v.unpayable, isEmpty);
    expect(v.toPay.length, 2);
    await c.disconnect();
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(c.phase, Phase.unpaired);
    expect(book.view(id)!.unpayable, isEmpty);
    expect(w.session, isNotNull);
  });

  test('every payment carries its payee\'s name as its label, as the wallet '
      'receives it', () async {
    final (c, book, w) = await paired();
    final id = await annOwesTwo(book);
    expect(await book.settleUp(id, c), isNull);
    final req = await w.nextRequest();
    expect({for (final p in req.payments) p.address: p.label}, {
      orchardUa2: 'Bob',
      orchardUa4: 'Cat',
    });
  });

  test('a name with a bidi override, control characters and many bytes '
      'reaches the wallet cleaned and cut at a character boundary', () async {
    final (c, book, w) = await paired();
    // 'Bob' + RLO + 'evil' + PDF + a tab, then 60 two-byte letters.
    final name = 'Bob\u202Eevil\u202C\t${'é' * 60}';
    final id = await book.createBill(
      name: 'Names',
      myName: 'Ann',
      currency: 'USD',
      people: [(name, orchardUa4)],
    );
    await book.setRate(billId: id, typed: '1391.88');
    final bob = book.view(id)!.bill.participants.firstWhere((p) => p.id != book.me).id;
    await book.addExpense(billId: id, paidBy: bob, amount: '1', among: {book.me});
    expect(await book.settleUp(id, c), isNull);
    final req = await w.nextRequest();
    // 'Bobevil' is 7 bytes; 44 'é' (88 bytes) fill it to 95; a 45th would
    // make 97, past the 96 the core allows.
    // past 96 bytes the label keeps the id's tail (payeeLabel): 7 + 78 + 11
    expect(req.payments.single.label, 'Bobevil${'é' * 39} (bob-evil)');
    expect(utf8.encode(req.payments.single.label!).length, 96);
  });

  test(
    'a send interrupted by a disconnect is resolved by the person',
    () async {
      final (c, book, w) = await paired();
      final id = await annOwesTwo(book);
      expect(await book.settleUp(id, c), isNull);
      await w.nextRequest();
      await c.disconnect();
      expect(book.statusOf(id, c), SendStatus.interrupted);
      expect(
        await book.settleUp(id, c),
        anyOf(contains('Pair'), contains('not resolved')),
      );

      await expectLater(
        book.recordInterrupted(id, 'not a txid', c),
        throwsA(isA<BillRefusal>()),
      );
      expect(book.view(id)!.payments, isEmpty);
      // The wallet's history shows it went out: recorded under that id.
      await book.recordInterrupted(id, hexOf(txid).toUpperCase(), c);
      final v = book.view(id)!;
      expect(v.pending, isNull);
      expect(v.payments.map((p) => p.reference).toSet(), {hexOf(txid)});
      expect(v.toPay, isEmpty);
    },
  );

  test(
    'a forged unsigned record under the send\'s id does not stop the real '
    'one being recorded (§10.7)',
    () async {
      final (c, book, w) = await paired();
      final id = await annOwesTwo(book);
      expect(await book.settleUp(id, c), isNull);
      await w.nextRequest();
      await c.disconnect();
      expect(book.statusOf(id, c), SendStatus.interrupted);
      final owed = {for (final l in book.view(id)!.toPay) l.id: l.minor};
      // Anybody who saw the txid plants an unsigned record as Ann under the
      // id her record of each payee will take.
      await BillStore(storage).merge(id, [
        for (final to in ['bob', 'cat'])
          splitz.recordPayment(
            host: AddedPerson(book.me),
            paymentId: '${hexOf(txid)}:$to',
            to: to,
            amount: 1,
            method: 'cash',
          ),
      ]);
      await book.refresh();
      expect(book.view(id)!.payments, isEmpty, reason: 'the verified bill sets both aside');
      await book.recordInterrupted(id, hexOf(txid), c);
      final v = book.view(id)!;
      expect(v.pending, isNull);
      expect(v.toPay, isEmpty);
      expect({for (final p in v.payments) p.to: p.amount}, owed);
    },
  );

  test(
    'an interrupted send is not cleared on the person\'s word alone',
    () async {
      final (c, book, w) = await paired();
      final id = await annOwesTwo(book);
      expect(await book.settleUp(id, c), isNull);
      await w.nextRequest();
      // while the wallet may still answer, the note cannot be cleared
      await expectLater(
        book.clearInterrupted(id, c),
        throwsA(
          isA<BillRefusal>().having((e) => e.words, 'words', contains('not answered')),
        ),
      );
      await expectLater(
        book.recordInterrupted(id, hexOf(txid), c),
        throwsA(isA<BillRefusal>()),
      );
      expect(book.view(id)!.payments, isEmpty);
      expect(book.view(id)!.pending, isNotNull);
      await c.disconnect();
      expect(book.statusOf(id, c), SendStatus.interrupted);
      expect(book.clearable(id), isFalse);
      await expectLater(
        book.clearInterrupted(id, c),
        throwsA(
          isA<BillRefusal>().having(
            (e) => e.words,
            'words',
            contains('Only the wallet'),
          ),
        ),
      );
      expect(book.view(id)!.pending, isNotNull);
      expect(await book.settleUp(id, c), isNotNull);
      // The way out: the transaction the wallet shows.
      await book.recordInterrupted(id, hexOf(txid), c);
      expect(book.view(id)!.pending, isNull);
      expect(book.view(id)!.toPay, isEmpty);
    },
  );

  test(
    'a not-built answer whose note could not be removed is named as not built and clears',
    () async {
      final bills = _DeleteFailsOnce('pendingsend/');
      final (c, book, w) = await paired(bills: bills);
      final id = await annOwesTwo(book);
      expect(await book.settleUp(id, c), isNull);
      final req = await w.nextRequest();
      bills.armed = true;
      await w.answer(req.requestId, ResultStatus.notBuilt, reason: 'no funds');
      await until(c, () => book.clearable(id));
      expect(book.clearAnswer(id), WalletAnswer.notBuilt);
      expect(clearWords(book.clearAnswer(id)!), 'The wallet did not build it: clear it');
      await book.clearInterrupted(id, c);
      expect(book.view(id)!.pending, isNull);
      expect(book.clearAnswer(id), isNull);
    },
  );

  test('each answer that clears a note has its own words; built, unsent has none', () {
    final words = [for (final a in WalletAnswer.values) clearWords(a)];
    expect(clearWords(WalletAnswer.builtUnsent), isNull);
    final cleared = [for (final a in WalletAnswer.values) if (a.noteMayGo) clearWords(a)];
    expect(cleared, everyElement(isNotNull));
    expect(cleared.toSet().length, cleared.length);
    expect(words.where((w) => w == null).length, 1);
  });

  test(
    'a declined answer whose note could not be removed clears on the person\'s tap',
    () async {
      final bills = _DeleteFailsOnce('pendingsend/');
      final (c, book, w) = await paired(bills: bills);
      final id = await annOwesTwo(book);
      expect(await book.settleUp(id, c), isNull);
      final req = await w.nextRequest();
      bills.armed = true;
      await w.answer(req.requestId, ResultStatus.declined, reason: 'no');
      await until(c, () => c.requests.single.state == RequestPhase.declined);
      expect(c.error, contains('Could not record'));
      expect(book.view(id)!.pending, isNotNull);
      expect(book.clearable(id), isTrue);
      expect(book.clearAnswer(id), WalletAnswer.declined);
      expect(book.statusOf(id, c), SendStatus.interrupted);
      await book.clearInterrupted(id, c);
      expect(book.view(id)!.pending, isNull);
      expect(book.view(id)!.payments, isEmpty);
      expect(book.statusOf(id, c), SendStatus.none);
      expect(await book.settleUp(id, c), isNull);
      expect((await w.nextRequest()).payments.length, 2);
    },
  );

  test('settling makes no price request; the rate came from the refresh', () async {
    final markets = CapturedPrices();
    final prices = LivePrices(get: markets.get);
    await prices.refresh();
    final (c, book, w) = await paired(prices: prices);
    final id = await annOwesTwo(book);
    expect(book.view(id)!.rate!.minorUnitsPerZec, 139188);
    expect(book.view(id)!.rate!.source, 'coinbase+binance');
    expect(await book.settleUp(id, c), isNull);
    final req = await w.nextRequest();
    expect(req.payments.length, 2);
    expect(markets.asked.length, 2);
  });

  test('a request that changed since it was shown is refused', () async {
    final (c, book, w) = await paired();
    final id = await annOwesTwo(book);
    final shown = book.view(id)!.owed!.uri;
    await book.addExpense(
      billId: id,
      paidBy: 'bob',
      amount: '0.10',
      among: {book.me},
    );
    expect(await book.settleUp(id, c, reviewedUri: shown), contains('changed'));
    final v = book.view(id)!;
    expect(v.pending, isNull);
    expect(v.closed, isFalse, reason: 'a refused settle-up closes nothing');
    expect(await w.tryEvent(), isNull);
    // honest: the request as it now stands goes
    expect(await book.settleUp(id, c, reviewedUri: v.owed!.uri), isNull);
    expect((await w.nextRequest()).payments.length, 2);
  });
}

/// Bill storage whose next delete under [prefix] fails once [armed].
class _DeleteFailsOnce extends InMemoryBillStorage {
  _DeleteFailsOnce(this.prefix);
  final String prefix;
  bool armed = false;

  @override
  Future<void> delete(String key) async {
    if (armed && key.startsWith(prefix)) {
      armed = false;
      throw BillStorageUnreadable(key, 'disk full');
    }
    await super.delete(key);
  }
}
