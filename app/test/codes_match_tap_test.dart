// The button that confirms a pairing by its code appears on a screen that
// showed other buttons a moment before. A tap meant for one of those never
// confirms the codes.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:splitz_app/src/bills/bill_book.dart';
import 'package:splitz_app/src/connect/controller.dart';
import 'package:splitz_app/src/connect/wallet_handoff.dart';
import 'package:splitz_app/src/ffi/zeconnect_ffi.dart' show Network, WalletHello;
import 'package:splitz_app/ui/consent_button.dart';
import 'package:splitz_app/ui/home.dart';
import 'package:splitz_app/ui/theme.dart';
import 'package:splitz_host/splitz_host.dart' show InMemoryBillStorage, InMemorySecretStore;

import 'counting_pairing.dart';
import 'ui_failures_test.dart' show realFonts;

const vizorHere = WalletEntry(
  name: 'Vizor',
  androidPackage: 'com.keplr.vizor',
  iosLinkPrefix: 'https://link.vizor.cash/zeconnect/pair',
  iosLinkConfirmed: false,
  androidCertSha256: ['00112233445566778899aabbccddeeff00112233445566778899aabbccddeeff'],
  takesTurns: true,
);

/// A pairing whose steps the test sets, with nothing at a mailbox.
class _Steps extends CountingPairing {
  bool sent = false;
  int confirms = 0, cancels = 0, rejects = 0;

  void step(Phase p, {WalletEntry? to, bool sent = false, String? error}) {
    phase = p;
    handingOffTo = to;
    this.sent = sent;
    this.error = error;
    offerExpiry = DateTime.now().millisecondsSinceEpoch ~/ 1000 + 100;
    if (p == Phase.confirming) {
      confirmationCode = '805 558';
      wallet = const WalletHello(
        walletName: 'Vizor',
        network: Network.main,
        multiRecipient: true,
        nu63: true,
        queries: true,
        maxPayments: 0,
        swaps: true,
        handoffReturn: false,
      );
    }
    notifyListeners();
  }

  @override
  bool get canConfirm => phase == Phase.confirming && sent;
  @override
  bool get canReject => phase == Phase.confirming;
  @override
  Future<void> confirmCodes() async => confirms++;
  @override
  void cancelPairing() => cancels++;
  @override
  Future<void> rejectCodes() async => rejects++;
}

void main() {
  setUpAll(realFonts);

  Future<_Steps> home(WidgetTester t, Size size, double scale) async {
    t.view.physicalSize = size;
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final c = _Steps();
    final book = BillBook(storage: InMemoryBillStorage(), secrets: InMemorySecretStore());
    await t.runAsync(book.load);
    c.step(Phase.offering);
    await t.pumpWidget(MaterialApp(
      theme: splitzLight(),
      builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)), child: child!),
      home: Home(
          controller: c,
          book: book,
          handoff: WalletHandoff(platform: HandoffPlatform.android, registry: const [vizorHere])),
    ));
    await t.pumpAndSettle();
    return c;
  }

  const pollFailed = 'Could not reach the mailbox. Try again. (get: timed out)';
  final match = find.byKey(const Key('codesMatch'));

  /// The part of the button [f] a tap can reach: not under the actions at
  /// the foot, or off the screen. Null when there is none.
  Rect? reach(WidgetTester t, Finder f) {
    if (f.evaluate().isEmpty) return null;
    final list = t.getRect(find.byType(ListView));
    final r = t.getRect(f).intersect(list);
    return r.width > 0 && r.height > 0 ? r : null;
  }

  // What the screen showed when a tap was aimed, and the button it was aimed
  // at: a failed poll shows a notice above, which goes when a later one
  // reaches the mailbox (ConnectController.poll).
  final aims = <(String, void Function(_Steps), Finder)>[
    ('Vizor, under a notice', (c) => c.step(Phase.offering, error: pollFailed),
        find.widgetWithText(FilledButton, 'Vizor')),
    ('Vizor', (c) => c.step(Phase.offering), find.widgetWithText(FilledButton, 'Vizor')),
    ('Cancel', (c) => c.step(Phase.offering), find.widgetWithText(TextButton, 'Cancel')),
    ('Cancel of a hand-off', (c) => c.step(Phase.offering, to: vizorHere), find.byKey(const Key('handoffCancel'))),
    ('They are different', (c) => c.step(Phase.confirming), find.byKey(const Key('codesDiffer'))),
  ];

  // Where the button that confirms the codes stands on a button a tap was
  // aimed at. Kept as it is measured, so a layout that adds one is seen.
  final stands = {
    'Vizor, under a notice': {(390, 1.0), (412, 1.0), (360, 1.0), (390, 2.0), (412, 2.0)},
    'They are different': {(390, 1.0), (412, 1.0), (360, 1.0), (390, 2.0), (412, 2.0)},
  };

  for (final size in const [Size(390, 844), Size(412, 915), Size(360, 640)]) {
    for (final scale in const [1.0, 2.0]) {
      testWidgets(
          'a tap aimed at what stood there before never confirms the codes: '
          '${size.width.toInt()}x${size.height.toInt()}, text x$scale', (t) async {
        final c = await home(t, size, scale);
        final found = <String>{};
        for (final (aim, show, button) in aims) {
          for (final after in [null, 'A message could not be read.']) {
            show(c);
            await t.pump();
            await t.pump(handoffHintDelay);
            final aimed = reach(t, button);
            // Message 2 is stored: the codes can be compared.
            c.step(Phase.confirming, sent: true, error: after);
            await t.pump();
            final here = reach(t, match);
            if (aimed == null || here == null) continue;
            final both = here.intersect(aimed);
            if (both.width <= 0 || both.height <= 0) continue;
            found.add(aim);
            await t.tapAt(both.center);
            await t.pump();
            expect(c.confirms, 0, reason: '$aim, then $after');
          }
        }
        expect(found, {
          for (final e in stands.entries)
            if (e.value.contains((size.width.toInt(), scale))) e.key,
        });
      });
    }
  }

  Future<void> ready(WidgetTester t, _Steps c) async {
    c.step(Phase.confirming);
    await t.pump();
    c.step(Phase.confirming, sent: true);
    await t.pump();
    await t.pump(); // the wait counts from this frame, and ends past its length
  }

  bool live(WidgetTester t) => t.widget<FilledButton>(match).onPressed != null;

  testWidgets('it takes a tap once it has been live for ConsentButton.armsAfter; '
      '"They are different" at once', (t) async {
    final c = await home(t, const Size(390, 844), 1);
    await ready(t, c);
    await t.tap(find.byKey(const Key('codesDiffer')));
    expect(c.rejects, 1);
    await t.pump(ConsentButton.armsAfter - const Duration(milliseconds: 50));
    expect(live(t), isFalse);
    await t.pump(const Duration(milliseconds: 100));
    await t.pump();
    expect(live(t), isTrue);
    await t.tap(match);
    expect(c.confirms, 1);
  });

  testWidgets('the wait starts again after a dialog, and after the app was behind another', (t) async {
    final c = await home(t, const Size(390, 844), 1);
    await ready(t, c);
    await t.pump(ConsentButton.armsAfter + const Duration(milliseconds: 50));
    await t.pump();
    expect(live(t), isTrue);
    c.unaskedApproval = true;
    c.step(Phase.confirming, sent: true);
    await t.pumpAndSettle();
    expect(live(t), isFalse, reason: 'covered');
    await t.tap(find.byKey(const Key('unaskedOk')));
    await t.pump();
    await t.pump(const Duration(milliseconds: 300));
    expect(live(t), isFalse, reason: 'just uncovered');
    await t.pumpAndSettle();
    expect(live(t), isTrue);
    for (final s in [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]) {
      t.binding.handleAppLifecycleStateChanged(s);
    }
    await t.pump();
    expect(live(t), isFalse, reason: 'just back in front');
    await t.pump();
    await t.pump(ConsentButton.armsAfter + const Duration(milliseconds: 50));
    await t.pump();
    expect(live(t), isTrue);
  });
}
