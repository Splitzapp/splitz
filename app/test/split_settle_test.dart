// A settle-up for a wallet that declared `max_payments` (CONNECT §6.1, §6.2
// rule 10), through the real core and the real mailbox, the test playing the
// wallet (test_wallet.dart). Ann owes five people; a wallet that takes two
// payments per request is sent three requests, one at a time, each only
// after the one before was broadcast.
//
//   flutter test test/split_settle_test.dart \
//     --dart-define=SPLITZ_LIBRARY=$PWD/../../zeconnect/ffi/target/debug/libzeconnect_ffi.dylib \
//     --dart-define=SPLITZ_MAILBOX_BIN=$PWD/../../zeconnect/mailbox/target/debug/zeconnect-mailbox
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:splitz_app/src/bills/bill_book.dart';
import 'package:splitz_app/src/connect/controller.dart';
import 'package:splitz_app/src/connect/mailbox.dart';
import 'package:splitz_app/src/connect/native.dart';
import 'package:splitz_app/src/ffi/zeconnect_ffi.dart';
import 'package:splitz_host/splitz_host.dart';

import 'fixtures.dart';
import 'test_wallet.dart';
import 'local_mailbox.dart';

const port = int.fromEnvironment('SPLITZ_SPLIT_PORT', defaultValue: 18804);

/// Where each of the five payees is paid.
const addressOf = {
  'bob': orchardUa2,
  'cat': orchardUa4,
  'dan': orchardUa3,
  'eve': orchardUa5,
  'fay': orchardUa6,
};

void main() {
  late LocalMailbox server;
  var now = 1800000000;

  setUpAll(() async {
    loadConnectLibrary();
    const bin = String.fromEnvironment('SPLITZ_MAILBOX_BIN');
    server = await startLocalMailbox(bin, port);
  });
  tearDownAll(() => server.kill());

  late MemorySessionStore sessions;
  late InMemoryBillStorage storage;
  late InMemorySecretStore secrets;

  Future<(ConnectController, BillBook)> open() async {
    final c = ConnectController(
      route: server.route,
      store: sessions,
      mailbox: Mailbox(server.route),
      clock: () => now,
      pollEvery: const Duration(hours: 1),
    );
    final book = BillBook(storage: storage, secrets: secrets);
    book.attach(c);
    await book.load();
    await c.open();
    return (c, book);
  }

  Future<(ConnectController, BillBook, TestWallet)> paired({
    required int maxPayments,
    bool multi = true,
  }) async {
    sessions = MemorySessionStore();
    storage = InMemoryBillStorage();
    secrets = InMemorySecretStore();
    final (c, book) = await open();
    await c.startPairing();
    final w = TestWallet(multi: multi, maxPayments: maxPayments, now: () => now);
    await w.pair(c.offerText!, () => c.poll());
    await c.confirmCodes();
    expect(c.phase, Phase.paired);
    expect(c.wallet!.maxPayments, maxPayments);
    return (c, book, w);
  }

  /// A USD bill at 1391.88 where each of five people paid 10.00 for
  /// themselves and Ann, so Ann owes each of them 5.00.
  Future<String> annOwesFive(BillBook book) async {
    final id = await book.createBill(
      name: 'Trip',
      myName: 'Ann',
      currency: 'USD',
      people: [
        ('Bob', orchardUa2),
        ('Cat', orchardUa4),
        ('Dan', orchardUa3),
        ('Eve', orchardUa5),
        ('Fay', orchardUa6),
      ],
    );
    await book.setRate(billId: id, typed: '1391.88');
    for (final who in addressOf.keys) {
      await book.addExpense(
        billId: id,
        paidBy: who,
        amount: '10',
        among: {book.me, who},
      );
    }
    return id;
  }

  Future<void> until(ConnectController c, bool Function() done) async {
    for (var i = 0; i < 100 && !done(); i++) {
      await c.poll();
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(done(), isTrue);
  }

  Uint8List txidOf(int n) =>
      Uint8List.fromList(List.generate(32, (i) => (n << 4) + (i % 16)));

  /// The ids each request of [v]'s settle-up pays, by the review's grouping.
  List<List<String>> idGroups(BillView v) {
    final ids = v.owed!.request.recipients;
    return [
      for (final g in requestGroups(ids.length, v.perRequest))
        [for (final i in g) ids[i]],
    ];
  }

  /// What [req] pays, as address → zatoshi.
  Map<String, int> paid(EventPaymentRequest req) => {
    for (final p in req.payments) p.address: p.amountZat,
  };

  test(
    'five payees, a wallet without multiRecipient: five one-payment requests '
    'in order, and the bill is paid',
    () async {
      final (c, book, w) = await paired(maxPayments: 0, multi: false);
      final id = await annOwesFive(book);
      final before = book.view(id)!;
      expect(before.perRequest, 1);
      expect([for (final g in before.requests) g.length], [1, 1, 1, 1, 1]);
      final groups = idGroups(before);
      expect(await book.settleUp(id, c, reviewedUri: before.owed!.uri), isNull);
      for (var k = 0; k < 5; k++) {
        if (k > 0) await until(c, () => book.view(id)!.run?.part == k + 1);
        final req = await w.nextRequest();
        expect(req.payments.length, 1, reason: 'request ${k + 1}');
        expect(paid(req).keys.single, addressOf[groups[k].single]);
        expect(await w.tryEvent(), isNull);
        await w.answer(req.requestId, ResultStatus.broadcast, txid: txidOf(k + 1));
      }
      await until(c, () => book.view(id)!.pending == null);
      expect(book.view(id)!.toPay, isEmpty);
      expect(book.view(id)!.payments.length, 5);
      c.dispose();
    },
  );

  test(
    'five payees, a wallet taking two: three requests in order, each sent '
    'after the one before was broadcast, each recording its own payees',
    () async {
      final (c, book, w) = await paired(maxPayments: 2);
      final id = await annOwesFive(book);
      final before = book.view(id)!;
      expect(before.toPay.length, 5);
      expect(before.perRequest, 2);
      expect([for (final g in before.requests) g.length], [2, 2, 1]);
      expect(
        before.requests.expand((g) => g).toList(),
        before.toPay.map((l) => l.to).toList(),
        reason: 'the review lists the requests in the order they are sent',
      );
      final groups = idGroups(before);
      final zat = {
        for (final (i, p) in before.owed!.request.payments.indexed)
          before.owed!.request.recipients[i]: p.zatoshi,
      };
      Map<String, int> expected(List<String> ids) => {
        for (final r in ids) addressOf[r]!: zat[r]!,
      };

      expect(await book.settleUp(id, c, reviewedUri: before.owed!.uri), isNull);
      for (var k = 0; k < 3; k++) {
        if (k > 0) await until(c, () => book.view(id)!.run?.part == k + 1);
        final req = await w.nextRequest();
        expect(paid(req), expected(groups[k]), reason: 'request ${k + 1}');
        final v = book.view(id)!;
        expect((v.run!.part, v.run!.parts), (k + 1, 3));
        expect(v.pending!.carried.keys.toSet(), groups[k].toSet());
        expect(v.pendingTo, [for (final r in groups[k]) v.nameOf(r)]);
        expect(book.statusOf(id, c), SendStatus.waiting);
        expect(await w.tryEvent(), isNull,
            reason: 'nothing more is sent before this one is answered');
        // Paid so far: exactly the earlier requests' payees.
        expect(
          v.payments.map((p) => p.to).toSet(),
          groups.take(k).expand((g) => g).toSet(),
        );
        await w.answer(req.requestId, ResultStatus.broadcast, txid: txidOf(k + 1));
      }
      await until(c, () => book.view(id)!.pending == null);

      final after = book.view(id)!;
      expect(after.run, isNull);
      expect(book.statusOf(id, c), SendStatus.none);
      expect(after.toPay, isEmpty);
      expect(book.stoppedFor(id), isNull);
      // Each payment is recorded under the transaction of its own request.
      expect(
        {for (final p in after.payments) p.to: p.reference},
        {
          for (final (k, g) in groups.indexed)
            for (final r in g) r: hexOf(txidOf(k + 1)),
        },
      );
      expect(
        {for (final p in after.payments) p.to: p.zatoshi},
        zat,
      );
      expect(
        {for (final a in after.awaiting) a.to: a.paid},
        before.owed!.carriedTo,
      );
      expect(after.bill.confirmedPayments, isEmpty);
      expect(await book.settleUp(id, c), 'You owe nothing on this bill.');
      expect(c.error, isNull);
    },
  );

  test(
    'a decline of the second request ends the run: the first stays paid, '
    'the rest owed, nothing more is sent until the person settles again',
    () async {
      final (c, book, w) = await paired(maxPayments: 2);
      final id = await annOwesFive(book);
      final groups = idGroups(book.view(id)!);
      expect(await book.settleUp(id, c, reviewedUri: book.view(id)!.owed!.uri),
          isNull);
      final first = await w.nextRequest();
      await w.answer(first.requestId, ResultStatus.broadcast, txid: txidOf(1));
      await until(c, () => book.view(id)!.run?.part == 2);
      final second = await w.nextRequest();
      await w.answer(second.requestId, ResultStatus.declined, reason: 'no');
      await until(c, () => book.view(id)!.pending == null);

      var v = book.view(id)!;
      expect(v.run, isNull);
      expect(book.statusOf(id, c), SendStatus.none);
      expect(v.payments.map((p) => p.to).toSet(), groups[0].toSet());
      expect(
        v.owed!.request.recipients.toSet(),
        {...groups[1], ...groups[2]},
        reason: 'the declined request\'s payees and the unsent one stay owed',
      );
      expect(await w.tryEvent(), isNull, reason: 'no third request');
      expect(book.stoppedFor(id), isNull);
      expect(
        book.unpaidFor(id),
        'Declined in the wallet. The wallet says: “no” The rest of this '
        'settle-up was not sent. What you owe is unchanged.',
      );
      expect(await storage.keys('zeconnect_split/'), isEmpty);

      // Settling again pays the rest, two then one.
      expect([for (final g in v.requests) g.length], [2, 1]);
      expect(await book.settleUp(id, c, reviewedUri: v.owed!.uri), isNull);
      final again = await w.nextRequest();
      expect(again.payments.length, 2);
      v = book.view(id)!;
      expect((v.run!.part, v.run!.parts), (1, 2));
    },
  );

  test(
    'built, not sent on the second request holds the bill: no third request, '
    'no new settle-up, until the transaction is entered',
    () async {
      final (c, book, w) = await paired(maxPayments: 2);
      final id = await annOwesFive(book);
      final groups = idGroups(book.view(id)!);
      expect(await book.settleUp(id, c), isNull);
      final first = await w.nextRequest();
      await w.answer(first.requestId, ResultStatus.broadcast, txid: txidOf(1));
      await until(c, () => book.view(id)!.run?.part == 2);
      final second = await w.nextRequest();
      await w.answer(second.requestId, ResultStatus.builtUnsent,
          reason: 'timeout');
      await until(c, () => book.statusOf(id, c) == SendStatus.builtUnsent);

      var v = book.view(id)!;
      expect(v.pending!.carried.keys.toSet(), groups[1].toSet());
      expect((v.run!.part, v.run!.parts), (2, 3));
      expect(await w.tryEvent(), isNull, reason: 'no third request');
      expect(await book.settleUp(id, c), contains('not resolved'));
      expect(v.payments.map((p) => p.to).toSet(), groups[0].toSet());

      // The person reads the transaction from the wallet: the second
      // request's payees are recorded, and the run goes no further.
      await book.recordInterrupted(id, hexOf(txidOf(2)), c);
      v = book.view(id)!;
      expect(v.pending, isNull);
      expect(v.run, isNull);
      expect(
        v.payments.map((p) => p.to).toSet(),
        {...groups[0], ...groups[1]},
      );
      expect(v.owed!.request.recipients, groups[2]);
      expect(await w.tryEvent(), isNull);
      expect(await storage.keys('zeconnect_split/'), isEmpty);
    },
  );

  test('a request out when the app stops: its broadcast answer after a '
      'restart sends the next one', () async {
    final (c, book, w) = await paired(maxPayments: 2);
    final id = await annOwesFive(book);
    final groups = idGroups(book.view(id)!);
    expect(await book.settleUp(id, c), isNull);
    final first = await w.nextRequest();
    c.dispose();

    final (c2, book2) = await open();
    expect((book2.view(id)!.run!.part, book2.view(id)!.run!.parts), (1, 3));
    await w.answer(first.requestId, ResultStatus.broadcast, txid: txidOf(1));
    await until(c2, () => book2.view(id)!.run?.part == 2);
    final second = await w.nextRequest();
    expect(paid(second).keys.toSet(), {for (final r in groups[1]) addressOf[r]});
  });

  test('a stored run whose request is no longer out is dropped on load, so '
      'nothing more of it is sent', () async {
    final (c, book, w) = await paired(maxPayments: 2);
    final id = await annOwesFive(book);
    final key = 'zeconnect_split/${Uri.encodeComponent(id)}';
    await storage.write(
      key,
      SplitRun(session: c.sessionId!, part: 1, parts: 3, at: 'x', rest: 'zcash:r')
          .encode(),
    );
    c.dispose();
    final (c2, book2) = await open();
    expect(book2.view(id)!.run, isNull);
    expect(await storage.read(key), isNull);
    expect(book2.statusOf(id, c2), SendStatus.none);
    expect(await w.tryEvent(), isNull);
  });

  test(
    'the bill changing between requests stops the run; the rest stays owed '
    'and the screen says why',
    () async {
      final (c, book, w) = await paired(maxPayments: 2);
      final id = await annOwesFive(book);
      final groups = idGroups(book.view(id)!);
      expect(await book.settleUp(id, c), isNull);
      final first = await w.nextRequest();
      // While the first request is out, somebody in the last request pays
      // Ann in cash and Ann confirms it: what she owes them changes.
      final last = groups[2].single;
      await book.recordReceived(
        billId: id,
        from: last,
        amount: '1',
        how: PaidHow.cash,
      );
      final line = book.view(id)!.toConfirm.single;
      await book.confirmReceived(
        billId: id,
        paymentId: line.payment.id,
        reviewedDigest: line.digest,
        confirmer: line.confirmer,
      );
      await w.answer(first.requestId, ResultStatus.broadcast, txid: txidOf(1));
      await until(c, () => book.view(id)!.pending == null);

      final v = book.view(id)!;
      expect(v.run, isNull);
      expect(book.stoppedFor(id), contains('The bill changed'));
      expect(await w.tryEvent(), isNull, reason: 'the changed rest is not sent');
      expect(
        v.payments.where((p) => p.method == 'shieldedZec').map((p) => p.to).toSet(),
        groups[0].toSet(),
      );
      expect(v.owed!.request.recipients.toSet(), {...groups[1], ...groups[2]});
      // Honest: settling again sends the rest as it now stands, and clears
      // the words.
      expect(await book.settleUp(id, c, reviewedUri: v.owed!.uri), isNull);
      expect(book.stoppedFor(id), isNull);
      expect((await w.nextRequest()).payments.length, 2);
    },
  );

  test('an answer read after the wallet was disconnected and another paired '
      'sends nothing more, to either', () async {
    final (c, book, w) = await paired(maxPayments: 2);
    final id = await annOwesFive(book);
    expect(await book.settleUp(id, c), isNull);
    final first = await w.nextRequest();
    await c.disconnect();
    await c.startPairing();
    final w2 = TestWallet(multi: true, maxPayments: 2, now: () => now);
    await w2.pair(c.offerText!, () => c.poll());
    await c.confirmCodes();
    expect(c.phase, Phase.paired);
    // The answer handed to the book directly: the controller no longer
    // holds the session it came over.
    await book.onResult(PaymentResult(
      requestId: first.requestId,
      status: ResultStatus.broadcast,
      txid: txidOf(1),
      reason: '',
    ));
    final v = book.view(id)!;
    expect(v.pending, isNull);
    expect(v.run, isNull);
    expect(v.payments.length, 2);
    expect(book.stoppedFor(id), contains('no longer paired'));
    expect(await w2.tryEvent(), isNull, reason: 'the new wallet is sent nothing');
  });

  for (final max in [0, 5, 6]) {
    test(
      'a wallet with ${max == 0 ? 'no declared limit' : 'a limit of $max'} '
      'gets one request for five payees',
      () async {
        final (c, book, w) = await paired(maxPayments: max);
        final id = await annOwesFive(book);
        final v = book.view(id)!;
        expect(v.requests.length, 1);
        expect(await book.settleUp(id, c, reviewedUri: v.owed!.uri), isNull);
        final req = await w.nextRequest();
        expect(paid(req).keys.toSet(), addressOf.values.toSet());
        expect(book.view(id)!.run, isNull);
        expect(book.view(id)!.pending!.uri, v.owed!.uri,
            reason: 'one request: the note names the whole obligation');
      },
    );
  }

  test(
    'the request code the bill shows is the one the wallet computes for the '
    'request it received, for every request of a run',
    () async {
      final (c, book, w) = await paired(maxPayments: 2);
      final id = await annOwesFive(book);
      expect(await book.settleUp(id, c), isNull);
      final codes = <String>{};
      for (var k = 0; k < 3; k++) {
        if (k > 0) await until(c, () => book.view(id)!.run?.part == k + 1);
        final req = await w.nextRequest();
        final shown = book.view(id)!.requestCode;
        expect(shown, w.requestCode(req.requestId));
        expect(shown, matches(RegExp(r'^[0-9A-HJKMNP-TV-Z]{4}$')));
        final tracked = c.requests.firstWhere(
          (r) => hexOf(r.id) == hexOf(req.requestId),
        );
        expect(tracked.code, shown, reason: 'the request card shows it too');
        codes.add(shown!);
        await w.answer(req.requestId, ResultStatus.broadcast, txid: txidOf(k + 1));
      }
      expect(codes.length, 3, reason: 'each request its own code');
    },
  );
}
