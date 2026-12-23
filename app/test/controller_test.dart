// The app controller against the real mailbox server and the real core,
// with the test playing the wallet through the same binding.
//
//   tool/native.sh host && (cd ../../zeconnect/mailbox && cargo build --bin zeconnect-mailbox --bin zeconnect-ohttp-relay)
//   flutter test test/controller_test.dart \
//     --dart-define=SPLITZ_LIBRARY=$PWD/../../zeconnect/ffi/target/debug/libzeconnect_ffi.dylib \
//     --dart-define=SPLITZ_MAILBOX_BIN=$PWD/../../zeconnect/mailbox/target/debug/zeconnect-mailbox
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:splitz_app/src/connect/controller.dart';
import 'package:splitz_app/src/connect/mailbox.dart';
import 'package:splitz_app/src/connect/native.dart';
import 'package:splitz_app/src/ffi/zeconnect_ffi.dart';
import 'package:splitz_host/splitz_host.dart' show shortForm;

import 'fixtures.dart';
import 'test_wallet.dart';
import 'local_mailbox.dart';

const port = int.fromEnvironment('SPLITZ_CONTROLLER_PORT', defaultValue: 18788);

/// Passes every request to the real server unless [down] is set.
class SwitchableClient extends http.BaseClient {
  final _inner = http.Client();
  bool down = false;
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    if (down) throw const SocketException('switched off by the test');
    return _inner.send(request);
  }
}

/// Passes every request to the real server; from the request numbered
/// [failFrom] (from 0, counted from the last [arm]) on, each fails as no
/// connection.
class CountingClient extends http.BaseClient {
  final _inner = http.Client();
  int sent = 0;
  int? failFrom;

  void arm(int n) {
    sent = 0;
    failFrom = n;
  }

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    final n = sent++;
    final from = failFrom;
    if (from != null && n >= from) throw const SocketException('failed by the test');
    return _inner.send(request);
  }
}

Future<void> settle(ConnectController c, bool Function() done) async {
  for (var i = 0; i < 50 && !done(); i++) {
    await c.poll();
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
  expect(done(), isTrue);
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

  ConnectController controller(SessionStore store, [http.Client? client]) =>
      ConnectController(
        route: server.route,
        store: store,
        mailbox: Mailbox(server.route, client: client),
        clock: () => now,
        pollEvery: const Duration(hours: 1),
      );

  Future<(ConnectController, TestWallet, MemorySessionStore)> paired({
    bool multi = true,
    bool nu63 = true,
    bool queries = false,
    int maxPayments = 0,
    http.Client? client,
  }) async {
    final store = MemorySessionStore();
    final c = controller(store, client);
    await c.startPairing();
    expect(c.phase, Phase.offering);
    final w = TestWallet(
      multi: multi,
      nu63: nu63,
      queries: queries,
      maxPayments: maxPayments,
      now: () => now,
    );
    final code = await w.pair(c.offerText!, () => c.poll());
    expect(c.phase, Phase.confirming);
    expect(c.confirmationCode, code);
    expect(store.bytes, isNull, reason: 'nothing saved before the codes match');
    await c.confirmCodes();
    expect(c.phase, Phase.paired);
    expect(store.bytes, isNotNull);
    return (c, w, store);
  }

  test('before the codes are confirmed nothing is requested or saved, and after '
      'they are a request reaches the wallet (CONNECT §4.4)', () async {
    final store = MemorySessionStore();
    final c = controller(store);
    await c.startPairing();
    final w = TestWallet(multi: true, now: () => now);
    await w.pair(c.offerText!, () => c.poll());
    expect(c.phase, Phase.confirming);
    const one = PaymentSpec(address: orchardUa3, amountZat: 1, label: null);
    expect(await c.requestPayment([one]), 'No wallet is paired.');
    expect(c.requests, isEmpty);
    expect(await w.tryEvent(), isNull, reason: 'no frame reached the wallet');
    expect(store.bytes, isNull);
    await c.confirmCodes();
    expect(await c.requestPayment([one]), isNull);
    expect((await w.nextRequest()).payments.single.amountZat, 1);
  });

  test('pair, settle two payees in one request, broadcast result', () async {
    final (c, w, store) = await paired();
    expect(c.wallet!.multiRecipient, isTrue);
    final why = await c.requestPayment([
      const PaymentSpec(address: orchardUa2, amountZat: 150000, label: null),
      const PaymentSpec(address: orchardUa4, amountZat: 250000, label: null),
    ]);
    expect(why, isNull);
    expect(c.requests.single.state, RequestPhase.waiting);

    final req = await w.nextRequest();
    expect(req.payments.map((p) => (p.address, p.amountZat)).toList(), [
      (orchardUa2, 150000),
      (orchardUa4, 250000),
    ]);
    final txid = Uint8List.fromList(List.filled(32, 0xab));
    await w.answer(req.requestId, ResultStatus.broadcast, txid: txid);
    await settle(c, () => c.requests.single.state == RequestPhase.broadcast);
    expect(c.requests.single.txid, txid);

    // A restart restores the session from storage and keeps working.
    final c2 = controller(store);
    await c2.open();
    expect(c2.phase, Phase.paired);
    expect(c2.requests, isEmpty);
    expect(
      await c2.requestPayment([const PaymentSpec(address: orchardUa3, amountZat: 1, label: null)]),
      isNull,
    );
    expect((await w.nextRequest()).payments.single.address, orchardUa3);
  });

  /// Five requests answered, the first four answers lost at the directory
  /// (a restart of its in-memory store, or retention): the fifth sits four
  /// ids past the next one.
  Future<(ConnectController, MemorySessionStore, Uint8List)> fifthAnswerOnly() async {
    final (c, w, store) = await paired();
    await c.poll(); // this run's wide poll, before any frame is lost
    for (var i = 0; i < 5; i++) {
      expect(
          await c.requestPayment([PaymentSpec(address: orchardUa2, amountZat: 1000 + i, label: null)]),
          isNull);
    }
    final reqs = [for (var i = 0; i < 5; i++) await w.nextRequest()];
    for (var i = 0; i < 5; i++) {
      await w.answer(reqs[i].requestId, ResultStatus.broadcast,
          txid: Uint8List.fromList(List.filled(32, i + 1)), deliver: i == 4);
    }
    return (c, store, reqs[4].requestId);
  }

  RequestPhase stateOf(ConnectController c, Uint8List id) =>
      c.requests.singleWhere((r) => listEquals(r.id, id)).state;

  test('after four lost frames, the first poll of a run reaches the fifth', () async {
    final (c, store, id) = await fifthAnswerOnly();
    c.dispose();
    final c2 = controller(store);
    await c2.open();
    expect(stateOf(c2, id), RequestPhase.broadcast);
    expect(c2.requests.where((r) => r.state == RequestPhase.waiting), hasLength(4),
        reason: 'the lost answers stay pending (CONNECT §3)');
    c2.dispose();
  });

  test('after four lost frames, a running app reaches the fifth within 30 minutes', () async {
    final (c, _, id) = await fifthAnswerOnly();
    await c.poll();
    expect(stateOf(c, id), RequestPhase.waiting, reason: 'four ids past the next');
    now += 1799;
    await c.poll();
    expect(stateOf(c, id), RequestPhase.waiting);
    now += 1;
    await c.poll();
    expect(stateOf(c, id), RequestPhase.broadcast);
    c.dispose();
  });

  test('a GET that fails partway: earlier answers are read, later ones wait for the next poll',
      () async {
    final client = CountingClient();
    final (c, w, _) = await paired(client: client);
    await c.poll(); // this run's wide poll
    for (var i = 0; i < 4; i++) {
      expect(
          await c.requestPayment([PaymentSpec(address: orchardUa2, amountZat: 2000 + i, label: null)]),
          isNull);
    }
    final reqs = [for (var i = 0; i < 4; i++) await w.nextRequest()];
    for (var i = 0; i < 4; i++) {
      await w.answer(reqs[i].requestId, ResultStatus.broadcast,
          txid: Uint8List.fromList(List.filled(32, i + 1)));
    }
    now += ConnectController.shortPollEvery; // the poll of four ids
    client.arm(2); // its four GETs start first: the third on fail
    await c.poll();
    expect([for (final r in reqs) stateOf(c, r.requestId)], [
      RequestPhase.broadcast,
      RequestPhase.broadcast,
      RequestPhase.waiting,
      RequestPhase.waiting,
    ]);
    expect(c.error, contains('GET: no connection'));
    client.failFrom = null;
    await c.poll();
    expect([for (final r in reqs) stateOf(c, r.requestId)],
        everyElement(RequestPhase.broadcast));
    expect(c.error, isNull);
    c.dispose();
  });

  test('after four lost frames, a clock set back counts as the 30 minutes passed', () async {
    final (c, _, id) = await fifthAnswerOnly();
    await c.poll();
    expect(stateOf(c, id), RequestPhase.waiting);
    now -= 1;
    await c.poll();
    expect(stateOf(c, id), RequestPhase.broadcast);
    c.dispose();
  });

  test('a mailbox failure is cleared by the next poll that reaches it; other errors stay', () async {
    final client = SwitchableClient();
    final (c, _, _) = await paired(client: client);
    client.down = true;
    await c.poll();
    expect(c.error, 'Could not reach the mailbox. Try again. (GET: no connection)');
    client.down = false;
    await c.poll();
    expect(c.error, isNull);
    c.error = 'Could not record the wallet\'s answer: x';
    await c.poll();
    expect(c.error, 'Could not record the wallet\'s answer: x');
    c.dispose();
  });

  test('while offering, a mailbox failure clears once the mailbox answers', () async {
    final client = SwitchableClient();
    final c = controller(MemorySessionStore(), client);
    await c.startPairing();
    client.down = true;
    await c.poll();
    expect(c.error, 'Could not reach the mailbox. Try again. (GET: no connection)');
    client.down = false;
    await c.poll();
    expect(c.error, isNull);
    expect(c.phase, Phase.offering);
    c.dispose();
  });

  test('a pending request survives a restart and gets its answer', () async {
    final (c, w, store) = await paired();
    await c.requestPayment([const PaymentSpec(address: orchardUa2, amountZat: 7, label: null)]);
    final req = await w.nextRequest();
    final c2 = controller(store);
    await c2.open();
    expect(c2.requests.single.state, RequestPhase.waiting);
    await w.answer(req.requestId, ResultStatus.declined, reason: 'person said no');
    await settle(c2, () => c2.requests.single.state == RequestPhase.declined);
    expect(c2.requests.single.reason, 'person said no');
    expect(c2.requests.single.txid, isNull);
  });

  test('the offer names the offer route; the wallet pairs through it', () async {
    // The same mailbox under another name, as a wallet on another device
    // reaches a development mailbox by a LAN address.
    final alias = 'http://localhost:${server.port}';
    final aliasRelay = 'http://localhost:${server.port + 1000}/';
    final store = MemorySessionStore();
    final c = ConnectController(
      route: server.route,
      offerRoute: MailboxRoute(relay: alias, ohttpRelay: aliasRelay, keysHash: server.route.keysHash),
      store: store,
      mailbox: Mailbox(server.route),
      clock: () => now,
      pollEvery: const Duration(hours: 1),
    );
    await c.startPairing();
    final scanned = WalletPairing.fromOfferText(
      c.offerText!,
      now,
      const WalletHello(walletName: 'w', network: Network.test, multiRecipient: true,
          nu63: true, queries: false, maxPayments: 0, swaps: false, handoffReturn: false),
    ).offer();
    expect(scanned.route.relay, alias);
    expect(scanned.route.ohttpRelay, aliasRelay);
    expect(scanned.route.keysHash, server.route.keysHash);
    final w = TestWallet(multi: true, now: () => now);
    await w.pair(c.offerText!, () => c.poll());
    await c.confirmCodes();
    expect(c.phase, Phase.paired);
  });

  test('a release build refuses a regtest wallet before any code; test and '
      'main still pair; a debug build pairs regtest', () async {
    ConnectController make(MemorySessionStore store, {required bool allowRegtest}) =>
        ConnectController(
          route: server.route,
          store: store,
          mailbox: Mailbox(server.route),
          clock: () => now,
          pollEvery: const Duration(hours: 1),
          allowRegtest: allowRegtest,
        );

    // Release: refused, nothing stored, message 2 never sent.
    final store = MemorySessionStore();
    final c = make(store, allowRegtest: false);
    await c.startPairing();
    final w = TestWallet(multi: true, now: () => now, network: Network.regtest);
    await expectLater(w.pair(c.offerText!, () => c.poll()), throwsA(anything));
    expect(c.phase, Phase.unpaired);
    expect(c.error, regtestRefusedWords);
    expect(c.confirmationCode, isNull);
    expect(c.wallet, isNull);
    expect(store.bytes, isNull);

    // Release: the honest test-network wallet still pairs.
    final c2 = make(MemorySessionStore(), allowRegtest: false);
    await c2.startPairing();
    await TestWallet(multi: true, now: () => now).pair(c2.offerText!, () => c2.poll());
    expect(c2.phase, Phase.confirming);
    expect(c2.error, isNull);

    // Debug: regtest pairs.
    final c3 = make(MemorySessionStore(), allowRegtest: true);
    await c3.startPairing();
    await TestWallet(multi: true, now: () => now, network: Network.regtest)
        .pair(c3.offerText!, () => c3.poll());
    await c3.confirmCodes();
    expect(c3.phase, Phase.paired);
    expect(c3.wallet!.network, Network.regtest);
  });

  test('several payees refused when the wallet did not declare it', () async {
    final (c, w, _) = await paired(multi: false);
    final why = await c.requestPayment([
      const PaymentSpec(address: orchardUa2, amountZat: 1, label: null),
      const PaymentSpec(address: orchardUa3, amountZat: 1, label: null),
    ]);
    expect(why, contains('several people'));
    expect(c.requests, isEmpty);
    // honest: one payee to the same wallet goes through
    expect(
      await c.requestPayment([const PaymentSpec(address: orchardUa2, amountZat: 1, label: null)]),
      isNull,
    );
    final req = await w.nextRequest();
    await w.answer(req.requestId, ResultStatus.notBuilt, reason: 'insufficient funds');
    await settle(c, () => c.requests.single.state == RequestPhase.notBuilt);
    expect(c.requests.single.txid, isNull);
  });

  test('unshielded, wrong-network and out-of-range amounts refused', () async {
    final (c, _, _) = await paired();
    for (final (spec, words) in [
      (const PaymentSpec(address: transparent7, amountZat: 1, label: null), 'Orchard receiver'),
      (const PaymentSpec(address: tex9, amountZat: 1, label: null), 'Orchard receiver'),
      (const PaymentSpec(address: mainOrchardUa4, amountZat: 1, label: null), 'different Zcash network'),
      (const PaymentSpec(address: orchardUa2, amountZat: 0, label: null), 'Amount refused'),
      (const PaymentSpec(address: orchardUa2, amountZat: 2100000000000001, label: null), 'Amount refused'),
      (const PaymentSpec(address: orchardUa2, amountZat: -1, label: null), 'Amount refused'),
    ]) {
      expect(await c.requestPayment([spec]), contains(words), reason: '$spec');
    }
    expect(c.requests, isEmpty);
    // the largest amount the range admits is accepted
    expect(
      await c.requestPayment(
          [const PaymentSpec(address: orchardUa2, amountZat: 2100000000000000, label: null)]),
      isNull,
    );
  });

  test('a request takes the state the wallet later reports for it', () async {
    final (c, w, _) = await paired(queries: true);
    final txid = Uint8List.fromList(List.filled(32, 0xee));
    for (final (state, phase, wantTxid) in [
      (RequestState.mined, RequestPhase.broadcast, true),
      (RequestState.expired, RequestPhase.expired, true),
    ]) {
      expect(
        await c.requestPayment([const PaymentSpec(address: orchardUa2, amountZat: 1, label: null)]),
        isNull,
      );
      final req = await w.nextRequest();
      await w.answer(req.requestId, ResultStatus.builtUnsent, txid: txid, reason: 'cut off');
      await settle(c, () => c.requests.first.state == RequestPhase.builtUnsent);
      expect(await c.queryRequestStatus(req.requestId), isNull);
      final q = await w.nextEvent();
      expect(q, isA<EventRequestStatusQuery>());
      await w.answerRequestStatus(q as EventRequestStatusQuery, state,
          txid: txid, height: state == RequestState.mined ? 900 : 0);
      await settle(c, () => c.requests.first.state == phase);
      expect(c.requests.first.txid, wantTxid ? txid : null);
    }
  });

  for (final (state, phase) in [
    (RequestState.declined, RequestPhase.declined),
    (RequestState.notBuilt, RequestPhase.notBuilt),
    (RequestState.unknown, RequestPhase.neverReceived),
  ]) {
    test('${state.name} after a transaction was named holds the request as '
        'built, not sent; with none named it is taken', () async {
      final (c, w, _) = await paired(queries: true);
      final txid = Uint8List.fromList(List.filled(32, 0xee));
      // The wallet's core answers unknown only for a request it never read.
      final read = state != RequestState.unknown;
      Future<void> status(Uint8List id, RequestState s, {Uint8List? named}) async {
        expect(await c.queryRequestStatus(id), isNull);
        await w.answerRequestStatus(
            await w.nextRequestStatusQuery(), s, txid: named);
      }

      Future<Uint8List> ask() async {
        expect(
          await c.requestPayment([const PaymentSpec(address: orchardUa2, amountZat: 1, label: null)]),
          isNull,
        );
        if (read) {
          await w.nextRequest();
        } else {
          expect(await w.dropNext(), isTrue);
        }
        return c.requests.first.id;
      }

      Future<void> contradicted(Uint8List id) async {
        c.requests.first.state = RequestPhase.waiting;
        await status(id, state);
        await settle(c, () => c.requests.first.state != RequestPhase.waiting);
        expect(c.requests.first.state, RequestPhase.builtUnsent);
        expect(c.requests.first.txid, txid);
      }

      if (read) {
        final id = await ask();
        await w.answer(id, ResultStatus.builtUnsent, txid: txid, reason: 'cut off');
        await settle(c, () => c.requests.first.state == RequestPhase.builtUnsent);
        await contradicted(id);
      }

      var id = await ask();
      await status(id, RequestState.builtUnsent, named: txid);
      await settle(c, () => c.requests.first.state == RequestPhase.builtUnsent);
      await contradicted(id);
      // Expired is no contradiction.
      await status(id, RequestState.expired, named: txid);
      await settle(c, () => c.requests.first.state == RequestPhase.expired);

      // Built with no transaction named: the later answer stands.
      id = await ask();
      await status(id, RequestState.builtUnsent);
      await settle(c, () => c.requests.first.state == RequestPhase.builtUnsent);
      await status(id, state);
      await settle(c, () => c.requests.first.state == phase);
      expect(c.requests.first.txid, isNull);
    });
  }

  test('built, not sent keeps its txid when given, and none when not', () async {
    final (c, w, _) = await paired();
    final txid = Uint8List.fromList(List.filled(32, 0xcd));
    for (final (given, want) in [(txid, txid), (null, null)]) {
      expect(
        await c.requestPayment([const PaymentSpec(address: orchardUa2, amountZat: 1, label: null)]),
        isNull,
      );
      final req = await w.nextRequest();
      await w.answer(req.requestId, ResultStatus.builtUnsent,
          txid: given, reason: 'cut off');
      await settle(c, () => c.requests.first.state == RequestPhase.builtUnsent);
      expect(c.requests.first.txid, want);
    }
  });

  test('a send that fails is retryable and then lands', () async {
    final client = SwitchableClient();
    final (c, w, _) = await paired(client: client);
    client.down = true;
    await c.requestPayment([const PaymentSpec(address: orchardUa2, amountZat: 9, label: null)]);
    expect(c.requests.single.state, RequestPhase.sendFailed);
    client.down = false;
    await c.retry(c.requests.single);
    expect(c.requests.single.state, RequestPhase.waiting);
    expect((await w.nextRequest()).payments.single.amountZat, 9);
  });

  test('withdrawShown leaves a request whose frame is still queued, and '
      'removes one with none', () async {
    final client = SwitchableClient();
    final (c, w, _) = await paired(client: client);
    client.down = true;
    await c.requestPayment([const PaymentSpec(address: orchardUa2, amountZat: 9, label: null)]);
    final queued = c.requests.single;
    expect(queued.state, RequestPhase.sendFailed);
    c.withdrawShown(queued.id);
    expect(c.requests.single.id, queued.id, reason: 'its frame is still queued');
    client.down = false;
    await c.retry(queued);
    expect((await w.nextRequest()).payments.single.amountZat, 9);
    c.withdrawShown(queued.id);
    expect(c.requests, isEmpty, reason: 'no frame of it is queued');
  });

  test('wallet revoke resets the app and deletes the stored session', () async {
    final (c, w, store) = await paired();
    await w.revoke();
    await settle(c, () => c.phase == Phase.unpaired);
    expect(store.bytes, isNull);
    expect(c.error, contains('disconnected'));
  });

  test('mismatched codes revoke the pairing at the wallet', () async {
    final store = MemorySessionStore();
    final c = controller(store);
    await c.startPairing();
    final w = TestWallet(multi: true, now: () => now);
    await w.pair(c.offerText!, () => c.poll());
    await c.rejectCodes();
    expect(c.phase, Phase.unpaired);
    expect(store.bytes, isNull);
    expect(await w.nextEvent(), isA<EventRevoked>());
  });

  test('an expired offer ends the pairing', () async {
    final c = controller(MemorySessionStore());
    await c.startPairing();
    now += 301;
    await c.poll();
    expect(c.phase, Phase.unpaired);
    expect(c.error, contains('expired'));
  });

  test('the app side refuses to answer a request', () async {
    final (_, _, store) = await paired();
    final s = Session.fromBytes(SessionBytes(bytes: store.bytes!));
    expect(
      () => s.sendResult(PaymentResult(
        requestId: Uint8List(16),
        status: ResultStatus.declined,
        txid: Uint8List(32),
        reason: '',
      )),
      throwsA(isA<ConnectErrorExceptionWrongDirection>()),
    );
  });

  test('Orchard payees refused for a wallet without nu63, Sapling payees '
      'for every wallet', () async {
    final (c, w, _) = await paired(nu63: false);
    expect(c.wallet!.nu63, isFalse);
    for (final addr in [orchardUa2, orchardUa3, saplingOrchardUa8]) {
      expect(await c.requestPayment([PaymentSpec(address: addr, amountZat: 5, label: null)]),
          contains('Ironwood'), reason: addr);
    }
    expect(await c.requestPayment([const PaymentSpec(address: sapling4, amountZat: 5, label: null)]),
        notPayableWords);
    expect(c.requests, isEmpty);
    expect(await w.tryEvent(), isNull, reason: 'nothing reached the wallet');
  });

  test('a Sapling address or a Unified Address without Orchard refuses the '
      'whole request; Orchard beside Sapling is paid', () async {
    final (c, w, _) = await paired(nu63: true);
    for (final addr in [sapling4, saplingOnlyUa4, p2pkhSaplingUa4]) {
      expect(await c.requestPayment([PaymentSpec(address: addr, amountZat: 5, label: null)]),
          notPayableWords, reason: addr);
      // second of two payees: the payable first one is not sent either
      expect(
        await c.requestPayment([
          const PaymentSpec(address: orchardUa4, amountZat: 5, label: null),
          PaymentSpec(address: addr, amountZat: 5, label: null),
        ]),
        'Payee 2 (${shortForm(addr)}): $notPayableWords',
        reason: addr,
      );
      expect(
        await c.requestPayment([
          PaymentSpec(address: addr, amountZat: 5, label: 'Cat'),
          const PaymentSpec(address: orchardUa4, amountZat: 5, label: 'Bob'),
        ]),
        'Payee 1 (Cat): $notPayableWords',
        reason: addr,
      );
    }
    expect(
      await c.requestPayment([
        const PaymentSpec(address: orchardUa4, amountZat: 5, label: null),
        const PaymentSpec(address: mainOrchardUa4, amountZat: 5, label: null),
      ]),
      allOf(startsWith('Payee 2 (${shortForm(mainOrchardUa4)}): '),
          contains('different Zcash network')),
    );
    expect(c.requests, isEmpty);
    expect(await w.tryEvent(), isNull, reason: 'nothing reached the wallet');
    expect(
      await c.requestPayment([
        const PaymentSpec(address: saplingOrchardUa8, amountZat: 5, label: null),
        const PaymentSpec(address: orchardUa4, amountZat: 5, label: null),
      ]),
      isNull,
    );
    expect((await w.nextRequest()).payments.map((p) => p.address).toList(),
        [saplingOrchardUa8, orchardUa4]);
  });

  test('a wallet that declared max_payments 2: the core refuses three '
      'payments in one request, sends nothing, and takes two', () async {
    final (c, w, _) = await paired(maxPayments: 2);
    expect(c.wallet!.maxPayments, 2);
    expect(paymentsPerRequest(c.wallet), 2);
    final why = await c.requestPayment([
      const PaymentSpec(address: orchardUa2, amountZat: 1, label: null),
      const PaymentSpec(address: orchardUa3, amountZat: 1, label: null),
      const PaymentSpec(address: orchardUa4, amountZat: 1, label: null),
    ]);
    expect(why, 'This wallet takes at most 2 payments in one request.');
    expect(c.requests, isEmpty);
    expect(await w.tryEvent(), isNull, reason: 'nothing reached the wallet');
    expect(
      await c.requestPayment([
        const PaymentSpec(address: orchardUa2, amountZat: 1, label: null),
        const PaymentSpec(address: orchardUa3, amountZat: 1, label: null),
      ]),
      isNull,
    );
    expect((await w.nextRequest()).payments.length, 2);
  });

  test('a request carries the code the wallet computes for it, also after a '
      'restart', () async {
    final (c, w, store) = await paired();
    expect(
      await c.requestPayment([const PaymentSpec(address: orchardUa2, amountZat: 3, label: null)]),
      isNull,
    );
    final req = await w.nextRequest();
    final code = w.requestCode(req.requestId);
    expect(code, matches(RegExp(r'^[0-9A-HJKMNP-TV-Z]{4}$')));
    expect(c.requests.single.code, code);
    expect(c.requestCodeOf(req.requestId), code);
    // Another request id, another code (2^-20 to collide).
    expect(c.requestCodeOf(Uint8List(16)), isNot(code));

    final c2 = controller(store);
    await c2.open();
    expect(c2.requests.single.code, code, reason: 'restored pending request');
    await w.answer(req.requestId, ResultStatus.declined);
    await settle(c2, () => c2.requests.single.state == RequestPhase.declined);
    expect(c2.requests.single.code, code);
  });

  test('a session stored before request codes existed shows no code and '
      'still sends', () async {
    final (_, w, store) = await paired();
    // The state as zeconnect wrote it before version 4 (core/src/tests.rs
    // `as_v3`): version byte 3, without the code key, the offer time and the
    // sent accept that versions 4 and 5 add at the end. With no previous
    // epoch, version 6 is laid out as version 5; version 7 is version 6 with
    // a trailing list of swap request ids, empty here; version 9 is version
    // 7 with 17 bytes of access state, empty here (core/src/tests.rs).
    final st = StoredSession.decode(store.encoded!);
    final v9 = st.session;
    expect(v9[0], 9);
    expect(v9.sublist(v9.length - 17), List.filled(17, 0));
    final v7 = v9.sublist(0, v9.length - 17);
    expect((v7[v7.length - 2], v7[v7.length - 1]), (0, 0));
    final v6 = v7.sublist(0, v7.length - 2);
    final n = v6.length;
    expect((v6[n - 35], v6[n - 2], v6[n - 1]), (1, 0, 0));
    final v3 = Uint8List.fromList(v6.sublist(0, n - 35))..[0] = 3;
    final old = MemorySessionStore()
      ..encoded = StoredSession(v3, sessionId: st.sessionId).encode();
    final c = controller(old);
    await c.open();
    expect(c.phase, Phase.paired);
    expect(c.error, isNull);
    expect(
      await c.requestPayment([const PaymentSpec(address: orchardUa2, amountZat: 4, label: null)]),
      isNull,
    );
    final req = await w.nextRequest();
    expect(req.payments.single.amountZat, 4);
    expect(c.requests.single.code, isNull);
    expect(c.requestCodeOf(req.requestId), isNull);
    expect(
      () => Session.fromBytes(SessionBytes(bytes: v3))
          .requestCode(RequestId(requestId: req.requestId)),
      throwsA(isA<ConnectErrorExceptionState>()),
    );
    // The wallet's side still has its key.
    expect(w.requestCode(req.requestId), matches(RegExp(r'^[0-9A-HJKMNP-TV-Z]{4}$')));
  });
}
