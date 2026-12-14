// The offering screen with a real offer from the core over the real
// mailbox: "Open in Vizor" hands the wallet exactly the offer the QR code
// shows, and the QR stays for a wallet on another device.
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

  testWidgets('Android before 14: Open in Vizor sends the offer the QR code shows', (t) async {
    final calls = <MethodCall>[];
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel(WalletHandoff.channelName), (call) async {
      calls.add(call);
      return call.method == 'canReturn' ? false : 'opened';
    });
    final c = await offering(t, WalletHandoff(platform: HandoffPlatform.android, registry: [signed]));
    expect(find.text('Open in Vizor'), findsOneWidget);
    expect(find.byType(QrImageView), findsOneWidget);
    await t.tap(find.byKey(const Key('openIn-Vizor')));
    await t.pump();
    expect(calls.map((m) => m.method), ['canReturn', 'openAndroid']);
    expect(calls.last.arguments,
        {'package': 'com.keplr.vizor', 'offer': c.offerText, 'certs': signed.androidCertSha256, 'name': 'Vizor'});
    expect(c.offerText, startsWith('zeconnect1:'));
    expect(c.phase, Phase.offering);
    c.dispose();
  });

  testWidgets('Android 14+: Open in Vizor hands over a fresh offer and shows no QR, '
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
    expect(find.byKey(const Key('approveInWallet')), findsOneWidget);
    expect(find.textContaining('Cancel · '), findsOneWidget);
    await t.tap(find.byKey(const Key('handoffCancel')));
    await t.pump();
    expect(c.phase, Phase.unpaired);
    await t.pumpWidget(const SizedBox());
    c.dispose();
  });

  testWidgets('Android: no button while Vizor\'s digest is unknown; the QR remains', (t) async {
    final c = await offering(t, WalletHandoff(platform: HandoffPlatform.android));
    expect(find.textContaining('Open in'), findsNothing);
    expect(find.byType(QrImageView), findsOneWidget);
    c.dispose();
  });

  testWidgets('the offer is shown but cannot be selected or copied', (t) async {
    final c = await offering(t, WalletHandoff(platform: HandoffPlatform.android));
    final shown = t.widget(find.byKey(const Key('offerText')));
    expect(shown, isA<Text>());
    expect((shown as Text).data, c.offerText);
    expect(find.byType(SelectableText), findsNothing);
    expect(find.byType(SelectionArea), findsNothing);
    c.dispose();
  });

  testWidgets('iOS: no button while Vizor\'s link is unconfirmed; the QR remains', (t) async {
    final c = await offering(t, WalletHandoff(platform: HandoffPlatform.ios));
    expect(find.textContaining('Open in'), findsNothing);
    expect(find.text('Scan this in your wallet:'), findsOneWidget);
    expect(find.byType(QrImageView), findsOneWidget);
    c.dispose();
  });
}
