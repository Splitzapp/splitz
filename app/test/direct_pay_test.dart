// A direct payment ("Pay addresses directly") is kept in the bill storage
// and listed again after a restart, with its payees, amounts and the
// wallet's answer. Real core and real mailbox, the test playing the wallet:
//
//   tool/test.sh test/direct_pay_test.dart
import 'dart:async';
import 'dart:convert';
import 'dart:io' show FileSystemException;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:splitz_app/src/bills/bill_book.dart';
import 'package:splitz_app/src/bills/direct_pays.dart';
import 'package:splitz_host/splitz_host.dart'
    show BillStorage, InMemoryBillStorage, InMemorySecretStore;
import 'package:splitz_app/src/connect/controller.dart';
import 'package:splitz_app/src/connect/mailbox.dart';
import 'package:splitz_app/src/connect/native.dart';
import 'package:splitz_app/src/ffi/zeconnect_ffi.dart';

import 'fixtures.dart';
import 'local_mailbox.dart';
import 'test_wallet.dart';

const port = int.fromEnvironment('SPLITZ_DIRECT_PORT', defaultValue: 18811);

void main() {
  late LocalMailbox server;
  var now = 1800000000;

  setUpAll(() async {
    loadConnectLibrary();
    const bin = String.fromEnvironment('SPLITZ_MAILBOX_BIN');
    server = await startLocalMailbox(bin, port);
  });
  tearDownAll(() => server.kill());

  // One app install: its session store, bill storage and keychain.
  late MemorySessionStore sessions;
  late InMemoryBillStorage storage;
  late InMemorySecretStore secrets;

  /// Starts the app over the install: a restart when called again.
  Future<(ConnectController, BillBook)> open() async {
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
      clock: () => DateTime.fromMillisecondsSinceEpoch(now * 1000),
    );
    book.attach(c);
    await book.load();
    await c.open();
    return (c, book);
  }

  Future<(ConnectController, BillBook, TestWallet)> paired({
    bool queries = false,
  }) async {
    sessions = MemorySessionStore();
    storage = InMemoryBillStorage();
    secrets = InMemorySecretStore();
    final (c, book) = await open();
    await c.startPairing();
    final w = TestWallet(multi: true, queries: queries, now: () => now);
    await w.pair(c.offerText!, () => c.poll());
    await c.confirmCodes();
    expect(c.phase, Phase.paired);
    return (c, book, w);
  }

  /// A restart over [over] (wrapping the install's bill storage) after
  /// stopping [before].
  Future<(ConnectController, BillBook)> reopenOver(
    BillStorage over,
    ConnectController before,
  ) async {
    before.dispose();
    final c = ConnectController(
      route: server.route,
      store: sessions,
      mailbox: Mailbox(server.route),
      clock: () => now,
      pollEvery: const Duration(hours: 1),
    );
    final book = BillBook(
      storage: over,
      secrets: secrets,
      clock: () => DateTime.fromMillisecondsSinceEpoch(now * 1000),
    );
    book.attach(c);
    await book.load();
    await c.open();
    return (c, book);
  }

  Future<void> until(ConnectController c, bool Function() done) async {
    for (var i = 0; i < 100 && !done(); i++) {
      await c.poll();
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(done(), isTrue);
  }

  const specs = [
    PaymentSpec(address: orchardUa2, amountZat: 150000, label: 'Bob'),
    PaymentSpec(address: orchardUa4, amountZat: 250000, label: null),
  ];
  final txid = Uint8List.fromList(List.generate(32, (i) => 0xb0 + (i % 16)));

  /// Sends [specs] as a direct payment, as the home screen does.
  Future<Uint8List> send(ConnectController c, BillBook book) async {
    final why = await book.requestDirectPay(c, specs);
    expect(why, isNull);
    return c.requests.first.id;
  }

  void expectPayees(TrackedRequest r) {
    expect([for (final p in r.payments) (p.address, p.amountZat, p.label)], [
      (orchardUa2, 150000, 'Bob'),
      (orchardUa4, 250000, null),
    ]);
    expect(r.totalZat, 400000);
    expect(r.sentAt, DateTime.fromMillisecondsSinceEpoch(1800000000 * 1000));
  }

  test('a broadcast direct payment is listed after a restart, with its txid',
      () async {
    final (c, book, w) = await paired();
    final id = await send(c, book);
    final ev = await w.nextRequest();
    await w.answer(ev.requestId, ResultStatus.broadcast, txid: txid);
    await until(c, () => c.tracked(id)?.state == RequestPhase.broadcast);
    c.dispose();

    final (c2, book2) = await open();
    final same = c2.requests.where((r) => hexOf(r.id) == hexOf(id)).toList();
    expect(same, hasLength(1));
    expect(same.single.state, RequestPhase.broadcast);
    expect(same.single.txid, txid);
    expectPayees(same.single);
    expect(book2.directPays.single.txid, hexOf(txid));
    c2.dispose();
  });

  test('an unanswered direct payment comes back waiting, with its payees, '
      'and its answer after the restart is kept', () async {
    final (c, book, w) = await paired();
    final id = await send(c, book);
    await until(c, () => c.tracked(id)?.state == RequestPhase.waiting);
    c.dispose();

    now += 60;
    final (c2, book2) = await open();
    final same = c2.requests.where((r) => hexOf(r.id) == hexOf(id)).toList();
    expect(same, hasLength(1), reason: 'restored once, not twice');
    expect(same.single.state, RequestPhase.waiting);
    expectPayees(same.single);

    final ev = await w.nextRequest();
    await w.answer(ev.requestId, ResultStatus.declined, reason: 'not now');
    await until(c2, () => c2.tracked(id)?.state == RequestPhase.declined);
    expect(book2.directPays.single.state, RequestPhase.declined);
    c2.dispose();

    final (c3, _) = await open();
    final kept = c3.tracked(id)!;
    expect(kept.state, RequestPhase.declined);
    expect(kept.reason, 'not now');
    expectPayees(kept);
    c3.dispose();
    now = 1800000000;
  });

  test('a direct payment whose transaction was named is held after a restart '
      'when the wallet then says it never received it', () async {
    final (c, book, w) = await paired(queries: true);
    final id = await send(c, book);
    // The wallet's core answers unknown only for a request it never read.
    expect(await w.dropNext(), isTrue);
    expect(await c.queryRequestStatus(id), isNull);
    await w.answerRequestStatus(
        await w.nextRequestStatusQuery(), RequestState.builtUnsent, txid: txid);
    await until(c, () => c.tracked(id)?.state == RequestPhase.builtUnsent);
    expect(c.tracked(id)!.txid, txid);
    await until(c, () => book.directPays.single.txid == hexOf(txid));
    c.dispose();

    final (c2, book2) = await open();
    expect(c2.tracked(id)!.state, RequestPhase.builtUnsent);
    expect(c2.tracked(id)!.txid, txid);
    expect(await c2.queryRequestStatus(id), isNull);
    await w.answerRequestStatus(await w.nextRequestStatusQuery(), RequestState.unknown);
    for (var i = 0; i < 20; i++) {
      await c2.poll();
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(c2.tracked(id)!.state, RequestPhase.builtUnsent);
    expect(book2.directPays.single.state, RequestPhase.builtUnsent);
    expect(book2.directPays.single.txid, hexOf(txid));
    expectPayees(c2.tracked(id)!);
    c2.dispose();
  });

  test('direct payments stay listed after the wallet is disconnected',
      () async {
    final (c, book, w) = await paired();
    final id = await send(c, book);
    final ev = await w.nextRequest();
    await w.answer(ev.requestId, ResultStatus.broadcast, txid: txid);
    await until(c, () => c.tracked(id)?.state == RequestPhase.broadcast);
    await c.disconnect();
    await until(c, () => c.tracked(id) != null);
    expect(c.phase, Phase.unpaired);
    expect(c.tracked(id)!.state, RequestPhase.broadcast);
    c.dispose();
  });

  test('after a restart, disconnecting still reaches the wallet', () async {
    final (c, book, w) = await paired();
    final id = await send(c, book);
    final ev = await w.nextRequest();
    await w.answer(ev.requestId, ResultStatus.broadcast, txid: txid);
    await until(c, () => c.tracked(id)?.state == RequestPhase.broadcast);
    c.dispose();
    final (c2, _) = await open();
    await c2.disconnect();
    expect(await w.nextEvent(), isA<EventRevoked>());
    c2.dispose();
  });

  test('a request that is not a direct payment is not kept as one', () async {
    final (c, book, w) = await paired();
    final why = await c.requestPayment(specs);
    expect(why, isNull);
    final ev = await w.nextRequest();
    await w.answer(ev.requestId, ResultStatus.broadcast, txid: txid);
    await until(
      c,
      () => c.tracked(ev.requestId)?.state == RequestPhase.broadcast,
    );
    expect(book.directPays, isEmpty);
    expect(await storage.keys('direct_pay/'), isEmpty);
    c.dispose();
  });

  test('a damaged record is skipped and the others still load', () async {
    final (c, book, w) = await paired();
    final id = await send(c, book);
    final ev = await w.nextRequest();
    await w.answer(ev.requestId, ResultStatus.broadcast, txid: txid);
    await until(c, () => c.tracked(id)?.state == RequestPhase.broadcast);
    c.dispose();
    await storage.write('direct_pay/${'0' * 32}', '{"v":1,"id":"zz"}');

    final (c2, book2) = await open();
    expect(book2.error, isNull);
    expect(book2.directPays.map((d) => d.id), [hexOf(id)]);
    expect(c2.tracked(id)!.state, RequestPhase.broadcast);
    c2.dispose();
  });

  group('a record write that fails', () {
    test('withdraws the request: nothing is sent, nothing listed', () async {
      final (c, _, w) = await paired();
      final failing = _FailingDirectWrites(storage, fails: 1);
      final (c1, book1) = await reopenOver(failing, c);
      final why = await book1.requestDirectPay(c1, specs);
      expect(why, contains('not sent'));
      expect(why, contains('disk full'));
      expect(c1.requests, isEmpty);
      expect(book1.directPays, isEmpty);
      expect(book1.error, isNull, reason: 'the refusal is the message');
      expect(await storage.keys('direct_pay/'), isEmpty);
      expect(await w.tryEvent(), isNull, reason: 'no frame reached the mailbox');

      // The withdrawn frame's id is sealed again by the next request, which
      // the wallet opens and is kept.
      final id = await send(c1, book1);
      final req = await w.nextRequest();
      expect(hexOf(req.requestId), hexOf(id));
      expect(await storage.keys('direct_pay/'), ['direct_pay/${hexOf(id)}']);
      c1.dispose();

      final (c2, book2) = await open();
      expect(book2.directPays.map((d) => d.id), [hexOf(id)]);
      c2.dispose();
    });

    test('withdraws every time it fails, and sends once it succeeds', () async {
      final (c, _, w) = await paired();
      final failing = _FailingDirectWrites(storage, fails: 2);
      final (c1, book1) = await reopenOver(failing, c);
      expect(await book1.requestDirectPay(c1, specs), contains('not sent'));
      expect(await book1.requestDirectPay(c1, specs), contains('not sent'));
      expect(await w.tryEvent(), isNull);
      final id = await send(c1, book1);
      expect(hexOf((await w.nextRequest()).requestId), hexOf(id));
      expect(await w.tryEvent(), isNull, reason: 'exactly one request');
      c1.dispose();
    });

    test('a poll while the record is written sends nothing; the failed '
        'write still withdraws it', () async {
      final (c, _, w) = await paired();
      final gated = _GatedDirectWrites(storage);
      final (c1, book1) = await reopenOver(gated, c);
      final first = book1.requestDirectPay(c1, specs);
      await gated.waiting.future;
      await c1.poll();
      expect(await w.tryEvent(), isNull, reason: 'the frame waits for its record');
      gated.release.completeError(const FileSystemException('disk full'));
      expect(await first, contains('not sent'));
      expect(await w.tryEvent(), isNull);
      expect(book1.directPays, isEmpty);
      c1.dispose();
    });

    test('a poll while the record is written sends nothing; once written the '
        'request goes', () async {
      final (c, _, w) = await paired();
      final gated = _GatedDirectWrites(storage);
      final (c1, book1) = await reopenOver(gated, c);
      final first = book1.requestDirectPay(c1, specs);
      await gated.waiting.future;
      await c1.poll();
      expect(await w.tryEvent(), isNull);
      gated.release.complete();
      expect(await first, isNull);
      final id = c1.requests.first.id;
      expect(hexOf((await w.nextRequest()).requestId), hexOf(id));
      expect(await storage.keys('direct_pay/'), ['direct_pay/${hexOf(id)}']);
      c1.dispose();
    });

    for (final failed in [false, true]) {
      test('a disconnect while the record is written withdraws the request '
          '(write ${failed ? 'fails' : 'succeeds'}): nothing is left sending', () async {
        final (c, _, w) = await paired();
        final gated = _GatedDirectWrites(storage);
        final (c1, book1) = await reopenOver(gated, c);
        final first = book1.requestDirectPay(c1, specs);
        await gated.waiting.future;
        await c1.disconnect();
        if (failed) {
          gated.release.completeError(const FileSystemException('disk full'));
        } else {
          gated.release.complete();
        }
        expect(await first, 'The wallet was disconnected before the request was sent.');
        expect(c1.phase, Phase.unpaired);
        expect(c1.requests, isEmpty, reason: 'no request is left sending');
        expect(book1.directPays, isEmpty);
        expect(await storage.keys('direct_pay/'), isEmpty);
        // The wallet hears the revoke and no request.
        final ev = await w.tryEvent();
        expect(ev, isNot(isA<EventPaymentRequest>()));
        c1.dispose();
      });
    }

    // A poll during the record write consumes an earlier request's answer
    // whose handler throws; its undo rebuilds the session from the same
    // state, with this request's frame still queued. That is not the
    // session ending: the request goes, and its record with it.
    for (final failed in [false, true]) {
      test('a handler undone while the record is written (write '
          '${failed ? 'fails' : 'succeeds'}): the request goes and is kept', () async {
        final (c, _, w) = await paired();
        final gated = _GatedDirectWrites(storage);
        final (c1, book1) = await reopenOver(gated, c);
        expect(await c1.requestPayment(specs), isNull);
        final r0 = await w.nextRequest();
        final first = book1.requestDirectPay(c1, specs);
        await gated.waiting.future;
        await w.answer(r0.requestId, ResultStatus.declined);
        final saved = c1.onResult;
        var thrown = 0;
        c1.onResult = (_) async {
          thrown++;
          throw Exception('handler failed');
        };
        await c1.poll();
        expect(thrown, 1, reason: 'the answer reached the handler while the record was written');
        c1.onResult = saved;
        if (failed) {
          gated.release.completeError(const FileSystemException('disk full'));
        } else {
          gated.release.complete();
        }
        expect(await first, isNull, reason: 'not withdrawn: the session did not end');
        final id = hexOf(c1.requests.first.id);
        expect(hexOf((await w.nextRequest()).requestId), id);
        expect(book1.directPays.map((d) => d.id), [id]);
        if (failed) {
          expect(await storage.keys('direct_pay/'), isEmpty);
          await book1.refresh();
        }
        expect(await storage.keys('direct_pay/'), ['direct_pay/$id']);
        c1.dispose();
      });
    }

    test('a request that cannot be withdrawn goes out, kept unsaved, and is '
        'written on the next refresh', () async {
      final (c, _, w) = await paired();
      final gated = _GatedDirectWrites(storage);
      final (c1, book1) = await reopenOver(gated, c);
      // The first record write waits; a second request seals meanwhile, so
      // the first can no longer be withdrawn.
      final first = book1.requestDirectPay(c1, specs);
      await gated.waiting.future;
      final second = book1.requestDirectPay(c1, specs);
      await Future<void>.delayed(Duration.zero);
      gated.release.completeError(const FileSystemException('disk full'));
      expect(await first, isNull);
      expect(await second, isNull);
      expect(c1.requests.length, 2);
      expect(book1.error, contains('Could not save the payment'));
      await w.nextRequest();
      await w.nextRequest();
      final ids = [for (final r in c1.requests) 'direct_pay/${hexOf(r.id)}'];
      expect(await storage.keys('direct_pay/'), hasLength(1));

      await book1.refresh();
      expect(book1.error, isNull);
      expect((await storage.keys('direct_pay/'))..sort(), ids..sort());
      c1.dispose();
    });
    test('a session save begun while the record is written: no save holds '
        'a frame for a request that was not sent', () async {
      final (c, _, w) = await paired();
      final held = _HeldSessionSaves()..encoded = sessions.encoded;
      sessions = held;
      final gated = _GatedDirectWrites(storage);
      final (c1, book1) = await reopenOver(gated, c);
      // A frame from the wallet makes the next poll save the session.
      await w.startRekey();
      final first = book1.requestDirectPay(c1, specs);
      await gated.waiting.future;
      held.hold = Completer<void>();
      final polled = c1.poll();
      await held.holding.future;
      gated.release.completeError(const FileSystemException('disk full'));
      // The failed write is handled while the save is still held.
      await Future<void>.delayed(Duration.zero);
      held.hold!.complete();
      final why = await first;
      await polled;

      final sent = {for (final r in c1.requests) hexOf(r.id)};
      for (final saved in held.saves) {
        for (final f in StoredSession.decode(saved).outbox) {
          if (f.request == null) continue;
          expect(sent, contains(hexOf(f.request!)),
              reason: 'a saved frame for a request that was not sent '
                  '(answer: $why) goes out after a restart');
        }
      }
      // The save holds the sealed frame, so the request goes on, unsaved,
      // and is written on the next refresh.
      expect(why, isNull);
      expect(book1.error, contains('Could not save the payment'));
      final id = c1.requests.single.id;
      expect(hexOf((await w.nextRequest()).requestId), hexOf(id));
      await book1.refresh();
      expect(book1.error, isNull);
      expect(await storage.keys('direct_pay/'), ['direct_pay/${hexOf(id)}']);
      c1.dispose();
    });

    test('a save of the session before the seal does not stop the withdrawal',
        () async {
      final (c, _, w) = await paired();
      final held = _HeldSessionSaves()..encoded = sessions.encoded;
      sessions = held;
      final gated = _GatedDirectWrites(storage);
      final (c1, book1) = await reopenOver(gated, c);
      final first = book1.requestDirectPay(c1, specs);
      await gated.waiting.future;
      await c1.poll();
      gated.release.completeError(const FileSystemException('disk full'));
      expect(await first, contains('not sent'));
      for (final saved in held.saves) {
        expect(StoredSession.decode(saved).outbox.where((f) => f.request != null),
            isEmpty);
      }
      expect(await w.tryEvent(), isNull);
      c1.dispose();
    });
  });

  group('a request the wallet never answered', () {
    test('reads as no answer once the wallet is disconnected', () async {
      final (c, book, _) = await paired();
      final id = await send(c, book);
      await until(c, () => c.tracked(id)?.state == RequestPhase.waiting);
      await c.disconnect();
      await until(c, () => c.tracked(id) != null);
      expect(c.tracked(id)!.state, RequestPhase.unanswered);
      expectPayees(c.tracked(id)!);
      c.dispose();
    });

    test('reads as no answer after a restart with no wallet paired',
        () async {
      final (c, book, _) = await paired();
      final id = await send(c, book);
      await until(c, () => c.tracked(id)?.state == RequestPhase.waiting);
      await c.disconnect();
      c.dispose();
      final (c2, _) = await open();
      expect(c2.phase, Phase.unpaired);
      expect(c2.tracked(id)!.state, RequestPhase.unanswered);
      c2.dispose();
    });

    test('one sealed by a session state not saved before the app stopped '
        'reads as no answer on the same pairing: the bills load before the '
        'session is restored, as main.dart starts', () async {
      final (c, book, w) = await paired();
      final before = await sessions.load();
      final id = await send(c, book);
      await sessions.save(before!);
      expect(await w.dropNext(), isTrue);
      c.dispose();
      final (c2, _) = await open();
      expect(c2.phase, Phase.paired);
      expect(c2.sessionId, before.sessionId);
      expect(c2.sentRequest(id), isFalse);
      expect(c2.tracked(id)!.state, RequestPhase.unanswered);
      expectPayees(c2.tracked(id)!);
      c2.dispose();
    });

    test('one the restored session did send still waits for its answer',
        () async {
      final (c, book, w) = await paired();
      final id = await send(c, book);
      await until(c, () => c.tracked(id)?.state == RequestPhase.waiting);
      c.dispose();
      final (c2, _) = await open();
      expect(c2.sentRequest(id), isTrue);
      expect(c2.tracked(id)!.state, RequestPhase.waiting);
      final ev = await w.nextRequest();
      await w.answer(ev.requestId, ResultStatus.declined, reason: 'no');
      await until(c2, () => c2.tracked(id)?.state == RequestPhase.declined);
      c2.dispose();
    });

    test('an answered one keeps its answer after the disconnect', () async {
      final (c, book, w) = await paired();
      final id = await send(c, book);
      final ev = await w.nextRequest();
      await w.answer(ev.requestId, ResultStatus.notBuilt, reason: 'no funds');
      await until(c, () => c.tracked(id)?.state == RequestPhase.notBuilt);
      await c.disconnect();
      await until(c, () => c.tracked(id) != null);
      expect(c.tracked(id)!.state, RequestPhase.notBuilt);
      c.dispose();
    });
  });

  group('the kept records are capped', () {
    DirectPay rec(int i, {RequestPhase state = RequestPhase.broadcast,
        String? session}) => DirectPay(
      id: i.toRadixString(16).padLeft(32, '0'),
      at: 1700000000 + i,
      payments: specs,
      state: state,
      session: session,
    );

    Future<void> seed(Iterable<DirectPay> records) async {
      sessions = MemorySessionStore();
      storage = InMemoryBillStorage();
      secrets = InMemorySecretStore();
      for (final d in records) {
        await storage.write('direct_pay/${d.id}', d.encode());
      }
    }

    test('past ${BillBook.maxDirectPays}, the oldest is deleted', () async {
      await seed([for (var i = 0; i <= BillBook.maxDirectPays; i++) rec(i)]);
      final (c, book) = await open();
      expect(book.directPays, hasLength(BillBook.maxDirectPays));
      expect(book.directPays.last.id, rec(1).id);
      expect(await storage.keys('direct_pay/${rec(0).id}'), isEmpty);
      c.dispose();
    });

    test('an open record is not deleted while the pairing is unknown; the '
        'next oldest goes', () async {
      await seed([
        rec(0, state: RequestPhase.waiting, session: 'other'),
        for (var i = 1; i <= BillBook.maxDirectPays; i++) rec(i),
      ]);
      final (c, book) = await open();
      expect(book.directPays.map((d) => d.id), contains(rec(0).id));
      expect(book.directPays.map((d) => d.id), isNot(contains(rec(1).id)));
      c.dispose();
    });

    test('exactly ${BillBook.maxDirectPays} are all kept', () async {
      await seed([for (var i = 0; i < BillBook.maxDirectPays; i++) rec(i)]);
      final (c, book) = await open();
      expect(book.directPays, hasLength(BillBook.maxDirectPays));
      c.dispose();
    });
  });

  group('the identity guard', () {
    final kept = DirectPay(
      id: '7e' * 16,
      at: 1800000000,
      payments: specs,
      state: RequestPhase.broadcast,
    );

    test('direct payments alone with no identity: a new one is drawn',
        () async {
      final store = InMemoryBillStorage();
      await store.write('direct_pay/${kept.id}', kept.encode());
      final book = BillBook(storage: store, secrets: InMemorySecretStore());
      await book.load();
      expect(book.directPays.single.id, kept.id);
      expect(book.me, isNotEmpty);
    });

    test('a signed record beside them with no identity is still refused',
        () async {
      final store = InMemoryBillStorage();
      await store.write('direct_pay/${kept.id}', kept.encode());
      await store.write('zeconnect_send/bill', '{}');
      final book = BillBook(storage: store, secrets: InMemorySecretStore());
      await expectLater(book.load(), throwsA(isA<IdentityLost>()));
    });
  });

  group('DirectPay.decode', () {
    final honest = DirectPay(
      id: 'ab' * 16,
      at: 1800000000,
      payments: specs,
      session: 's1',
      code: '123456',
      state: RequestPhase.builtUnsent,
      txid: 'cd' * 32,
      reason: 'offline',
    );

    test('an honest record reads back as written', () {
      final back = DirectPay.decode(honest.encode());
      expect(back.encode(), honest.encode());
      expect(back.toTracked().totalZat, 400000);
    });

    test('a record with no session, code or txid reads back', () {
      final bare = DirectPay(id: '01' * 16, at: 0, payments: specs.sublist(1));
      expect(DirectPay.decode(bare.encode()).encode(), bare.encode());
    });

    String edit(void Function(Map<String, Object?> m) f) {
      final m = Map<String, Object?>.from(jsonDecode(honest.encode()) as Map);
      f(m);
      return jsonEncode(m);
    }

    for (final (name, broken) in [
      ('another version', edit((m) => m['v'] = 2)),
      ('a short id', edit((m) => m['id'] = 'ab' * 15)),
      ('an upper-case id', edit((m) => m['id'] = 'AB' * 16)),
      ('a negative time', edit((m) => m['at'] = -1)),
      ('no payees', edit((m) => m['payments'] = [])),
      ('a zero amount', edit((m) => m['payments'] = [
            {'address': orchardUa4, 'zat': 0},
          ])),
      ('a fractional amount', edit((m) => m['payments'] = [
            {'address': orchardUa4, 'zat': 1.5},
          ])),
      ('an unknown state', edit((m) => m['state'] = 'paid')),
      ('a short txid', edit((m) => m['txid'] = 'cd' * 31)),
      ('a numeric session', edit((m) => m['session'] = 7)),
      ('not JSON', 'direct'),
    ]) {
      test('refuses $name', () {
        expect(() => DirectPay.decode(broken), throwsFormatException);
      });
    }
  });
}

/// [inner], whose next [fails] writes of a direct payment record throw.
class _FailingDirectWrites implements BillStorage {
  _FailingDirectWrites(this.inner, {required this.fails});
  final BillStorage inner;
  int fails;

  @override
  Future<String?> read(String key) => inner.read(key);
  @override
  Future<void> write(String key, String value) async {
    if (key.startsWith('direct_pay/') && fails > 0) {
      fails--;
      throw const FileSystemException('disk full');
    }
    await inner.write(key, value);
  }

  @override
  Future<void> delete(String key) => inner.delete(key);
  @override
  Future<List<String>> keys(String prefix) => inner.keys(prefix);
  @override
  Future<int> sweepUnfinishedWrites() => inner.sweepUnfinishedWrites();
}

/// [inner], whose first direct payment record write waits for [release].
class _GatedDirectWrites implements BillStorage {
  _GatedDirectWrites(this.inner);
  final BillStorage inner;
  final waiting = Completer<void>();
  final release = Completer<void>();

  @override
  Future<String?> read(String key) => inner.read(key);
  @override
  Future<void> write(String key, String value) async {
    if (key.startsWith('direct_pay/') && !waiting.isCompleted) {
      waiting.complete();
      await release.future;
    }
    await inner.write(key, value);
  }

  @override
  Future<void> delete(String key) => inner.delete(key);
  @override
  Future<List<String>> keys(String prefix) => inner.keys(prefix);
  @override
  Future<int> sweepUnfinishedWrites() => inner.sweepUnfinishedWrites();
}

/// A session store whose saves wait on [hold] while it is set, and which
/// keeps every state it was asked to save, in order.
class _HeldSessionSaves extends MemorySessionStore {
  final saves = <String>[];
  Completer<void>? hold;
  final holding = Completer<void>();

  @override
  Future<void> save(StoredSession state) async {
    final encoded = state.encode();
    saves.add(encoded);
    final h = hold;
    if (h != null && !h.isCompleted) {
      if (!holding.isCompleted) holding.complete();
      await h.future;
    }
    this.encoded = encoded;
  }
}
