// No message is lost across an app kill. A kill is simulated by a store that
// throws at a chosen save (before or after writing), abandoning that
// controller; a new controller then opens over the same stored record.
// Real mailbox server and real core, as in controller_test.dart:
//
//   flutter test test/persistence_test.dart \
//     --dart-define=SPLITZ_LIBRARY=$PWD/../../zeconnect/ffi/target/debug/libzeconnect_ffi.dylib \
//     --dart-define=SPLITZ_MAILBOX_BIN=$PWD/../../zeconnect/mailbox/target/debug/zeconnect-mailbox
import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter_test/flutter_test.dart';
import 'package:splitz_app/src/bills/bill_book.dart' show bytesOfHex;
import 'package:splitz_app/src/connect/controller.dart';
import 'package:splitz_app/src/connect/mailbox.dart';
import 'package:splitz_app/src/connect/native.dart';
import 'package:splitz_app/src/ffi/zeconnect_ffi.dart';

import 'fixtures.dart';
import 'test_wallet.dart';
import 'fault_mailbox.dart';
import 'local_mailbox.dart';

const port = int.fromEnvironment('SPLITZ_PERSIST_PORT', defaultValue: 18789);

/// The process died here.
class Killed extends Error {}

/// A store that dies at the first save matching [killBefore] (nothing
/// written) or [killAfter] (written, then dead). Every save is recorded.
class KillStore implements SessionStore {
  final inner = MemorySessionStore();
  bool Function(StoredSession)? killBefore;
  bool Function(StoredSession)? killAfter;
  final saves = <StoredSession>[];

  @override
  Future<StoredSession?> load() => inner.load();
  @override
  Future<void> delete() => inner.delete();
  @override
  Future<void> save(StoredSession st) async {
    final before = killBefore, after = killAfter;
    if (before != null && before(st)) {
      killBefore = null;
      throw Killed();
    }
    await inner.save(st);
    saves.add(st);
    if (after != null && after(st)) {
      killAfter = null;
      throw Killed();
    }
  }
}

/// Counts reads of [inner].
class CountingStore implements SessionStore {
  CountingStore(this.inner);
  final SessionStore inner;
  int loads = 0;
  @override
  Future<StoredSession?> load() {
    loads++;
    return inner.load();
  }

  @override
  Future<void> delete() => inner.delete();
  @override
  Future<void> save(StoredSession st) => inner.save(st);
}

String hex(Uint8List b) => hexOf(b);

void main() {
  late LocalMailbox server;
  var now = 1800000000;

  setUpAll(() async {
    loadConnectLibrary();
    const bin = String.fromEnvironment('SPLITZ_MAILBOX_BIN');
    server = await startLocalMailbox(bin, port);
  });
  tearDownAll(() => server.kill());

  ConnectController controller(SessionStore store, [FaultMailbox? client]) =>
      ConnectController(
        route: server.route,
        store: store,
        mailbox: client,
        clock: () => now,
        pollEvery: const Duration(hours: 1),
      );

  Future<(ConnectController, TestWallet, KillStore, FaultMailbox)> paired() async {
    final store = KillStore();
    final client = FaultMailbox(server.route);
    final c = controller(store, client);
    await c.startPairing();
    final w = TestWallet(multi: true, now: () => now);
    await w.pair(c.offerText!, () => c.poll());
    await c.confirmCodes();
    expect(c.phase, Phase.paired);
    return (c, w, store, client);
  }

  Future<void> settle(ConnectController c, bool Function() done) async {
    for (var i = 0; i < 50 && !done(); i++) {
      await c.poll();
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(done(), isTrue);
  }

  /// Polls once and expects the store to kill it.
  Future<void> pollUntilKilled(ConnectController c) async {
    await expectLater(c.poll(), throwsA(isA<Killed>()));
    c.dispose();
  }

  Future<StoredSession> stored(KillStore s) async => (await s.inner.load())!;

  int epochOf(Uint8List sessionBytes) =>
      Session.fromBytes(SessionBytes(bytes: sessionBytes)).info().epoch;

  /// One request from [c] reaches [w] and its answer comes back: both sides
  /// still agree on the session.
  Future<void> roundTrip(ConnectController c, TestWallet w, int zat) async {
    expect(await c.requestPayment([PaymentSpec(address: orchardUa3, amountZat: zat, label: null)]), isNull);
    final req = await w.nextRequest();
    expect(req.payments.single.amountZat, zat);
    await w.answer(req.requestId, ResultStatus.declined, reason: 'r$zat');
    await settle(c, () => c.requests.first.state == RequestPhase.declined);
    expect(c.requests.first.reason, 'r$zat');
  }

  /// A request answered by the wallet, with the result frame waiting at the
  /// mailbox for the app.
  Future<Uint8List> answered(ConnectController c, TestWallet w) async {
    await c.requestPayment([const PaymentSpec(address: orchardUa2, amountZat: 5, label: null)]);
    final req = await w.nextRequest();
    await w.answer(req.requestId, ResultStatus.broadcast,
        txid: Uint8List.fromList(List.filled(32, 0xcd)));
    return req.requestId;
  }

  test('killed after GET, before receive: the result is applied on reopen', () async {
    final (c, w, store, _) = await paired();
    final reqId = await answered(c, w);
    store.killAfter = (st) => st.inbox.isNotEmpty;
    await pollUntilKilled(c);

    final st = await stored(store);
    expect(st.inbox, hasLength(1), reason: 'the fetched frame is in storage');
    expect(hex(st.deletes.single), hex(st.inbox.single.id),
        reason: 'stored together with its pending delete');
    expect(await Mailbox(server.route).get(st.inbox.single.id), isNotNull,
        reason: 'not deleted at the mailbox before it was stored here');

    final c2 = controller(store.inner);
    await c2.open();
    await c2.poll();
    expect(await Mailbox(server.route).get(st.inbox.single.id), isNull,
        reason: 'deleted once the reopened app polls');
    expect((await stored(store)).deletes, isEmpty);
    expect(c2.requests.single.state, RequestPhase.broadcast);
    expect(hex(c2.requests.single.id), hex(reqId));
    expect(c2.requests.single.txid, Uint8List.fromList(List.filled(32, 0xcd)));
    expect((await stored(store)).inbox, isEmpty);
    expect(c2.error, isNull);
    await c2.poll();
    expect(c2.requests, hasLength(1), reason: 'applied once');
    await roundTrip(c2, w, 11);
  });

  test('a DELETE that fails stays listed and is sent on a later poll', () async {
    final (c, w, store, client) = await paired();
    await answered(c, w);
    client.deletesDown = true;
    await settle(c, () => c.requests.first.state == RequestPhase.broadcast);
    final st = await stored(store);
    expect(st.deletes, hasLength(1), reason: 'kept for a retry');
    final id = st.deletes.single;
    expect(await Mailbox(server.route).get(id), isNotNull, reason: 'still at the mailbox');
    expect(c.error, isNull, reason: 'a failed delete is not the person\'s problem');

    client.deletesDown = false;
    await c.poll();
    expect(client.deleted, contains(hex(id)));
    expect(await Mailbox(server.route).get(id), isNull);
    expect((await stored(store)).deletes, isEmpty);
    await roundTrip(c, w, 12);
  });

  test('every frame the app fetches is deleted after it is stored', () async {
    final (c, w, store, client) = await paired();
    await roundTrip(c, w, 13);
    await roundTrip(c, w, 14);
    expect(client.deleted.length, greaterThanOrEqualTo(2));
    for (final id in client.deleted) {
      expect(await Mailbox(server.route).get(bytesOfHex(id)), isNull);
    }
    expect((await stored(store)).deletes, isEmpty);
  });

  test('killed after receive, before the session write: same outcome', () async {
    final (c, w, store, _) = await paired();
    await answered(c, w);
    var fetched = false;
    store.killAfter = (st) {
      fetched |= st.inbox.isNotEmpty;
      return false;
    };
    store.killBefore = (st) => fetched && st.inbox.isEmpty;
    await pollUntilKilled(c);
    expect((await stored(store)).inbox, hasLength(1));

    final c2 = controller(store.inner);
    await c2.open();
    expect(c2.requests.single.state, RequestPhase.broadcast);
    expect((await stored(store)).inbox, isEmpty);
    await roundTrip(c2, w, 12);
    expect(c2.requests.where((r) => r.state == RequestPhase.broadcast), hasLength(1));
  });

  test('a frame the stored session already consumed is dropped, state intact', () async {
    final (c, w, store, _) = await paired();
    await answered(c, w);
    await settle(c, () => c.requests.single.state == RequestPhase.broadcast);
    final consumed = store.saves.firstWhere((s) => s.inbox.isNotEmpty).inbox.single;
    final after = await stored(store);
    expect(after.inbox, isEmpty);

    // The core refuses the replay and leaves the session as it was.
    final s = Session.fromBytes(SessionBytes(bytes: after.session));
    expect(() => s.receive(Fetched(id: consumed.id, frame: consumed.frame)),
        throwsA(isA<ConnectErrorExceptionCrypto>()));
    expect(s.toBytes().bytes, after.session);

    // A record holding the consumed frame again opens cleanly.
    final replay = MemorySessionStore()
      ..encoded = StoredSession(after.session, inbox: [consumed]).encode();
    c.dispose();
    final c2 = controller(replay);
    await c2.open();
    expect(c2.error, isNull);
    expect(c2.requests, isEmpty, reason: 'the result is not applied twice');
    expect((await replay.load())!.inbox, isEmpty);
    expect(epochOf((await replay.load())!.session), 0);
    await roundTrip(c2, w, 13);
  });

  test('killed after requestPayment, before PUT: restored as not sent, then delivered once',
      () async {
    final (c, w, store, client) = await paired();
    store.killAfter = (st) => st.outbox.any((f) => f.request != null);
    await expectLater(
      c.requestPayment([const PaymentSpec(address: orchardUa2, amountZat: 21, label: null)]),
      throwsA(isA<Killed>()),
    );
    c.dispose();
    expect(await w.tryEvent(), isNull, reason: 'nothing reached the mailbox');

    final c2 = controller(store.inner, client..putsDown = true);
    final shown = <RequestPhase>[];
    c2.addListener(() => shown.addAll(c2.requests.map((r) => r.state)));
    await c2.open();
    expect(shown.first, RequestPhase.sendFailed, reason: 'restored as not sent');
    expect(shown, isNot(contains(RequestPhase.waiting)));
    expect(c2.requests.single.state, RequestPhase.sendFailed);
    expect(await w.tryEvent(), isNull);

    client.putsDown = false;
    await c2.retry(c2.requests.single);
    expect(c2.requests.single.state, RequestPhase.waiting);
    expect((await stored(store)).outbox, isEmpty);
    final req = await w.nextRequest();
    expect(req.payments.single.amountZat, 21);
    expect(await w.tryEvent(), isNull, reason: 'delivered once');
    await w.answer(req.requestId, ResultStatus.notBuilt, reason: 'no funds');
    await settle(c2, () => c2.requests.single.state == RequestPhase.notBuilt);
  });

  test('an unsent request restored with the mailbox up is sent by open', () async {
    final (c, w, store, _) = await paired();
    store.killAfter = (st) => st.outbox.any((f) => f.request != null);
    await expectLater(
      c.requestPayment([const PaymentSpec(address: orchardUa2, amountZat: 22, label: null)]),
      throwsA(isA<Killed>()),
    );
    c.dispose();
    final c2 = controller(store.inner);
    await c2.open();
    expect(c2.requests.single.state, RequestPhase.waiting);
    expect((await w.nextRequest()).payments.single.amountZat, 22);
    expect(await w.tryEvent(), isNull);
  });

  test('the rekey clock started by a poll survives a relaunch', () async {
    final (c, w, store, _) = await paired();
    await c.poll(); // starts the epoch clock, with nothing else to save
    c.dispose();
    now += 23 * 3600;
    final c2 = controller(store.inner);
    await c2.open();
    await c2.poll();
    expect((await stored(store)).outbox, isEmpty, reason: 'not due before 24 h');
    expect(await w.tryEvent(), isNull);
    c2.dispose();
    now += 3600;
    final c3 = controller(store.inner);
    await c3.open();
    await c3.poll();
    final ev = await w.nextEvent();
    expect(ev, isA<EventRekeyed>().having((e) => e.epoch, 'epoch', 1),
        reason: 'due 24 h after the first poll, across two relaunches');
    await settle(c3, () => epochOf(store.inner.bytes!) == 1);
    c3.dispose();
  });

  test('a rekey offer whose PUT failed is sent after a kill and completes', () async {
    final (c, w, store, client) = await paired();
    await c.poll(); // starts the epoch clock
    now += 24 * 3600;
    client.putsDown = true;
    await c.poll();
    final st = await stored(store);
    expect(st.outbox, hasLength(1), reason: 'the offer is queued');
    expect(st.outbox.single.request, isNull);
    expect(await w.tryEvent(), isNull);
    c.dispose(); // killed

    final c2 = controller(store.inner);
    await c2.open();
    expect((await stored(store)).outbox, isEmpty);
    final ev = await w.nextEvent(); // the wallet sends its accept
    expect(ev, isA<EventRekeyed>().having((e) => e.epoch, 'epoch', 1));
    await settle(c2, () => epochOf(store.inner.bytes!) == 1);
    expect(await w.tryEvent(), isNull, reason: 'one offer');
    await roundTrip(c2, w, 31);
  });

  test('a rekey accept whose PUT failed is sent after a kill and completes', () async {
    final (c, w, store, client) = await paired();
    await w.startRekey();
    client.putsDown = true;
    await c.poll();
    final st = await stored(store);
    expect(epochOf(st.session), 1, reason: 'the app moved on');
    expect(st.outbox, hasLength(1), reason: 'its accept is queued');
    c.dispose(); // killed

    final c2 = controller(store.inner);
    await c2.open();
    expect((await stored(store)).outbox, isEmpty);
    final ev = await w.nextEvent();
    expect(ev, isA<EventRekeyed>().having((e) => e.epoch, 'epoch', 1));
    expect(await w.tryEvent(), isNull);
    await roundTrip(c2, w, 32);
  });

  test('a rekey accept is queued in the same write that consumes the offer', () async {
    final (c, w, store, client) = await paired();
    await w.startRekey();
    client.putsDown = true;
    var fetched = false;
    store.killAfter = (st) {
      fetched |= st.inbox.isNotEmpty;
      return fetched && st.inbox.isEmpty; // die right after that write
    };
    await pollUntilKilled(c);
    final st = await stored(store);
    expect(st.inbox, isEmpty);
    expect(epochOf(st.session), 1);
    expect(st.outbox, hasLength(1));

    client.putsDown = false;
    final c2 = controller(store.inner, client);
    await c2.open();
    expect(await w.nextEvent(), isA<EventRekeyed>());
    await roundTrip(c2, w, 33);
  });

  test('a disconnect keeps only its Revoke until it is sent, then deletes '
      'the whole record', () async {
    final (c, w, store, client) = await paired();
    client.putsDown = true;
    await c.requestPayment([const PaymentSpec(address: orchardUa2, amountZat: 1, label: null)]);
    final request = (await stored(store)).outbox.single;
    await c.disconnect();
    final kept = (await store.inner.load())!;
    expect(kept.inbox, isEmpty);
    expect(kept.outbox, hasLength(1));
    expect(listEquals(kept.outbox.single.frame, request.frame), isFalse,
        reason: 'the unsent request kept after a disconnect');
    expect(Session.fromBytes(SessionBytes(bytes: kept.session)).info().revoked, isTrue);
    client.putsDown = false;
    final c2 = controller(store.inner, client);
    await c2.open();
    // Behind the request that was never sent: the wallet looks for it, finds
    // nothing and ends the session (CONNECT §5.4).
    expect(await w.nextEvent(), isA<EventRevokeBehind>());
    expect(await store.inner.load(), isNull);
  });

  group('record encoding', () {
    final id = Uint8List.fromList(List.generate(16, (i) => i));
    final frame = Uint8List.fromList(List.generate(frameLen, (i) => i & 0xff));

    test('round-trips session, inbox and outbox', () {
      final st = StoredSession(Uint8List.fromList([1, 2, 3]),
          inbox: [StoredFrame(id, frame)],
          outbox: [StoredFrame(id, frame, request: id), StoredFrame(id, frame)]);
      final back = StoredSession.decode(st.encode());
      expect(back.session, [1, 2, 3]);
      expect(back.inbox.single.frame, frame);
      expect(back.inbox.single.request, isNull);
      expect(back.outbox.map((f) => f.request == null).toList(), [false, true]);
      expect(back.outbox.first.request, id);
    });

    test('reads a version-1 record (bare base64 session bytes)', () {
      final back = StoredSession.decode(base64Encode([9, 8, 7]));
      expect(back.session, [9, 8, 7]);
      expect(back.inbox, isEmpty);
      expect(back.outbox, isEmpty);
    });

    test('refuses an unknown record version', () {
      expect(() => StoredSession.decode('{"v":4,"session":"","inbox":[],"outbox":[],"deletes":[]}'),
          throwsFormatException);
    });

    test('carries the delete list; reads version 2 without one; refuses version 3 without one', () {
      final back = StoredSession.decode(
          StoredSession(Uint8List.fromList([1]), deletes: [id, id]).encode());
      expect(back.deletes.map(hex).toList(), [hex(id), hex(id)]);
      final v2 = StoredSession.decode('{"v":2,"session":"AQ==","inbox":[],"outbox":[]}');
      expect(v2.deletes, isEmpty);
      expect(v2.session, [1]);
      expect(() => StoredSession.decode('{"v":3,"session":"AQ==","inbox":[],"outbox":[]}'),
          throwsFormatException);
    });

    test('carries the pairing name; a record without one reads as none', () {
      final sid = 'ab' * 16;
      final back = StoredSession.decode(
          StoredSession(Uint8List.fromList([1]), sessionId: sid).encode());
      expect(back.sessionId, sid);
      expect(StoredSession.decode(StoredSession(Uint8List.fromList([1])).encode()).sessionId,
          isNull);
      expect(StoredSession.decode(base64Encode([9])).sessionId, isNull);
    });

    test('refuses a pairing name that is not 32 lower-case hex digits', () {
      for (final bad in ['"${'AB' * 16}"', '"${'ab' * 15}"', '"${'ab' * 17}"', '7', '""']) {
        expect(
          () => StoredSession.decode('{"v":2,"session":"AQ==","inbox":[],"outbox":[],"sid":$bad}'),
          throwsFormatException,
          reason: bad,
        );
      }
    });
  });

  test('a pairing gets a fresh name, kept across a restart and deleted on '
      'disconnect; a record saved without one is named on open', () async {
    final (c, w, store, _) = await paired();
    final sid = c.sessionId!;
    expect(sid, matches(RegExp(r'^[0-9a-f]{32}$')));
    expect((await stored(store)).sessionId, sid);
    c.dispose();
    final c2 = controller(store);
    await c2.open();
    expect(c2.sessionId, sid);

    // A record from before pairings were named.
    final old = await stored(store);
    await store.inner.save(StoredSession(old.session, inbox: old.inbox, outbox: old.outbox));
    c2.dispose();
    final c3 = controller(store);
    await c3.open();
    final named = c3.sessionId!;
    expect(named, isNot(sid));
    expect((await stored(store)).sessionId, named);

    await c3.disconnect();
    expect(c3.sessionId, isNull);
    expect(await store.inner.load(), isNull);
    // Pairing again gives another name.
    await c3.startPairing();
    final w2 = TestWallet(multi: true, now: () => now);
    await w2.pair(c3.offerText!, () => c3.poll());
    await c3.confirmCodes();
    expect(c3.sessionId, allOf(isNotNull, isNot(named), isNot(sid)));
    expect(w.session, isNotNull);
  });
  group('disposed while a poll is out', () {
    test('a session poll waiting on a GET fetches nothing more and announces nothing',
        () async {
      final (c, _, store, _) = await paired();
      c.dispose();
      final client = FaultMailbox(server.route)
        ..getGate = Completer<void>()
        ..getStarted = Completer<void>();
      final started = client.getStarted!.future;
      final c2 = controller(store.inner, client);
      await c2.restore();
      var told = 0;
      c2.addListener(() => told++);
      final polling = c2.poll();
      await started;
      final before = told;
      c2.dispose();
      client.getGate!.complete();
      client.getGate = null;
      await polling;
      expect(client.gets, ConnectController.getsInFlight,
          reason: 'a GET started after dispose');
      expect(client.puts, isEmpty);
      expect(told, before);
    });

    test('a GET that fails after dispose announces nothing', () async {
      final (c, _, _, client) = await paired();
      client
        ..getGate = Completer<void>()
        ..getStarted = Completer<void>();
      final started = client.getStarted!.future;
      var told = 0;
      c.addListener(() => told++);
      final polling = c.poll();
      await started;
      c.dispose();
      client.getsDown = true;
      client.getGate!.complete();
      client.getGate = null;
      await polling;
      expect(told, 0);
    });

    test('disposed during the last GET of a poll: the outbox is not sent', () async {
      final (c, _, _, client) = await paired();
      await c.poll(); // the run's wide poll
      now += ConnectController.shortPollEvery; // the next reads the short window
      client.putsDown = true;
      await c.requestPayment([const PaymentSpec(address: orchardUa2, amountZat: 9, label: null)]);
      client.putsDown = false;
      final sent = client.puts.length;
      client
        ..gateSkip = ConnectController.shortPollWindow - 1
        ..getGate = Completer<void>()
        ..getStarted = Completer<void>();
      final started = client.getStarted!.future;
      final gets = client.gets;
      final polling = c.poll();
      await started;
      expect(client.gets - gets, ConnectController.shortPollWindow);
      c.dispose();
      client.getGate!.complete();
      client.getGate = null;
      await polling;
      expect(client.puts.length, sent);
      expect(client.gets - gets, ConnectController.shortPollWindow);
    });

    test('a poll asked for after dispose sends nothing', () async {
      final (c, _, _, client) = await paired();
      c.dispose();
      final gets = client.gets;
      await c.poll();
      expect(client.gets, gets);
    });

    test('a pairing poll waiting on its GET ends quietly after dispose', () async {
      final client = FaultMailbox(server.route);
      final c = controller(MemorySessionStore(), client);
      await c.startPairing();
      client
        ..getGate = Completer<void>()
        ..getStarted = Completer<void>();
      final started = client.getStarted!.future;
      final polling = c.poll();
      await started;
      c.dispose();
      client.getGate!.complete();
      client.getGate = null;
      await polling;
      expect(client.puts.length, 1, reason: 'only message 0, sent before dispose');
    });

    test('a wide poll keeps a bounded number of GETs out at once and reads every id',
        () async {
      final (c, _, store, _) = await paired();
      c.dispose();
      final client = FaultMailbox(server.route)..getDelay = const Duration(milliseconds: 20);
      final c2 = controller(store.inner, client);
      await c2.restore();
      await c2.poll();
      expect(client.maxGetsOut, greaterThan(1), reason: 'GETs in sequence');
      expect(client.maxGetsOut, ConnectController.getsInFlight);
      expect(client.gets, greaterThan(ConnectController.getsInFlight * 2),
          reason: 'the wide window, not one batch');
      c2.dispose();
    });

    test('not disposed, the first poll of a run reads the wide window and announces',
        () async {
      final (c, _, store, _) = await paired();
      c.dispose();
      final client = FaultMailbox(server.route);
      final c2 = controller(store.inner, client);
      await c2.restore();
      var told = 0;
      c2.addListener(() => told++);
      await c2.poll();
      expect(client.gets, greaterThan(ConnectController.shortPollWindow));
      expect(told, greaterThan(0));
      c2.dispose();
    });

    test('a poll asked for while one is out makes no GET of its own', () async {
      final (c, _, store, _) = await paired();
      c.dispose();
      final client = FaultMailbox(server.route)
        ..getGate = Completer<void>()
        ..getStarted = Completer<void>();
      final c2 = controller(store.inner, client);
      await c2.restore();
      final started = client.getStarted!.future;
      final first = c2.poll();
      await started;
      final out = client.gets;
      await c2.poll(); // returns at once: the first is still out
      expect(client.gets, out);
      client.getGate!.complete();
      client.getGate = null;
      await first;
      final after = client.gets;
      await c2.poll(); // the next one, once the first is done, runs
      expect(client.gets, greaterThan(after));
      c2.dispose();
    });

    test('a disposed controller polls no more on its timer', () async {
      final (c, _, store, _) = await paired();
      c.dispose();
      final client = FaultMailbox(server.route);
      // Every poll reads the clock, so its reads count the polls the timer
      // starts, whether or not any reaches the mailbox.
      var reads = 0;
      final c2 = ConnectController(
        route: server.route,
        store: store.inner,
        mailbox: client,
        clock: () {
          reads++;
          return now;
        },
        pollEvery: const Duration(milliseconds: 20),
      );
      await c2.open();
      await Future<void>.delayed(const Duration(milliseconds: 120));
      expect(client.gets, greaterThan(0), reason: 'the timer polls while open');
      c2.dispose();
      await Future<void>.delayed(const Duration(milliseconds: 60));
      final after = client.gets;
      final readsAfter = reads;
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(client.gets, after);
      expect(reads, readsAfter, reason: 'the timer is stopped, not only its GETs');
    });

    /// The GETs [c] makes in one poll on [client].
    Future<int> getsIn(ConnectController c, FaultMailbox client) async {
      final before = client.gets;
      await c.poll();
      return client.gets - before;
    }

    test('a first poll that fails leaves the next poll wide (CONNECT 5.2)', () async {
      final (c, _, store, _) = await paired();
      c.dispose();
      final client = FaultMailbox(server.route)..getsDown = true;
      final c2 = controller(store.inner, client);
      await c2.restore();
      await c2.poll();
      expect(c2.error, contains('no connection'));
      client.getsDown = false;
      expect(await getsIn(c2, client), greaterThan(ConnectController.shortPollWindow));
      c2.dispose();
    });

    test('a wide poll cut short partway leaves the next poll wide', () async {
      final (c, _, store, _) = await paired();
      c.dispose();
      final client = FaultMailbox(server.route)
        ..gateSkip = ConnectController.getsInFlight + 2
        ..getGate = Completer<void>()
        ..getStarted = Completer<void>();
      final c2 = controller(store.inner, client);
      await c2.restore();
      final started = client.getStarted!.future;
      final polling = c2.poll();
      await started;
      client.getsDown = true;
      client.getGate!.complete();
      client.getGate = null;
      await polling;
      expect(c2.error, contains('no connection'));
      client.getsDown = false;
      expect(await getsIn(c2, client), greaterThan(ConnectController.shortPollWindow));
      c2.dispose();
    });

    test('a wide poll that reads every id makes the next poll read one', () async {
      final (c, _, store, _) = await paired();
      c.dispose();
      final client = FaultMailbox(server.route);
      final c2 = controller(store.inner, client);
      await c2.restore();
      expect(await getsIn(c2, client), greaterThan(ConnectController.shortPollWindow));
      expect(await getsIn(c2, client), ConnectController.nextPollWindow);
      c2.dispose();
    });

    test('offline at start, four answers lost: the first poll that reaches the mailbox finds the fifth',
        () async {
      final (c, w, store, _) = await paired();
      await c.poll();
      for (var i = 0; i < 5; i++) {
        expect(await c.requestPayment([PaymentSpec(address: orchardUa2, amountZat: 1000 + i, label: null)]),
            isNull);
      }
      final reqs = [for (var i = 0; i < 5; i++) await w.nextRequest()];
      for (var i = 0; i < 5; i++) {
        await w.answer(reqs[i].requestId, ResultStatus.broadcast,
            txid: Uint8List.fromList(List.filled(32, i + 1)), deliver: i == 4);
      }
      c.dispose();
      final client = FaultMailbox(server.route)..getsDown = true;
      final c2 = controller(store.inner, client);
      await c2.open();
      expect(c2.error, contains('no connection'));
      client.getsDown = false;
      await c2.poll();
      final fifth = c2.requests.singleWhere((r) => hex(r.id) == hex(reqs[4].requestId));
      expect(fifth.state, RequestPhase.broadcast);
      c2.dispose();
    });
  });

  group('restore before the network', () {
    /// A mailbox that is not reachable: PUTs fail and GETs never answer.
    FaultMailbox offline() => FaultMailbox(server.route)
      ..putsDown = true
      ..getGate = Completer<void>()
      ..getStarted = Completer<void>();

    test('restore reads the saved pairing with no mailbox call', () async {
      final (c, _, store, _) = await paired();
      await c.requestPayment([const PaymentSpec(address: orchardUa2, amountZat: 9, label: null)]);
      c.dispose();
      final client = offline();
      final c2 = controller(store.inner, client);
      expect(c2.opened, isFalse);
      await c2.restore();
      expect(c2.opened, isTrue);
      expect(c2.phase, Phase.paired);
      expect(c2.wallet, isNotNull);
      expect(c2.requests, hasLength(1));
      expect(client.getStarted!.isCompleted, isFalse);
      expect(client.puts, isEmpty);
      c2.dispose();
    });

    test('startPairing over a saved pairing restores it and starts nothing', () async {
      final (c, _, store, _) = await paired();
      c.dispose();
      final client = offline();
      final c2 = controller(store.inner, client);
      await c2.startPairing();
      expect(c2.phase, Phase.paired);
      expect(c2.offerText, isNull);
      expect(c2.error, isNull);
      expect(client.puts, isEmpty);
      expect(client.getStarted!.isCompleted, isFalse);
      c2.dispose();
    });

    test('startPairing and restore at once read the store once; nothing starts', () async {
      final (c, _, store, _) = await paired();
      c.dispose();
      final counting = CountingStore(store.inner);
      final client = offline();
      final c2 = controller(counting, client);
      await Future.wait([c2.startPairing(), c2.restore(), c2.restore()]);
      expect(counting.loads, 1);
      expect(c2.phase, Phase.paired);
      expect(c2.offerText, isNull);
      expect(client.puts, isEmpty);
      c2.dispose();
    });

    test('with nothing saved, startPairing still offers and pairs', () async {
      final counting = CountingStore(MemorySessionStore());
      final c = controller(counting, FaultMailbox(server.route));
      await c.startPairing();
      expect(counting.loads, 1);
      expect(c.opened, isTrue);
      expect(c.phase, Phase.offering);
      final w = TestWallet(multi: true, now: () => now);
      await w.pair(c.offerText!, () => c.poll());
      await c.confirmCodes();
      expect(c.phase, Phase.paired);
      c.dispose();
    });

    test('open after restore does not read again or list a request twice', () async {
      final (c, w, store, _) = await paired();
      await c.requestPayment([const PaymentSpec(address: orchardUa2, amountZat: 13, label: null)]);
      c.dispose();
      final counting = CountingStore(store.inner);
      final c2 = controller(counting);
      await c2.restore();
      await c2.open();
      expect(counting.loads, 1);
      expect(c2.requests, hasLength(1));
      final req = await w.nextRequest();
      await w.answer(req.requestId, ResultStatus.declined, reason: 'no');
      await settle(c2, () => c2.requests.single.state == RequestPhase.declined);
      c2.dispose();
    });
  });
}
