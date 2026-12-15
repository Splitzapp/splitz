// The offering screen with a real offer from the core over the real
// mailbox: the connect screen lists the wallets on this phone, tapping
// Vizor hands it the offer, and no QR code or offer text is ever shown.
//
//   flutter test test/home_handoff_test.dart \
//     --dart-define=SPLITZ_LIBRARY=$PWD/../../zeconnect/ffi/target/debug/libzeconnect_ffi.dylib \
//     --dart-define=SPLITZ_MAILBOX_BIN=$PWD/../../zeconnect/mailbox/target/debug/zeconnect-mailbox
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:splitz_app/src/bills/bill_book.dart';
import 'package:splitz_app/src/connect/controller.dart';
import 'package:splitz_app/src/connect/mailbox.dart';
import 'package:splitz_app/src/connect/native.dart';
import 'package:splitz_app/src/connect/wallet_handoff.dart';
import 'package:splitz_app/ui/home.dart';
import 'package:splitz_host/splitz_host.dart';

import 'bill_book_test.dart' show seeded;
import 'bill_ui_test.dart' show tall;
import 'local_mailbox.dart';

const port = int.fromEnvironment('SPLITZ_HANDOFF_PORT', defaultValue: 18813);

void main() {
  late LocalMailbox server;

  setUpAll(() async {
    loadConnectLibrary();
    const bin = String.fromEnvironment('SPLITZ_MAILBOX_BIN');
    server = await startLocalMailbox(bin, port);
  });
  tearDownAll(() => server.kill());

  Future<ConnectController> offering(WidgetTester t, WalletHandoff h) async {
    tall(t);
    HttpOverrides.global = null; // testWidgets answers every request 400

    final c = ConnectController(
        route: server.route,
        store: MemorySessionStore(),
        mailbox: Mailbox(server.route),
        pollEvery: const Duration(hours: 1),
        handoff: h);
    final book = BillBook(
        storage: InMemoryBillStorage(),
        secrets: await t.runAsync(seeded) as SecretStore);
    await t.runAsync(c.startPairing);
    expect(c.phase, Phase.offering);
    await t.pumpWidget(MaterialApp(home: Home(controller: c, book: book, handoff: h)));
    return c;
  }

  // Vizor's Android signing-certificate digest is not in the registry yet,
  // so a wallet entry with one stands in for it here.
  const signed = WalletEntry(
    name: 'Vizor',
    androidPackage: 'com.keplr.vizor',
    iosLinkPrefix: 'https://link.vizor.cash/zeconnect/pair',
    iosLinkConfirmed: false,
    androidCertSha256: ['00112233445566778899aabbccddeeff00112233445566778899aabbccddeeff'],
    takesTurns: true,
  );

  testWidgets('Android before 14: tapping Vizor sends it the offer; no QR', (t) async {
    final calls = <MethodCall>[];
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel(WalletHandoff.channelName), (call) async {
      calls.add(call);
      return call.method == 'canReturn' ? false : 'opened';
    });
    final c = await offering(t, WalletHandoff(platform: HandoffPlatform.android, registry: [signed]));
    expect(find.text('Connect Zcash wallet'), findsOneWidget);
    expect(find.byKey(const Key('openIn-Vizor')), findsOneWidget);
    expect(find.byKey(const Key('noConnect-Vizor')), findsNothing);
    expect(find.byType(QrImageView), findsNothing);
    expect(find.textContaining('zeconnect1:'), findsNothing);
    await t.tap(find.byKey(const Key('openIn-Vizor')));
    await t.pump();
    expect(calls.map((m) => m.method), ['canReturn', 'openAndroid']);
    expect(calls.last.arguments,
        {'package': 'com.keplr.vizor', 'offer': c.offerText, 'certs': signed.androidCertSha256, 'name': 'Vizor'});
    expect(c.offerText, startsWith('zeconnect1:'));
    expect(c.phase, Phase.offering);
    c.dispose();
  });

  testWidgets('Android 14+: tapping Vizor hands over a fresh offer and shows no QR, '
      'only the countdown', (t) async {
    final calls = <MethodCall>[];
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel(WalletHandoff.channelName), (call) async {
      calls.add(call);
      return call.method == 'canReturn' ? true : 'opened';
    });
    final c = await offering(t, WalletHandoff(platform: HandoffPlatform.android, registry: [signed]));
    final qrOffer = c.offerText;
    await t.tap(find.byKey(const Key('openIn-Vizor')));
    // The fresh offer's message 0 goes to the real mailbox: real time.
    for (var i = 0; i < 100 && calls.length < 2; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await t.pump();
    }
    expect(calls.map((m) => m.method), ['canReturn', 'openAndroid']);
    expect(calls.last.arguments['offer'], c.offerText);
    expect(c.offerText, isNot(qrOffer));
    expect(c.handingOffTo, signed);
    expect(find.byType(QrImageView), findsNothing);
    expect(find.byKey(const Key('offerText')), findsNothing);
    expect(find.text('Connecting to Vizor…'), findsOneWidget);
    // Splitz's turn reads as one step: no hint or Cancel for its first
    // seconds in front, then both.
    expect(find.byKey(const Key('approveInWallet')), findsNothing);
    expect(find.byKey(const Key('handoffCancel')), findsNothing);
    await t.pump(handoffHintDelay);
    expect(find.byKey(const Key('approveInWallet')), findsOneWidget);
    await t.tap(find.byKey(const Key('handoffCancel')));
    await t.pump();
    expect(c.phase, Phase.unpaired);
    await t.pumpWidget(const SizedBox());
    c.dispose();
  });

  for (final (os, platform) in [('Android', HandoffPlatform.android), ('iOS', HandoffPlatform.ios)]) {
    testWidgets('$os: Vizor without a confirmed hand-off is listed, not tappable, '
        'beside the wallets that cannot connect; no QR, no offer text', (t) async {
      final c = await offering(t, WalletHandoff(platform: platform));
      expect(find.text('Connect Zcash wallet'), findsOneWidget);
      expect(find.byKey(const Key('openIn-Vizor')), findsNothing);
      for (final name in ['Vizor', ...otherWallets]) {
        final tile = find.byKey(Key('noConnect-$name'));
        expect(tile, findsOneWidget, reason: name);
        expect(t.widget<ListTile>(tile).enabled, isFalse, reason: name);
      }
      expect(find.byType(QrImageView), findsNothing);
      expect(find.byKey(const Key('offerText')), findsNothing);
      expect(find.textContaining('zeconnect1:'), findsNothing);
      expect(c.offerText, startsWith('zeconnect1:'));
      c.dispose();
    });
  }
}
