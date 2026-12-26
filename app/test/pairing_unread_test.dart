// A held swap or settle-up, before the saved pairing is read and when it
// cannot be read: nothing says yet that the pairing it went out over is
// gone, so the person cannot clear it on that ground (docs/APP.md §9
// step 2). Over the real core and mailbox.
import 'dart:io' show HttpOverrides;
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show PlatformException;
import 'package:flutter_test/flutter_test.dart';
import 'package:splitz_app/src/bills/bill_book.dart';
import 'package:splitz_app/src/connect/controller.dart';
import 'package:splitz_app/src/connect/mailbox.dart';
import 'package:splitz_app/src/connect/native.dart';
import 'package:splitz_app/src/ffi/zeconnect_ffi.dart';
import 'package:splitz_app/ui/settle.dart' show SettleScreen;
import 'package:splitz_core/splitz_core.dart' as protocol;
import 'package:splitz_host/splitz_host.dart' show InMemoryBillStorage, InMemorySecretStore;

import 'bill_ui_test.dart' show settle, tall, textOf;
import 'fixtures.dart';
import 'local_mailbox.dart';
import 'swap_test.dart' show annOwesBob, refusal, usdcBase;
import 'test_wallet.dart';

const port = int.fromEnvironment('SPLITZ_PAIRING_UNREAD_PORT', defaultValue: 18904);
const deposit = 't1ZGyMmS4GN1CmUixCXrKgpfB7RuUDGsrRe';
const now = 1800000000;
const notRead = 'Splitz has not read its saved wallet connection yet, so it '
    'cannot say whether your wallet can still answer for this swap.';

/// A store whose reads fail while [broken].
class _Store extends MemorySessionStore {
  bool broken = false;
  @override
  Future<StoredSession?> load() async {
    if (broken) throw PlatformException(code: '-25308', message: 'interaction not allowed');
    return super.load();
  }
}

void main() {
  setUpAll(loadConnectLibrary);
  setUp(() => HttpOverrides.global = null);
  late LocalMailbox server;
  setUpAll(() async => server =
      await startLocalMailbox(const String.fromEnvironment('SPLITZ_MAILBOX_BIN'), port));
  tearDownAll(() => server.kill());

  ConnectController controller(_Store store) => ConnectController(
      route: server.route, store: store, mailbox: Mailbox(server.route),
      clock: () => now, pollEvery: const Duration(hours: 1));

  Future<TestWallet> pair(ConnectController c) async {
    await c.startPairing();
    final w = TestWallet(multi: true, now: () => now, network: Network.main, swaps: true, queries: true);
    await w.pair(c.offerText!, () => c.poll());
    await c.confirmCodes();
    return w;
  }

  /// Ann's bill with a swap to Bob, or a settle-up, at the wallet, and the
  /// app stopped since: a fresh book over what it stored.
  Future<(BillBook, String, _Store, TestWallet, Uint8List)> stopped({bool swap = true}) async {
    final storage = InMemoryBillStorage();
    final secrets = InMemorySecretStore();
    final store = _Store();
    final (book, id) = await annOwesBob(
        storage: storage, secrets: secrets,
        bob: swap
            ? usdcBase
            : const protocol.Payout(type: 'zec', address: mainOrchardUa4));
    final c = controller(store);
    book.attach(c);
    await c.open();
    final w = await pair(c);
    final Uint8List request;
    if (swap) {
      expect(await book.swapThroughWallet(billId: id, to: 'bob', connect: c), isNull);
      request = (await w.nextSwapRequest()).requestId;
    } else {
      await book.close(id);
      expect(await book.settleUp(id, c, reviewedUri: book.view(id)!.owed!.uri), isNull);
      request = (await w.nextRequest()).requestId;
    }
    c.dispose();
    final again = BillBook(storage: storage, secrets: secrets, network: Network.main);
    await again.load();
    return (again, id, store, w, request);
  }

  Future<void> polls(ConnectController c) async {
    for (var i = 0; i < 30; i++) {
      await c.poll();
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
  }

  test('a swap is not cleared before the saved pairing is read; the wallet\'s answer is then recorded', () async {
    final (book, id, store, w, request) = await stopped();
    expect(book.swapSendClearable(id), isFalse, reason: 'no controller yet');
    final c = controller(store);
    book.attach(c);
    expect((c.pairingKnown, book.pairingUnread(id), book.swapSendClearable(id)), (false, true, false));
    expect(await refusal(() => book.clearSwapSend(id)), notRead);
    expect(await book.checkSwapWithWallet(id, c), notRead);
    expect(book.swapSendHeld(id), isTrue);
    await c.open();
    expect((c.pairingKnown, book.pairingUnread(id), book.swapSendClearable(id)), (true, false, false));
    await w.answerSwap(request, ResultStatus.broadcast,
        txid: Uint8List.fromList(List.filled(32, 7)), provider: 'p', depositAddress: deposit, reference: 'r');
    await polls(c);
    expect(book.view(id)!.payments.single.method, 'swap');
    expect(book.swapSendHeld(id), isFalse);
    c.dispose();
  });

  test('a saved pairing that cannot be read is not one that is gone; it is read on the next start, '
      'or a new pairing takes its place and the swap may be cleared', () async {
    for (final repaired in [true, false]) {
      final (book, id, store, _, _) = await stopped();
      store.broken = true;
      var c = controller(store);
      book.attach(c);
      await c.open();
      expect((c.opened, c.pairingKnown, c.sessionId), (true, false, null));
      expect(book.swapSendClearable(id), isFalse);
      expect(await refusal(() => book.clearSwapSend(id)), pairingUnreadWords(c));
      expect(pairingUnreadWords(c), startsWith('Splitz could not open its saved wallet connection'));
      if (repaired) {
        c.dispose();
        store.broken = false;
        c = controller(store);
        book.attach(c);
        await c.open();
        expect(c.sessionId, book.swapSendOf(id)!.session);
        expect(book.swapSendClearable(id), isFalse, reason: 'its wallet can still answer');
      } else {
        await pair(c);
        expect(book.swapSendClearable(id), isTrue, reason: 'the pairing was replaced');
        await c.disconnect();
        expect((c.pairingKnown, book.swapSendClearable(id)), (true, true));
        await book.clearSwapSend(id);
        expect(book.swapSendHeld(id), isFalse);
      }
      c.dispose();
    }
  });

  test('a store read as empty, and a pairing the person ended: gone, and the swap may be cleared', () async {
    for (final ended in [true, false]) {
      final (book, id, store, _, _) = await stopped();
      if (ended) {
        final c = controller(store);
        await c.open();
        await c.disconnect();
        c.dispose();
      } else {
        store.encoded = null;
      }
      final c = controller(store);
      book.attach(c);
      expect(book.swapSendClearable(id), isFalse, reason: 'not read yet');
      await c.open();
      expect((c.pairingKnown, c.sessionId), (true, null));
      expect(book.swapSendClearable(id), isTrue, reason: 'ended: $ended');
      await book.clearSwapSend(id);
      expect(book.view(id)!.swapsToPay.single.minor, 1000);
      c.dispose();
    }
  });

  test('a pairing on a network this build refuses is still held, not gone', () async {
    final (book, id, store, _, _) = await stopped();
    final c = ConnectController(
        route: server.route, store: store, mailbox: Mailbox(server.route),
        clock: () => now, pollEvery: const Duration(hours: 1), onlyNetwork: Network.test);
    book.attach(c);
    await c.open();
    expect((c.phase, c.pairingKnown), (Phase.unpaired, false));
    expect(book.swapSendClearable(id), isFalse);
    c.dispose();
  });

  test('a ZEC settle-up is cleared neither before the pairing is read, nor when it cannot be, nor '
      'once it is gone', () async {
    final (book, id, store, _, _) = await stopped(swap: false);
    final c = controller(store);
    book.attach(c);
    Future<void> kept(String when, SendStatus status, ConnectController c) async {
      expect(book.statusOf(id, c), status, reason: when);
      expect((book.clearable(id), book.neverSent(id)), (false, false), reason: when);
      expect(await refusal(() => book.clearInterrupted(id, c)), isNotNull, reason: when);
      expect(book.view(id)!.pending, isNotNull, reason: when);
    }

    await kept('unread', SendStatus.waiting, c);
    store.broken = true;
    await c.open();
    await kept('unreadable', SendStatus.interrupted, c);
    c.dispose();
    store
      ..broken = false
      ..encoded = null;
    final gone = controller(store);
    book.attach(gone);
    await gone.open();
    await kept('gone', SendStatus.interrupted, gone);
    gone.dispose();
  });

  testWidgets('the settle screen says the pairing is unread, or cannot be read, and offers no clearing', (t) async {
    tall(t);
    final (book, id, store, _, _) = (await t.runAsync(stopped))!;
    store.broken = true;
    final c = controller(store);
    book.attach(c);
    await t.pumpWidget(MaterialApp(home: SettleScreen(book: book, controller: c, billId: id)));
    await settle(t);
    expect(textOf(t, const Key('swapHeldUnread')), notRead);
    expect(find.byKey(const Key('swapHeldClear')), findsNothing);
    await t.runAsync(c.restore);
    await settle(t);
    expect(textOf(t, const Key('swapHeldUnread')), pairingUnreadWords(c));
    expect(find.byKey(const Key('swapHeldClear')), findsNothing);
    store.broken = false;
    final c2 = controller(store..encoded = null);
    book.attach(c2);
    await t.runAsync(c2.restore);
    await t.pumpWidget(MaterialApp(
        home: SettleScreen(key: const Key('again'), book: book, controller: c2, billId: id)));
    await settle(t);
    expect(find.byKey(const Key('swapHeldUnread')), findsNothing);
    expect(find.byKey(const Key('swapHeldClear')), findsOneWidget);
    await t.pumpWidget(const SizedBox());
    c.dispose();
    c2.dispose();
  });
}
