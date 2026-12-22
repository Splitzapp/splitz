// Held sends, withdrawals and arrivals decided by asking the paired wallet
// (CONNECT §6.4, §6.5; SPEC §14.3, §14.4, §14.7), through the real core and
// the real mailbox, the test playing the wallet (test_wallet.dart).
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:splitz_app/src/bills/bill_book.dart';
import 'package:splitz_app/src/connect/controller.dart';
import 'package:splitz_app/src/connect/mailbox.dart';
import 'package:splitz_app/src/connect/native.dart';
import 'package:splitz_app/src/ffi/zeconnect_ffi.dart';
import 'package:splitz_app/src/settle_form.dart' show zecText;
import 'package:splitz_core/splitz_core.dart' as protocol;
import 'package:splitz_host/splitz_host.dart';

import 'fixtures.dart';
import 'test_wallet.dart';
import 'local_mailbox.dart';

const port = int.fromEnvironment('SPLITZ_QUERIES_PORT', defaultValue: 18803);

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
  DateTime Function()? bookClock;

  Future<(ConnectController, BillBook)> open({
    Duration askEvery = const Duration(hours: 1),
    int maxAsks = 30,
    SplitsRelay? relay,
  }) async {
    final c = ConnectController(
      route: server.route,
      store: sessions,
      mailbox: Mailbox(server.route),
      clock: () => now,
      pollEvery: const Duration(hours: 1),
    );
    final book = BillBook(
      storage: storage,
      secrets: secrets,
      clock: bookClock,
      askEvery: askEvery,
      maxAsks: maxAsks,
      relay: relay,
    );
    book.attach(c);
    await book.load();
    await c.open();
    return (c, book);
  }

  Future<TestWallet> pair(ConnectController c, {bool queries = true}) async {
    await c.startPairing();
    final w = TestWallet(multi: true, now: () => now, queries: queries);
    await w.pair(c.offerText!, () => c.poll());
    await c.confirmCodes();
    expect(c.phase, Phase.paired);
    return w;
  }

  Future<(ConnectController, BillBook, TestWallet)> paired({
    bool queries = true,
    Duration askEvery = const Duration(hours: 1),
    int maxAsks = 30,
    SplitsRelay? relay,
  }) async {
    sessions = MemorySessionStore();
    storage = InMemoryBillStorage();
    secrets = InMemorySecretStore();
    final (c, book) = await open(askEvery: askEvery, maxAsks: maxAsks, relay: relay);
    return (c, book, await pair(c, queries: queries));
  }

  Future<String> annOwesTwo(BillBook book) async {
    final id = await book.createBill(
      name: 'Dinner',
      myName: 'Ann',
      currency: 'USD',
      people: [('Bob', orchardUa2), ('Cat', orchardUa4)],
    );
    await book.setRate(billId: id, typed: '1391.88');
    await book.addExpense(billId: id, paidBy: 'bob', amount: '10', among: {book.me, 'bob', 'cat'});
    await book.addExpense(billId: id, paidBy: 'cat', amount: '10', among: {book.me, 'cat'});
    return id;
  }

  Future<void> until(ConnectController c, bool Function() done) async {
    for (var i = 0; i < 100 && !done(); i++) {
      await c.poll();
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(done(), isTrue);
  }

  /// Lets the app take its turn [n] times.
  Future<void> turns(ConnectController c, [int n = 10]) async {
    for (var i = 0; i < n; i++) {
      await c.poll();
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
  }

  final txid = Uint8List.fromList(List.generate(32, (i) => 0xb0 + (i % 16)));
  final hex = hexOf(txid);

  /// Settles, and the wallet answers built-not-sent with [built] as the txid.
  Future<(String, EventPaymentRequest)> builtUnsent(
    ConnectController c,
    BillBook book,
    TestWallet w, {
    Uint8List? built,
  }) async {
    final id = await annOwesTwo(book);
    expect(await book.settleUp(id, c), isNull);
    final req = await w.nextRequest();
    await w.answer(req.requestId, ResultStatus.builtUnsent, txid: built, reason: 'timeout');
    await until(c, () => book.statusOf(id, c) == SendStatus.builtUnsent);
    return (id, req);
  }

  /// Settles; the wallet declines, and the answer never reaches the bills
  /// (the handler is detached): the send reads as interrupted.
  Future<(String, EventPaymentRequest)> lostAnswer(
    ConnectController c,
    BillBook book,
    TestWallet w,
    ResultStatus status,
  ) async {
    final id = await annOwesTwo(book);
    expect(await book.settleUp(id, c), isNull);
    final req = await w.nextRequest();
    c.onResult = null;
    await w.answer(req.requestId, status, txid: status == ResultStatus.broadcast ? txid : null);
    await until(c, () => book.statusOf(id, c) == SendStatus.interrupted);
    c.onResult = book.onResult;
    expect(book.view(id)!.pending, isNotNull);
    expect(book.view(id)!.payments, isEmpty);
    return (id, req);
  }

  group('the test wallet reads both status queries in either order', () {
    test('sent request-first, transaction-first, or only one kind', () async {
      final (c, book, w) = await paired();
      final (_, req) = await builtUnsent(c, book, w, built: txid);
      // As "Check with wallet" sends them.
      expect(await c.queryRequestStatus(req.requestId), isNull);
      expect(await c.queryTxStatus([txid]), isNull);
      var (q, tq) = await w.nextStatusQueries();
      expect(q.requestId, req.requestId);
      expect(tq.txids.map(hexOf), [hexOf(txid)]);
      // The other way round.
      expect(await c.queryTxStatus([txid]), isNull);
      expect(await c.queryRequestStatus(req.requestId), isNull);
      (q, tq) = await w.nextStatusQueries();
      expect(q.requestId, req.requestId);
      expect(tq.txids.map(hexOf), [hexOf(txid)]);
      // Four of one kind and none of the other: refused, naming them.
      for (var i = 0; i < 4; i++) {
        expect(await c.queryTxStatus([txid]), isNull);
      }
      await expectLater(
        w.nextStatusQueries(),
        throwsA(isA<StateError>().having(
            (e) => e.message, 'message', contains('expected both status queries'))),
      );
    });
  });

  group('RequestStatus resolves a held send (SPEC §14.3, CONNECT §6.4)', () {
    test('built, not sent, then asked: mined is recorded under its txid', () async {
      final (c, book, w) = await paired();
      final (id, req) = await builtUnsent(c, book, w, built: txid);
      expect(book.heldTxid(id), hex, reason: 'the built txid is shown');
      expect(book.canAsk(id, c), isTrue);
      expect(await book.checkWithWallet(id, c), isNull);
      final (q, tq) = await w.nextStatusQueries();
      expect(q.requestId, req.requestId);
      expect(tq.txids.map(hexOf), [hex]);
      await w.answerRequestStatus(q, RequestState.mined, txid: txid, height: 900);
      await until(c, () => book.view(id)!.pending == null);
      final v = book.view(id)!;
      expect(v.payments.map((p) => p.reference).toSet(), {hex});
      expect(v.payments.length, 2);
      expect(v.toPay, isEmpty);
      expect(book.statusOf(id, c), SendStatus.none);
    });

    test('a lost answer, then asked: broadcast is recorded', () async {
      final (c, book, w) = await paired();
      final (id, _) = await lostAnswer(c, book, w, ResultStatus.broadcast);
      expect(book.clearable(id), isFalse);
      expect(await book.checkWithWallet(id, c), isNull);
      final q = await w.nextRequestStatusQuery();
      await w.answerRequestStatus(q, RequestState.broadcast, txid: txid);
      await until(c, () => book.view(id)!.pending == null);
      expect(book.view(id)!.payments.map((p) => p.reference).toSet(), {hex});
    });

    for (final (state, result, words) in [
      (RequestState.declined, ResultStatus.declined, 'declined'),
      (RequestState.notBuilt, ResultStatus.notBuilt, 'not built'),
    ]) {
      test('a lost answer, then asked: $words clears the note, nothing recorded, '
          'and the debt goes again', () async {
        final (c, book, w) = await paired();
        final (id, _) = await lostAnswer(c, book, w, result);
        expect(await book.checkWithWallet(id, c), isNull);
        final q = await w.nextRequestStatusQuery();
        await w.answerRequestStatus(q, state);
        await until(c, () => book.view(id)!.pending == null);
        expect(book.view(id)!.payments, isEmpty);
        expect(book.statusOf(id, c), SendStatus.none);
        expect(await book.settleUp(id, c), isNull);
        expect((await w.nextRequest()).payments.length, 2);
      });
    }

    test('a request the wallet never received: 6 over the same pairing clears '
        'the note', () async {
      final (c, book, w) = await paired();
      final id = await annOwesTwo(book);
      expect(await book.settleUp(id, c), isNull);
      final req = c.requests.single;
      // The frame is taken from the mailbox unread: this wallet never
      // receives the request.
      expect(await w.dropNext(), isTrue);
      expect(book.statusOf(id, c), SendStatus.waiting);
      expect(book.canAsk(id, c), isFalse, reason: 'a waiting request is not asked about');
      expect(await c.queryRequestStatus(req.id), isNull);
      final q = await w.nextRequestStatusQuery();
      expect(q.requestId, req.id);
      await w.answerRequestStatus(q, RequestState.unknown);
      await until(c, () => book.view(id)!.pending == null);
      expect(book.view(id)!.payments, isEmpty);
      expect(await book.settleUp(id, c), isNull);
      expect((await w.nextRequest()).payments.length, 2);
    });

    test('expired clears the note: it can no longer land', () async {
      final (c, book, w) = await paired();
      final (id, _) = await builtUnsent(c, book, w);
      expect(await book.checkWithWallet(id, c), isNull);
      final q = await w.nextRequestStatusQuery();
      await w.answerRequestStatus(q, RequestState.expired, txid: txid);
      await until(c, () => book.view(id)!.pending == null);
      expect(book.view(id)!.payments, isEmpty);
    });

    test('built, not sent with no txid keeps the note and asks nothing more', () async {
      final (c, book, w) = await paired();
      final (id, _) = await builtUnsent(c, book, w);
      expect(book.heldTxid(id), isNull);
      expect(await book.checkWithWallet(id, c), isNull);
      final q = await w.nextRequestStatusQuery();
      await w.answerRequestStatus(q, RequestState.builtUnsent);
      await turns(c);
      expect(book.view(id)!.pending, isNotNull);
      expect(book.statusOf(id, c), SendStatus.builtUnsent);
      expect(await w.tryEvent(), isNull, reason: 'no txid to ask about');
      expect(await book.settleUp(id, c), contains('not resolved'));
    });

    test('built, not sent with a txid: the app asks TxStatus for it', () async {
      final (c, book, w) = await paired();
      final (id, _) = await lostAnswer(c, book, w, ResultStatus.builtUnsent);
      expect(await book.checkWithWallet(id, c), isNull);
      final q = await w.nextRequestStatusQuery();
      await w.answerRequestStatus(q, RequestState.builtUnsent, txid: txid);
      await turns(c, 3);
      final tq = await w.nextTxStatusQuery();
      expect(tq.txids.map(hexOf), [hex]);
      expect(book.heldTxid(id), hex);
      expect(book.statusOf(id, c), SendStatus.builtUnsent);
    });
  });

  /// Settles, and a status answer says built, not sent, naming the
  /// transaction. The wallet reads the request only when [read]: its core
  /// answers unknown only for one it never read. The question the app then
  /// asks about the transaction is answered waiting.
  Future<(String, Uint8List)> namedByStatus(
    ConnectController c,
    BillBook book,
    TestWallet w, {
    bool read = true,
  }) async {
    final id = await annOwesTwo(book);
    expect(await book.settleUp(id, c), isNull);
    final request = c.requests.first.id;
    if (read) {
      await w.nextRequest();
    } else {
      expect(await w.dropNext(), isTrue);
    }
    expect(await c.queryRequestStatus(request), isNull);
    await w.answerRequestStatus(
        await w.nextRequestStatusQuery(), RequestState.builtUnsent, txid: txid);
    await until(c, () => book.heldTxid(id) == hex);
    await w.answerTxStatus(await w.nextTxStatusQuery(), (_) => (TxState.waiting, 0, 0));
    await turns(c, 3);
    return (id, request);
  }

  group('an answer that contradicts a named transaction (CONNECT §6.4)', () {
    for (final state in [
      RequestState.declined,
      RequestState.notBuilt,
      RequestState.unknown,
    ]) {
      test('${state.name}: the send stays held under its txid, is not paid '
          'again, and ends on the transaction\'s own state', () async {
        final (c, book, w) = await paired();
        final (id, request) = await namedByStatus(c, book, w,
            read: state != RequestState.unknown);
        expect(await c.queryRequestStatus(request), isNull);
        await w.answerRequestStatus(await w.nextRequestStatusQuery(), state);
        await until(c, () => book.heardFor(id) == contradictedWords);
        expect(book.view(id)!.pending, isNotNull);
        expect(book.statusOf(id, c), SendStatus.builtUnsent);
        expect(book.heldTxid(id), hex);
        expect(book.clearable(id), isFalse);
        expect(await book.settleUp(id, c), contains('not resolved'));
        // The transaction is asked about, and decides.
        final asked = await w.nextTxStatusQuery();
        expect(asked.txids.map(hexOf), [hex]);
        await w.answerTxStatus(asked, (_) => (TxState.expired, 0, 0));
        await until(c, () => book.view(id)!.pending == null);
        expect(book.view(id)!.payments, isEmpty);
        expect(await book.settleUp(id, c), isNull);
      });
    }

    test('a transaction named by the payment result holds it through a later '
        'status answer', () async {
      final (c, book, w) = await paired();
      final (id, req) = await builtUnsent(c, book, w, built: txid);
      expect(await c.queryRequestStatus(req.requestId), isNull);
      await w.answerRequestStatus(await w.nextRequestStatusQuery(), RequestState.notBuilt);
      await until(c, () => book.heardFor(id) == contradictedWords);
      expect(book.statusOf(id, c), SendStatus.builtUnsent);
      expect(book.heldTxid(id), hex);
    });

    for (final status in [ResultStatus.declined, ResultStatus.notBuilt]) {
      test('a ${status.name} result after a status answer named the '
          'transaction holds the send too', () async {
        final (c, book, w) = await paired();
        final (id, request) = await namedByStatus(c, book, w);
        await w.answer(request, status, reason: 'no');
        await until(c, () => book.heardFor(id) == contradictedWords);
        expect(c.tracked(request)!.state, RequestPhase.builtUnsent);
        expect(book.view(id)!.pending, isNotNull);
        expect(await book.settleUp(id, c), contains('not resolved'));
      });
    }

    test('after a restart the request restored from the session is held too', () async {
      final (c, book, w) = await paired();
      final (id, request) = await namedByStatus(c, book, w, read: false);
      c.dispose();

      final (c2, book2) = await open();
      expect(c2.tracked(request), isNotNull);
      expect(await c2.queryRequestStatus(request), isNull);
      await w.answerRequestStatus(await w.nextRequestStatusQuery(), RequestState.unknown);
      await until(c2, () => book2.heardFor(id) == contradictedWords);
      expect(c2.tracked(request)!.state, RequestPhase.builtUnsent);
      expect(c2.tracked(request)!.txid, txid);
      expect(book2.view(id)!.pending, isNotNull);
      c2.dispose();
    });
  });

  group('TxStatus decides a built transaction (namedSendRefusal)', () {
    for (final (state, height, cleared, recorded) in [
      (TxState.mined, 777, true, true),
      (TxState.expired, 0, true, false),
      (TxState.absent, 0, true, false),
      (TxState.waiting, 0, false, false),
      (TxState.unread, 0, false, false),
    ]) {
      test('${state.name}: ${recorded ? 'recorded' : cleared ? 'cleared' : 'kept'}', () async {
        final (c, book, w) = await paired();
        final (id, _) = await builtUnsent(c, book, w, built: txid);
        expect(await book.checkWithWallet(id, c), isNull);
        final (q, tq) = await w.nextStatusQueries();
        await w.answerTxStatus(tq, (_) => (state, height, 0));
        if (cleared) {
          await until(c, () => book.view(id)!.pending == null);
        } else {
          await turns(c);
          expect(book.view(id)!.pending, isNotNull);
          expect(book.heardFor(id), isNotNull);
        }
        expect(
          book.view(id)!.payments.map((p) => p.reference).toSet(),
          recorded ? {hex} : <String>{},
        );
        // The request answer arriving afterwards changes nothing settled.
        await w.answerRequestStatus(q, RequestState.builtUnsent, txid: txid);
        await turns(c, 3);
        expect(book.view(id)!.pending == null, cleared);
      });
    }
  });

  group('a request the paired session never sent (CONNECT §3)', () {
    Future<String?> refusal(Future<void> Function() f) async {
      try {
        await f();
        return null;
      } on BillRefusal catch (e) {
        return e.words;
      }
    }

    /// The app stopped and started again over the same install.
    Future<(ConnectController, BillBook)> restart(ConnectController c) async {
      c.dispose();
      return open();
    }

    /// The note is cleared on the session's word, nothing is recorded, and
    /// the debt goes to the wallet again in one request.
    Future<void> clearsAndPaysAgain(
        ConnectController c, BillBook book, TestWallet w, String id) async {
      expect(book.statusOf(id, c), SendStatus.interrupted);
      expect(book.neverSent(id), isTrue);
      expect(book.clearable(id), isTrue);
      expect(book.clearAnswer(id), isNull, reason: 'no wallet answer');
      expect(book.canAsk(id, c), isFalse);
      expect(await book.checkWithWallet(id, c), contains('never reached your wallet'));
      await book.clearInterrupted(id, c);
      expect(book.view(id)!.pending, isNull);
      expect(book.view(id)!.payments, isEmpty);
      expect(book.statusOf(id, c), SendStatus.none);
      expect(await book.settleUp(id, c), isNull);
      expect((await w.nextRequest()).payments.length, 2);
    }

    test('sealed from a state not saved before the app stopped: cleared and '
        'paid again', () async {
      final (c, book, w) = await paired();
      final id = await annOwesTwo(book);
      final before = await sessions.load();
      expect(await book.settleUp(id, c), isNull);
      // The saved state is the one from before the seal, and the frame never
      // reached the wallet.
      await sessions.save(before!);
      expect(await w.dropNext(), isTrue);
      final (c2, book2) = await restart(c);
      expect(c2.sessionId, before.sessionId, reason: 'same pairing');
      await clearsAndPaysAgain(c2, book2, w, id);
      c2.dispose();
    });

    test('the session save failed, then the app stopped: the frame never '
        'left, cleared and paid again', () async {
      final (c, book, w) = await paired();
      final failing = _FailingSaves()..encoded = sessions.encoded;
      sessions = failing;
      c.dispose();
      final (c1, book1) = await open();
      final id = await annOwesTwo(book1);
      failing.fail = true;
      expect(await book1.settleUp(id, c1), isNull);
      expect(await w.tryEvent(), isNull, reason: 'no frame leaves unsaved');
      // While this run holds the sealed request it waits to be sent.
      expect(book1.statusOf(id, c1), SendStatus.waiting);
      expect(book1.neverSent(id), isFalse);
      expect(book1.clearable(id), isFalse);
      failing.fail = false;
      final (c2, book2) = await restart(c1);
      await clearsAndPaysAgain(c2, book2, w, id);
      c2.dispose();
    });

    test('the session save failed and the app kept running: the request goes '
        'once a save succeeds, and is not cleared', () async {
      final (c, _, w) = await paired();
      final failing = _FailingSaves()..encoded = sessions.encoded;
      sessions = failing;
      c.dispose();
      final (c1, book1) = await open();
      final id = await annOwesTwo(book1);
      failing.fail = true;
      expect(await book1.settleUp(id, c1), isNull);
      await c1.poll();
      expect(await refusal(() => book1.clearInterrupted(id, c1)), isNotNull);
      failing.fail = false;
      await c1.poll();
      final req = await w.nextRequest();
      expect(req.payments.length, 2);
      expect(book1.neverSent(id), isFalse);
      expect(book1.clearable(id), isFalse);
      await w.answer(req.requestId, ResultStatus.broadcast, txid: txid);
      await until(c1, () => book1.view(id)!.pending == null);
      expect(book1.view(id)!.payments.length, 2);
      c1.dispose();
    });

    test('a request the restored session did send is not cleared: the '
        'wallet may hold it', () async {
      final (c, book, w) = await paired();
      final id = await annOwesTwo(book);
      expect(await book.settleUp(id, c), isNull);
      final req = await w.nextRequest();
      final (c2, book2) = await restart(c);
      expect(c2.sentRequest(req.requestId), isTrue);
      expect(book2.statusOf(id, c2), SendStatus.waiting,
          reason: 'restored pending: the wallet may still answer');
      expect(book2.neverSent(id), isFalse);
      expect(book2.clearable(id), isFalse);
      expect(await refusal(() => book2.clearInterrupted(id, c2)),
          contains('not answered'));
      expect(book2.view(id)!.pending, isNotNull);
      expect(await book2.settleUp(id, c2), contains('not resolved'));
      c2.dispose();
    });

    test('a request the wallet answered built, not sent is not read as never '
        'sent: that transaction may still land', () async {
      final (c, book, w) = await paired();
      final id = await annOwesTwo(book);
      final before = await sessions.load();
      expect(await book.settleUp(id, c), isNull);
      await sessions.save(before!);
      expect(await w.dropNext(), isTrue);
      // The link as kept after a built-not-sent answer.
      final key = 'zeconnect_send/${Uri.encodeComponent(id)}';
      final link = SendLink.decode((await storage.read(key))!)!;
      await storage.write(key, link.answered(WalletAnswer.builtUnsent).encode());
      final (c2, book2) = await restart(c);
      expect(c2.sentRequest(bytesOfHex(link.requestId)), isFalse);
      expect(book2.neverSent(id), isFalse);
      expect(book2.clearable(id), isFalse);
      expect(book2.statusOf(id, c2), SendStatus.builtUnsent);
      expect(await refusal(() => book2.clearInterrupted(id, c2)),
          contains('Only the wallet'));
      c2.dispose();
    });

    test('a request from an earlier pairing is not read as never sent', () async {
      final (c, book, w) = await paired();
      final id = await annOwesTwo(book);
      final before = await sessions.load();
      expect(await book.settleUp(id, c), isNull);
      await sessions.save(before!);
      expect(await w.dropNext(), isTrue);
      final (c2, book2) = await restart(c);
      await c2.disconnect();
      await pair(c2);
      expect(c2.sessionId, isNot(before.sessionId));
      expect(book2.neverSent(id), isFalse);
      expect(book2.clearable(id), isFalse);
      expect(await refusal(() => book2.clearInterrupted(id, c2)),
          contains('Only the wallet'));
      c2.dispose();
    });
  });

  test('a request sent over an earlier pairing is never asked about there, '
      'and an answer of 6 over the new pairing leaves the note', () async {
    final (c, book, w) = await paired();
    final id = await annOwesTwo(book);
    expect(await book.settleUp(id, c), isNull);
    final req = await w.nextRequest();
    await c.disconnect();
    expect(c.sessionId, isNull, reason: 'deleted on disconnect');
    expect(book.statusOf(id, c), SendStatus.interrupted);

    final w2 = await pair(c);
    expect(c.sessionId, isNotNull);
    expect(book.statusOf(id, c), SendStatus.interrupted);
    expect(book.canAsk(id, c), isFalse);
    expect(await book.checkWithWallet(id, c), contains('earlier pairing'));
    await book.askHeld(c);
    await turns(c, 3);
    expect(await w2.tryEvent(), isNull, reason: 'nothing asked over the new pairing');

    // Asked anyway, past the bills' rule: the session itself refuses to ask
    // about a request it did not send (CONNECT §6.4), so the new wallet is
    // never asked and no answer of 6, declined or mined can arrive for it.
    expect(await c.queryRequestStatus(req.requestId), contains('not sent over this pairing'));
    expect(await w2.tryEvent(), isNull);
    await turns(c);
    expect(book.view(id)!.pending, isNotNull, reason: 'the note stays');
    expect(book.statusOf(id, c), SendStatus.interrupted);
    expect(book.view(id)!.payments, isEmpty);
    // The way out is still the person's transaction id.
    await book.recordInterrupted(id, hex, c);
    expect(book.view(id)!.pending, isNull);
  });

  test('a built transaction from an earlier pairing is not cleared by the new '
      'wallet saying it is absent', () async {
    final (c, book, w) = await paired();
    final (id, _) = await builtUnsent(c, book, w, built: txid);
    await c.disconnect();
    final w2 = await pair(c);
    expect(book.canAsk(id, c), isFalse);
    expect(await c.queryTxStatus([txid]), isNull);
    final tq = await w2.nextTxStatusQuery();
    await w2.answerTxStatus(tq, (_) => (TxState.absent, 0, 0));
    await turns(c);
    expect(book.view(id)!.pending, isNotNull);
  });

  test('the pairing a request went out over survives a restart; asking still '
      'works there', () async {
    final (c, book, w) = await paired();
    final (id, _) = await builtUnsent(c, book, w, built: txid);
    final sid = c.sessionId;
    c.dispose();
    final (c2, book2) = await open();
    expect(c2.sessionId, sid);
    expect(book2.heldTxid(id), hex);
    expect(book2.canAsk(id, c2), isTrue);
    expect(await book2.checkWithWallet(id, c2), isNull);
    final q = await w.nextRequestStatusQuery();
    await w.answerRequestStatus(q, RequestState.mined, txid: txid, height: 3);
    await until(c2, () => book2.view(id)!.pending == null);
    expect(book2.view(id)!.payments.length, 2);
  });

  test('a wallet that did not declare queries is never asked', () async {
    final (c, book, w) = await paired(queries: false);
    final (id, _) = await builtUnsent(c, book, w, built: txid);
    expect(c.answersQueries, isFalse);
    expect(book.canAsk(id, c), isFalse);
    expect(await book.checkWithWallet(id, c), contains('does not answer'));
    expect(await c.queryRequestStatus(Uint8List(16)), contains('does not answer'));
    expect(await c.queryTxStatus([txid]), contains('does not answer'));
    await book.askHeld(c);
    expect(await w.tryEvent(), isNull);
    // as before: the person's transaction id resolves it
    await book.recordInterrupted(id, hex, c);
    expect(book.view(id)!.pending, isNull);
  });

  test('held sends are asked about on a timer, at most maxAsks times', () async {
    final (c, book, w) = await paired(
      askEvery: const Duration(milliseconds: 40),
      maxAsks: 3,
    );
    final (id, _) = await builtUnsent(c, book, w);
    book.startAsking(c);
    var asked = 0;
    for (var i = 0; i < 30; i++) {
      final ev = await w.tryEvent();
      if (ev is EventRequestStatusQuery) asked++;
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    book.stopAsking();
    expect(asked, 3);
    expect(book.view(id)!.pending, isNotNull);
  });

  group('withdrawing my own record (SPEC §14.4, ownPaymentWithdrawalRefusal)', () {
    Future<(String, String)> paidThroughWallet(
      ConnectController c,
      BillBook book,
      TestWallet w,
    ) async {
      final id = await annOwesTwo(book);
      expect(await book.settleUp(id, c), isNull);
      final req = await w.nextRequest();
      await w.answer(req.requestId, ResultStatus.broadcast, txid: txid);
      await until(c, () => book.view(id)!.pending == null);
      final p = book.view(id)!.payments.firstWhere((p) => p.to == 'bob');
      return (id, p.id);
    }

    Future<void> answerAbout(
      ConnectController c,
      BillBook book,
      TestWallet w,
      String id,
      String paymentId,
      TxState state,
    ) async {
      expect(await book.askAboutPayment(id, paymentId, c), isNull);
      final tq = await w.nextTxStatusQuery();
      expect(tq.txids.map(hexOf), [hex]);
      await w.answerTxStatus(tq, (_) => (state, state == TxState.mined ? 10 : 0, 0));
      await turns(c, 5);
    }

    for (final state in [TxState.expired, TxState.absent]) {
      test('${state.name}: withdrawn, and the debt is offered again', () async {
        final (c, book, w) = await paired();
        final (id, pid) = await paidThroughWallet(c, book, w);
        var v = book.view(id)!;
        final p = v.payments.firstWhere((x) => x.id == pid);
        expect(book.withdrawable(v, p, c), isFalse, reason: 'not asked yet');
        await expectLater(book.withdrawOwnPayment(id, pid, c), throwsA(isA<BillRefusal>()));
        await answerAbout(c, book, w, id, pid, state);
        v = book.view(id)!;
        expect(book.withdrawable(v, p, c), isTrue);
        await book.withdrawOwnPayment(id, pid, c);
        v = book.view(id)!;
        expect(v.payments.map((x) => x.to), isNot(contains('bob')));
        expect(v.toPay.map((l) => l.to), contains('Bob'));
      });
    }

    for (final state in [TxState.mined, TxState.waiting, TxState.unread]) {
      test('${state.name}: refused, nothing written', () async {
        final (c, book, w) = await paired();
        final (id, pid) = await paidThroughWallet(c, book, w);
        await answerAbout(c, book, w, id, pid, state);
        final v = book.view(id)!;
        final p = v.payments.firstWhere((x) => x.id == pid);
        expect(book.withdrawable(v, p, c), isFalse);
        await expectLater(book.withdrawOwnPayment(id, pid, c), throwsA(isA<BillRefusal>()));
        expect(book.view(id)!.payments.length, 2);
      });
    }

    test('an answer from a later pairing does not decide it', () async {
      final (c, book, w) = await paired();
      final (id, pid) = await paidThroughWallet(c, book, w);
      await c.disconnect();
      final w2 = await pair(c);
      await answerAbout(c, book, w2, id, pid, TxState.absent);
      await expectLater(
        book.withdrawOwnPayment(id, pid, c),
        throwsA(isA<BillRefusal>().having((e) => e.words, 'words', contains('another pairing'))),
      );
      expect(book.view(id)!.payments.length, 2);
    });

    test('an answer older than answerFreshFor is asked again first', () async {
      var t = DateTime.utc(2027, 1, 1);
      bookClock = () => t;
      addTearDown(() => bookClock = null);
      final (c, book, w) = await paired();
      final (id, pid) = await paidThroughWallet(c, book, w);
      await answerAbout(c, book, w, id, pid, TxState.expired);
      t = t.add(BillBook.answerFreshFor + const Duration(seconds: 1));
      await expectLater(
        book.withdrawOwnPayment(id, pid, c),
        throwsA(isA<BillRefusal>().having((e) => e.words, 'words', contains('Ask your wallet'))),
      );
      await answerAbout(c, book, w, id, pid, TxState.expired);
      await book.withdrawOwnPayment(id, pid, c);
      expect(book.view(id)!.payments.length, 1);
    });

    test('a confirmed record is not withdrawn', () async {
      final (c, book, w) = await paired();
      final (id, pid) = await paidThroughWallet(c, book, w);
      final line = book.view(id)!.toConfirm.firstWhere((l) => l.payment.id == pid);
      await book.confirmReceived(
        billId: id,
        paymentId: pid,
        reviewedDigest: line.digest,
        confirmer: line.confirmer,
      );
      await answerAbout(c, book, w, id, pid, TxState.absent);
      await expectLater(
        book.withdrawOwnPayment(id, pid, c),
        throwsA(isA<BillRefusal>().having((e) => e.words, 'words', contains('confirmed'))),
      );
    });
  });

  group('the payee\'s wallet on the review screen (SPEC §14.7)', () {
    /// Bob, added by hand, paid me 5.00 USD from his wallet in tx [txid].
    Future<(String, PayeeLine)> bobPaidMe(BillBook book) async {
      final id = await book.createBill(
        name: 'Lunch',
        myName: 'Ann',
        currency: 'USD',
        people: [('Bob', orchardUa4)],
      );
      await book.setRate(billId: id, typed: '1391.88');
      await book.addExpense(billId: id, paidBy: book.me, amount: '10', among: {book.me, 'bob'});
      await book.recordReceived(
        billId: id,
        from: 'bob',
        amount: '5',
        how: PaidHow.shieldedZec,
        reference: hex,
      );
      final line = book.view(id)!.toConfirm.single;
      expect(line.confirmer, book.me);
      return (id, line);
    }

    for (final (state, height, received, words) in [
      (TxState.mined, 4321, 359226, 'Your wallet received ${zecText(359226)} in tx $hex (mined at height 4321).'),
      (TxState.absent, 0, 0, 'Your wallet has not seen this transaction.'),
      (TxState.unread, 0, 0, 'Your wallet could not read its history.'),
      (TxState.waiting, 0, 359226, 'Your wallet sees this transaction, not yet mined.'),
      (TxState.expired, 0, 0, 'This transaction expired without being mined.'),
      (TxState.mined, 9, 0, 'This transaction brought nothing to your wallet.'),
    ]) {
      test('${state.name}, $received zat: "$words"', () async {
        final (c, book, w) = await paired();
        final (id, line) = await bobPaidMe(book);
        expect(book.arrivalWords(book.view(id)!, line, c), isNull, reason: 'not asked yet');
        expect(await book.askAboutPayment(id, line.payment.id, c), isNull);
        final tq = await w.nextTxStatusQuery();
        await w.answerTxStatus(tq, (_) => (state, height, received));
        await turns(c, 5);
        expect(book.arrivalWords(book.view(id)!, line, c), startsWith(words));
        expect(book.view(id)!.toConfirm.length, 1, reason: 'confirming is the person\'s tap');
        expect(book.view(id)!.bill.confirmedPayments, isEmpty);
      });
    }

    test('received: arrivalsFor reads the record as stating no ZEC', () async {
      final (c, book, w) = await paired();
      final (id, line) = await bobPaidMe(book);
      expect(await book.askAboutPayment(id, line.payment.id, c), isNull);
      final tq = await w.nextTxStatusQuery();
      await w.answerTxStatus(tq, (_) => (TxState.mined, 50, 100000000));
      await turns(c, 5);
      expect(book.arrivalWords(book.view(id)!, line, c), endsWith('This record states no ZEC to compare it with.'));
    });

    test('a payment I confirm for somebody added by hand is not looked up in my '
        'wallet', () async {
      final (c, book, w) = await paired();
      final id = await annOwesTwo(book);
      expect(await book.settleUp(id, c), isNull);
      final req = await w.nextRequest();
      await w.answer(req.requestId, ResultStatus.broadcast, txid: txid);
      await until(c, () => book.view(id)!.pending == null);
      final v = book.view(id)!;
      final line = v.toConfirm.first;
      expect(v.vouching(line), isTrue);
      expect(book.arrivalWords(v, line, c), isNull);
    });
  });

  group('a payment synced from its payer, confirmed from the wallet (SPEC §14.7)', () {
    /// Bob, on his own device with his own paired wallet, paid Ann (this
    /// device, paired) 5.00 USD in tx [hex], recorded with its zatoshi from
    /// his wallet's answer; the record reached Ann through the relay.
    /// Returns the zatoshi.
    Future<(ConnectController, BillBook, TestWallet, String, PayeeLine, int)> bobPaidAnn() async {
      final relay = InMemorySplitsRelay();
      final (c, ann, w) = await paired(relay: relay);
      final bob = BillBook(
        storage: InMemoryBillStorage(),
        secrets: InMemorySecretStore(),
        relay: relay,
        network: Network.test,
      );
      await bob.load();
      final id = await ann.createBill(name: 'Lunch', myName: 'Ann', currency: 'USD', people: const []);
      await ann.setPayout(billId: id, id: ann.me, payout: const protocol.Payout(type: 'zec', address: orchardUa2));
      await ann.setRate(billId: id, typed: '1391.88');
      final invite = (await ann.shareBill(id)).invite;
      await ann.syncAll();
      await bob.joinScanned(invite, myName: 'Bob', payTo: orchardUa4);
      await bob.syncAll();
      await ann.syncAll();
      await ann.addExpense(billId: id, paidBy: ann.me, amount: '10', among: {ann.me, bob.me});
      await ann.close(id);
      await ann.syncAll();
      await bob.syncAll();
      final bobC = ConnectController(
        route: server.route,
        store: MemorySessionStore(),
        mailbox: Mailbox(server.route),
        clock: () => now,
        pollEvery: const Duration(hours: 1),
      );
      bob.attach(bobC);
      await bobC.open();
      final bobW = await pair(bobC);
      final l = bob.view(id)!.toPay.single;
      expect(l.id, ann.me);
      expect(await bob.settleUp(id, bobC, reviewedUri: bob.view(id)!.owed?.uri), isNull);
      final req = await bobW.nextRequest();
      await bobW.answer(req.requestId, ResultStatus.broadcast, txid: txid);
      await until(bobC, () => bob.view(id)!.payments.isNotEmpty);
      bobC.dispose();
      await bob.syncAll();
      await ann.syncAll();
      final line = ann.view(id)!.toConfirm.single;
      expect(line.payment.zatoshi, l.zat);
      return (c, ann, w, id, line, l.zat);
    }

    Future<String> methodWritten(String id) async => [
          for (final e in await BillStore(storage).read(id))
            if (e['kind'] == 'confirmPayment') (e['confirmation'] as Map)['method'] as String,
        ].single;

    for (final (label, state, extra, method) in [
      ('mined and covering', TxState.mined, 0, 'walletReceived'),
      ('mined, one zatoshi short', TxState.mined, -1, 'recipientConfirmed'),
      ('seen, not yet mined', TxState.waiting, 0, 'recipientConfirmed'),
    ]) {
      test('$label: the tap writes $method', () async {
        final (c, ann, w, id, line, zat) = await bobPaidAnn();
        expect(await ann.askAboutPayment(id, line.payment.id, c), isNull);
        final tq = await w.nextTxStatusQuery();
        await w.answerTxStatus(tq, (_) => (state, state == TxState.mined ? 700 : 0, zat + extra));
        await turns(c, 5);
        await ann.confirmReceived(
          billId: id,
          paymentId: line.payment.id,
          reviewedDigest: line.digest,
          confirmer: line.confirmer,
          connect: c,
        );
        expect(await methodWritten(id), method);
        expect(ann.view(id)!.bill.confirmedPayments, contains(line.payment.id));
      });
    }

    test('covering, but the screen passed no pairing: recipientConfirmed', () async {
      final (c, ann, w, id, line, zat) = await bobPaidAnn();
      expect(await ann.askAboutPayment(id, line.payment.id, c), isNull);
      await w.answerTxStatus(await w.nextTxStatusQuery(), (_) => (TxState.mined, 700, zat));
      await turns(c, 5);
      await ann.confirmReceived(
        billId: id,
        paymentId: line.payment.id,
        reviewedDigest: line.digest,
        confirmer: line.confirmer,
      );
      expect(await methodWritten(id), 'recipientConfirmed');
    });
  });
}

/// A session store whose saves fail while [fail] is set, as a keychain
/// write refused.
class _FailingSaves extends MemorySessionStore {
  bool fail = false;
  @override
  Future<void> save(StoredSession state) async {
    if (fail) throw Exception('keychain write refused');
    return super.save(state);
  }
}
