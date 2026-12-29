// On a simulator or emulator: the app's screens pair with a wallet and
// settle two payees in one request, through the real core, the device's
// secure storage and the mailbox on the development machine. The test plays
// the wallet with the same binding (test/test_wallet.dart).
//
// Debug build, against a mailbox and its Oblivious HTTP relay on the
// development machine:
//
//   (cd ../../zeconnect/mailbox && cargo run --bin zeconnect-mailbox -- 0.0.0.0:8787)
//   (cd ../../zeconnect/mailbox && cargo run --bin zeconnect-ohttp-relay -- \
//      0.0.0.0:8788 http://127.0.0.1:8787/.well-known/ohttp-gateway)
//   flutter test integration_test/pair_settle_test.dart -d <device> \
//     --dart-define=SPLITZ_KEYS_HASH=<keys_hash the mailbox printed>
//
// Profile build, over Tor against an https mailbox and relay (the native
// library built with PROFILE=release for the device's ABI):
//
//   flutter drive --profile -d <device> \
//     --driver=test_driver/integration_test.dart \
//     --target=integration_test/pair_settle_test.dart \
//     --dart-define=SPLITZ_RELAY=https://<mailbox host>:8443 \
//     --dart-define=SPLITZ_OHTTP_RELAY=https://<relay host>:8443/ \
//     --dart-define=SPLITZ_KEYS_HASH=<keys_hash the mailbox printed>

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:splitz_app/main.dart';
import 'package:splitz_app/src/connect/controller.dart';
import 'package:splitz_app/src/connect/mailbox.dart';
import 'package:splitz_app/src/connect/native.dart';
import 'package:splitz_app/src/ffi/zeconnect_ffi.dart';

import '../test/fixtures.dart';
import '../test/paid_by.dart';
import '../test/test_wallet.dart';

int unixNow() => DateTime.now().millisecondsSinceEpoch ~/ 1000;

/// Pumps until [f] is built. With [scroll], each miss also drags the page
/// up a little: a list builds only what is near the screen, so a widget
/// below it never appears by pumping alone.
/// Brings [f] on screen and returns once it can be hit, with no frame left
/// to run before the caller acts on it. A frame can move the target after
/// it was scrolled into view: on a device the keyboard's insets arrive
/// late and shrink the list, so the target is checked after the last frame
/// and scrolled to again while it cannot be hit. A target already built
/// is moved by its own scrollable (a sheet's, not the page's).
Future<void> showOnScreen(WidgetTester t, Finder f) async {
  for (var i = 0; i < 5; i++) {
    if (f.evaluate().isNotEmpty) {
      await t.ensureVisible(f);
    } else {
      // A list scrolled down (to a chip below, say) builds nothing above
      // its viewport, so a target there is found only by scrolling back.
      final list = find.byType(Scrollable).first;
      try {
        await t.scrollUntilVisible(f, 150, scrollable: list);
      } on StateError {
        await t.scrollUntilVisible(f, -150, scrollable: list);
      }
    }
    await t.pumpAndSettle();
    if (f.hitTestable().evaluate().isNotEmpty) return;
    await t.pump(const Duration(milliseconds: 300));
  }
  fail('${f.describeMatch(Plurality.one)} stayed off screen after five scrolls');
}

/// Whether screenshot holds run: `--dart-define=SPLITZ_SHOTS=true` keeps a
/// screen still after its `SHOT <name>` line long enough to capture it.
/// Without it a run prints the line and goes on.
const holdShots = bool.fromEnvironment('SPLITZ_SHOTS');

/// A step that takes at least this long prints `SLOW <ms> ms <step>`, so a
/// run's log shows where its time went.
const slowMs = 400;

/// Runs [step] and prints it when it took [slowMs] or more of wall time.
Future<T> timed<T>(String what, Future<T> Function() step) async {
  final w = Stopwatch()..start();
  try {
    return await step();
  } finally {
    // ignore: avoid_print
    if (w.elapsedMilliseconds >= slowMs) print('SLOW ${w.elapsedMilliseconds} ms $what');
  }
}

/// Hides the keyboard, brings [f] on screen, and taps it. A disabled
/// button fails: the tap would be dropped without a trace.
Future<void> tapShown(WidgetTester t, Finder f) =>
    timed('tap ${f.describeMatch(Plurality.one)}', () => _tapShown(t, f));

Future<void> _tapShown(WidgetTester t, Finder f) async {
  FocusManager.instance.primaryFocus?.unfocus();
  await t.pumpAndSettle();
  await showOnScreen(t, f);
  final w = t.widget(f);
  if (w is ButtonStyleButton && !w.enabled) {
    fail('${f.describeMatch(Plurality.one)} is disabled');
  }
  await t.tap(f);
}

/// On a bill's screen: "Add someone" named [name], then how they are paid
/// in the payout dialog, or Cancel for no way to be paid when [paid] is null.
Future<void> addSomeoneShown(WidgetTester t, String name, PaidBy? paid) async {
  await tapShown(t, find.byKey(const Key('addSomeone')));
  await pumpUntil(t, find.byKey(const Key('someoneName')));
  await enterShown(t, find.byKey(const Key('someoneName')), name);
  await tapShown(t, find.byKey(const Key('someoneAdd')));
  await pumpUntil(t, find.byKey(const Key('saveAddress')));
  switch (paid) {
    case null:
      await tapShown(t, find.text('Cancel'));
    case PaidZec(:final address, :final public):
      await enterShown(t, find.byKey(const Key('editAddress')), address);
      if (public) await tapShown(t, find.byKey(const Key('usePublic')));
      await tapShown(t, find.byKey(const Key('saveAddress')));
    case PaidUsdc(:final chainLabel, :final address):
      await tapShown(t, find.byKey(const Key('payKind-usdc')));
      await pumpUntil(t, find.byKey(const Key('payChain')));
      await tapShown(t, find.byKey(const Key('payChain')));
      await t.pumpAndSettle();
      await t.tap(find.text(chainLabel).last);
      await t.pumpAndSettle();
      await enterShown(t, find.byKey(const Key('payUsdc')), address);
      await tapShown(t, find.byKey(const Key('saveAddress')));
    case PaidCash():
      await tapShown(t, find.byKey(const Key('payKind-cash')));
      await t.pumpAndSettle();
      await tapShown(t, find.byKey(const Key('saveAddress')));
  }
  await pumpUntil(t, find.byKey(const Key('addSomeone')));
  await t.pumpAndSettle();
}

/// Closes the open bill from its menu, as its creator does before anyone
/// pays (SPEC §10.9): Settle up is enabled only on a closed bill.
Future<void> closeShown(WidgetTester t) async {
  await tapShown(t, find.byKey(const Key('billMenu')));
  await t.pumpAndSettle();
  await tapShown(t, find.byKey(const Key('closeBill')));
  await t.pumpAndSettle();
}

/// Taps the app bar's back arrow.
Future<void> backShown(WidgetTester t) async {
  await tapShown(t, find.byType(BackButton));
  await t.pumpAndSettle();
}

/// Waits up to [seconds] for the button [f] to be enabled, then taps it.
/// "The codes match" is enabled only once message 2 is at the mailbox,
/// which over Tor can come seconds after the code is shown.
Future<void> tapWhenEnabled(WidgetTester t, Finder f, {int seconds = 60}) async {
  for (var i = 0; i < seconds * 10; i++) {
    final w = f.evaluate().isEmpty ? null : t.widget(f);
    if (w is ButtonStyleButton && w.enabled) break;
    await t.pump(const Duration(milliseconds: 100));
  }
  await tapShown(t, f);
}

/// Brings the field [f] on screen and types [text] into it.
/// The field focused before is let go first: its keyboard shrinks the list,
/// and while focused it scrolls itself back into view. In a profile build
/// the test's text input is not attached and typing goes to the device
/// keyboard, so the field's controller is set instead when the text did
/// not arrive; the screen reads the same controller either way.
/// The controller is taken before typing: the keyboard's insets arrive over
/// several frames, and a list can lay out at no height mid-way and build
/// none of its children, so the field may be gone just after the typing.
Future<void> enterShown(WidgetTester t, Finder f, String text) =>
    timed('type into ${f.describeMatch(Plurality.one)}', () => _enterShown(t, f, text));

Future<void> _enterShown(WidgetTester t, Finder f, String text) async {
  FocusManager.instance.primaryFocus?.unfocus();
  await t.pumpAndSettle();
  await showOnScreen(t, f);
  final c = t.widget<TextField>(f).controller!;
  await t.enterText(f, text);
  if (c.text != text) {
    expect(kDebugMode, isFalse, reason: 'enterText did not reach ${f.describeMatch(Plurality.one)}');
    c.text = text;
    await t.pump();
  }
}

/// Pumps until [f] finds a widget. With [scroll], every two seconds the
/// screen's list is swept from its top to its bottom, so a widget built
/// only while near the viewport is found wherever it appears.
Future<void> pumpUntil(WidgetTester t, Finder f, {int seconds = 30, bool scroll = false}) =>
    timed('wait for ${f.describeMatch(Plurality.one)}',
        () => _pumpUntil(t, f, seconds: seconds, scroll: scroll));

Future<void> _pumpUntil(WidgetTester t, Finder f,
    {int seconds = 30, bool scroll = false}) async {
  for (var i = 0; i < seconds * 10; i++) {
    await t.pump(const Duration(milliseconds: 100));
    if (f.evaluate().isNotEmpty) return;
    final list = find.byType(Scrollable);
    if (scroll && i % 20 == 19 && list.evaluate().isNotEmpty) {
      final s = t
          .stateList<ScrollableState>(list)
          .map((st) => st.position)
          .where((p) => p.axis == Axis.vertical && p.hasContentDimensions)
          .reduce((a, b) => a.maxScrollExtent >= b.maxScrollExtent ? a : b);
      s.jumpTo(s.minScrollExtent);
      await t.pump();
      while (f.evaluate().isEmpty && s.pixels < s.maxScrollExtent) {
        s.jumpTo((s.pixels + 200).clamp(s.minScrollExtent, s.maxScrollExtent));
        await t.pump();
      }
      if (f.evaluate().isNotEmpty) return;
    }
  }
  // What the screen says instead: the home error banner, or a bill's refusal card (settle.dart refusalCard).
  String said(Key k) => find.byKey(k).evaluate().isEmpty ? 'none' : textOf(t, k);
  fail('timed out waiting for $f; error banner: ${said(const Key('error'))}; '
      'bill refusal: ${said(const Key('billRefusal'))}');
}

/// Pumps until [done] holds: for state the screen reaches in steps, read
/// once the last step has run rather than at the first widget it shows.
Future<void> pumpUntilTrue(WidgetTester t, String what, bool Function() done, {int seconds = 30}) =>
    timed('wait until $what', () async {
      for (var i = 0; i < seconds * 10 && !done(); i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(done(), isTrue, reason: 'timed out waiting until $what');
    });

String textOf(WidgetTester t, Key k) {
  final w = t.widget(find.byKey(k));
  return switch (w) {
    Text(:final data) => data!,
    SelectableText(:final data) => data!,
    _ => throw StateError('$w'),
  };
}

/// Waits until the device reaches the mailbox: a sealed GET of an empty
/// slot through the relay answers (CONNECT §3.1). A freshly booted emulator
/// can take a while to route to the host.
Future<void> waitForMailbox() async {
  // The probe seals its request with the native library.
  loadConnectLibrary();
  final route = mailboxRoute();
  for (var i = 0; i < 60; i++) {
    final probe = Mailbox(route);
    try {
      await probe.get(Uint8List(16));
      return;
    } on MailboxException {
      // not reachable yet; anything else is a fault and is thrown
    } finally {
      probe.close();
    }
    await Future<void>.delayed(const Duration(seconds: 1));
  }
  fail('the mailbox at ${route.relay} (relay ${route.ohttpRelay}) did not answer');
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(waitForMailbox);

  testWidgets('pair, confirm, settle two payees, see the wallet answer',
      (t) async {
    final store = SecureSessionStore();
    await store.delete();
    final controller = buildController();
    final book = await buildBillBook();
    await start(controller, book);
    await t.pumpWidget(SplitzApp(controller: controller, book: book));

    await t.tap(find.byKey(const Key('pair')));
    await pumpUntil(t, find.byKey(const Key('connectTitle')));
    final offer = controller.offerText!;
    expect(offer, startsWith('zeconnect1:'));

    final wallet = TestWallet(multi: true, now: unixNow);
    final walletCode = await wallet.pair(offer, () => t.pump(const Duration(milliseconds: 200)));
    await pumpUntil(t, find.byKey(const Key('confirmCode')));
    expect(textOf(t, const Key('confirmCode')), walletCode);

    await tapWhenEnabled(t, find.byKey(const Key('codesMatch')));
    await pumpUntil(t, find.byKey(const Key('walletName')));
    expect(await store.load(), isNotNull, reason: 'session saved in secure storage');

    // A transparent payee nobody chose is refused on screen and nothing is sent.
    await t.scrollUntilVisible(find.byKey(const Key('request')), 200,
        scrollable: find.byType(Scrollable).first);
    await enterShown(t, find.byKey(const Key('address0')), transparent7);
    await enterShown(t, find.byKey(const Key('amount0')), '0.0015');
    await tapShown(t, find.byKey(const Key('request')));
    await pumpUntil(t, find.byKey(const Key('refusal')));
    expect(textOf(t, const Key('refusal')), contains('payments to it are public'));
    expect(controller.requests, isEmpty);

    // Two shielded payees, one request.
    await enterShown(t, find.byKey(const Key('address0')), orchardUa2);
    await tapShown(t, find.byKey(const Key('addPayee')));
    await t.pump();
    await enterShown(t, find.byKey(const Key('address1')), orchardUa4);
    await enterShown(t, find.byKey(const Key('amount1')), '0.0025');
    await tapShown(t, find.byKey(const Key('request')));
    await pumpUntil(t, find.byKey(const Key('state-waiting')), scroll: true);
    // The request went out: the form is back to one empty row.
    expect(find.byKey(const Key('address1')), findsNothing);
    expect(
        t.widget<TextField>(find.byKey(const Key('address0'))).controller!.text,
        isEmpty);

    final req = await wallet.nextRequest();
    expect(req.payments.map((p) => (p.address, p.amountZat)).toList(), [
      (orchardUa2, 150000),
      (orchardUa4, 250000),
    ]);
    final txid = Uint8List.fromList(List.generate(32, (i) => i));
    await wallet.answer(req.requestId, ResultStatus.broadcast, txid: txid);
    await pumpUntil(t, find.byKey(const Key('state-broadcast')), scroll: true);
    expect(find.byKey(const Key('txid')), findsNothing);
    await tapShown(t, find.byKey(Key('request-${hexOf(req.requestId)}')));
    await pumpUntil(t, find.byKey(const Key('txid')));
    expect(textOf(t, const Key('txid')), 'txid ${hexOf(txid)}');
    Navigator.of(t.element(find.byKey(const Key('txid')))).pop();
    await t.pumpAndSettle();

    // A restart over the same keychain and bill storage lists the direct
    // payment again, answered, with its txid.
    final row = find.byKey(Key('request-${hexOf(req.requestId)}'));
    // The first run stops once its saved session has settled: nothing
    // queued in or out, and the same across two reads.
    await t.runAsync(() async {
      for (var i = 0; i < 40; i++) {
        final a = await store.load();
        await Future<void>.delayed(const Duration(milliseconds: 500));
        final b = await store.load();
        if (a != null && b != null && a.inbox.isEmpty && a.outbox.isEmpty &&
            a.encode() == b.encode()) {
          return;
        }
      }
      fail('the saved session did not settle');
    });
    controller.dispose();
    final again = buildController();
    final book2 = await buildBillBook();
    await start(again, book2);
    await t.pumpWidget(SplitzApp(controller: again, book: book2));
    await pumpUntil(t, find.byKey(const Key('walletName')));
    await pumpUntil(t, row, scroll: true);
    expect(again.tracked(req.requestId)!.state, RequestPhase.broadcast);
    expect(again.tracked(req.requestId)!.totalZat, 400000);
    await tapShown(t, row);
    await pumpUntil(t, find.byKey(const Key('txid')));
    expect(textOf(t, const Key('txid')), 'txid ${hexOf(txid)}');
    Navigator.of(t.element(find.byKey(const Key('txid')))).pop();
    await t.pumpAndSettle();

    await tapShown(t, find.byKey(const Key('disconnect')));
    await tapShown(t, find.byKey(const Key('disconnectYes')));
    await pumpUntil(t, find.byKey(const Key('pair')), scroll: true);
    // The record keeps the Revoke frame until it is sent, then is deleted.
    expect(await wallet.nextEvent(), isA<EventRevoked>());
    await t.runAsync(() async {
      for (var i = 0; i < 100 && await store.load() != null; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
    });
    expect(await store.load(), isNull);
    // Unpaired, the direct payment is still listed.
    await pumpUntil(t, row, scroll: true);
    again.dispose();
  });
}
