// On a simulator or emulator: create a USD bill on screen, priced from the
// live-price snapshot, record two expenses, and settle what I owe two people
// in one request through the real core, the device's keychain, the encrypted
// bill store and the mailbox on the development machine, then confirm both
// payments as the bill's creator until the bill reads even. The test plays the
// wallet (test/test_wallet.dart); the price sources answer with their
// captured answers (test/fake_prices.dart).
//
//   (cd ../../zeconnect/mailbox && cargo run --bin zeconnect-mailbox -- 0.0.0.0:8787)
//   (cd ../../zeconnect/mailbox && cargo run --bin zeconnect-ohttp-relay -- \
//      0.0.0.0:8788 http://127.0.0.1:8787/.well-known/ohttp-gateway)
//   flutter test integration_test/bill_settle_test.dart -d <device> \
//     --dart-define=SPLITZ_KEYS_HASH=<keys_hash the mailbox printed>
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:splitz_app/main.dart';
import 'package:splitz_app/src/bills/bill_book.dart';
import 'package:splitz_app/src/bills/prices.dart';
import 'package:splitz_app/src/connect/controller.dart';
import 'package:splitz_app/src/ffi/zeconnect_ffi.dart';

import '../test/fake_prices.dart';
import '../test/fixtures.dart';
import '../test/test_wallet.dart';
import 'pair_settle_test.dart'
    show enterShown, pumpUntil, tapShown, tapWhenEnabled, textOf, unixNow, waitForMailbox;

/// Pairs, opens a USD bill on screen where I owe Bob and Cat, and returns
/// the wallet, the book and the bill id, on the bill's screen. The wallet
/// declares `queries` when [queries] is set, and `maxPayments` when
/// [maxPayments] is 2 or more. With [dan], Dan (Orchard UA) is on the bill
/// too and paid 10.00 for himself and Ann. [last] receives the controller.
Future<(TestWallet, BillBook, String)> owingTwo(
  WidgetTester t, {
  bool queries = false,
  int maxPayments = 0,
  bool dan = false,
  void Function(ConnectController)? last,
}) async {
  final store = SecureSessionStore();
  await store.delete();
  final controller = buildController();
  final prices = LivePrices(get: CapturedPrices().get);
  final book = await buildBillBook(prices: prices);
  last?.call(controller);
  await start(controller, book);
  await prices.refresh();
  await t.pumpWidget(SplitzApp(controller: controller, book: book));

  // Pair.
  await t.tap(find.byKey(const Key('pair')));
  await pumpUntil(t, find.byKey(const Key('offerText')));
  final wallet = TestWallet(
    multi: true,
    now: unixNow,
    queries: queries,
    maxPayments: maxPayments,
  );
  await wallet.pair(
    textOf(t, const Key('offerText')),
    () => t.pump(const Duration(milliseconds: 200)),
  );
  await pumpUntil(t, find.byKey(const Key('confirmCode')));
  await tapWhenEnabled(t, find.byKey(const Key('codesMatch')));
  await pumpUntil(t, find.byKey(const Key('walletName')));

  final id = await openOwingBill(t, book, dan: dan);
  return (wallet, book, id);
}

/// From the home screen of a paired app: a new USD bill where Bob ([bob])
/// paid 10.00 for Ann, Bob and Cat and Cat ([cat]) paid 10.00 for Ann and
/// Cat, so Ann owes both; with [dan], Dan (Orchard UA) paid 10.00 for Ann,
/// Bob and Dan. Returns the bill id, on its Settle up screen.
Future<String> openOwingBill(
  WidgetTester t,
  BillBook book, {
  String bob = orchardUa2,
  String cat = sapling4,
  bool dan = false,
}) async {
  final name = 'Trip ${DateTime.now().microsecondsSinceEpoch}';
  await tapShown(t, find.byKey(const Key('newBill')));
  await t.pumpAndSettle();
  await enterShown(t, find.byKey(const Key('billName')), name);
  await enterShown(t, find.byKey(const Key('myName')), 'Ann');
  await enterShown(t, find.byKey(const Key('billCurrency')), 'USD');
  await enterShown(t, find.byKey(const Key('personName0')), 'Bob');
  await enterShown(t, find.byKey(const Key('personAddress0')), bob);
  await tapShown(t, find.byKey(const Key('addPerson')));
  await t.pump();
  await enterShown(t, find.byKey(const Key('personName1')), 'Cat');
  await enterShown(t, find.byKey(const Key('personAddress1')), cat);
  if (dan) {
    await tapShown(t, find.byKey(const Key('addPerson')));
    await t.pump();
    await enterShown(t, find.byKey(const Key('personName2')), 'Dan');
    await enterShown(t, find.byKey(const Key('personAddress2')), orchardUa3);
  }
  await tapShown(t, find.byKey(const Key('createBill')));
  final tile = find.text(name);
  await pumpUntil(t, tile, scroll: true);
  await t.pumpAndSettle();
  await tapShown(t, tile);
  await t.pumpAndSettle();
  final id = book.bills.firstWhere((b) => b.bill.name == name).id;

  // Priced from the snapshot: Coinbase and Binance agree, Binance's figure.
  await tapShown(t, find.byKey(const Key('openSettle')));
  await t.pumpAndSettle();
  expect(textOf(t, const Key('rate')), 'Rate: 1 ZEC = 1391.88 USD');
  await t.pageBack();
  await t.pumpAndSettle();

  // Opens Add expense from the bill and picks who paid.
  Future<void> paidBy(String who) async {
    await tapShown(t, find.byKey(const Key('openAddExpense')));
    await t.pumpAndSettle();
    await tapShown(t, find.byKey(Key('paidBy-$who')));
    await t.pumpAndSettle();
  }

  // Bob paid 10.00 for all three.
  await paidBy('bob');
  await enterShown(t, find.byKey(const Key('expenseAmount')), '10');
  await tapShown(t, find.byKey(const Key('addExpense')));
  for (var i = 0; i < 300 && book.view(id)!.bill.expenses.isEmpty; i++) {
    await t.pump(const Duration(milliseconds: 100));
  }
  expect(book.view(id)!.bill.expenses.length, 1);

  // Cat paid 10.00 for Ann and Cat.
  await paidBy('cat');
  await enterShown(t, find.byKey(const Key('expenseAmount')), '10');
  await tapShown(t, find.byKey(const Key('among-bob')));
  await t.pump();
  await t.ensureVisible(find.byKey(const Key('addExpense')));
  await t.pumpAndSettle();
  await tapShown(t, find.byKey(const Key('addExpense')));
  for (var i = 0; i < 300 && book.view(id)!.bill.expenses.length < 2; i++) {
    await t.pump(const Duration(milliseconds: 100));
  }
  expect(book.view(id)!.bill.expenses.length, 2);

  if (dan) {
    // Dan paid 10.00 for Ann, Bob and Dan: Ann then owes Bob, Cat and Dan.
    await paidBy('dan');
    await enterShown(t, find.byKey(const Key('expenseAmount')), '10');
    await tapShown(t, find.byKey(const Key('among-cat')));
    await t.pump();
    await t.ensureVisible(find.byKey(const Key('addExpense')));
    await t.pumpAndSettle();
    await tapShown(t, find.byKey(const Key('addExpense')));
    for (var i = 0; i < 300 && book.view(id)!.bill.expenses.length < 3; i++) {
      await t.pump(const Duration(milliseconds: 100));
    }
    expect(book.view(id)!.bill.expenses.length, 3);
  }
  await t.pumpAndSettle();
  await tapShown(t, find.byKey(const Key('openSettle')));
  await t.pumpAndSettle();
  return id;
}

/// Sends the settle-up from the bill's screen and returns the request the
/// wallet received, checked against what splitz_host said I owe.
Future<EventPaymentRequest> settleFromScreen(
  WidgetTester t,
  TestWallet wallet,
  BillBook book,
  String id,
) async {
  final owed = {
    for (final p in book.view(id)!.owed!.request.payments)
      p.address: p.zatoshi,
  };
  expect(owed.keys.toSet(), {orchardUa2, sapling4});
  await t.scrollUntilVisible(
    find.byKey(const Key('settleUp')),
    200,
    scrollable: find.byType(Scrollable).first,
  );
  expect(textOf(t, const Key('pricedAt')), 'Priced at 1 ZEC = 1391.88 USD');
  expect(find.byKey(const Key('toPay0')), findsOneWidget);
  expect(find.byKey(const Key('toPay1')), findsOneWidget);
  await tapShown(t, find.byKey(const Key('settleUp')));
  await pumpUntil(t, find.byKey(const Key('settleWaiting')), scroll: true);

  final req = await wallet.nextRequest();
  expect({for (final p in req.payments) p.address: p.amountZat}, owed);
  expect(book.view(id)!.payments, isEmpty, reason: 'nothing recorded on send');
  await expectCodeShown(t, wallet, req);
  return req;
}

/// The bill shows the request code the wallet computes for [req] (CONNECT
/// §6.2.1), and what the code does not show.
Future<void> expectCodeShown(
  WidgetTester t,
  TestWallet wallet,
  EventPaymentRequest req,
) async {
  await pumpUntil(t, find.byKey(const Key('requestCode')), scroll: true);
  expect(
    textOf(t, const Key('requestCode')),
    'If your wallet shows a code for this request, it is '
    '${wallet.requestCode(req.requestId)}.',
  );
  expect(
    textOf(t, const Key('requestCodeCaveat')),
    'The code only matches the two screens; check the amounts in your wallet.',
  );
}

/// From Settle up back past the bill to the home screen, then disconnects.
Future<void> disconnect(WidgetTester t) async {
  await t.pageBack();
  await t.pumpAndSettle();
  await t.pageBack();
  await t.pumpAndSettle();
  await tapShown(t, find.byKey(const Key('disconnect')));
  await pumpUntil(t, find.byKey(const Key('pair')));
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(waitForMailbox);

  testWidgets('a USD bill where I owe two people settles in one request and reaches zero', (
    t,
  ) async {
    final (wallet, book, id) = await owingTwo(t);
    final req = await settleFromScreen(t, wallet, book, id);

    final txid = Uint8List.fromList(List.generate(32, (i) => 0x40 + i));
    await wallet.answer(req.requestId, ResultStatus.broadcast, txid: txid);
    await pumpUntil(t, find.byKey(const Key('awaiting1')), scroll: true);
    expect(find.byKey(const Key('settleUp')), findsNothing);
    await t.scrollUntilVisible(
      find.byKey(const Key('payment1')),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    expect(textOf(t, const Key('payment0')), contains(hexOf(txid)));
    expect(textOf(t, const Key('payment0')), contains('USD'));
    expect(textOf(t, const Key('payment0')), contains('unconfirmed'));

    // Bob and Cat were added by hand and hold no key: this device, the
    // bill's creator, confirms each payment, signed (SPEC §14.11).
    for (var left = 2; left > 0; left--) {
      // Above the payments list, where the scroll stopped.
      await t.scrollUntilVisible(
        find.byKey(const Key('confirmFor0')),
        -200,
        scrollable: find.byType(Scrollable).first,
      );
      expect(textOf(t, const Key('confirmFor0')), contains('vouch'));
      await tapShown(t, find.byKey(const Key('confirm0')));
      for (var i = 0; i < 300 && book.view(id)!.toConfirm.length >= left; i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(book.view(id)!.toConfirm.length, left - 1);
    }
    await t.pumpAndSettle();
    expect(find.byKey(const Key('confirm0')), findsNothing);
    expect(textOf(t, const Key('payment0')), isNot(contains('unconfirmed')));
    expect(textOf(t, const Key('payment1')), isNot(contains('unconfirmed')));

    // Settled: everyone even, nobody pays anybody.
    for (final who in [book.me, 'bob', 'cat']) {
      await t.scrollUntilVisible(
        find.byKey(Key('balance-$who')),
        -200,
        scrollable: find.byType(Scrollable).first,
      );
      expect(textOf(t, Key('balance-$who')), endsWith(': even'));
    }
    expect(find.byKey(const Key('plan0')), findsNothing);

    await disconnect(t);
  });

  testWidgets(
    'built, not sent keeps the bill pending until the transaction is entered',
    (t) async {
      final (wallet, book, id) = await owingTwo(t);
      final req = await settleFromScreen(t, wallet, book, id);

      await wallet.answer(req.requestId, ResultStatus.builtUnsent, reason: 'timeout');
      await pumpUntil(t, find.byKey(const Key('settleBuiltUnsent')), scroll: true);
      expect(
        textOf(t, const Key('settleBuiltUnsent')),
        contains('may still go through; check your wallet'),
      );
      expect(find.byKey(const Key('settleUp')), findsNothing);
      expect(find.byKey(const Key('clearInterrupted')), findsNothing);
      expect(book.view(id)!.pending, isNotNull);

      final txid = Uint8List.fromList(List.generate(32, (i) => 0x60 + i));
      await enterShown(t, find.byKey(const Key('txidInput')), hexOf(txid));
      await tapShown(t, find.byKey(const Key('recordTxid')));
      await pumpUntil(t, find.byKey(const Key('awaiting1')), scroll: true);
      expect(book.view(id)!.pending, isNull);
      expect(
        book.view(id)!.payments.map((p) => p.reference).toSet(),
        {hexOf(txid)},
      );

      await disconnect(t);
    },
  );

  testWidgets(
    'built, not sent, then "Check with wallet": the wallet says mined and the '
    'payments are recorded under its txid',
    (t) async {
      final (wallet, book, id) = await owingTwo(t, queries: true);
      final req = await settleFromScreen(t, wallet, book, id);
      final txid = Uint8List.fromList(List.generate(32, (i) => 0x70 + i));
      await wallet.answer(req.requestId, ResultStatus.builtUnsent, txid: txid, reason: 'timeout');
      await pumpUntil(t, find.byKey(const Key('settleBuiltUnsent')), scroll: true);
      await pumpUntil(t, find.byKey(const Key('heldTxid')), scroll: true);
      expect(textOf(t, const Key('heldTxid')), 'Transaction ${hexOf(txid)}');
      await tapShown(t, find.byKey(const Key('askWallet')));
      // On open the app asked once already; answer the latest question.
      EventRequestStatusQuery? q;
      for (var i = 0; i < 4; i++) {
        final ev = await wallet.nextEvent();
        if (ev is EventRequestStatusQuery) q = ev;
        if (ev is EventTxStatusQuery) break;
      }
      await wallet.answerRequestStatus(q!, RequestState.mined, txid: txid, height: 1200);
      await pumpUntil(t, find.byKey(const Key('awaiting1')), scroll: true);
      expect(book.view(id)!.pending, isNull);
      expect(
        book.view(id)!.payments.map((p) => p.reference).toSet(),
        {hexOf(txid)},
      );
      expect(find.byKey(const Key('settleBuiltUnsent')), findsNothing);
      await disconnect(t);
    },
  );

  testWidgets(
    'an answer that never reached the bill, then "Check with wallet": the '
    'wallet says declined, the send clears and the debt can be sent again',
    (t) async {
      late ConnectController controller;
      final (wallet, book, id) = await owingTwo(
        t,
        queries: true,
        last: (c) => controller = c,
      );
      final req = await settleFromScreen(t, wallet, book, id);
      controller.onResult = null;
      await wallet.answer(req.requestId, ResultStatus.declined, reason: 'no');
      await pumpUntil(t, find.byKey(const Key('settleInterrupted')), scroll: true);
      controller.onResult = book.onResult;
      expect(find.byKey(const Key('clearInterrupted')), findsNothing);
      await tapShown(t, find.byKey(const Key('askWallet')));
      final q = await wallet.nextRequestStatusQuery();
      expect(q.requestId, req.requestId);
      await wallet.answerRequestStatus(q, RequestState.declined);
      await pumpUntil(t, find.byKey(const Key('settleUp')), scroll: true);
      expect(book.view(id)!.pending, isNull);
      expect(book.view(id)!.payments, isEmpty);
      await tapShown(t, find.byKey(const Key('settleUp')));
      expect((await wallet.nextRequest()).payments.length, 2);
      await disconnect(t);
    },
  );

  testWidgets(
    'three payees and a wallet that takes two: paid in two requests, the '
    'second sent once the first is broadcast, each with its code',
    (t) async {
      final (wallet, book, id) = await owingTwo(t, maxPayments: 2, dan: true);
      final v = book.view(id)!;
      final names = v.requests;
      expect([for (final g in names) g.length], [2, 1]);
      await t.scrollUntilVisible(
        find.byKey(const Key('settleUp')),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      expect(
        textOf(t, const Key('splitReview')),
        'Paid in 2 requests: this one pays ${names[0].join(', ')}.',
      );
      await tapShown(t, find.byKey(const Key('settleUp')));
      final first = await wallet.nextRequest();
      expect(first.payments.length, 2);
      await pumpUntil(t, find.byKey(const Key('splitProgress')), scroll: true);
      expect(
        textOf(t, const Key('splitProgress')),
        'Request 1 of 2: pays ${names[0].join(', ')}.',
      );
      await expectCodeShown(t, wallet, first);

      await wallet.answer(
        first.requestId,
        ResultStatus.broadcast,
        txid: Uint8List.fromList(List.generate(32, (i) => 0x20 + i)),
      );
      final second = await wallet.nextRequest();
      expect(second.payments.length, 1);
      await pumpUntil(
        t,
        find.text('Request 2 of 2: pays ${names[1].single}.'),
        scroll: true,
      );
      await expectCodeShown(t, wallet, second);
      await wallet.answer(
        second.requestId,
        ResultStatus.broadcast,
        txid: Uint8List.fromList(List.generate(32, (i) => 0x90 + i)),
      );
      await pumpUntil(t, find.byKey(const Key('awaiting2')), scroll: true);
      expect(book.view(id)!.pending, isNull);
      expect(book.view(id)!.payments.length, 3);
      expect(find.byKey(const Key('settleUp')), findsNothing);
      await disconnect(t);
    },
  );
}
