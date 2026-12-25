// Faults outside the protocol: an unreadable store, a failed save, message 2
// that never lands, a pairing cancelled mid-poll, a regtest pairing restored
// in a release build. Each ends in a shown error and a usable state.
import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:splitz_app/src/connect/controller.dart';
import 'package:splitz_app/src/connect/mailbox.dart';
import 'package:splitz_app/src/connect/native.dart';
import 'package:splitz_app/src/ffi/zeconnect_ffi.dart';

import 'fixtures.dart' show orchardUa2;
import 'test_wallet.dart';
import 'fault_mailbox.dart';
import 'local_mailbox.dart';

const port = int.fromEnvironment('SPLITZ_FAULTS_PORT', defaultValue: 18823);

class ThrowingLoadStore implements SessionStore {
  @override
  Future<StoredSession?> load() async =>
      throw PlatformException(code: '-25308', message: 'interaction not allowed');
  @override
  Future<void> save(StoredSession state) async {}
  @override
  Future<void> delete() async {}
}

class FailSaveStore extends MemorySessionStore {
  bool fail = false;
  @override
  Future<void> save(StoredSession state) async {
    if (fail) throw PlatformException(code: '-25308', message: 'interaction not allowed');
    return super.save(state);
  }
}

const hello = WalletHello(
    walletName: 'W',
    network: Network.test,
    multiRecipient: true,
    nu63: true,
    queries: false,
    maxPayments: 0,
    swaps: false,
    handoffReturn: false);

void main() {
  late LocalMailbox server;
  const now = 1800000000;

  setUpAll(() async {
    loadConnectLibrary();
    const bin = String.fromEnvironment('SPLITZ_MAILBOX_BIN');
    server = await startLocalMailbox(bin, port);
  });
  tearDownAll(() => server.kill());

  ConnectController controller(SessionStore store,
          {FaultMailbox? client, bool allowRegtest = true, Network? onlyNetwork}) =>
      ConnectController(
        route: server.route,
        store: store,
        mailbox: client ?? Mailbox(server.route),
        clock: () => now,
        pollEvery: const Duration(hours: 1),
        allowRegtest: allowRegtest,
        onlyNetwork: onlyNetwork,
      );

  /// Plays the wallet up to message 1, so the app's next poll reads it.
  Future<WalletPairing> walletSentMsg1(ConnectController c) async {
    final p = WalletPairing.fromOfferText(c.offerText!, now, hello);
    final scanned = p.offer();
    final mb = Mailbox(server.route);
    final m0 = await mb.get(scanned.msg0Id);
    final m1 = p.onMsg0(Fetched(id: scanned.msg0Id, frame: m0!), now);
    await mb.put(m1.id, m1.frame);
    return p;
  }

  group('open', () {
    test('a corrupted record: open finishes with an error, unpaired', () async {
      final c = controller(MemorySessionStore()..encoded = '{"v":3,"deletes":[]}');
      await c.open();
      expect(c.opened, isTrue);
      expect(c.error, isNotNull);
      expect(c.phase, Phase.unpaired);
    });

    test('a keychain read failure: open finishes with an error', () async {
      final c = controller(ThrowingLoadStore());
      await c.open();
      expect(c.opened, isTrue);
      expect(c.error, contains('could not be read'));
    });

    test('a release build does not restore a regtest pairing; a debug build does', () async {
      final store = MemorySessionStore();
      final c = controller(store);
      await c.startPairing();
      final w = TestWallet(multi: true, now: () => now, network: Network.regtest);
      await w.pair(c.offerText!, () => c.poll());
      await c.confirmCodes();
      expect(c.wallet!.network, Network.regtest);
      c.dispose();
      final rel = controller(store, allowRegtest: false);
      await rel.open();
      expect(rel.phase, Phase.unpaired);
      expect(rel.error, regtestRefusedWords);
      rel.dispose();
      final dbg = controller(store);
      await dbg.open();
      expect(dbg.phase, Phase.paired);
      expect(dbg.error, isNull);
      dbg.dispose();
    });
  });

  group('a testnet build', () {
    for (final network in [Network.main, Network.regtest]) {
      test('refuses a wallet on ${network.name} before any code, and stores nothing', () async {
        final store = MemorySessionStore();
        // allowRegtest true, as in a debug build: onlyNetwork decides alone.
        final c = controller(store, onlyNetwork: Network.test);
        await c.startPairing();
        final w = TestWallet(multi: true, now: () => now, network: network);
        await expectLater(w.pair(c.offerText!, () => c.poll()), throwsA(anything));
        expect(c.phase, Phase.unpaired);
        expect(c.error, testnetOnlyWords);
        expect(c.confirmationCode, isNull);
        expect(c.wallet, isNull);
        expect(store.bytes, isNull);
        c.dispose();
      });

      test('does not restore a pairing with a wallet on ${network.name}', () async {
        final store = MemorySessionStore();
        final any = controller(store);
        await any.startPairing();
        final w = TestWallet(multi: true, now: () => now, network: network);
        await w.pair(any.offerText!, () => any.poll());
        await any.confirmCodes();
        any.dispose();
        final c = controller(store, allowRegtest: false, onlyNetwork: Network.test);
        await c.open();
        expect(c.phase, Phase.unpaired);
        expect(c.error, testnetOnlyWords);
        c.dispose();
      });
    }

    test('pairs a wallet on testnet and restores the pairing', () async {
      final store = MemorySessionStore();
      final c = controller(store, allowRegtest: false, onlyNetwork: Network.test);
      await c.startPairing();
      final w = TestWallet(multi: true, now: () => now, network: Network.test);
      await w.pair(c.offerText!, () => c.poll());
      await c.confirmCodes();
      expect(c.phase, Phase.paired);
      c.dispose();
      final again = controller(store, allowRegtest: false, onlyNetwork: Network.test);
      await again.open();
      expect(again.phase, Phase.paired);
      expect(again.error, isNull);
      again.dispose();
    });
  });

  group('pairing', () {
    test('message 2 that never lands ends the pairing; nothing to confirm', () async {
      final client = FaultMailbox(server.route);
      final c = controller(MemorySessionStore(), client: client);
      await c.startPairing();
      await walletSentMsg1(c);
      client.putsDown = true;
      await c.poll(); // reads message 1; message 2 fails every try
      expect(c.phase, Phase.unpaired);
      expect(c.error, isNotNull);
      expect(c.canConfirm, isFalse);
      await c.confirmCodes();
      expect(c.phase, Phase.unpaired);
      // pairing again works
      client.putsDown = false;
      await c.startPairing();
      final w = TestWallet(multi: true, now: () => now);
      await w.pair(c.offerText!, () => c.poll());
      await c.confirmCodes();
      expect(c.phase, Phase.paired);
    }, timeout: const Timeout(Duration(seconds: 60)));

    test('the codes cannot be confirmed while message 2 is still being sent', () async {
      final client = FaultMailbox(server.route);
      final c = controller(MemorySessionStore(), client: client);
      await c.startPairing();
      final p = await walletSentMsg1(c);
      client.putsDown = true;
      final polling = c.poll();
      for (var i = 0; i < 100 && c.phase != Phase.confirming; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(c.phase, Phase.confirming);
      expect(c.canConfirm, isFalse);
      await c.confirmCodes();
      expect(c.phase, Phase.confirming, reason: 'confirmed before the wallet could show a code');
      client.putsDown = false; // a later try lands
      await polling;
      expect(c.canConfirm, isTrue);
      final m2 = await Mailbox(server.route).get(p.offer().msg2Id);
      expect(m2, isNotNull);
      await c.confirmCodes();
      expect(c.phase, Phase.paired);
    }, timeout: const Timeout(Duration(seconds: 60)));

    test('cancelled while a pairing poll waits on the mailbox: poll returns quietly', () async {
      final client = FaultMailbox(server.route);
      final c = controller(MemorySessionStore(), client: client);
      await c.startPairing();
      await walletSentMsg1(c);
      client.getGate = Completer<void>();
      client.getStarted = Completer<void>();
      final started = client.getStarted!.future;
      final polling = c.poll();
      await started;
      c.cancelPairing();
      client.getGate!.complete();
      client.getGate = null;
      await polling;
      expect(c.phase, Phase.unpaired);
      expect(c.error, isNull);
    });
  });

  test('a save that fails during a poll is shown; the next poll recovers', () async {
    final store = FailSaveStore();
    final c = controller(store);
    await c.startPairing();
    final w = TestWallet(multi: true, now: () => now);
    await w.pair(c.offerText!, () => c.poll());
    await c.confirmCodes();
    await w.startRekey(); // a frame for the poll to save
    store.fail = true;
    await c.poll();
    expect(c.error, contains('Could not save'));
    store.fail = false;
    await c.poll();
    await c.poll();
    expect((await store.load())!.inbox, isEmpty);
    expect(c.phase, Phase.paired);
  });

  group('a frame whose id other bytes hold', () {
    Future<(ConnectController, TestWallet, MemorySessionStore, FaultMailbox)> paired() async {
      final store = MemorySessionStore();
      final client = FaultMailbox(server.route);
      final c = controller(store, client: client);
      await c.startPairing();
      final w = TestWallet(multi: true, now: () => now);
      await w.pair(c.offerText!, () => c.poll());
      await c.confirmCodes();
      expect(c.phase, Phase.paired);
      return (c, w, store, client);
    }

    /// Puts another sender's bytes at the id this app's next frame goes to.
    Future<void> takeNext(TestWallet w) =>
        Mailbox(server.route).put(w.session!.pollIds(4).ids.first, Uint8List(frameLen));

    const pay = [PaymentSpec(address: orchardUa2, amountZat: 7, label: null)];

    test('is dropped, reads as waiting, and the next request is sent', () async {
      final (c, w, store, client) = await paired();
      await takeNext(w);
      expect(await c.requestPayment(pay), isNull);
      expect(client.puts.last.status, 409);
      expect(c.requests.first.state, RequestPhase.waiting,
          reason: 'not "never received": the mailbox may have handed over an earlier copy');
      expect(c.error, contains('check the wallet before paying again'));
      expect((await store.load())!.outbox, isEmpty);

      final before = client.puts.length;
      expect(await c.requestPayment(pay), isNull);
      expect(client.puts.length, before + 1, reason: 'the refused frame is not sent again');
      expect(client.puts.last.status, 201);
      final id = w.session!.pollIds(4).ids[1];
      final ev = w.session!.receive(Fetched(id: id, frame: (await Mailbox(server.route).get(id))!));
      expect((ev as EventPaymentRequest).requestId, c.requests.first.id);
      c.dispose();
    });

    test('a mailbox out of reach still keeps the frame, to be sent later', () async {
      final (c, w, store, client) = await paired();
      client.putsDown = true;
      expect(await c.requestPayment(pay), isNull);
      expect(c.requests.first.state, RequestPhase.sendFailed);
      expect((await store.load())!.outbox, hasLength(1));
      client.putsDown = false;
      await c.retry(c.requests.first);
      expect(c.requests.first.state, RequestPhase.waiting);
      expect(await w.nextEvent(), isA<EventPaymentRequest>());
      c.dispose();
    });

    test('an earlier attempt of the same frame counts as sent', () async {
      final (c, w, _, client) = await paired();
      client.putsDown = true;
      await c.requestPayment(pay);
      final f = (await c.store.load())!.outbox.single;
      await Mailbox(server.route).put(f.id, f.frame);
      client.putsDown = false;
      c.error = null;
      await c.retry(c.requests.first);
      expect(client.puts.last.status, 409);
      expect(c.requests.first.state, RequestPhase.waiting);
      expect(c.error, isNull);
      expect(await w.nextEvent(), isA<EventPaymentRequest>());
      c.dispose();
    });

    test('a Revoke: the record is deleted; out of reach, it is kept', () async {
      final (c, w, store, _) = await paired();
      await takeNext(w);
      await c.disconnect();
      expect(store.encoded, isNull);
      c.dispose();

      final (d, _, kept, down) = await paired();
      down.putsDown = true;
      await d.disconnect();
      expect((await kept.load())!.outbox, hasLength(1));
      down.putsDown = false;
      await d.startPairing();
      expect(down.puts.any((p) => p.status == 201), isTrue);
      d.dispose();
    });
  });
}
