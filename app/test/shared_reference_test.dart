// A payment to confirm that names a transaction or swap another payment on
// this device names too says so, with the other bill's name, before it can
// be confirmed (docs/APP.md §8).
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:splitz_app/src/bills/bill_book.dart';
import 'package:splitz_app/src/connect/native.dart';
import 'package:splitz_app/ui/settle.dart' show SettleScreen;
import 'package:splitz_core/host.dart' as splitz;
import 'package:splitz_host/splitz_host.dart';

import 'bill_book_test.dart' show AddedPerson;
import 'bill_ui_test.dart' show settle, tall, textOf, unpaired;
import 'fixtures.dart';

final tx = 'ab' * 32, otherTx = 'cd' * 32;

/// Somebody added by hand who writes several entries, each under an id of
/// its own.
class Payer extends AddedPerson {
  Payer(super.me);
  static final _random = Random(1);
  @override
  splitz.Randomness get randomBytes =>
      (n) => Uint8List.fromList([for (var i = 0; i < n; i++) _random.nextInt(256)]);
}

void main() {
  setUpAll(loadConnectLibrary);

  late InMemoryBillStorage storage;
  late BillBook book;
  var n = 0;

  setUp(() async {
    storage = InMemoryBillStorage();
    book = BillBook(storage: storage, secrets: InMemorySecretStore());
    await book.load();
  });

  /// A closed bill of this device's, where Ann, Cat and Dan owe it.
  Future<String> bill(String name) async {
    final id = await book.createBill(name: name, myName: 'Me', currency: 'USD', people: [
      ('Ann', orchardUa2),
      ('Cat', orchardUa4),
      ('Dan', orchardUa2),
    ]);
    await book.setRate(billId: id, typed: '1391.88');
    await book.addExpense(billId: id, paidBy: book.me, amount: '40', among: {book.me, 'ann', 'cat', 'dan'});
    await book.close(id);
    return id;
  }

  /// Records that [from], added by hand, paid [to], or this device, 5.00.
  Future<void> paid(String id, {String from = 'ann', String? to, String method = 'shieldedZec', String? ref}) async {
    await BillStore(storage).merge(id, [
      splitz.recordPayment(
        host: Payer(from),
        paymentId: 'p${n++}',
        to: to ?? book.me,
        amount: 500,
        method: method,
        reference: ref,
        zatoshi: method == 'cash' ? null : 359226,
      ),
    ]);
    await book.refresh();
  }

  /// The words beside each payment to confirm on [id], by payer.
  Map<String, String?> words(String id) {
    final v = book.view(id)!;
    return {
      for (final l in v.toConfirm) '${l.payment.from}>${l.payment.to == book.me ? 'me' : l.payment.to}': book.sharedReferenceWords(v, l),
    };
  }

  String said(String where, [String what = 'transaction']) =>
      'Another payment names this $what too: on $where. Confirm this one only if the $what paid for it as well.';

  test('one transaction on two bills: each names the other, also once one is confirmed', () async {
    final dinner = await bill('Dinner'), taxi = await bill('Taxi');
    await paid(dinner, ref: tx);
    expect(words(dinner), {'ann>me': null}, reason: 'one payment names it');
    await paid(taxi, ref: tx);
    expect(words(dinner), {'ann>me': said('another bill, "Taxi"')});
    expect(words(taxi), {'ann>me': said('another bill, "Dinner"')});
    final line = book.view(dinner)!.toConfirm.single;
    await book.confirmReceived(
        billId: dinner, paymentId: line.payment.id, reviewedDigest: line.digest, confirmer: line.confirmer);
    expect(book.view(dinner)!.toConfirm, isEmpty, reason: 'a warning: it can be confirmed');
    expect(words(taxi), {'ann>me': said('another bill, "Dinner"')});
  });

  test('written in capitals or with spaces round it, it is the same transaction; three bills are listed', () async {
    final a = await bill('A'), b = await bill('B'), c = await bill('C');
    await paid(a, ref: tx);
    await paid(b, ref: ' ${tx.toUpperCase()}\n');
    await paid(c, from: 'cat', ref: tx);
    final here = words(c)['cat>me']!;
    expect(here, anyOf(said('other bills, "A" and "B"'), said('other bills, "B" and "A"')));
  });

  test('twice on one bill, from one payer or two', () async {
    for (final second in ['ann', 'cat']) {
      final id = await bill('Dinner $second');
      final ref = (second == 'ann' ? '1a' : '2b') * 32;
      await paid(id, ref: ref);
      await paid(id, from: second, ref: ref);
      expect(words(id).values.toSet(), {said('this bill')}, reason: second);
    }
  });

  test('on this bill and another', () async {
    final a = await bill('A'), b = await bill('B');
    await paid(a, ref: tx);
    await paid(a, from: 'cat', ref: tx);
    await paid(b, ref: tx);
    expect(words(a)['ann>me'], said('this bill and on another bill, "B"'));
  });

  test('a swap reference is compared the same way', () async {
    final a = await bill('A'), b = await bill('B');
    await paid(a, method: swapMethod, ref: 'corr-1');
    await paid(b, method: swapMethod, ref: 'corr-1');
    expect(words(a), {'ann>me': said('another bill, "B"', 'swap')});
    // A payment recorded in ZEC under a swap's reference names it too.
    final c = await bill('C');
    await paid(c, method: 'swap', ref: tx);
    await paid(b, from: 'cat', ref: tx);
    expect(words(b)['cat>me'], said('another bill, "C"'));
  });

  test('honest payments say nothing: other transactions, one settle-up that pays several people on '
      'the bill, no reference, and cash', () async {
    final a = await bill('A'), b = await bill('B');
    await paid(a, ref: tx);
    await paid(b, ref: otherTx);
    expect([...words(a).values, ...words(b).values], everyElement(isNull));
    // Ann pays this device and Dan, for whom this device confirms, at once.
    await paid(a, to: 'dan', ref: tx);
    expect(words(a), {'ann>me': null, 'ann>dan': null});
    final c = await bill('C');
    await paid(b, from: 'cat');
    await paid(c);
    // Cash, whatever reference its record carries: the screen shows none.
    await paid(c, from: 'cat', method: 'cash', ref: tx);
    expect(words(a).values, everyElement(isNull));
    await paid(b, from: 'dan', ref: ' ');
    await paid(c, from: 'dan', ref: '');
    expect([...words(b).values, ...words(c).values], everyElement(isNull));
  });

  testWidgets('the settle screen says it above the confirm button, which stays live', (t) async {
    tall(t);
    late String dinner, taxi;
    await t.runAsync(() async {
      dinner = await bill('Dinner');
      taxi = await bill('Taxi');
      await paid(dinner, ref: tx);
    });
    await t.pumpWidget(MaterialApp(home: SettleScreen(book: book, controller: unpaired(), billId: dinner)));
    await settle(t);
    expect(find.byKey(const Key('confirm0')), findsOneWidget);
    expect(find.byKey(const Key('confirmShared0')), findsNothing);
    // The second record arrives while the screen is open.
    await t.runAsync(() => paid(taxi, ref: tx));
    await settle(t);
    expect(textOf(t, const Key('confirmShared0')), said('another bill, "Taxi"'));
    expect(t.getTopLeft(find.byKey(const Key('confirmShared0'))).dy,
        lessThan(t.getTopLeft(find.byKey(const Key('confirm0'))).dy));
    await t.tap(find.byKey(const Key('confirm0')));
    await settle(t);
    expect(book.view(dinner)!.toConfirm, isEmpty);
  });
}
