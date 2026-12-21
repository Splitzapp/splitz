// The home screen: the first-open screen while there are no bills and no
// wallet, then the wallet card over the bills, whose figures are BillBook's
// standings (owed and owing kept apart, one line per currency).
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:splitz_app/src/bills/bill_book.dart';
import 'package:splitz_app/src/bills/prices.dart';
import 'package:splitz_app/src/connect/controller.dart';
import 'package:splitz_app/src/connect/wallet_handoff.dart';
import 'package:splitz_app/ui/home.dart';
import 'package:splitz_app/ui/logo.dart';
import 'package:splitz_app/ui/theme.dart';
import 'package:splitz_host/splitz_host.dart';

import 'bill_book_test.dart' show seeded;
import 'bill_ui_test.dart' show settle, tall, textOf, unpaired;
import 'fake_prices.dart';
import 'fixtures.dart';
import 'new_bill_flow.dart';

Future<BillBook> emptyBook() async {
  final book = BillBook(
    storage: InMemoryBillStorage(),
    secrets: await seeded(),
  );
  await book.load();
  return book;
}

/// Bob paid 10 USD for both: I owe 5 USD. I paid 8 USD for Cat and me: I am
/// owed 4 USD. I paid 6 EUR for Dan and me: I am owed 3 EUR. A fourth USD
/// bill has no expenses.
Future<BillBook> fourBills() async {
  final book = await emptyBook();
  Future<String> bill(String name, String currency, String who, String at) =>
      book.createBill(
        name: name,
        myName: 'Ann',
        currency: currency,
        people: [(who, at)],
      );
  final a = await bill('Taxi', 'USD', 'Bob', orchardUa2);
  await book.addExpense(
    billId: a,
    paidBy: 'bob',
    amount: '10',
    among: {book.me, 'bob'},
  );
  final b = await bill('Lunch', 'USD', 'Cat', orchardUa4);
  await book.addExpense(
    billId: b,
    paidBy: book.me,
    amount: '8',
    among: {book.me, 'cat'},
  );
  final c = await bill('Museum', 'EUR', 'Dan', orchardUa3);
  await book.addExpense(
    billId: c,
    paidBy: book.me,
    amount: '6',
    among: {book.me, 'dan'},
  );
  await bill('Empty', 'USD', 'Eve', orchardUa5);
  return book;
}

Widget app(BillBook book, ConnectController c) => MaterialApp(
  theme: splitzLight(),
  home: Home(
    controller: c,
    book: book,
    handoff: WalletHandoff(platform: HandoffPlatform.none),
  ),
);

void main() {
  test(
    'standings: per currency, owed and owing apart, even bills not open',
    () async {
      final book = await fourBills();
      final s = {for (final x in standings(book.bills)) x.currency: x};
      expect(s.keys.toList(), ['EUR', 'USD']);
      // The same bills listed the other way round give the same order.
      expect(
        [for (final x in standings(book.bills.reversed.toList())) x.currency],
        ['EUR', 'USD'],
      );
      // Owed 4.00 and owing 5.00 in USD: not netted to "owe 1.00".
      expect(
        (s['USD']!.owedToMe, s['USD']!.iOwe, s['USD']!.unsettled),
        (400, 500, 2),
      );
      expect(
        (s['EUR']!.owedToMe, s['EUR']!.iOwe, s['EUR']!.unsettled),
        (300, 0, 1),
      );
    },
  );

  test(
    'standings: no bills, nothing; a bill with no expenses, zeros',
    () async {
      expect(standings(const []), isEmpty);
      final book = await emptyBook();
      await book.createBill(
        name: 'Empty',
        myName: 'Ann',
        currency: 'JPY',
        people: [('Bob', orchardUa2)],
      );
      final only = standings(book.bills).single;
      expect(
        (only.currency, only.owedToMe, only.iOwe, only.unsettled),
        ('JPY', 0, 0, 0),
      );
    },
  );

  testWidgets(
    'no bills and no wallet: the first-open screen and its two ways in',
    (t) async {
      tall(t);
      final book = (await t.runAsync(emptyBook))!;
      await t.pumpWidget(app(book, unpaired()));
      await t.pumpAndSettle();
      expect(find.byKey(const Key('welcome')), findsOneWidget);
      expect(find.byKey(const Key('walletCard')), findsNothing);
      expect(find.byType(SplitzLogo), findsOneWidget);
      expect(find.bySemanticsLabel('Splitz'), findsOneWidget);
      expect(find.text('Start your first bill'), findsOneWidget);
      expect(find.byKey(const Key('pair')), findsOneWidget);

      // The first bill: once it exists the home is the wallet card and list.
      await t.tap(find.byKey(const Key('newBill')));
      await t.pumpAndSettle();
      await newBillOnScreen(
        t,
        name: 'Dinner',
        me: 'Ann',
        people: [('Bob', const PaidZec(orchardUa2))],
      );
      expect(find.byKey(const Key('welcome')), findsNothing);
      expect(find.byKey(const Key('walletCard')), findsOneWidget);
      expect(find.text('Dinner'), findsOneWidget);
      expect(textOf(t, const Key('standing')), 'All settled');
      expect(find.byKey(const Key('openBills')), findsNothing);
    },
  );

  testWidgets(
    'with bills: the wallet card says what is owed each way, per currency',
    (t) async {
      tall(t);
      final book = (await t.runAsync(fourBills))!;
      await t.pumpWidget(app(book, unpaired()));
      await t.pumpAndSettle();
      expect(find.byKey(const Key('welcome')), findsNothing);
      // Currencies in code order: EUR before USD, whatever the bill order.
      expect(textOf(t, const Key('standing')), "You're owed 3.00 EUR");
      // "You owe 5.00 USD": once on the card, once as the Taxi bill's headline.
      expect(find.text('You owe 5.00 USD'), findsNWidgets(2));
      expect(find.text("You're owed 3.00 EUR"), findsNWidgets(2));
      expect(textOf(t, const Key('openBills')), 'across 3 open bills');
      expect(find.text('No wallet connected'), findsOneWidget);
      expect(find.byKey(const Key('pair')), findsOneWidget);
      expect(find.byKey(const Key('walletName')), findsNothing);
      expect(find.text('No expenses yet'), findsOneWidget);
      expect(find.byKey(const Key('newBill')), findsOneWidget);
    },
  );

  group(
    'home header: the welcome wordmark, and prices only when they need a tap',
    () {
      late DateTime now;
      Future<(BillBook, LivePrices, CapturedPrices)> withPrices({
        bool down = false,
      }) async {
        final markets = CapturedPrices(coinbaseDown: down, binanceDown: down);
        final prices = LivePrices(get: markets.get, clock: () => now);
        final book = BillBook(
          storage: InMemoryBillStorage(),
          secrets: await seeded(),
          prices: prices,
        );
        await book.load();
        await book.createBill(
          name: 'Dinner',
          myName: 'Ann',
          currency: 'USD',
          people: [('Bob', orchardUa2)],
        );
        await prices.refresh();
        return (book, prices, markets);
      }

      setUp(() => now = DateTime.utc(2026, 11, 26, 12));

      testWidgets(
        'prices up to date: no chip; the wordmark is the welcome size',
        (t) async {
          tall(t);
          final (book, prices, _) = (await t.runAsync(withPrices))!;
          expect((prices.error, prices.stale), (null, false));
          await t.pumpWidget(app(book, unpaired()));
          await t.pumpAndSettle();
          expect(find.byKey(const Key('walletCard')), findsOneWidget);
          expect(find.byKey(const Key('refreshPrices')), findsNothing);
          expect(find.text('Prices up to date'), findsNothing);
          expect(find.byType(AppBar), findsNothing);
          expect(t.widget<SplitzLogo>(find.byType(SplitzLogo)).size, 96);
        },
      );

      testWidgets('prices unavailable: the chip shows, and a tap reads again', (
        t,
      ) async {
        tall(t);
        final (book, prices, markets) = (await t.runAsync(
          () => withPrices(down: true),
        ))!;
        expect(prices.error, isNotNull);
        await t.pumpWidget(app(book, unpaired()));
        await t.pumpAndSettle();
        expect(textOf(t, const Key('pricesStatus')), 'Prices unavailable');
        final before = markets.asked.length;
        await t.tap(find.byKey(const Key('refreshPrices')));
        await settle(t);
        expect(markets.asked.length, greaterThan(before));
      });

      testWidgets(
        'prices not read yet: no chip while they are read; no price source: no chip',
        (t) async {
          tall(t);
          final markets = CapturedPrices();
          final unread = LivePrices(get: markets.get, clock: () => now);
          final book = (await t.runAsync(() async {
            final b = BillBook(
              storage: InMemoryBillStorage(),
              secrets: await seeded(),
              prices: unread,
            );
            await b.load();
            await b.createBill(
              name: 'Dinner',
              myName: 'Ann',
              currency: 'USD',
              people: [('Bob', orchardUa2)],
            );
            return b;
          }))!;
          expect((unread.refreshed, unread.stale), (false, true));
          await t.pumpWidget(app(book, unpaired()));
          await t.pump();
          expect(find.byKey(const Key('refreshPrices')), findsNothing);

          final none = (await t.runAsync(fourBills))!;
          expect(none.prices, isNull);
          await t.pumpWidget(const SizedBox());
          await t.pumpWidget(app(none, unpaired()));
          await t.pumpAndSettle();
          expect(find.byKey(const Key('walletCard')), findsOneWidget);
          expect(find.byKey(const Key('refreshPrices')), findsNothing);
        },
      );

      testWidgets(
        'prices past LivePrices.liveFor are read again with no chip; at the '
        'bound, nothing is read',
        (t) async {
          tall(t);
          final (book, prices, markets) = (await t.runAsync(withPrices))!;
          final first = markets.asked.length;
          now = now.add(LivePrices.liveFor);
          await t.pumpWidget(app(book, unpaired()));
          await t.pumpAndSettle();
          expect(find.byKey(const Key('refreshPrices')), findsNothing);
          expect(markets.asked.length, first, reason: 'the bound itself is live');
          now = now.add(const Duration(seconds: 1));
          expect(prices.stale, isTrue);
          await t.pumpWidget(const SizedBox());
          await t.pumpWidget(app(book, unpaired()));
          await settle(t);
          expect(find.byKey(const Key('refreshPrices')), findsNothing);
          expect(find.text('Prices out of date'), findsNothing);
          expect(markets.asked.length, greaterThan(first), reason: 'read again');
          expect(prices.stale, isFalse);
        },
      );
    },
  );

  for (final withBills in [false, true]) {
    testWidgets(
      'Join a bill opens from the ${withBills ? 'home' : 'welcome'} screen',
      (t) async {
        tall(t);
        final book = (await t.runAsync(withBills ? fourBills : emptyBook))!;
        await t.pumpWidget(app(book, unpaired()));
        await t.pumpAndSettle();
        expect(
          find.byKey(const Key('welcome')),
          withBills ? findsNothing : findsOneWidget,
        );
        await t.tap(find.byKey(const Key('joinBill')));
        await t.pumpAndSettle();
        expect(find.byKey(const Key('joinCode')), findsOneWidget);
      },
    );
  }

  testWidgets('a closed bill with payments due offers Settle on its card', (
    t,
  ) async {
    tall(t);
    final book = (await t.runAsync(fourBills))!;
    final taxi = book.bills.firstWhere((b) => b.bill.name == 'Taxi').id;
    await t.runAsync(() => book.setRate(billId: taxi, typed: '1391.88'));
    await t.runAsync(() => book.close(taxi));
    await t.pumpWidget(app(book, unpaired()));
    await t.pumpAndSettle();
    expect(book.view(taxi)!.closed, isTrue);
    expect(find.text('You owe 5.00 USD · ready to settle'), findsOneWidget);
    // An open bill has no Settle button on its card.
    final lunch = book.bills.firstWhere((b) => b.bill.name == 'Lunch').id;
    expect(find.byKey(Key('settleBill-$lunch')), findsNothing);
    await t.tap(find.byKey(Key('settleBill-$taxi')));
    await t.pumpAndSettle();
    expect(find.byKey(const Key('settleHeadline')), findsOneWidget);
  });
}
