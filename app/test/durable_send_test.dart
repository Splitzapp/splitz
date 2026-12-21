// No frame reaches the mailbox before a save holding the session that sealed
// it has completed; outbox frames go out in order.
import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:splitz_app/src/connect/controller.dart';
import 'package:splitz_app/src/connect/native.dart';
import 'package:splitz_app/src/ffi/zeconnect_ffi.dart';

import 'fixtures.dart';
import 'test_wallet.dart';
import 'fault_mailbox.dart';
import 'local_mailbox.dart';

const port = int.fromEnvironment('SPLITZ_DURABLE_PORT', defaultValue: 18820);

/// A store whose saves can be held (never landing: the app is killed during
/// the write) or made to fail.
class FaultStore extends MemorySessionStore {
  bool hold = false;
  bool fail = false;

  /// When set, a save lands once this completes.
  Future<void>? gate;
  int saves = 0;
  @override
  Future<void> save(StoredSession state) {
    saves++;
    if (hold) return Completer<void>().future;
    final g = gate;
    if (g != null) return g.then((_) => super.save(state));
    if (fail) return Future.error(const FileSystemException('keychain write failed'));
    return super.save(state);
  }
}

void main() {
  late LocalMailbox server;
  var now = 1800000000;

  setUpAll(() async {
    loadConnectLibrary();
    const bin = String.fromEnvironment('SPLITZ_MAILBOX_BIN');
    server = await startLocalMailbox(bin, port);
  });
  tearDownAll(() => server.kill());

  ConnectController controller(SessionStore store, FaultMailbox client) =>
      ConnectController(
        route: server.route,
        store: store,
        mailbox: client,
        clock: () => now,
        pollEvery: const Duration(hours: 1),
      );

  Future<(ConnectController, TestWallet)> paired(FaultStore store, FaultMailbox client,
      {bool queries = false}) async {
    final c = controller(store, client);
    await c.startPairing();
    final w = TestWallet(multi: true, queries: queries, now: () => now);
    await w.pair(c.offerText!, () => c.poll());
    await c.confirmCodes();
    expect(c.phase, Phase.paired);
    return (c, w);
  }

  Future<void> settle() async {
    for (var i = 0; i < 10; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
  }

  const pay = [PaymentSpec(address: orchardUa2, amountZat: 111, label: null)];
  const pay2 = [PaymentSpec(address: orchardUa4, amountZat: 999, label: null)];

  test('a save that never lands sends nothing; the restored state reuses no id', () async {
    final client = FaultMailbox(server.route);
    final store = FaultStore();
    final (c, _) = await paired(store, client);
    final saved = store.encoded;
    store.hold = true;
    unawaited(c.requestPayment(pay));
    await Future<void>.delayed(Duration.zero);
    final base = client.puts.length;
    unawaited(c.poll()); // the poll timer fires while the save is in flight
    await settle();
    expect(client.puts.sublist(base), isEmpty, reason: 'frame sent before its session was saved');
    // the app is killed; it restarts from what the keychain holds
    store.hold = false;
    expect(store.encoded, saved);
    final c2 = controller(store, client);
    await c2.open();
    final before = client.puts.length;
    expect(await c2.requestPayment(pay2), isNull);
    final second = client.puts.sublist(before);
    expect(second.map((p) => p.status), [201]);
    expect(c2.requests.first.state, RequestPhase.waiting);
  });

  test('a save that fails sends nothing; retry saves and sends it once', () async {
    final client = FaultMailbox(server.route);
    final store = FaultStore();
    final (c, w) = await paired(store, client);
    store.fail = true;
    final base = client.puts.length;
    expect(await c.requestPayment(pay), isNull);
    await c.poll();
    expect(client.puts.sublist(base), isEmpty);
    expect(c.requests.first.state, RequestPhase.sendFailed);
    store.fail = false;
    await c.retry(c.requests.first);
    expect(client.puts.sublist(base).map((p) => p.status), [201]);
    expect(c.requests.first.state, RequestPhase.waiting);
    final got = await w.nextRequest();
    expect(got.payments.single.amountZat, 111);
    expect(await w.tryEvent(), isNull, reason: 'the request arrived twice');
  });

  test('a status query is held to the same rule', () async {
    final client = FaultMailbox(server.route);
    final store = FaultStore();
    final (c, _) = await paired(store, client, queries: true);
    expect(await c.requestPayment(pay), isNull);
    final rid = c.requests.first.id;
    store.hold = true;
    final base = client.puts.length;
    unawaited(c.queryRequestStatus(rid));
    await settle();
    unawaited(c.poll());
    await settle();
    expect(client.puts.sublist(base), isEmpty, reason: 'query sent before its session was saved');
  });

  test('an honest request is sent at once, one PUT, and reaches the wallet', () async {
    final client = FaultMailbox(server.route);
    final store = FaultStore();
    final (c, w) = await paired(store, client);
    final base = client.puts.length;
    expect(await c.requestPayment(pay), isNull);
    expect(client.puts.sublist(base).map((p) => p.status), [201]);
    expect(c.requests.first.state, RequestPhase.waiting);
    final saved = await store.load();
    expect(saved!.outbox, isEmpty, reason: 'sent frame left in the saved outbox');
    final got = await w.nextRequest();
    expect(listEquals(got.requestId, c.requests.first.id), isTrue);
  });

  test('while a confirmation is saved, rejecting does nothing and the '
      'saved pairing works after a restart', () async {
    final store = FaultStore();
    final client = FaultMailbox(server.route);
    final c = controller(store, client);
    await c.startPairing();
    final w = TestWallet(multi: true, now: () => now);
    await w.pair(c.offerText!, () => c.poll());
    final gate = Completer<void>();
    store.gate = gate.future;
    final confirming = c.confirmCodes();
    expect(c.canConfirm, isFalse);
    expect(c.canReject, isFalse);
    await c.confirmCodes(); // a second tap saves nothing more
    await c.rejectCodes();
    expect(await w.tryEvent(), isNull, reason: 'Revoke sent while saving');
    gate.complete();
    await confirming;
    expect(c.phase, Phase.paired);
    expect(store.saves, 1);
    final c3 = controller(MemorySessionStore()..encoded = store.encoded, client);
    await c3.open();
    expect(c3.phase, Phase.paired);
    const one = PaymentSpec(address: orchardUa3, amountZat: 1, label: null);
    expect(await c3.requestPayment([one]), isNull);
    expect(client.puts.last.status, 201);
    expect((await w.nextRequest()).payments.single.amountZat, 1);
  });

  test('a disconnect is saved with its Revoke, which the next open sends', () async {
    final store = FaultStore();
    final client = FaultMailbox(server.route);
    final (c, w) = await paired(store, client);
    client.putsDown = true;
    await c.disconnect();
    expect(c.phase, Phase.unpaired);
    final kept = await store.load();
    expect(kept, isNotNull, reason: 'record deleted before the wallet was told');
    expect(kept!.outbox, hasLength(1));
    expect(await w.tryEvent(), isNull);
    client.putsDown = false;
    final c2 = controller(store, client);
    await c2.open();
    expect(c2.phase, Phase.unpaired);
    expect(await w.nextEvent(), isA<EventRevoked>());
    expect(await store.load(), isNull);
  });

  test('a Revoke not sent at disconnect is sent before the next pairing', () async {
    final store = FaultStore();
    final client = FaultMailbox(server.route);
    final (c, w) = await paired(store, client);
    client.putsDown = true;
    await c.disconnect();
    client.putsDown = false;
    final c2 = controller(store, client);
    await c2.startPairing();
    expect(c2.phase, Phase.offering);
    expect(await w.nextEvent(), isA<EventRevoked>());
  });

  test('a Revoke not sent at disconnect is sent before a pairing begun in '
      'the same run', () async {
    final store = FaultStore();
    final client = FaultMailbox(server.route);
    final (c, w) = await paired(store, client);
    client.putsDown = true;
    await c.disconnect();
    client.putsDown = false;
    await c.startPairing();
    expect(c.phase, Phase.offering);
    expect(await w.nextEvent(), isA<EventRevoked>());
  });

  test('a Revoke sent at disconnect is not sent again by the next pairing',
      () async {
    final store = FaultStore();
    final client = FaultMailbox(server.route);
    final (c, w) = await paired(store, client);
    await c.disconnect();
    expect(await w.nextEvent(), isA<EventRevoked>());
    final revoke = hexOf(client.puts.last.id);
    final before = client.puts.length;
    await c.startPairing();
    expect(c.phase, Phase.offering);
    expect(client.puts.skip(before).map((p) => hexOf(p.id)), isNot(contains(revoke)),
        reason: 'Revoke sent twice');
  });

  test('a Revoke that fails at disconnect and again at the next pairing is '
      'still sent by the pairing after', () async {
    final store = FaultStore();
    final client = FaultMailbox(server.route);
    final (c, w) = await paired(store, client);
    client.putsDown = true;
    await c.disconnect();
    await c.startPairing();
    expect(await w.tryEvent(), isNull);
    expect((await store.load())?.outbox, hasLength(1),
        reason: 'unsent Revoke dropped from the record');
    c.cancelPairing();
    client.putsDown = false;
    await c.startPairing();
    expect(await w.nextEvent(), isA<EventRevoked>());
  });

  test('a disconnect whose save fails sends no Revoke', () async {
    final store = FaultStore();
    final client = FaultMailbox(server.route);
    final (c, w) = await paired(store, client);
    final before = client.puts.length;
    store.fail = true;
    await expectLater(c.disconnect(), throwsA(isA<FileSystemException>()));
    expect(client.puts.length, before, reason: 'Revoke sent from unsaved state');
    expect(await w.tryEvent(), isNull);
  });

  test('a disconnect that reaches the mailbox revokes at the wallet and '
      'deletes the record', () async {
    final store = FaultStore();
    final client = FaultMailbox(server.route);
    final (c, w) = await paired(store, client);
    await c.disconnect();
    expect(await w.nextEvent(), isA<EventRevoked>());
    expect(await store.load(), isNull);
  });
}
