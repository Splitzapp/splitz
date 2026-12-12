// On a simulator or emulator, with no wallet connected: create a USD bill on
// screen, pay Bob and Cat each from "any wallet" (the QR sheet, then "I've
// paid"), and confirm both as the bill's creator until the bill reads even.
// Cat's address changes while Cat's code is open, so Cat's payment is
// recorded from the changed sheet with "I already sent Cat what was shown".
// The real core decides which addresses are payable; the bills are in the
// device's encrypted store. The mailbox is not used, but buildController
// parses SPLITZ_KEYS_HASH, so any 64 hex digits are given:
//
//   flutter test integration_test/pay_outside_test.dart -d <device> \
//     --dart-define=SPLITZ_KEYS_HASH=<64 hex digits>
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:splitz_app/main.dart';
import 'package:splitz_app/src/bills/prices.dart';
import 'package:splitz_app/src/connect/controller.dart';

import '../test/fake_prices.dart';
import '../test/fixtures.dart';
import 'pair_settle_test.dart' show enterShown, pumpUntil, tapShown, textOf;

// A debug build pays on testnet and a profile or release build on mainnet
// (payNetwork), and a payee on another network cannot be paid.
const bobAddress = kDebugMode ? orchardUa2 : mainOrchardUa2;
const catAddress = kDebugMode ? sapling4 : mainSapling4;
// Cat's new address, set while Cat's code is open.
const catAddressAfter = kDebugMode ? orchardUa3 : mainOrchardUa2;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('no wallet connected: pay each person, record it, confirm', (t) async {
    await SecureSessionStore().delete();
    final controller = buildController();
    final prices = LivePrices(get: CapturedPrices().get);
    final book = await buildBillBook(prices: prices);
    await start(controller, book);
    await prices.refresh();
    await t.pumpWidget(SplitzApp(controller: controller, book: book));
    await t.pumpAndSettle();
    expect(controller.phase, Phase.unpaired);

    final name = 'Lunch ${DateTime.now().microsecondsSinceEpoch}';
    await tapShown(t, find.byKey(const Key('newBill')));
    await t.pumpAndSettle();
    await enterShown(t, find.byKey(const Key('billName')), name);
    await enterShown(t, find.byKey(const Key('myName')), 'Ann');
    await enterShown(t, find.byKey(const Key('billCurrency')), 'USD');
    await enterShown(t, find.byKey(const Key('personName0')), 'Bob');
    await enterShown(t, find.byKey(const Key('personAddress0')), bobAddress);
    await tapShown(t, find.byKey(const Key('addPerson')));
    await t.pump();
    await enterShown(t, find.byKey(const Key('personName1')), 'Cat');
    await enterShown(t, find.byKey(const Key('personAddress1')), catAddress);
    await tapShown(t, find.byKey(const Key('createBill')));
    final tile = find.text(name);
    await pumpUntil(t, tile, scroll: true);
    await t.pumpAndSettle();
    await tapShown(t, tile);
    await t.pumpAndSettle();
    final id = book.bills.firstWhere((b) => b.bill.name == name).id;

    Future<void> expense(String who) async {
      final before = book.view(id)!.bill.expenses.length;
      await tapShown(t, find.byKey(const Key('openAddExpense')));
      await t.pumpAndSettle();
      await tapShown(t, find.byKey(Key('paidBy-$who')));
      await t.pumpAndSettle();
      await enterShown(t, find.byKey(const Key('expenseAmount')), '10');
      await tapShown(t, find.byKey(const Key('addExpense')));
      for (var i = 0; i < 300 && book.view(id)!.bill.expenses.length == before; i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(book.view(id)!.bill.expenses.length, before + 1);
    }

    // Bob and Cat each paid 10.00 for all three.
    await expense('bob');
    await expense('cat');

    // No wallet: no settle-up button, a Pay row per person.
    await t.pumpAndSettle();
    await tapShown(t, find.byKey(const Key('openSettle')));
    await t.pumpAndSettle();
    await pumpUntil(t, find.byKey(const Key('payAnyHint')), scroll: true);
    expect(find.byKey(const Key('settleUp')), findsNothing);

    Future<void> payFromSheet(String who, String txid) async {
      final pay = find.text('You → $who');
      await pumpUntil(t, pay, scroll: true);
      await tapShown(t, pay);
      await pumpUntil(t, find.byKey(const Key('outsideQr')));
      await t.pumpAndSettle();
      if (txid.isNotEmpty) {
        await enterShown(t, find.byKey(const Key('outsideTxid')), txid);
      }
      await tapShown(t, find.byKey(const Key('paidOutside')));
      for (var i = 0;
          i < 300 && find.byKey(const Key('outsideQr')).evaluate().isNotEmpty;
          i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
      await t.pumpAndSettle();
      expect(find.byKey(const Key('outsideQr')), findsNothing);
    }

    final bobLine = book.view(id)!.toPay.firstWhere((l) => l.id == 'bob');
    final txid = 'cd' * 32;
    await payFromSheet('Bob', txid);
    expect(book.view(id)!.payments.single.reference, txid);
    expect(book.view(id)!.payments.single.zatoshi, bobLine.zat);
    expect(book.view(id)!.toPay.map((l) => l.id), ['cat']);

    // Cat's address changes while Cat's code is open: the code is taken
    // away, and the payment already sent is recorded as it was shown.
    final catLine = book.view(id)!.toPay.single;
    expect(catLine.id, 'cat');
    await pumpUntil(t, find.text('You → Cat'), scroll: true);
    await tapShown(t, find.text('You → Cat'));
    await pumpUntil(t, find.byKey(const Key('outsideQr')));
    await t.pumpAndSettle();
    await book.setAddress(billId: id, id: 'cat', address: catAddressAfter);
    await pumpUntil(t, find.byKey(const Key('outsideChanged')));
    expect(find.byKey(const Key('outsideQr')), findsNothing);
    await tapShown(t, find.byKey(const Key('outsideSentAsShown')));
    for (var i = 0;
        i < 300 && find.byKey(const Key('outsideChanged')).evaluate().isNotEmpty;
        i++) {
      await t.pump(const Duration(milliseconds: 100));
    }
    await t.pumpAndSettle();
    expect(find.byKey(const Key('outsideChanged')), findsNothing);
    expect(find.byKey(const Key('outsideSentAsShownRefusal')), findsNothing);
    final cat = book.view(id)!.payments.firstWhere((p) => p.to == 'cat');
    expect((cat.amount, cat.zatoshi), (catLine.carried, catLine.zat));
    expect(book.view(id)!.payments.length, 2);
    expect(book.view(id)!.toPay, isEmpty);

    // Bob and Cat were added by hand: the creator confirms each for them.
    for (var left = 2; left > 0; left--) {
      final confirm = find.byKey(const Key('confirm0'));
      await pumpUntil(t, confirm, scroll: true);
      await tapShown(t, confirm);
      for (var i = 0; i < 300 && book.view(id)!.toConfirm.length >= left; i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(book.view(id)!.toConfirm.length, left - 1);
    }
    await t.pumpAndSettle();
    for (final who in [book.me, 'bob', 'cat']) {
      await pumpUntil(t, find.byKey(Key('balance-$who')), scroll: true);
      expect(textOf(t, Key('balance-$who')), endsWith(': even'));
    }
    controller.dispose();
  });
}
