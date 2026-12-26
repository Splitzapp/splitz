// Same-device pairing without a code (zeconnect CONNECT §2.2), app side:
// a pairing handed to a wallet on this phone carries the return link, lasts
// handoffApproveSeconds, and is confirmed only by the wallet's return.
import 'dart:async';
import 'dart:io' show HttpOverrides;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:splitz_app/src/bills/bill_book.dart';
import 'package:splitz_app/src/connect/controller.dart';
import 'package:splitz_app/src/connect/mailbox.dart';
import 'package:splitz_app/src/connect/native.dart';
import 'package:splitz_app/src/connect/wallet_handoff.dart';
import 'package:splitz_app/src/ffi/zeconnect_ffi.dart' hide wakeText;
import 'package:splitz_app/src/ffi/zeconnect_ffi.dart' as ffi show wakeText, handoffWakeLink;
import 'package:splitz_app/ui/home.dart';
import 'package:splitz_host/splitz_host.dart' show InMemoryBillStorage, InMemorySecretStore;

import 'counting_pairing.dart';
import 'fixtures.dart';
import 'local_mailbox.dart';
import 'test_wallet.dart';

const port = int.fromEnvironment('SPLITZ_HANDOFF_RETURN_PORT', defaultValue: 18898);

const signed = WalletEntry(
  name: 'Linked',
  androidPackage: 'org.example.linked',
  iosLinkPrefix: 'https://wallet.example/zeconnect/pair',
  iosLinkConfirmed: true,
  androidCertSha256: ['0000000000000000000000000000000000000000000000000000000000000000'],
  takesTurns: true,
);

const channel = MethodChannel(WalletHandoff.channelName);

/// Answers the handoff channel: `canReturn` with [canReturn], `openAndroid`
/// with [open], `wakeAndroid` with [wake], `launchReturn` with [launch].
/// Records each call.
List<MethodCall> platform(
    {bool canReturn = true, String open = 'opened', String? wake = 'opened', String? launch}) {
  final calls = <MethodCall>[];
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel,
      (call) async {
    calls.add(call);
    return switch (call.method) {
      'canReturn' => canReturn,
      'openAndroid' => open,
      'wakeAndroid' => wake,
      'launchReturn' => launch,
      _ => null,
    };
  });
  addTearDown(() => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(channel, null));
  return calls;
}

/// Delivers [method]([args]) from the platform to the Dart side.
Future<void> fromPlatform(String method, Object? args) =>
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.handlePlatformMessage(
        channel.name, channel.codec.encodeMethodCall(MethodCall(method, args)), (_) {});

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('return text form', () {
    test('zeconnect1r: and 43 base64url characters', () {
      expect(isReturnText('zeconnect1r:${'A' * 42}_'), isTrue);
      expect(isReturnText('zeconnect1r:${'A' * 42}-'), isTrue);
      for (final bad in [
        'zeconnect1r:${'A' * 42}',
        'zeconnect1r:${'A' * 44}',
        'zeconnect1r:${'A' * 42}=',
        'zeconnect1r:${'A' * 42}+',
        'zeconnect1:${'A' * 43}',
        ' zeconnect1r:${'A' * 43}',
        'zeconnect1r:${'A' * 43}\n',
        '',
      ]) {
        expect(isReturnText(bad), isFalse, reason: bad);
      }
    });

    test('the platform hands over only a well-formed text or this app\'s own link', () async {
      platform();
      final h = WalletHandoff(platform: HandoffPlatform.android, registry: const [signed]);
      final got = <WalletReturn>[];
      h.onReturn = got.add;
      final text = 'zeconnect1r:${'b' * 43}';
      var wakes = 0;
      h.onWake = () => wakes++;
      await fromPlatform('returnText', text);
      await fromPlatform('returnLink', '$returnLink#$text');
      expect(got, hasLength(2));
      // a wake: on Android the extra, on iOS this app's link; never a return
      await fromPlatform('wake', wakeText);
      await fromPlatform('returnLink', '$returnLink#$wakeText');
      expect((wakes, got.length), (2, 2));
      for (final (m, a) in <(String, Object?)>[
        ('wake', 'zeconnect1W'),
        ('wake', '${wakeText}x'),
        ('wake', 7),
        ('wake', null),
        ('returnText', wakeText),
        ('returnLink', 'https://other.example/zeconnect/return#$wakeText'),
        ('returnLink', wakeText),
      ]) {
        await fromPlatform(m, a);
      }
      expect((wakes, got.length), (2, 2));

      expect((got[0] as ReturnText).text, text);
      expect((got[1] as ReturnLinkOpened).url, '$returnLink#$text');
      for (final (m, a) in <(String, Object?)>[
        ('returnText', 'zeconnect1r:short'),
        ('returnText', 7),
        ('returnText', null),
        ('returnLink', 'https://other.example/zeconnect/return#$text'),
        ('returnLink', '${returnLink}x#$text'),
        ('somethingElse', text),
      ]) {
        await fromPlatform(m, a);
      }
      expect(got, hasLength(2));
      // on this app's link, anything but the exact wake goes to the pairing as a
      // return, which refuses what is not its own (confirmHandoffLink)
      await fromPlatform('returnLink', '$returnLink#${wakeText}x');
      expect(wakes, 2);
      expect((got.last as ReturnLinkOpened).url, '$returnLink#${wakeText}x');
    });

    test('a return link is sent on Android 14+, and on iOS only once confirmed', () async {
      final calls = platform(canReturn: true);
      final a = WalletHandoff(platform: HandoffPlatform.android, registry: const [signed]);
      expect(await a.handoffReturnLink(), returnLink);
      expect(calls.single.method, 'canReturn');
      platform(canReturn: false);
      expect(await a.handoffReturnLink(), isNull);
      expect(iosReturnLinkConfirmed, isFalse);
      expect(await WalletHandoff(platform: HandoffPlatform.ios).handoffReturnLink(), isNull);
      expect(await WalletHandoff(platform: HandoffPlatform.none).handoffReturnLink(), isNull);
    });
  });

  group('controller', () {
    late LocalMailbox server;
    var now = 1800000000;

    setUpAll(() async {
      loadConnectLibrary();
      server = await startLocalMailbox(const String.fromEnvironment('SPLITZ_MAILBOX_BIN'), port);
    });
    tearDownAll(() => server.kill());
    setUp(() => HttpOverrides.global = null);

    ConnectController controller(SessionStore store) => ConnectController(
          route: server.route,
          store: store,
          mailbox: Mailbox(server.route),
          clock: () => now,
          pollEvery: const Duration(hours: 1),
          handoff: WalletHandoff(platform: HandoffPlatform.android, registry: const [signed]),
        );

    /// Starts pairing and hands it to [signed]; the wallet reads the offer
    /// the platform was given and completes the handshake.
    Future<TestWallet> handOver(ConnectController c,
        {bool declares = true, bool lifecycle = false}) async {
      await c.startPairing();
      final calls = platform();
      expect(await c.handOffTo(signed), HandoffResult.opened);
      final offer = calls.lastWhere((m) => m.method == 'openAndroid').arguments['offer'] as String;
      final w = TestWallet(
          multi: true, now: () => now, name: 'Linked', handoffReturn: declares,
          queries: lifecycle, lifecycle: lifecycle);
      await w.pair(offer, () => c.poll());
      return w;
    }

    test('the return shows the wallet confirmed (§6.7): a payment goes at once, after a '
        'restart too; a pairing by codes that follows waits for the wallet', () async {
      const pay = PaymentSpec(address: orchardUa2, amountZat: 5, label: null);
      final store = MemorySessionStore();
      final c = controller(store);
      final w = await handOver(c, lifecycle: true);
      await c.takeReturn(ReturnText(w.approve().retText));
      expect((c.phase, c.awaitingWallet), (Phase.paired, false));
      c.dispose();
      final c2 = controller(store);
      addTearDown(c2.dispose);
      await c2.open();
      expect(c2.awaitingWallet, isFalse);
      expect(await c2.requestPayment(const [pay]), isNull);
      expect((await w.nextRequest()).payments.single.amountZat, 5);

      await c2.disconnect();
      await c2.startPairing();
      final byCode = TestWallet(multi: true, now: () => now, queries: true, lifecycle: true);
      await byCode.pair(c2.offerText!, () => c2.poll());
      await c2.confirmCodes();
      expect((c2.phase, c2.awaitingWallet), (Phase.paired, true));
      expect(await c2.requestPayment(const [pay]), walletUnconfirmedWords);
      await byCode.confirm();
      await c2.poll();
      expect(await c2.requestPayment(const [pay]), isNull);
    });

    test('the wallet\'s return confirms the pairing; no code is confirmed; the session works',
        () async {
      final store = MemorySessionStore();
      final c = controller(store);
      await c.startPairing();
      final qrOffer = c.offerText;
      expect(c.offerExpiry! - now, 300);
      expect(c.handoffSecondsLeft, isNull, reason: 'the QR offer has no countdown');
      final calls = platform();
      final seen = <Phase>[];
      void watch() => seen.add(c.phase);
      c.addListener(watch);
      expect(await c.handOffTo(signed), HandoffResult.opened);
      c.removeListener(watch);
      expect(seen, isNotEmpty);
      expect(seen.toSet(), {Phase.offering}, reason: 'the screen never falls back while the offer is replaced');
      expect(calls.map((m) => m.method), ['canReturn', 'openAndroid']);
      final offer = calls.last.arguments['offer'] as String;
      expect(offer, isNot(qrOffer), reason: 'a fresh offer carries the return link');
      expect(c.offerText, offer);
      expect(c.offerExpiry! - now, handoffApproveSeconds);
      expect(c.handingOffTo, signed);
      expect(c.handoffSecondsLeft, 120);

      final w = TestWallet(multi: true, now: () => now, name: 'Linked', handoffReturn: true);
      await w.pair(offer, () => c.poll());
      expect(w.handoff, isTrue);
      expect(c.phase, Phase.confirming);
      expect(c.awaitingReturn, isTrue);
      await c.confirmCodes();
      expect(c.phase, Phase.confirming, reason: 'no code is compared in §2.2');
      expect(store.encoded, isNull, reason: 'nothing stored before the return');

      now += 30;
      expect(c.handoffSecondsLeft, handoffApproveSeconds - 30);
      await c.takeReturn(ReturnText(w.approve().retText));
      expect(c.phase, Phase.paired);
      expect(c.awaitingReturn, isFalse);
      expect(c.handingOffTo, isNull);
      expect(c.walletApp, 'Linked');
      expect(StoredSession.decode(store.encoded!).app, 'Linked');
      await c.requestPayment([const PaymentSpec(address: orchardUa2, amountZat: 5, label: null)]);
      expect(await w.nextEvent(), isA<EventPaymentRequest>());
      await c.disconnect();
    });

    test('the iOS form of the return (the link) confirms it too', () async {
      final c = controller(MemorySessionStore());
      final w = await handOver(c);
      await c.takeReturn(ReturnLinkOpened(w.approve().link));
      expect(c.phase, Phase.paired);
      await c.disconnect();
    });

    test('a return from another pairing, or a forged one, confirms nothing and ends nothing: it is '
        'said once, and the wallet\'s own return still confirms', () async {
      final other = controller(MemorySessionStore());
      final foreign = (await handOver(other)).approve();
      final forged = ReturnText('zeconnect1r:${'A' * 43}');
      for (final r in <WalletReturn>[
        ReturnText(foreign.retText),
        ReturnLinkOpened(foreign.link),
        forged,
        const ReturnLinkOpened('$returnLink#x'),
      ]) {
        final store = MemorySessionStore();
        final c = controller(store);
        final w = await handOver(c);
        var told = 0;
        void count() => told++;
        c.addListener(count);
        for (var i = 0; i < 20; i++) {
          await c.takeReturn(i.isEven ? r : forged);
        }
        c.removeListener(count);
        expect(told, 1, reason: '$r: the screen is told once');
        expect((c.phase, c.awaitingReturn), (Phase.confirming, true), reason: '$r');
        expect((c.otherAppApproved, c.unaskedApproval), (true, false));
        expect(store.encoded, isNull, reason: 'nothing is stored on it');
        expect(await w.tryEvent(), isNull, reason: 'the wallet is not told the pairing ended');
        await c.takeReturn(ReturnText(w.approve().retText));
        expect(c.phase, Phase.paired);
        expect(c.otherAppApproved, isFalse);
        await c.requestPayment([const PaymentSpec(address: orchardUa2, amountZat: 5, label: null)]);
        expect(await w.nextEvent(), isA<EventPaymentRequest>());
        await c.disconnect();
      }
      await other.rejectCodes();
    });

    test('a forged return before the wallet has answered ends nothing either, and is said the same way', () async {
      final c = controller(MemorySessionStore());
      await c.startPairing();
      final calls = platform();
      expect(await c.handOffTo(signed), HandoffResult.opened);
      await c.takeReturn(ReturnText('zeconnect1r:${'A' * 43}'));
      expect((c.phase, c.otherAppApproved, c.unaskedApproval), (Phase.offering, true, false));
      final offer = calls.lastWhere((m) => m.method == 'openAndroid').arguments['offer'] as String;
      final w = TestWallet(multi: true, now: () => now, name: 'Linked', handoffReturn: true);
      await w.pair(offer, () => c.poll());
      await c.takeReturn(ReturnText(w.approve().retText));
      expect((c.phase, c.otherAppApproved), (Phase.paired, false));
      await c.disconnect();
    });

    test('after a forged return the pairing ends as before: at the offer\'s end, or by the person', () async {
      final forged = ReturnText('zeconnect1r:${'A' * 43}');
      for (final expires in [true, false]) {
        final store = MemorySessionStore();
        final c = controller(store);
        final w = await handOver(c);
        await c.takeReturn(forged);
        if (expires) {
          now += handoffApproveSeconds + 1;
          await c.poll();
          expect(c.error, handoffExpiredWords);
        } else {
          await c.rejectCodes();
        }
        expect(c.phase, Phase.unpaired, reason: 'expires: $expires');
        expect(await w.nextEvent(), isA<EventRevoked>());
        await c.takeReturn(ReturnText(w.approve().retText));
        expect((c.phase, store.encoded), (Phase.unpaired, null), reason: 'its own return comes too late');
        expect(c.otherAppApproved, isTrue, reason: 'the notice outlives the pairing');
        c.dismissUnasked();
        await c.startPairing();
        expect(c.otherAppApproved, isFalse, reason: 'and not the next one');
        c.cancelPairing();
      }
    });

    testWidgets('a forged return shows a notice and Cancel at once, and one after another covers neither', (t) async {
      HttpOverrides.global = null;
      final c = controller(MemorySessionStore());
      final w = (await t.runAsync(() => handOver(c)))!;
      final book = BillBook(storage: InMemoryBillStorage(), secrets: InMemorySecretStore());
      await t.runAsync(book.load);
      await t.pumpWidget(MaterialApp(home: Home(controller: c, book: book, handoff: c.handoff)));
      expect(find.byKey(const Key('handoffCancel')), findsNothing);
      final forged = ReturnText('zeconnect1r:${'A' * 43}');
      for (var i = 0; i < 5; i++) {
        await c.takeReturn(forged);
        // each brings Splitz to the front again
        for (final s in [
          AppLifecycleState.inactive,
          AppLifecycleState.hidden,
          AppLifecycleState.inactive,
          AppLifecycleState.resumed,
        ]) {
          t.binding.handleAppLifecycleStateChanged(s);
        }
        await t.pump();
        expect(find.text(otherAppApprovedWords), findsOneWidget);
        expect(find.byType(AlertDialog), findsNothing);
        expect(find.byKey(const Key('handoffCancel')).hitTestable(), findsOneWidget);
      }
      await t.tap(find.byKey(const Key('handoffCancel')));
      for (var i = 0; i < 100 && c.phase != Phase.unpaired; i++) {
        await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
        await t.pump();
      }
      expect(c.phase, Phase.unpaired);
      expect(await t.runAsync(w.nextEvent), isA<EventRevoked>());
      expect(find.byKey(const Key('welcome')), findsOneWidget);
      await t.scrollUntilVisible(find.text(otherAppApprovedWords), 100);
      expect(find.text(otherAppApprovedWords), findsOneWidget, reason: 'still said once the pairing is over');
      await t.pumpWidget(const SizedBox());
      c.dispose();
    });

    test('the offer and its secret are forgotten once the pairing is confirmed, by return or by '
        'code; a save that failed keeps the pairing whole', () async {
      final byReturn = controller(MemorySessionStore());
      final w = await handOver(byReturn);
      expect(byReturn.offerText, startsWith('zeconnect1:'));
      await byReturn.takeReturn(ReturnText(w.approve().retText));
      expect((byReturn.phase, byReturn.offerText, byReturn.offerExpiry), (Phase.paired, null, null));
      await byReturn.disconnect();

      final store = _FailSaveStore()..fail = true;
      final byCode = controller(store);
      await byCode.startPairing();
      final w2 = TestWallet(multi: true, now: () => now);
      await w2.pair(byCode.offerText!, () => byCode.poll());
      await expectLater(byCode.confirmCodes(), throwsA(anything));
      expect(byCode.phase, Phase.confirming);
      store.fail = false;
      await byCode.confirmCodes();
      expect((byCode.phase, byCode.offerText, byCode.offerExpiry), (Phase.paired, null, null));
      await byCode.poll();
      expect(byCode.error, isNull);
      await byCode.disconnect();
      await byCode.startPairing();
      expect(byCode.offerText, startsWith('zeconnect1:'), reason: 'a later pairing has its own');
      byCode.cancelPairing();
    });

    test('not approved within the time: poll ends it, and a late return is refused', () async {
      for (final late in [false, true]) {
        final store = MemorySessionStore();
        final c = controller(store);
        final w = await handOver(c);
        now += handoffApproveSeconds + 1;
        expect(c.handoffSecondsLeft, 0);
        if (late) {
          await c.takeReturn(ReturnText(w.approve().retText));
        } else {
          await c.poll();
        }
        expect(c.phase, Phase.unpaired, reason: 'late: $late');
        expect(c.error, handoffExpiredWords);
        expect(store.encoded, isNull);
        expect(await w.nextEvent(), isA<EventRevoked>());
      }
    });

    test('at the last second a return is still taken', () async {
      final c = controller(MemorySessionStore());
      final w = await handOver(c);
      now += handoffApproveSeconds;
      await c.poll();
      expect(c.phase, Phase.confirming);
      await c.takeReturn(ReturnText(w.approve().retText));
      expect(c.phase, Phase.paired);
      await c.disconnect();
    });

    test('a save that fails on the return, through the platform, is shown and the pairing waits',
        () async {
      final store = _FailSaveStore();
      final c = controller(store);
      final w = await handOver(c);
      store.fail = true;
      // As the platform delivers it: the callback is not awaited.
      await fromPlatform('returnText', w.approve().retText);
      await pumpEventQueue();
      expect(c.phase, Phase.confirming);
      expect(c.awaitingReturn, isTrue);
      expect(c.error, startsWith('Could not save the connection'));
      expect(store.encoded, isNull);
      store.fail = false;
      await c.takeReturn(ReturnText(w.approve().retText));
      expect(c.phase, Phase.paired);
      await c.disconnect();
    });

    test('a wallet that takes no return link: codes are compared', () async {
      final c = controller(MemorySessionStore());
      final w = await handOver(c, declares: false);
      expect(w.handoff, isFalse);
      expect(c.awaitingReturn, isFalse);
      expect(c.handingOffTo, isNull, reason: 'the code screen shows');
      expect(c.confirmationCode, isNotNull);
      await c.confirmCodes();
      expect(c.phase, Phase.paired);
      await c.disconnect();
    });

    test('before Android 14 the shown offer is handed over and codes are compared', () async {
      final c = controller(MemorySessionStore());
      await c.startPairing();
      final shown = c.offerText!;
      final calls = platform(canReturn: false);
      expect(await c.handOffTo(signed), HandoffResult.opened);
      expect(calls.last.arguments['offer'], shown);
      expect(c.handingOffTo, isNull);
      expect(c.offerExpiry! - now, 300);
      final w = TestWallet(multi: true, now: () => now, handoffReturn: true);
      await w.pair(shown, () => c.poll());
      expect(w.handoff, isFalse, reason: 'the offer carried no return link');
      expect(c.awaitingReturn, isFalse);
      await c.rejectCodes();
    });

    test('a wallet that does not open: a plain offer is shown again', () async {
      final c = controller(MemorySessionStore());
      await c.startPairing();
      platform(open: 'notInstalled');
      expect(await c.handOffTo(signed), HandoffResult.notInstalled);
      expect(c.phase, Phase.offering);
      expect(c.handingOffTo, isNull);
      expect(c.offerExpiry! - now, 300);
      final w = TestWallet(multi: true, now: () => now, handoffReturn: true);
      await w.pair(c.offerText!, () => c.poll());
      expect(w.handoff, isFalse, reason: 'the QR offer carries no return link');
      await c.rejectCodes();
    });

    test('cancelled while the fresh offer is stored: nothing is handed over', () async {
      final c = controller(MemorySessionStore());
      await c.startPairing();
      final calls = platform();
      final f = c.handOffTo(signed);
      c.cancelPairing();
      expect(await f, HandoffResult.failed);
      expect(calls.map((m) => m.method), ['canReturn']);
      expect(c.phase, Phase.unpaired);
      expect(c.offerText, isNull);
      expect(c.handingOffTo, isNull);
    });

    int released(List<MethodCall> calls) => calls.where((m) => m.method == 'endHandoff').length;

    test('the network hold is released once, when message 2 is at the mailbox', () async {
      for (final declares in [true, false]) {
        final c = controller(MemorySessionStore());
        await c.startPairing();
        final calls = platform();
        expect(await c.handOffTo(signed), HandoffResult.opened);
        await pumpEventQueue();
        expect(released(calls), 0, reason: 'held while the wallet reads message 0 and answers');
        final offer = calls.lastWhere((m) => m.method == 'openAndroid').arguments['offer'] as String;
        final w = TestWallet(multi: true, now: () => now, name: 'Linked', handoffReturn: declares);
        await w.pair(offer, () => c.poll());
        await pumpEventQueue();
        expect(released(calls), 1, reason: 'returns: $declares');
        if (declares) {
          await c.takeReturn(ReturnText(w.approve().retText));
        } else {
          await c.confirmCodes();
        }
        expect(c.phase, Phase.paired);
        await c.disconnect();
        await pumpEventQueue();
        expect(released(calls), 1, reason: 'released once only');
      }
    });

    test('a hand-off that ends before message 2 releases the hold; one never opened holds nothing', () async {
      for (final (open, end, want) in [
        ('opened', 'cancel', 1),
        ('opened', 'expire', 1),
        ('notInstalled', 'cancel', 0),
        ('untrusted', 'cancel', 0),
      ]) {
        final c = controller(MemorySessionStore());
        await c.startPairing();
        final calls = platform(open: open);
        await c.handOffTo(signed);
        if (end == 'cancel') {
          c.cancelPairing();
        } else {
          now += handoffApproveSeconds + 1;
          await c.poll();
          expect(c.error, isNotNull);
        }
        await pumpEventQueue();
        expect(c.phase, Phase.unpaired, reason: '$open $end');
        expect(released(calls), want, reason: '$open $end');
      }
    });

    test('a pairing cancelled while the wallet is being opened releases the hold', () async {
      final c = controller(MemorySessionStore());
      await c.startPairing();
      final calls = <MethodCall>[];
      final opening = Completer<void>();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel,
          (call) async {
        calls.add(call);
        if (call.method == 'openAndroid') {
          await opening.future;
          return 'opened';
        }
        return call.method == 'canReturn' ? true : null;
      });
      addTearDown(() => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null));
      final f = c.handOffTo(signed);
      while (!calls.any((m) => m.method == 'openAndroid')) {
        await pumpEventQueue();
      }
      c.cancelPairing();
      opening.complete();
      expect(await f, HandoffResult.opened);
      await pumpEventQueue();
      expect(calls.map((m) => m.method), ['canReturn', 'openAndroid', 'endHandoff']);
      // nothing stays held for a later pairing to release
      await c.startPairing();
      c.cancelPairing();
      await pumpEventQueue();
      expect(released(calls), 1);
    });

    test('a pairing by QR code never touches the hold', () async {
      final c = controller(MemorySessionStore());
      final calls = platform();
      await c.startPairing();
      final w = TestWallet(multi: true, now: () => now, handoffReturn: true);
      await w.pair(c.offerText!, () => c.poll());
      await c.confirmCodes();
      expect(c.phase, Phase.paired);
      await c.disconnect();
      await pumpEventQueue();
      expect(calls, isEmpty);
    });

    test('the wake text and link are the core\'s', () {
      expect(wakeText, ffi.wakeText());
      expect(wakeLink(returnLink), ffi.handoffWakeLink(returnLink));
      expect(wakeLink(signed.iosLinkPrefix), ffi.handoffWakeLink(signed.iosLinkPrefix));
    });

    test('turns: the wallet\'s wake reads message 1, and message 2 wakes the wallet', () async {
      final c = controller(MemorySessionStore());
      await c.startPairing();
      final calls = platform();
      expect(await c.handOffTo(signed), HandoffResult.opened);
      final offer = calls.lastWhere((m) => m.method == 'openAndroid').arguments['offer'] as String;
      final w = TestWallet(multi: true, now: () => now, name: 'Linked', handoffReturn: true);
      // polls are an hour apart: only the wake makes the app read message 1
      var wakes = 0;
      await w.pair(offer, () async {
        wakes++;
        await fromPlatform('wake', wakeText);
        // the wake's poll runs on its own; wait for it to put message 2
        for (var i = 0; i < 200 && !calls.any((m) => m.method == 'wakeAndroid'); i++) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
      });
      expect(wakes, 1, reason: 'the first wake found message 1');
      expect(c.phase, Phase.confirming);
      final woke = calls.where((m) => m.method == 'wakeAndroid').toList();
      expect(woke, hasLength(1));
      expect(woke.single.arguments, {'package': signed.androidPackage, 'certs': signed.androidCertSha256});
      // a wake is never a return
      await fromPlatform('wake', wakeText);
      expect(c.phase, Phase.confirming);
      await c.takeReturn(ReturnText(w.approve().retText));
      expect(c.phase, Phase.paired);
      await c.disconnect();
    });

    test('a wallet that cannot be woken back never approves: the pairing ends and says so', () async {
      for (final answer in ['notInstalled', 'untrusted', 'failed', null]) {
        final c = controller(MemorySessionStore());
        await c.startPairing();
        final calls = platform(wake: answer);
        expect(await c.handOffTo(signed), HandoffResult.opened);
        final offer = calls.lastWhere((m) => m.method == 'openAndroid').arguments['offer'] as String;
        final w = TestWallet(multi: true, now: () => now, name: 'Linked', handoffReturn: true);
        await w.pair(offer, () => c.poll());
        await pumpEventQueue();
        expect(c.phase, Phase.unpaired, reason: '$answer');
        expect(c.error, walletNotWokenWords, reason: '$answer');
        await c.takeReturn(ReturnText(w.approve().retText));
        expect(c.phase, Phase.unpaired, reason: '$answer: a late return is refused');
        expect(await w.nextEvent(), isA<EventRevoked>(), reason: '$answer: the wallet is told');
      }
    });

    test('a wallet whose entry takes no turns gets no return link: codes, no wake', () async {
      const plain = WalletEntry(
        name: 'Linked',
        androidPackage: 'org.example.linked',
        iosLinkPrefix: 'https://wallet.example/zeconnect/pair',
        iosLinkConfirmed: true,
        androidCertSha256: ['0000000000000000000000000000000000000000000000000000000000000000'],
      );
      final c = ConnectController(
        route: server.route,
        store: MemorySessionStore(),
        mailbox: Mailbox(server.route),
        clock: () => now,
        pollEvery: const Duration(hours: 1),
        handoff: WalletHandoff(platform: HandoffPlatform.android, registry: const [plain]),
      );
      await c.startPairing();
      final qr = c.offerText;
      final calls = platform();
      expect(await c.handOffTo(plain), HandoffResult.opened);
      expect(calls.map((m) => m.method), ['openAndroid'], reason: 'canReturn is not even asked');
      expect(calls.single.arguments['offer'], qr, reason: 'the offer shown is handed over');
      final w = TestWallet(multi: true, now: () => now, name: 'Linked', handoffReturn: true);
      final code = await w.pair(qr!, () => c.poll());
      expect((w.handoff, c.awaitingReturn), (false, false));
      expect(c.confirmationCode, code);
      expect(calls.where((m) => m.method == 'wakeAndroid'), isEmpty);
      await c.confirmCodes();
      expect(c.phase, Phase.paired);
      await c.disconnect();
    });

    test('a wake while no hand-off is in progress changes nothing', () async {
      final c = controller(MemorySessionStore());
      await fromPlatform('wake', wakeText); // unpaired
      expect(c.phase, Phase.unpaired);
      await c.startPairing(); // offering by QR, nothing handed over
      final w = TestWallet(multi: true, now: () => now);
      final code = await w.pair(c.offerText!, () => c.poll());
      await fromPlatform('wake', wakeText); // confirming by code
      expect((c.phase, c.confirmationCode), (Phase.confirming, code));
      await c.confirmCodes();
      expect(c.phase, Phase.paired);
      await c.disconnect();
    });

    test('a return while nothing awaits one changes no pairing, and the person is told', () async {
      final c = controller(MemorySessionStore());
      Future<void> told(WalletReturn r, Phase phase) async {
        expect(c.unaskedApproval, isFalse);
        await c.takeReturn(r);
        expect(c.phase, phase);
        expect(c.unaskedApproval, isTrue, reason: '$phase');
        c.dismissUnasked();
      }

      final r = ReturnText('zeconnect1r:${'A' * 43}');
      await told(r, Phase.unpaired);
      await told(ReturnLinkOpened('$returnLink#${r.text}'), Phase.unpaired);
      await c.startPairing();
      await told(r, Phase.offering);
      final w = TestWallet(multi: true, now: () => now);
      await w.pair(c.offerText!, () => c.poll());
      await told(r, Phase.confirming); // by code
      await c.confirmCodes();
      await told(r, Phase.paired);
      expect(c.error, isNull);
      // a link of this app that carries no return says nothing of a wallet
      await c.takeReturn(const ReturnLinkOpened('$returnLink#x'));
      expect(c.unaskedApproval, isFalse);
      await c.disconnect();
    });

    test('a repeat of the return that completed this pairing says nothing, also after a restart; '
        'a forged one after it is told', () async {
      final store = MemorySessionStore();
      final c = controller(store);
      final w = await handOver(c);
      final own = w.approve();
      // both deliveries of one return, the second before the first is saved
      await Future.wait([
        c.takeReturn(ReturnText(own.retText)),
        c.takeReturn(ReturnText(own.retText)),
      ]);
      expect(c.phase, Phase.paired);
      expect(c.unaskedApproval, isFalse);
      await c.takeReturn(ReturnLinkOpened(own.link));
      expect(c.unaskedApproval, isFalse);
      // a later save keeps it
      await c.requestPayment([const PaymentSpec(address: orchardUa2, amountZat: 5, label: null)]);
      c.dispose();

      final forged = ReturnText('zeconnect1r:${'A' * 43}');
      for (final early in [false, true]) {
        final again = controller(store);
        if (!early) await again.restore(); // early: before the saved pairing is read
        await again.takeReturn(ReturnText(own.retText));
        expect(again.unaskedApproval, isFalse, reason: 'early: $early');
        await again.takeReturn(forged);
        expect(again.unaskedApproval, isTrue);
        expect(again.phase, Phase.paired, reason: 'the pairing held is untouched');
        again.dispose();
      }

      final last = controller(store);
      await last.restore();
      await last.disconnect();
      await last.takeReturn(ReturnText(own.retText));
      expect(last.unaskedApproval, isFalse, reason: 'the same run, after a disconnect');
    });

    test('a return whose pairing could not be saved is not taken for a completed one', () async {
      final store = _FailSaveStore();
      final c = controller(store);
      final w = await handOver(c);
      store.fail = true;
      await c.takeReturn(ReturnText(w.approve().retText));
      expect(c.phase, Phase.confirming);
      store.fail = false;
      now += handoffApproveSeconds + 1;
      await c.poll();
      expect(c.phase, Phase.unpaired);
      await c.takeReturn(ReturnText(w.approve().retText));
      expect(c.unaskedApproval, isTrue);
    });

    test('the return that started the app is asked for once the pairing is read', () async {
      final store = MemorySessionStore();
      final c = controller(store);
      final own = (await handOver(c)).approve().retText;
      await c.takeReturn(ReturnText(own));
      c.dispose();
      for (final (launched, told) in [
        (null, false),
        (own, false),
        ('zeconnect1r:${'A' * 43}', true),
        (wakeText, false),
        ('zeconnect1r:short', false),
      ]) {
        final again = controller(store);
        platform(launch: launched);
        await again.restore();
        await again.takeLaunchReturn();
        expect(again.unaskedApproval, told, reason: '$launched');
        expect(again.phase, Phase.paired);
        again.dispose();
      }
      final ios = WalletHandoff(platform: HandoffPlatform.ios, registry: const [signed]);
      platform(launch: '$returnLink#$own');
      expect(returnTextOf((await ios.launchReturn())!), own);
      platform(launch: '$returnLink#$wakeText');
      expect(await ios.launchReturn(), isNull);
      platform(launch: 'https://other.example/zeconnect/return#$own');
      expect(await ios.launchReturn(), isNull);
    });

    test('a stored return that is not one is refused; a record without it reads', () {
      final bytes = Uint8List.fromList([1, 2, 3]);
      final ret = 'zeconnect1r:${'b' * 43}';
      final kept = StoredSession(bytes, ret: ret).encode();
      expect(StoredSession.decode(kept).ret, ret);
      expect(StoredSession.decode(StoredSession(bytes).encode()).ret, isNull);
      expect(() => StoredSession.decode(kept.replaceFirst(ret, 'x')), throwsFormatException);
    });

    testWidgets('the person is told over any screen, until they have read it', (t) async {
      final c = CountingPairing();
      final book = BillBook(storage: InMemoryBillStorage(), secrets: InMemorySecretStore());
      await t.runAsync(book.load);
      await t.pumpWidget(MaterialApp(
          home: Home(
              controller: c,
              book: book,
              handoff: WalletHandoff(platform: HandoffPlatform.none))));
      Navigator.of(t.element(find.byType(Home))).push(
          MaterialPageRoute<void>(builder: (_) => const Scaffold(body: Text('another screen'))));
      await t.pumpAndSettle();
      expect(find.byKey(const Key('unaskedApproval')), findsNothing);
      await c.takeReturn(ReturnText('zeconnect1r:${'A' * 43}'));
      await t.pumpAndSettle();
      expect(find.text(unaskedApprovalWords), findsOneWidget);
      expect(find.text('another screen'), findsOneWidget);
      await t.tapAt(const Offset(5, 5)); // beside it
      await t.pumpAndSettle();
      expect(find.text(unaskedApprovalWords), findsOneWidget);
      await t.tap(find.byKey(const Key('unaskedOk')));
      await t.pumpAndSettle();
      expect(find.text(unaskedApprovalWords), findsNothing);
      expect(c.unaskedApproval, isFalse);
    });

    test('a second hand-off while one is in progress is refused', () async {
      final c = controller(MemorySessionStore());
      await handOver(c);
      expect(await c.handOffTo(signed), HandoffResult.failed);
      expect(c.awaitingReturn, isTrue);
      await c.rejectCodes();
      expect(c.phase, Phase.unpaired);
    });

    testWidgets('connecting alone at first; then the approval hint with the seconds left, '
        'and Cancel; coming back to the front starts the wait again', (t) async {
      final c = ConnectController(
          route: server.route,
          store: MemorySessionStore(),
          clock: () => now,
          handoff: WalletHandoff(platform: HandoffPlatform.none));
      c.handingOffTo = signed;
      c.offerExpiry = now + 75;
      var cancelled = false;
      await t.pumpWidget(MaterialApp(
          home: Scaffold(
              body: HandoffWaiting(
                  controller: c, wallet: 'Vizor', onCancel: () => cancelled = true))));
      expect(find.text('Connecting to Vizor…'), findsOneWidget);
      expect(find.byKey(const Key('approveInWallet')), findsNothing);
      expect(find.byKey(const Key('handoffCancel')), findsNothing);
      // One second short of the delay: still alone.
      await t.pump(handoffHintDelay - const Duration(seconds: 1));
      expect(find.byKey(const Key('handoffCancel')), findsNothing);
      await t.pump(const Duration(seconds: 1));
      expect(find.text('Approve Splitz in Vizor to finish (1:15 left).'), findsOneWidget);
      expect(find.byKey(const Key('handoffCancel')), findsOneWidget);
      now += 16;
      await t.pump(const Duration(seconds: 1));
      expect(find.text('Approve Splitz in Vizor to finish (0:59 left).'), findsOneWidget);
      // Behind the wallet and back: the wait starts again.
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      await t.pump(const Duration(seconds: 30));
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await t.pump();
      expect(find.byKey(const Key('handoffCancel')), findsNothing);
      await t.pump(handoffHintDelay);
      now += 100;
      await t.pump(const Duration(seconds: 1));
      expect(find.text('Approve Splitz in Vizor to finish (0:00 left).'), findsOneWidget);
      await t.tap(find.byKey(const Key('handoffCancel')));
      expect(cancelled, isTrue);
      await t.pumpWidget(const SizedBox());
    });
  });
}

class _FailSaveStore extends MemorySessionStore {
  bool fail = false;
  @override
  Future<void> save(StoredSession state) async {
    if (fail) throw PlatformException(code: '-25308', message: 'interaction not allowed');
    return super.save(state);
  }
}
