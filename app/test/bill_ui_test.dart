// The bill screens on the host: create a bill in a currency, price it, record
// expenses, read the balances and what I owe, and confirm a payment made to
// me, as BillBook renders them. No wallet is paired. The payer's and the
// payee's screens are held to §14.2 by splitz_host's own checks.
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:splitz_app/src/bills/bill_book.dart';
import 'package:splitz_app/src/connect/controller.dart';
import 'package:splitz_app/src/ffi/zeconnect_ffi.dart' show MailboxRoute;
import 'package:splitz_app/ui/bills.dart';
import 'package:splitz_app/ui/chrome.dart';
import 'package:splitz_core/host.dart' as splitz;
import 'package:splitz_core/splitz_core.dart' as protocol;
import 'package:splitz_host/splitz_host.dart';

import 'bill_book_test.dart' show AddedPerson, bobIsOwed, seeded, txA;
import 'fixtures.dart';
import 'new_bill_flow.dart';
import 'swap_test.dart' show usdcBase;

String textOf(WidgetTester t, Key k) => (t.widget(find.byKey(k)) as Text).data!;

/// Every string a Text on screen shows.
List<String> visibleText(WidgetTester t) => [
  for (final w in t.widgetList<Text>(find.byType(Text)))
    if (w.data != null) w.data!,
];

ConnectController unpaired() =>
    ConnectController(route: MailboxRoute(relay: 'http://127.0.0.1:1', ohttpRelay: 'http://127.0.0.1:1/', keysHash: Uint8List(32)), store: MemorySessionStore());

Future<void> settle(WidgetTester t) async {
  for (var i = 0; i < 20; i++) {
    await t.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await t.pump();
  }
  await t.pumpAndSettle();
}

/// A screen tall enough that every row of a bill is built.
void tall(WidgetTester t) {
  t.view.physicalSize = const Size(1200, 6000);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
}

/// A book with a send out on every bill, as on a payer's device after the
/// creator reopened the bill elsewhere (BillBook.sendOut is checked on real
/// sends in swap_wallet_test and bill_settle_test).
class _SendOut extends BillBook {
  _SendOut({required super.storage, required super.secrets});
  @override
  bool sendOut(String billId) => true;
}

/// Somebody with a key of their own, who writes what they like.
class SigningPerson extends AddedPerson {
  SigningPerson(super.me, this.sign);
  @override
  final splitz.SignEntry sign;
}

void main() {
  testWidgets('an open bill with a send out still reaches Settle up; with none it does not', (t) async {
    tall(t);
    for (final out in [true, false]) {
      final storage = InMemoryBillStorage();
      final secrets = await t.runAsync(seeded) as SecretStore;
      final book = out ? _SendOut(storage: storage, secrets: secrets) : BillBook(storage: storage, secrets: secrets);
      await t.runAsync(book.load);
      final id = (await t.runAsync(() => book.createBill(
            name: 'Dinner', myName: 'Ann', currency: 'USD', people: [('Bob', orchardUa2)])))!;
      expect(book.view(id)!.closed, isFalse);
      await t.pumpWidget(MaterialApp(
          key: ValueKey(out), home: BillScreen(book: book, controller: unpaired(), billId: id)));
      await settle(t);
      final settleUp = t.widget(find.byKey(const Key('openSettle'))) as SecondaryButton;
      expect(settleUp.onPressed != null, out, reason: out ? 'its recovery is on Settle up' : 'paying waits for the close');
      final addExpense = t.widget(find.byKey(const Key('openAddExpense'))) as FilledButton;
      expect(addExpense.onPressed, isNotNull, reason: 'the bill is open');
    }
  });

  for (final (lang, region) in [('en', 'IN'), ('ja', 'JP'), ('de', 'DE')]) {
    testWidgets('a new bill starts in USD on a $lang-$region phone', (t) async {
      t.platformDispatcher.localeTestValue = Locale(lang, region);
      addTearDown(t.platformDispatcher.clearLocaleTestValue);
      final book = BillBook(
        storage: InMemoryBillStorage(),
        secrets: await t.runAsync(seeded) as SecretStore,
      );
      await t.runAsync(book.load);
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: BillsPanel(book: book, controller: unpaired()),
          ),
        ),
      );
      await t.tap(find.byKey(const Key('newBill')));
      await t.pumpAndSettle();
      expect(
        (t.widget(find.byKey(const Key('billCurrency'))) as TextField)
            .controller!
            .text,
        'USD',
      );
    });
  }

  testWidgets('create a USD bill, price it, add expenses, see what I owe', (
    t,
  ) async {
    tall(t);
    final book = BillBook(
      storage: InMemoryBillStorage(),
      secrets: await t.runAsync(seeded) as SecretStore,
    );
    await t.runAsync(book.load);
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: BillsPanel(book: book, controller: unpaired()),
        ),
      ),
    );

    await t.tap(find.byKey(const Key('newBill')));
    await t.pumpAndSettle();
    expect(
      (t.widget(find.byKey(const Key('billCurrency'))) as TextField)
          .controller!
          .text,
      'USD',
    );
    await newBillOnScreen(
      t,
      name: 'Dinner',
      me: 'Ann',
      people: [
        ('Bob', const PaidZec(orchardUa2)),
        ('Cat', const PaidZec(orchardUa4)),
      ],
    );
    expect(find.text('Dinner'), findsOneWidget);

    await t.tap(find.text('Dinner'));
    await t.pumpAndSettle();
    expect(textOf(t, const Key('billHeadline')), 'No expenses yet');
    expect(textOf(t, const Key('billSummary')), '3 people · 0.00 USD total');
    // Settle up waits for the close (SPEC §10.9).
    bool enabled(String key) =>
        (t.widget(find.byKey(Key(key))) as SecondaryButton).onPressed != null;
    expect(enabled('openSettle'), isFalse);

    Future<void> expense(String who, String amount, {String? leaveOut}) async {
      if (find.byKey(const Key('openAddExpense')).evaluate().isNotEmpty) {
        await t.tap(find.byKey(const Key('openAddExpense')));
        await t.pumpAndSettle();
      }
      await t.tap(find.byKey(Key('paidBy-$who')));
      await t.pumpAndSettle();
      await t.enterText(find.byKey(const Key('expenseAmount')), amount);
      if (leaveOut != null) {
        await t.tap(find.byKey(Key('among-$leaveOut')));
        await t.pump();
      }
      await t.tap(find.byKey(const Key('addExpense')));
      await settle(t);
    }

    // A figure with three decimals is refused on screen; nothing is written.
    await expense('bob', '0.001');
    expect(
      textOf(t, const Key('billRefusal')),
      contains('not an amount in USD'),
    );
    expect(book.view(book.bills.single.id)!.bill.expenses, isEmpty);

    await expense('bob', '10');
    await expense('cat', '10', leaveOut: 'bob');
    final me = book.me;
    var v = book.view(book.bills.single.id)!;
    expect(v.bill.expenses.length, 2);
    // The refused figure kept the form; the next two went back to the bill.
    expect(textOf(t, const Key('expense0')), 'Expense');
    expect(textOf(t, const Key('expensePaidBy0')), 'Bob paid');
    expect(textOf(t, const Key('expenseAmount0')), '10.00 USD');
    expect(textOf(t, const Key('billHeadline')), 'You owe 8.33 USD');
    expect(textOf(t, const Key('billSummary')), '3 people · 20.00 USD total');
    expect(enabled('openSettle'), isFalse);
    await t.tap(find.byKey(const Key('billMenu')));
    await settle(t);
    await t.tap(find.byKey(const Key('closeBill')));
    await settle(t);
    expect(enabled('openSettle'), isTrue);
    expect(
      (t.widget(find.byKey(const Key('openAddExpense'))) as FilledButton).onPressed,
      isNull,
    );
    await t.tap(find.byKey(const Key('openSettle')));
    await t.pumpAndSettle();

    // No live price was read: the bill asks its creator for a rate.
    expect(find.byKey(const Key('rateMissing')), findsOneWidget);
    expect(find.byKey(const Key('useLiveRate')), findsNothing);
    await t.enterText(find.byKey(const Key('rateInput')), '1391.88');
    await t.tap(find.byKey(const Key('setRate')));
    await settle(t);
    expect(find.byKey(const Key('rateMissing')), findsNothing);
    expect(textOf(t, const Key('rate')), 'Rate: 1 ZEC = 1391.88 USD');
    v = book.view(v.id)!;

    // Figures as splitz_core computes them for this identity (bill_book_test).
    expect(textOf(t, Key('balance-$me')), 'Ann owes 8.33 USD');
    expect(textOf(t, const Key('balance-bob')), 'Bob is owed 6.66 USD');
    expect(textOf(t, const Key('balance-cat')), 'Cat is owed 1.67 USD');
    expect(
      {textOf(t, const Key('toPay0')), textOf(t, const Key('toPay1'))},
      {
        '0.0047849 ZEC to ${shortForm(orchardUa2)}',
        '0.00119982 ZEC to ${shortForm(orchardUa4)}',
      },
    );
    expect(textOf(t, const Key('pricedAt')), 'Priced at 1 ZEC = 1391.88 USD');
    expect(
      textOf(t, const Key('rateWarning0')),
      'No live price to compare the rate with.',
    );

    // §14.2 against what the screen shows, by splitz_host's own check.
    const words = {...unpayableWords, replacedAddressWords: replacedWords};
    final shown = visibleText(t);
    expect(
      checkPayerReview(
        obligation: v.owed!,
        folded: v.folded,
        visibleText: shown,
        reasonWords: words,
      ),
      isEmpty,
    );
    // Control: the same screen without its rate line fails that check.
    expect(
      checkPayerReview(
        obligation: v.owed!,
        folded: v.folded,
        visibleText: [
          for (final s in shown)
            if (!s.startsWith('Priced at') && !s.startsWith('Rate:')) s,
        ],
        reasonWords: words,
      ).map((f) => f.rule),
      [ReviewRule.rate],
    );

    // A replaced address is said on the review, and the check still passes.
    await t.runAsync(
      () => book.setAddress(billId: v.id, id: 'bob', address: orchardUa3),
    );
    await settle(t);
    expect(
      textOf(t, const Key('replaced0')),
      'Bob\'s $replacedWords since the bill was opened.',
    );
    final after = book.view(v.id)!;
    expect(
      checkPayerReview(
        obligation: after.owed!,
        folded: after.folded,
        visibleText: visibleText(t),
        reasonWords: words,
      ),
      isEmpty,
    );

    // No wallet paired: the button offers to connect one
    // (settle_rules_test.dart taps it).
    final button = t.widget<FilledButton>(find.byKey(const Key('settleUp')));
    expect(button.onPressed, isNotNull);
    expect(find.descendant(of: find.byKey(const Key('settleUp')), matching: find.text('Connect Zcash wallet')), findsOneWidget);
    expect(textOf(t, const Key('connectToSettle')), startsWith('Connect a Zcash wallet to settle up.'));
  });

  testWidgets('a payee sees the record\'s ZEC, rate and transaction, then confirms', (
    t,
  ) async {
    tall(t);
    final (book, id, _) = (await t.runAsync(bobIsOwed))!;
    await t.pumpWidget(
      MaterialApp(
        home: SettleScreen(book: book, controller: unpaired(), billId: id),
      ),
    );
    await t.pumpAndSettle();

    final lines = book.view(id)!.toConfirm;
    final i = lines.indexWhere((l) => l.payment.to == book.me);
    final payment = lines[i].payment;
    expect(textOf(t, Key('confirmWho$i')), 'Ann → you: 5.00 USD');
    expect(find.byKey(Key('confirmFor$i')), findsNothing);
    expect(textOf(t, Key('confirmTx$i')), '0.00359227 ZEC · tx ${txA.substring(0, 12)}…');
    // At the bill's rate: the card does not repeat it; the screen's "Rate:"
    // line shows it.
    expect(textOf(t, const Key('rate')), 'Rate: 1 ZEC = 1391.88 USD');
    expect(find.textContaining('Priced at'), findsNothing);
    final shown = visibleText(t);
    expect(
      checkPayeeReview(
        payment: payment,
        visibleText: shown,
        absentWords: notStatedWords,
      ),
      isEmpty,
    );
    // Controls: without the ZEC and transaction line the check finds both
    // missing; without the screen's "Rate:" line, the rate.
    expect(
      checkPayeeReview(
        payment: payment,
        visibleText: [
          for (final s in shown)
            if (!s.contains(txA.substring(0, 10))) s,
        ],
        absentWords: notStatedWords,
      ).map((f) => f.rule),
      [ReviewRule.payeeZec, ReviewRule.payeeReference],
    );
    expect(
      checkPayeeReview(
        payment: payment,
        visibleText: [
          for (final s in shown)
            if (!s.startsWith('Rate: ')) s,
        ],
        absentWords: notStatedWords,
      ).map((f) => f.rule),
      [ReviewRule.payeeRate],
    );

    expect(find.text('I received it'), findsOneWidget);
    await t.tap(find.byKey(Key('confirm$i')));
    await settle(t);
    expect(find.text('I received it'), findsNothing);
    expect(textOf(t, const Key('balance-ann')), 'Ann: settled');
    expect(book.view(id)!.bill.confirmedPayments, {payment.id});
  });

  testWidgets(
    'the creator confirms for somebody added by hand, and the screen says so',
    (t) async {
      tall(t);
      final (book, id, _) = (await t.runAsync(bobIsOwed))!;
      await t.pumpWidget(
        MaterialApp(
          home: SettleScreen(book: book, controller: unpaired(), billId: id),
        ),
      );
      await t.pumpAndSettle();
      final lines = book.view(id)!.toConfirm;
      final i = lines.indexWhere((l) => l.payment.to == 'ann');
      final payment = lines[i].payment;
      expect(textOf(t, Key('confirmWho$i')), 'Cat → Ann: 1.00 USD');
      expect(
        textOf(t, Key('confirmFor$i')),
        allOf(contains('confirming for Ann'), contains('vouch')),
      );
      expect(find.text('Confirm for Ann'), findsOneWidget);
      expect(find.text('Confirm only once Ann tells you it arrived.'), findsOneWidget);
      expect(
        checkPayeeReview(
          payment: payment,
          visibleText: visibleText(t),
          absentWords: notStatedWords,
        ),
        isEmpty,
      );
      await t.tap(find.byKey(Key('confirm$i')));
      await settle(t);
      expect(find.text('Confirm for Ann'), findsNothing);
      expect(book.view(id)!.bill.confirmedPayments, {payment.id});
    },
  );

  testWidgets(
    'a payment at another rate names that rate; one with no rate says so',
    (t) async {
      tall(t);
      const txC = 'c0c1c2c3c4c5c6c7c8c9cacbcccdcecfc0c1c2c3c4c5c6c7c8c9cacbcccdcecf';
      const txD = 'd0d1d2d3d4d5d6d7d8d9dadbdcdddedfd0d1d2d3d4d5d6d7d8d9dadbdcdddedf';
      final (book, id) = (await t.runAsync(() async {
        final (book, id, storage) = await bobIsOwed();
        const other = protocol.ExchangeRate(
          currency: 'USD',
          minorUnitsPerZec: 120000,
          at: '2026-12-15T00:00:00.000Z',
        );
        await BillStore(storage).merge(id, [
          splitz.recordPayment(
            host: AddedPerson('cat'),
            paymentId: txC,
            to: book.me,
            amount: 100,
            reference: txC,
            zatoshi: protocol.fiatToZatoshi(100, other),
            paidAtRate: protocol.rateToJson(other),
          ),
          splitz.recordPayment(
            host: AddedPerson('cat'),
            paymentId: txD,
            to: book.me,
            amount: 100,
            reference: txD,
            zatoshi: 71846,
          ),
        ]);
        await book.refresh();
        return (book, id);
      }))!;
      await t.pumpWidget(
        MaterialApp(
          home: SettleScreen(book: book, controller: unpaired(), billId: id),
        ),
      );
      await t.pumpAndSettle();
      final lines = book.view(id)!.toConfirm;
      final c = lines.indexWhere((l) => l.payment.reference == txC);
      final d = lines.indexWhere((l) => l.payment.reference == txD);
      expect([c, d], everyElement(isNonNegative));
      // Each passes §14.2's payee check without the screen's "Rate:" line:
      // the card itself shows the record's rate, or that it has none.
      final noHeader = [
        for (final s in visibleText(t))
          if (!s.startsWith('Rate: ')) s,
      ];
      for (final i in [c, d]) {
        expect(
          checkPayeeReview(
            payment: lines[i].payment,
            visibleText: noHeader,
            absentWords: notStatedWords,
          ),
          isEmpty,
          reason: lines[i].payment.id,
        );
      }
      expect(textOf(t, Key('confirmConcern$c-0')),
          'Priced at 1 ZEC = 1200.00 USD, not the bill\'s rate.');
      expect(textOf(t, Key('confirmTx$c')), endsWith('…'));
      expect(textOf(t, Key('confirmTx$d')),
          '0.00071846 ZEC · tx ${txD.substring(0, 12)}… · rate $notStatedWords');
    },
  );

  testWidgets('"Ann paid you" in cash, recorded and then confirmed on screen', (
    t,
  ) async {
    tall(t);
    final book = BillBook(
      storage: InMemoryBillStorage(),
      secrets: await t.runAsync(seeded) as SecretStore,
    );
    await t.runAsync(book.load);
    final id = (await t.runAsync(
      () => book.createBill(
        name: 'Taxi',
        myName: 'Bob',
        currency: 'USD',
        people: [('Ann', orchardUa2)],
      ),
    ))!;
    await t.runAsync(() => book.setRate(billId: id, typed: '1391.88'));
    await t.runAsync(
      () => book.addExpense(
        billId: id,
        paidBy: book.me,
        amount: '10',
        among: {book.me, 'ann'},
      ),
    );
    await t.pumpWidget(
      MaterialApp(
        home: SettleScreen(book: book, controller: unpaired(), billId: id),
      ),
    );
    await t.pumpAndSettle();
    expect(textOf(t, const Key('balance-ann')), 'Ann owes 5.00 USD');
    await t.tap(find.byKey(const Key('openReceived')));
    await t.pumpAndSettle();
    expect(find.text('Close bill and record it'), findsOneWidget);

    await t.tap(find.byKey(const Key('receivedHow-cash')));
    await t.pumpAndSettle();
    expect(find.byKey(const Key('receivedTxid')), findsNothing);
    await t.enterText(find.byKey(const Key('receivedAmount')), '5');
    await t.tap(find.byKey(const Key('recordReceived')));
    await settle(t);
    expect(find.byKey(const Key('billRefusal')), findsNothing);
    expect(textOf(t, const Key('confirmWho0')), 'Ann → you: 5.00 USD in cash');
    expect(find.byKey(const Key('confirmCash0')), findsOneWidget);
    expect(textOf(t, const Key('payment0')), 'Ann paid Bob 5.00 USD in cash, unconfirmed');
    expect(textOf(t, const Key('balance-ann')), 'Ann owes 5.00 USD');
    expect(
      checkPayeeReview(
        payment: book.view(id)!.toConfirm.single.payment,
        visibleText: visibleText(t),
        absentWords: notStatedWords,
      ),
      isEmpty,
    );

    await t.tap(find.byKey(const Key('confirm0')));
    await settle(t);
    expect(textOf(t, const Key('balance-ann')), 'Ann: settled');
    expect(textOf(t, Key('balance-${book.me}')), 'Bob: settled');
    expect(find.byKey(const Key('plan0')), findsNothing);
  });

  testWidgets('a refused "paid you" keeps its form; the next good one returns to Settle up', (
    t,
  ) async {
    tall(t);
    final book = BillBook(
      storage: InMemoryBillStorage(),
      secrets: await t.runAsync(seeded) as SecretStore,
    );
    await t.runAsync(book.load);
    final id = (await t.runAsync(
      () => book.createBill(
        name: 'Taxi',
        myName: 'Bob',
        currency: 'USD',
        people: [('Ann', orchardUa2)],
      ),
    ))!;
    await t.runAsync(() => book.setRate(billId: id, typed: '1391.88'));
    await t.runAsync(
      () => book.addExpense(
        billId: id,
        paidBy: book.me,
        amount: '10',
        among: {book.me, 'ann'},
      ),
    );
    await t.pumpWidget(
      MaterialApp(
        home: SettleScreen(book: book, controller: unpaired(), billId: id),
      ),
    );
    await t.pumpAndSettle();
    await t.tap(find.byKey(const Key('openReceived')));
    await t.pumpAndSettle();

    // Three decimals in USD: refused, nothing written, the form stays.
    await t.tap(find.byKey(const Key('receivedHow-cash')));
    await t.pumpAndSettle();
    await t.enterText(find.byKey(const Key('receivedAmount')), '0.001');
    await t.tap(find.byKey(const Key('recordReceived')));
    await settle(t);
    expect(textOf(t, const Key('billRefusal')), contains('not an amount in USD'));
    expect(find.byKey(const Key('recordReceived')), findsOneWidget);
    expect(book.view(id)!.payments, isEmpty);

    // An empty amount: refused the same way.
    await t.enterText(find.byKey(const Key('receivedAmount')), '');
    await t.tap(find.byKey(const Key('recordReceived')));
    await settle(t);
    expect(find.byKey(const Key('recordReceived')), findsOneWidget);
    expect(book.view(id)!.payments, isEmpty);

    // A good amount after the refusals: written, and back on Settle up.
    await t.enterText(find.byKey(const Key('receivedAmount')), '5');
    await t.tap(find.byKey(const Key('recordReceived')));
    await settle(t);
    expect(find.byKey(const Key('recordReceived')), findsNothing);
    expect(textOf(t, const Key('settleHeadline')), isNotEmpty);
    expect(textOf(t, const Key('payment0')), 'Ann paid Bob 5.00 USD in cash, unconfirmed');
    expect(book.view(id)!.payments.length, 1);
  });

  testWidgets('a refused expense keeps its form; the next good one returns to the bill', (
    t,
  ) async {
    tall(t);
    final book = BillBook(
      storage: InMemoryBillStorage(),
      secrets: await t.runAsync(seeded) as SecretStore,
    );
    await t.runAsync(book.load);
    final id = (await t.runAsync(
      () => book.createBill(
        name: 'Taxi',
        myName: 'Bob',
        currency: 'USD',
        people: [('Ann', orchardUa2)],
      ),
    ))!;
    await t.pumpWidget(
      MaterialApp(
        home: BillScreen(book: book, controller: unpaired(), billId: id),
      ),
    );
    await t.pumpAndSettle();
    expect(find.text('Nothing on it yet.'), findsOneWidget);
    await t.tap(find.byKey(const Key('openAddExpense')));
    await t.pumpAndSettle();

    // Nobody to split among: refused, the form stays.
    await t.enterText(find.byKey(const Key('expenseAmount')), '12');
    await t.tap(find.byKey(Key('among-${book.me}')));
    await t.pump();
    await t.tap(find.byKey(const Key('among-ann')));
    await t.pump();
    await t.tap(find.byKey(const Key('addExpense')));
    await settle(t);
    expect(find.byKey(const Key('billRefusal')), findsOneWidget);
    expect(find.byKey(const Key('addExpense')), findsOneWidget);
    expect(book.view(id)!.bill.expenses, isEmpty);

    // Ann alone shares it, paid by Ann: written, and back on the bill.
    await t.tap(find.byKey(const Key('among-ann')));
    await t.pump();
    await t.tap(find.byKey(const Key('paidBy-ann')));
    await t.enterText(find.byKey(const Key('expenseDescription')), 'Fuel');
    await t.pump();
    await t.tap(find.byKey(const Key('addExpense')));
    await settle(t);
    expect(find.byKey(const Key('addExpense')), findsNothing);
    expect(textOf(t, const Key('expense0')), 'Fuel');
    expect(textOf(t, const Key('expensePaidBy0')), 'Ann paid');
    expect(textOf(t, const Key('expenseAmount0')), '12.00 USD');
    // Ann paid a share only Ann had: nobody owes anybody.
    expect(textOf(t, const Key('billHeadline')), 'All settled');
    expect(textOf(t, const Key('billSummary')), '2 people · 12.00 USD total');
  });

  testWidgets('two people with one name are told apart on the settle screen, '
      'and in balances; a unique name stays plain', (t) async {
    tall(t);
    final book = BillBook(storage: InMemoryBillStorage(), secrets: await t.runAsync(seeded) as SecretStore);
    late String id;
    await t.runAsync(() async {
      await book.load();
      id = await book.createBill(
          name: 'D', myName: 'Ann', currency: 'USD',
          people: [('Bob', orchardUa2), ('Bob', orchardUa4), ('Cat', orchardUa5)]);
      await book.setRate(billId: id, typed: '1391.88');
      await book.addExpense(billId: id, paidBy: 'bob', amount: '10', among: {book.me, 'bob'});
      await book.addExpense(billId: id, paidBy: 'bob-2', amount: '30', among: {book.me, 'bob-2'});
      await book.addExpense(billId: id, paidBy: 'cat', amount: '4', among: {book.me, 'cat'});
    });
    final v = book.view(id)!;
    final bobs = v.toPay.where((l) => l.id.startsWith('bob')).map((l) => l.to).toSet();
    expect(bobs, hasLength(2), reason: 'two Bobs, two names');
    expect(bobs.every((n) => n.startsWith('Bob (')), isTrue);
    expect(v.nameOf('cat'), 'Cat');
    expect(v.balances.where((b) => b.id.startsWith('bob')).map((b) => b.name).toSet(), bobs);
    expect(v.nameOf(book.me), 'Ann');
    await t.pumpWidget(MaterialApp(home: SettleScreen(book: book, controller: unpaired(), billId: id)));
    await settle(t);
    expect(find.text('You → Bob'), findsNothing);
    for (final n in bobs) {
      expect(find.text('You → $n'), findsOneWidget);
    }
    expect(find.text('You → Cat'), findsOneWidget);
  });

  testWidgets('a bill name and an expense written with hidden characters are shown without '
      'them (§9.1); plain text is unchanged', (t) async {
    tall(t);
    final book = BillBook(storage: InMemoryBillStorage(), secrets: await t.runAsync(seeded) as SecretStore);
    late String id;
    late String plain;
    await t.runAsync(() async {
      await book.load();
      id = await book.createBill(
          name: 'Trip\u202E19', myName: 'Ann', currency: 'USD', people: [('Bob', orchardUa2)]);
      await book.addExpense(
          billId: id, paidBy: 'bob', amount: '10', among: {book.me, 'bob'}, description: 'Taxi\u2066 91');
      plain = await book.createBill(name: 'Dinner', myName: 'Ann', currency: 'USD', people: [('Bob', orchardUa2)]);
    });
    expect(book.view(id)!.bill.name, 'Trip\u202E19', reason: 'the stored name keeps what was written');
    await t.pumpWidget(MaterialApp(home: BillScreen(book: book, controller: unpaired(), billId: id)));
    await settle(t);
    final shown = visibleText(t);
    expect(shown, contains('Trip19'));
    expect(shown, contains('Taxi 91'));
    expect(shown.where((s) => s.contains('\u202E') || s.contains('\u2066')), isEmpty);
    await t.pumpWidget(MaterialApp(home: BillScreen(book: book, controller: unpaired(), billId: plain)));
    await settle(t);
    expect(visibleText(t), contains('Dinner'));
  });

  group('a payment beyond what the bill\'s debts explain is said (SPEC §6.3)', () {
    const words = {...unpayableWords, replacedAddressWords: replacedWords};

    Future<void> showSettle(WidgetTester t, BillBook book, String id) async {
      await t.pumpWidget(MaterialApp(home: SettleScreen(book: book, controller: unpaired(), billId: id)));
      await settle(t);
    }

    List<ReviewRule> findings(WidgetTester t, BillView v, {bool withWords = true}) => [
          for (final f in checkPayerReview(
            obligation: v.owed!,
            folded: v.folded,
            visibleText: visibleText(t),
            reasonWords: words,
            unexplainedWords: withWords ? unexplainedWords : 'not on the screen',
          ))
            f.rule,
        ];

    testWidgets('an overpayment: no debt explains it, and no refund is named', (t) async {
      tall(t);
      final book = BillBook(storage: InMemoryBillStorage(), secrets: await t.runAsync(seeded) as SecretStore);
      late String id;
      await t.runAsync(() async {
        await book.load();
        id = await book.createBill(name: 'Taxi', myName: 'Bob', currency: 'USD', people: [('Ann', orchardUa2)]);
        await book.setRate(billId: id, typed: '1391.88');
        await book.addExpense(billId: id, paidBy: book.me, amount: '10', among: {book.me, 'ann'});
        // Ann owed 5.00 and handed over 8.00: Bob owes her 3.00 back.
        await book.recordReceived(billId: id, from: 'ann', amount: '8', how: PaidHow.cash);
        final p = book.view(id)!.toConfirm.single;
        await book.confirmReceived(
            billId: id, paymentId: p.payment.id, reviewedDigest: p.digest, confirmer: p.confirmer);
      });
      final v = book.view(id)!;
      expect(v.unexplained.map((u) => (u.to, u.minor, u.refundsBy.join(','))), [('Ann', 300, '')]);
      await showSettle(t, book, id);
      expect(textOf(t, const Key('unexplained0')), '3.00 USD of what you pay Ann is $unexplainedWords.');
      expect(findings(t, v), isEmpty);
      // Control: the host's check, looking for other words, finds the fact missing.
      expect(findings(t, v, withWords: false), [ReviewRule.unexplained]);
    });

    testWidgets('a refund a peer put on the payer is named, with who wrote it', (t) async {
      tall(t);
      final storage = InMemoryBillStorage();
      final book = BillBook(storage: storage, secrets: await t.runAsync(seeded) as SecretStore);
      late String id;
      await t.runAsync(() async {
        await book.load();
        id = await book.createBill(
            name: 'D', myName: 'Ann', currency: 'USD', people: [('Bob', orchardUa2), ('Cat', orchardUa4)]);
        await book.setRate(billId: id, typed: '1391.88');
        // Bob, added by hand, writes a refund of 30.00 as paid by Ann
        // (SPEC §4 admits a negative total, §10.4 anybody may write it).
        await BillStore(storage).merge(id, [
          splitz.addExpense(
            host: AddedPerson('bob'),
            expenseId: 'refund',
            paidBy: book.me,
            amount: -3000,
            split: {'type': 'equal', 'among': [book.me, 'bob', 'cat']},
          ),
        ]);
        await book.refresh();
      });
      final v = book.view(id)!;
      expect(v.unexplained.map((u) => (u.to, u.minor, u.refundsBy.join(','))),
          [('Bob', 1000, 'Bob'), ('Cat', 1000, 'Bob')]);
      await showSettle(t, book, id);
      expect(textOf(t, const Key('unexplained0')),
          '10.00 USD of what you pay Bob is $unexplainedWords: a refund written by Bob moves it onto you.');
      expect(textOf(t, const Key('unexplained1')),
          '10.00 USD of what you pay Cat is $unexplainedWords: a refund written by Bob moves it onto you.');
      expect(findings(t, v), isEmpty);
      expect(findings(t, v, withWords: false), [ReviewRule.unexplained, ReviewRule.unexplained]);
    });

    // Ann paid 110.00: Bob, who holds this device, owes her 100.00 and Mal
    // 10.00. Mal then adds four people of her own, records 40.00 paid to
    // each and confirms them as them.
    Future<(BillBook, String)> steered(SecretStore secrets, protocol.Payout malPayout, {bool attack = true}) async {
      final storage = InMemoryBillStorage();
      final book = BillBook(storage: storage, secrets: secrets);
      await book.load();
      final id = await book.createBill(
          name: 'Trip', myName: 'Bob', currency: 'USD', people: [('Ann', orchardUa2), ('Mal', orchardUa4)]);
      await book.setRate(billId: id, typed: '1391.88');
      await book.setPayout(billId: id, id: 'mal', payout: malPayout);
      final store = BillStore(storage);
      await store.merge(id, [
        splitz.addExpense(host: AddedPerson('ann'), expenseId: 'd', paidBy: 'ann', amount: 11000, split: {
          'type': 'exact',
          'amounts': {book.me: 10000, 'mal': 1000},
        }),
      ]);
      if (attack) {
        final signer = SplitsSigner();
        for (var i = 0; i < 4; i++) {
          final seed = List.filled(32, 50 + i);
          final guest = SigningPerson(await signer.participantIdFromSeed(seed), signer.signerFor(seed));
          Future<Map<String, dynamic>> signed(Map<String, dynamic> e) =>
              splitz.signEntry(host: guest, entry: e, billId: id);
          await store.merge(id, [
            await signed(splitz.joinBill(
                host: guest,
                name: 'Guest$i',
                payTo: orchardUa2,
                identityKey: await signer.publicKeyFromSeed(seed))),
            splitz.recordPayment(
                host: AddedPerson('mal'), paymentId: 'p$i', to: guest.me, amount: 4000, method: 'cash'),
          ]);
          await book.refresh();
          await store.merge(id, [
            await signed(splitz.confirmPayment(
                host: guest,
                paymentId: 'mal:p$i',
                method: 'recipientConfirmed',
                record: book.view(id)!.folded.paymentDigests['mal:p$i']!)),
          ]);
        }
      }
      await book.refresh();
      return (book, id);
    }

    for (final (lane, payout) in [
      ('ZEC', const protocol.Payout(type: 'zec', address: orchardUa4)),
      ('a swap', usdcBase),
      ('cash', const protocol.Payout(type: 'cash')),
    ]) {
      testWidgets('a payment steered to somebody else, paid in $lane, says whose debt it covers', (t) async {
        tall(t);
        final (book, id) = (await t.runAsync(() async => steered(await seeded(), payout)))!;
        final v = book.view(id)!;
        expect(v.owed!.settlements.map((s) => (s.to, s.amount, s.isRerouted, s.unexplained)), [('mal', 10000, true, 0)]);
        await showSettle(t, book, id);
        expect(
          textOf(t, const Key('rerouted-mal')),
          'This covers what you owe Ann (100.00 USD). The bill combines payments, so you pay Mal instead. '
          'If you did not expect that, ask Ann first.',
        );
        expect(findings(t, v).where((r) => r == ReviewRule.rerouted), isEmpty);
      });
    }

    testWidgets('paid straight to the person owed, nothing is said of rerouting', (t) async {
      tall(t);
      final (book, id) = (await t.runAsync(() async => steered(
          await seeded(), const protocol.Payout(type: 'zec', address: orchardUa4), attack: false)))!;
      final v = book.view(id)!;
      expect(v.owed!.settlements.map((s) => (s.to, s.amount, s.isRerouted)), [('ann', 10000, false)]);
      await showSettle(t, book, id);
      expect(find.byKey(const Key('rerouted-ann')), findsNothing);
      expect(find.textContaining('This covers what you owe'), findsNothing);
      expect(findings(t, v), isEmpty);
    });

    testWidgets('an ordinary debt says nothing of the kind', (t) async {
      tall(t);
      final (book, id, _) = (await t.runAsync(bobIsOwed))!;
      expect(book.view(id)!.unexplained, isEmpty);
      await showSettle(t, book, id);
      expect(find.byKey(const Key('unexplained0')), findsNothing);
      expect(find.textContaining(unexplainedWords), findsNothing);
    });
  });

  group('PeopleStrip', () {
    Future<Set<double>> rowsOf(WidgetTester t, int n) async {
      await t.pumpWidget(MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 390,
            child: PeopleStrip(chips: [
              for (var i = 0; i < n; i++)
                ActionChip(key: Key('p$i'), label: Text('Traveller $i'), onPressed: () {}),
            ]),
          ),
        ),
      ));
      return {for (var i = 0; i < n; i++) t.getTopLeft(find.byKey(Key('p$i'))).dy};
    }

    ScrollPosition position(WidgetTester t) => t
        .state<ScrollableState>(find.descendant(
          of: find.byKey(const Key('peopleStrip')),
          matching: find.byType(Scrollable),
        ))
        .position;

    testWidgets('ten people sit in two rows that scroll sideways', (t) async {
      expect((await rowsOf(t, 10)).length, 2);
      expect(position(t).maxScrollExtent, greaterThan(0));
      expect(t.getTopLeft(find.byKey(const Key('p5'))).dx,
          t.getTopLeft(find.byKey(const Key('p0'))).dx,
          reason: 'the second row starts at the sixth person');
      await t.drag(find.byKey(const Key('p0')), const Offset(-200, 0));
      await t.pumpAndSettle();
      expect(position(t).pixels, greaterThan(0));
    });

    testWidgets('three people take two rows; two and one take one', (t) async {
      expect((await rowsOf(t, 3)).length, 2);
      expect((await rowsOf(t, 2)).length, 1);
      expect((await rowsOf(t, 1)).length, 1);
      expect(position(t).maxScrollExtent, 0);
    });
  });
}
