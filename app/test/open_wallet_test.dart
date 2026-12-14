// "Open <wallet>" while a request or swap waits: shown only for a wallet
// this device handed its offer to (CONNECT §2.1) and that gave the same
// name, kept with the pairing, and opened by its Android application id or,
// on iOS, its confirmed wake link. A request that reaches the mailbox opens
// it at once.
import 'dart:convert';
import 'dart:io' show File, HttpOverrides;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:splitz_app/src/connect/controller.dart';
import 'package:splitz_app/src/connect/mailbox.dart';
import 'package:splitz_app/src/connect/native.dart';
import 'package:splitz_app/src/connect/wallet_handoff.dart';
import 'package:splitz_app/src/ffi/zeconnect_ffi.dart';
import 'package:splitz_app/ui/open_wallet.dart';

import 'fixtures.dart';
import 'local_mailbox.dart';
import 'test_wallet.dart';

const port = int.fromEnvironment('SPLITZ_OPEN_WALLET_PORT', defaultValue: 18897);

const linked = WalletEntry(
  name: 'Linked',
  androidPackage: 'org.example.linked',
  iosLinkPrefix: 'https://wallet.example/zeconnect/pair',
  iosLinkConfirmed: true,
  takesTurns: true,
);

/// Answers the handoff channel with [answer] and records each call.
List<MethodCall> answering(Object? Function(MethodCall) answer) {
  final calls = <MethodCall>[];
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(const MethodChannel(WalletHandoff.channelName),
          (call) async {
    calls.add(call);
    final a = answer(call);
    if (a is PlatformException) throw a;
    return a;
  });
  addTearDown(() => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(const MethodChannel(WalletHandoff.channelName), null));
  return calls;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('StoredSession.app', () {
    final bytes = Uint8List.fromList([1, 2, 3]);

    test('round-trips, and a record without it reads as none', () {
      final s = StoredSession.decode(
          StoredSession(bytes, sessionId: 'ab' * 16, app: 'Vizor').encode());
      expect(s.app, 'Vizor');
      expect(s.sessionId, 'ab' * 16);
      expect(StoredSession.decode(StoredSession(bytes).encode()).app, isNull);
      expect(StoredSession(bytes).encode(), isNot(contains('"app"')));
    });

    test('a value that is not a short non-empty string is refused', () {
      for (final bad in <Object>[7, '', 'x' * 65, true, <String>[]]) {
        final m = {'v': 3, 'session': 'AQID', 'inbox': [], 'outbox': [], 'deletes': [], 'app': bad};
        expect(() => StoredSession.decode(_json(m)), throwsFormatException, reason: '$bad');
      }
      final m = {'v': 3, 'session': 'AQID', 'inbox': [], 'outbox': [], 'deletes': [], 'app': 'x' * 64};
      expect(StoredSession.decode(_json(m)).app, 'x' * 64);
    });
  });

  test('every registry wallet is a <package> query in the Android manifest', () {
    final manifest = File('android/app/src/main/AndroidManifest.xml').readAsStringSync();
    final listed = {
      for (final m in RegExp(r'<package android:name="([^"]+)"\s*/>').allMatches(manifest)) m[1]!
    };
    expect(listed, isNotEmpty);
    for (final w in walletRegistry) {
      expect(listed, contains(w.androidPackage), reason: w.name);
    }
  });

  group('WalletHandoff.launchable and launch', () {
    test('Android: a registry wallet by name; iOS: only with a confirmed link; '
        'any other name or null: none', () {
      final a = WalletHandoff(platform: HandoffPlatform.android, registry: const [linked]);
      expect(a.launchable('Linked'), linked);
      expect(a.launchable('linked'), isNull);
      expect(a.launchable('Vizor'), isNull);
      expect(a.launchable(null), isNull);
      final i = WalletHandoff(platform: HandoffPlatform.ios, registry: const [linked]);
      expect(i.launchable('Linked'), linked);
      expect(i.launchable('Vizor'), isNull);
      const unconfirmed = WalletEntry(
        name: 'Linked',
        androidPackage: 'org.example.linked',
        iosLinkPrefix: 'https://wallet.example/zeconnect/pair',
        iosLinkConfirmed: false,
      );
      expect(WalletHandoff(platform: HandoffPlatform.ios, registry: const [unconfirmed])
          .launchable('Linked'), isNull);
      expect(WalletHandoff(platform: HandoffPlatform.none, registry: const [linked])
          .launchable('Linked'), isNull);
    });

    test('launch asks the platform by package and reads each answer', () async {
      final h = WalletHandoff(platform: HandoffPlatform.android, registry: const [linked]);
      var answer = 'opened' as Object?;
      final calls = answering((_) => answer);
      expect(await h.launch(linked), HandoffResult.opened);
      expect(calls.single.method, 'launchAndroid');
      expect(calls.single.arguments, {'package': 'org.example.linked'});
      answer = 'notInstalled';
      expect(await h.launch(linked), HandoffResult.notInstalled);
      answer = 'something else';
      expect(await h.launch(linked), HandoffResult.failed);
      answer = PlatformException(code: 'x');
      expect(await h.launch(linked), HandoffResult.failed);
    });

    test('iOS: launch opens the wake link, which carries nothing, and reads the answer', () async {
      final h = WalletHandoff(platform: HandoffPlatform.ios, registry: const [linked]);
      var answer = 'opened' as Object?;
      final calls = answering((_) => answer);
      expect(await h.launch(linked), HandoffResult.opened);
      expect(calls.single.method, 'openLink');
      expect(calls.single.arguments,
          {'link': 'https://wallet.example/zeconnect/pair#zeconnect1w'});
      answer = 'notInstalled';
      expect(await h.launch(linked), HandoffResult.notInstalled);
      calls.clear();
      expect(await WalletHandoff(platform: HandoffPlatform.none, registry: const [linked])
          .launch(linked), HandoffResult.failed);
      expect(calls, isEmpty);
    });
  });

  group('the paired wallet', () {
    late LocalMailbox server;
    var now = 1800000000;

    setUpAll(() async {
      loadConnectLibrary();
      server = await startLocalMailbox(const String.fromEnvironment('SPLITZ_MAILBOX_BIN'), port);
    });
    tearDownAll(() => server.kill());
    // The test binding answers every HTTP request 400; these reach the
    // real local mailbox.
    setUp(() => HttpOverrides.global = null);

    ConnectController controller(SessionStore store, HandoffPlatform platform) => ConnectController(
          route: server.route,
          store: store,
          mailbox: Mailbox(server.route),
          clock: () => now,
          pollEvery: const Duration(hours: 1),
          handoff: WalletHandoff(platform: platform, registry: const [linked]),
        );

    /// Pairs [c] with a wallet named [name]; [handedTo] is noted as the
    /// wallet the offer was handed to before the wallet reads it.
    Future<TestWallet> pair(ConnectController c, String name, {WalletEntry? handedTo}) async {
      await c.startPairing();
      if (handedTo != null) c.noteHandoff(handedTo);
      final w = TestWallet(multi: true, now: () => now, name: name);
      await w.pair(c.offerText!, () => c.poll());
      await c.confirmCodes();
      expect(c.phase, Phase.paired);
      return w;
    }

    test('handed to and named the same: openable, kept across a save and a restart', () async {
      final store = MemorySessionStore();
      final c = controller(store, HandoffPlatform.android);
      await pair(c, 'Linked', handedTo: linked);
      expect(c.walletApp, 'Linked');
      expect(c.openableWallet, linked);
      expect(StoredSession.decode(store.encoded!).app, 'Linked');
      // A later save (a request sealed) keeps it.
      await c.requestPayment([const PaymentSpec(address: orchardUa2, amountZat: 1, label: null)]);
      expect(StoredSession.decode(store.encoded!).app, 'Linked');
      final c2 = controller(store, HandoffPlatform.android);
      await c2.open();
      expect(c2.openableWallet, linked);
      final calls = answering((_) => 'opened');
      expect(await c2.openWallet(), HandoffResult.opened);
      expect(calls.single.arguments, {'package': 'org.example.linked'});
      await c2.disconnect();
      await c.disconnect();
    });

    for (final (os, platform, method) in [
      ('Android', HandoffPlatform.android, 'launchAndroid'),
      ('iOS', HandoffPlatform.ios, 'openLink'),
    ]) {
      test('$os: a request that reaches the mailbox opens the wallet once; '
          'one the mailbox did not take does not', () async {
        final c = controller(MemorySessionStore(), platform);
        await pair(c, 'Linked', handedTo: linked);
        final calls = answering((_) => 'opened');
        expect(await c.requestPayment(
            [const PaymentSpec(address: orchardUa2, amountZat: 1, label: null)]), isNull);
        expect(calls.map((m) => m.method), [method]);
        expect(c.requests.first.state, isNot(RequestPhase.sendFailed));
        calls.clear();
        server.kill();
        await Future<void>.delayed(const Duration(milliseconds: 300));
        try {
          await c.requestPayment(
              [const PaymentSpec(address: orchardUa2, amountZat: 2, label: null)]);
          expect(c.requests.first.state, RequestPhase.sendFailed);
          expect(calls, isEmpty);
        } finally {
          server = await startLocalMailbox(
              const String.fromEnvironment('SPLITZ_MAILBOX_BIN'), port);
        }
        await c.disconnect();
      });
    }

    test('paired by scanning, with no hand-off: a sent request opens nothing', () async {
      final store = MemorySessionStore();
      final c = controller(store, HandoffPlatform.android);
      await pair(c, 'Linked');
      expect(c.walletApp, isNull);
      expect(c.openableWallet, isNull);
      expect(StoredSession.decode(store.encoded!).app, isNull);
      final calls = answering((_) => 'opened');
      expect(await c.openWallet(), HandoffResult.failed);
      await c.requestPayment([const PaymentSpec(address: orchardUa2, amountZat: 1, label: null)]);
      expect(calls, isEmpty);
      await c.disconnect();
    });

    test('handed to one wallet, paired by another name: nothing to open', () async {
      final store = MemorySessionStore();
      final c = controller(store, HandoffPlatform.android);
      await pair(c, 'Other Wallet', handedTo: linked);
      expect(c.walletApp, isNull);
      expect(c.openableWallet, isNull);
      await c.disconnect();
    });

    test('a hand-off noted before offering, or to a cancelled offer, is not kept', () async {
      final store = MemorySessionStore();
      final c = controller(store, HandoffPlatform.android);
      c.noteHandoff(linked); // unpaired: ignored
      await c.startPairing();
      c.noteHandoff(linked);
      c.cancelPairing();
      await pair(c, 'Linked');
      expect(c.walletApp, isNull);
      await c.disconnect();
    });

    test('disconnect forgets it; on iOS a handed-to wallet with a confirmed link is openable', () async {
      final store = MemorySessionStore();
      final c = controller(store, HandoffPlatform.android);
      await pair(c, 'Linked', handedTo: linked);
      await c.disconnect();
      expect(c.walletApp, isNull);
      expect(c.openableWallet, isNull);
      final ios = controller(MemorySessionStore(), HandoffPlatform.ios);
      await pair(ios, 'Linked', handedTo: linked);
      expect(ios.walletApp, 'Linked');
      expect(ios.openableWallet, linked);
      await ios.disconnect();
    });

    testWidgets('the button: shown for an openable wallet, says when it is not installed',
        (t) async {
      final c = await t.runAsync(() async {
        final c = controller(MemorySessionStore(), HandoffPlatform.android);
        await pair(c, 'Linked', handedTo: linked);
        return c;
      });
      final calls = answering((_) => 'notInstalled');
      await t.pumpWidget(MaterialApp(
          home: Scaffold(
              body: ListenableBuilder(
                  listenable: c!, builder: (_, _) => OpenWalletButton(controller: c)))));
      expect(find.text('Open Linked'), findsOneWidget);
      await t.tap(find.byKey(const Key('openWallet')));
      await t.pumpAndSettle();
      expect(calls.single.method, 'launchAndroid');
      expect(find.text("Linked isn't installed."), findsOneWidget);
      await t.runAsync(c.disconnect);
      await t.pump();
      expect(find.byKey(const Key('openWallet')), findsNothing);
    });

    testWidgets('the button: nothing for a wallet paired by scanning', (t) async {
      final c = await t.runAsync(() async {
        final c = controller(MemorySessionStore(), HandoffPlatform.android);
        await pair(c, 'Linked');
        return c;
      });
      await t.pumpWidget(MaterialApp(home: Scaffold(body: OpenWalletButton(controller: c!))));
      expect(find.byKey(const Key('openWallet')), findsNothing);
      await t.runAsync(c.disconnect);
    });
  });
}

String _json(Map<String, Object> m) => const JsonEncoder().convert(m);
