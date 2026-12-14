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
          {FaultMailbox? client, bool allowRegtest = true}) =>
      ConnectController(
        route: server.route,
        store: store,
        mailbox: client ?? Mailbox(server.route),
        clock: () => now,
        pollEvery: const Duration(hours: 1),
        allowRegtest: allowRegtest,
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
}
