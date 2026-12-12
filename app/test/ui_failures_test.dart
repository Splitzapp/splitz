// Failures a screen shows, and screens that fit at large text sizes.
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show FontLoader;
import 'package:flutter_test/flutter_test.dart';
import 'package:splitz_app/src/bills/bill_book.dart';
import 'package:splitz_app/src/bills/prices.dart';
import 'package:splitz_app/src/connect/controller.dart';
import 'package:splitz_app/src/ffi/zeconnect_ffi.dart';
import 'package:splitz_app/ui/bills.dart';
import 'package:splitz_app/ui/home.dart';
import 'package:splitz_app/ui/payouts.dart';
import 'package:splitz_app/ui/sharing.dart';
import 'package:splitz_app/ui/theme.dart';
import 'package:splitz_host/splitz_host.dart';

import 'bill_book_test.dart' show seeded;
import 'bill_ui_test.dart' show settle, unpaired;
import 'fake_prices.dart';
import 'fixtures.dart';
import 'home_test.dart' show app;
import 'sharing_ui_test.dart' show device, tall;

class FailingWrites extends InMemoryBillStorage {
  bool failing = false;
  @override
  Future<void> write(String key, String value) async {
    if (failing) throw const FileSystemException('disk full');
    return super.write(key, value);
  }
}

void phone(WidgetTester t, {double scale = 2.0}) {
  t.view.physicalSize = const Size(360, 740);
  t.view.devicePixelRatio = 1;
  t.platformDispatcher.textScaleFactorTestValue = scale;
  addTearDown(t.view.reset);
  addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
}

Future<void> realFonts() async {
  Future<void> load(String family, List<String> files) async {
    final l = FontLoader(family);
    for (final f in files) {
      final bytes = File('assets/fonts/$f').readAsBytesSync();
      l.addFont(Future.value(ByteData.view(bytes.buffer)));
    }
    await l.load();
  }
  await load('Geist', ['Geist-Regular.ttf', 'Geist-Medium.ttf', 'Geist-SemiBold.ttf']);
  await load('Young Serif', ['YoungSerif-Regular.ttf']);
}

/// Overflow reports raised while [body] runs.
Future<List<String>> overflows(Future<void> Function() body) async {
  final seen = <String>[];
  final old = FlutterError.onError;
  FlutterError.onError = (d) {
    if (d.toString().contains('overflowed')) seen.add(d.toString().split('\n').first);
  };
  try {
    await body();
  } finally {
    FlutterError.onError = old;
  }
  return seen;
}

Future<BillBook> pricesDown(WidgetTester t) async => (await t.runAsync(() async {
      final now = DateTime.utc(2026, 11, 26, 12);
      final markets = CapturedPrices(coinbaseDown: true, binanceDown: true);
      final prices = LivePrices(get: markets.get, clock: () => now);
      final b = BillBook(storage: InMemoryBillStorage(), secrets: await seeded(), prices: prices);
      await b.load();
      await b.createBill(name: 'Dinner', myName: 'Ann', currency: 'USD', people: [('Bob', orchardUa2)]);
      await prices.refresh();
      return b;
    }))!;

TrackedRequest request(int payees) => TrackedRequest(Uint8List(32), [
      for (final a in [orchardUa2, orchardUa3, sapling4, sapling5].take(payees))
        PaymentSpec(address: a, amountZat: 123456789, label: null),
    ])
      ..state = RequestPhase.broadcast
      ..code = '7KQ3'
      ..txid = Uint8List(32)
      ..sentAt = DateTime.utc(2026, 11, 28);

Future<(BillBook, String)> dinner(WidgetTester t, FailingWrites storage) async =>
    (await t.runAsync(() async {
      final b = BillBook(storage: storage, secrets: await seeded());
      await b.load();
      final id = await b.createBill(
          name: 'Dinner', myName: 'Ann', currency: 'USD', people: [('Bob', orchardUa2)]);
      return (b, id);
    }))!;

void main() {
  setUpAll(realFonts);

  group('a storage failure is shown', () {
    testWidgets('on "Set this rate"', (t) async {
      final storage = FailingWrites();
      final (book, id) = await dinner(t, storage);
      tall(t);
      await t.pumpWidget(MaterialApp(home: SettleScreen(book: book, controller: unpaired(), billId: id)));
      await t.pumpAndSettle();
      storage.failing = true;
      await t.enterText(find.byKey(const Key('rateInput')), '100');
      await t.tap(find.byKey(const Key('setRate')));
      await settle(t);
      expect(find.byKey(const Key('billRefusal')), findsOneWidget);
      expect((t.widget(find.byKey(const Key('billRefusal'))) as Text).data,
          contains('did not finish on this device'));
      expect((t.widget(find.byKey(const Key('setRate'))) as TextButton).onPressed, isNotNull);
    });

    testWidgets('on "Set this rate", and the rate is set once storage works', (t) async {
      final storage = FailingWrites();
      final (book, id) = await dinner(t, storage);
      tall(t);
      await t.pumpWidget(MaterialApp(home: SettleScreen(book: book, controller: unpaired(), billId: id)));
      await t.pumpAndSettle();
      await t.enterText(find.byKey(const Key('rateInput')), '100');
      await t.tap(find.byKey(const Key('setRate')));
      await settle(t);
      expect(find.byKey(const Key('billRefusal')), findsNothing);
      expect(find.byKey(const Key('rateMissing')), findsNothing);
    });

    testWidgets('on "Create bill"', (t) async {
      final storage = FailingWrites();
      final book = (await t.runAsync(() async {
        final b = BillBook(storage: storage, secrets: await seeded());
        await b.load();
        return b;
      }))!;
      tall(t);
      await t.pumpWidget(MaterialApp(home: NewBillScreen(book: book)));
      await t.pumpAndSettle();
      await t.enterText(find.byKey(const Key('billName')), 'Trip');
      await t.enterText(find.byKey(const Key('myName')), 'Ann');
      await t.enterText(find.byKey(const Key('billCurrency')), 'USD');
      await t.enterText(find.byKey(const Key('personName0')), 'Bob');
      await t.enterText(find.byKey(const Key('personAddress0')), orchardUa2);
      storage.failing = true;
      await t.tap(find.byKey(const Key('createBill')));
      await settle(t);
      expect((t.widget(find.byKey(const Key('billRefusal'))) as Text).data,
          contains('did not finish on this device'));
      expect(find.byKey(const Key('createBill')), findsOneWidget, reason: 'still on the form');
    });

    test('a refusal keeps its own words', () {
      expect(failureWords(const BillRefusal('Name the bill.')), 'Name the bill.');
      expect(failureWords(const FileSystemException('disk full')), contains('did not finish'));
    });
  });

  testWidgets('a merge refused because the bill changed says so, over the plan read again', (t) async {
    tall(t);
    final relay = InMemorySplitsRelay();
    final ann = await device(t, relay);
    final bob = await device(t, relay);
    final id = (await t.runAsync(() async {
      final id = await ann.createBill(
          name: 'Dinner', myName: 'Ann', currency: 'USD', people: const [('Bob', sapling4)]);
      await ann.addExpense(billId: id, paidBy: ann.me, amount: '10', among: {ann.me, 'bob'});
      final invite = (await ann.shareBill(id)).invite;
      await ann.syncAll();
      await bob.joinScanned(invite, myName: 'Bob', payTo: orchardUa2);
      await bob.syncAll();
      await ann.syncAll();
      return id;
    }))!;
    await t.pumpWidget(MaterialApp(home: BillScreen(book: ann, controller: unpaired(), billId: id)));
    await settle(t);
    await t.tap(find.byKey(const Key('billMenu')));
    await settle(t);
    await t.tap(find.byKey(const Key('menuMerge')));
    await settle(t);
    final v = ann.view(id)!;
    await t.tap(find.byKey(const Key('mergeFrom')));
    await settle(t);
    await t.tap(find.text(v.nameOf('bob')).last);
    await settle(t);
    await t.tap(find.byKey(const Key('mergeInto')));
    await settle(t);
    await t.tap(find.text(v.nameOf(bob.me)).last);
    await settle(t);
    final shownBefore = (t.widget(find.byKey(const Key('mergeChange-bob'))) as Text).data;
    // The bill changes after the plan was shown.
    await t.runAsync(() => ann.addExpense(billId: id, paidBy: ann.me, amount: '4', among: {ann.me, 'bob'}));
    await settle(t);
    await t.tap(find.byKey(const Key('mergeConfirm')));
    await settle(t);
    expect(ann.view(id)!.bill.participant('bob'), isNotNull, reason: 'not merged');
    expect((t.widget(find.byKey(const Key('mergeRefusal'))) as Text).data, contains('changed'));
    final shownAfter = (t.widget(find.byKey(const Key('mergeChange-bob'))) as Text).data;
    expect(shownAfter, isNot(shownBefore), reason: 'the plan is read again');
  });

  group('the keyboard', () {
    TextField field(WidgetTester t, String key) => t.widget<TextField>(find.byKey(Key(key)));
    void private(TextField f) {
      expect(f.enableIMEPersonalizedLearning, isFalse);
      expect(f.autocorrect, isFalse);
      expect(f.enableSuggestions, isFalse);
    }

    testWidgets('does not learn a joining code or address', (t) async {
      final book = (await t.runAsync(() async {
        final b = BillBook(storage: InMemoryBillStorage(), secrets: await seeded());
        await b.load();
        return b;
      }))!;
      tall(t);
      await t.pumpWidget(MaterialApp(home: JoinBillScreen(book: book)));
      await t.pumpAndSettle();
      private(field(t, 'joinCode'));
      private(field(t, 'joinAddress'));
      expect(field(t, 'joinName').enableSuggestions, isTrue, reason: 'a name keeps suggestions');
    });

    testWidgets('does not learn a payout address', (t) async {
      await t.pumpWidget(MaterialApp(
        home: Scaffold(body: PayoutPicker(draft: PayoutDraft())),
      ));
      await t.pumpAndSettle();
      private(field(t, 'payZec'));
    });
  });

  group('large text', () {
    for (final (scale, payees) in [(1.0, 1), (1.5, 4), (2.0, 1), (2.0, 4)]) {
      testWidgets('request details at ${scale}x with $payees payees fit, the code reachable',
          (t) async {
        phone(t, scale: scale);
        final seen = await overflows(() async {
          await t.pumpWidget(MaterialApp(
            theme: splitzLight(),
            home: Scaffold(body: RequestTile(request: request(payees), controller: unpaired())),
          ));
          await t.tap(find.byType(RequestTile));
          await t.pumpAndSettle();
        });
        expect(seen, isEmpty);
        await t.scrollUntilVisible(find.textContaining('7KQ3'), 200,
            scrollable: find.byType(Scrollable).last);
        expect(find.textContaining('7KQ3').hitTestable(), findsWidgets);
      });
    }

    for (final scale in [1.0, 1.3, 1.5, 2.0]) {
      testWidgets('the home header with the prices chip fits at ${scale}x', (t) async {
        phone(t, scale: scale);
        final book = await pricesDown(t);
        final seen = await overflows(() async {
          await t.pumpWidget(app(book, unpaired()));
          await t.pumpAndSettle();
        });
        expect(seen, isEmpty);
      });
    }
  });
}
