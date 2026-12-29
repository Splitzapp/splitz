// The New bill flow on screen: name, your name, currency, Create; the bill
// opens, and each person is added from it with "Add someone" and the
// payout dialog.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'bill_ui_test.dart' show settle;
import 'paid_by.dart';

export 'paid_by.dart';

/// On New bill: fills it in and taps Create bill. The bill screen opens.
Future<void> fillNewBill(
  WidgetTester t, {
  required String name,
  required String me,
  String? currency,
}) async {
  await t.enterText(find.byKey(const Key('billName')), name);
  await t.enterText(find.byKey(const Key('myName')), me);
  if (currency != null) {
    await t.enterText(find.byKey(const Key('billCurrency')), currency);
  }
  await t.tap(find.byKey(const Key('createBill')));
  await settle(t);
}

/// On a bill's screen: "Add someone" named [name], paid by [paid], or left
/// with no way to be paid when [paid] is null.
Future<void> addSomeone(WidgetTester t, String name, PaidBy? paid) async {
  await t.ensureVisible(find.byKey(const Key('addSomeone')));
  await t.tap(find.byKey(const Key('addSomeone')));
  await t.pumpAndSettle();
  await t.enterText(find.byKey(const Key('someoneName')), name);
  await t.tap(find.byKey(const Key('someoneAdd')));
  await settle(t);
  switch (paid) {
    case null:
      await t.tap(find.text('Cancel'));
    case PaidZec(:final address, :final public):
      await t.enterText(find.byKey(const Key('editAddress')), address);
      if (public) {
        await t.pump();
        await t.tap(find.byKey(const Key('usePublic')));
      }
      await t.tap(find.byKey(const Key('saveAddress')));
    case PaidUsdc(:final chainLabel, :final address):
      await t.tap(find.byKey(const Key('payKind-usdc')));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const Key('payChain')));
      await t.pumpAndSettle();
      await t.tap(find.text(chainLabel).last);
      await t.pumpAndSettle();
      await t.enterText(find.byKey(const Key('payUsdc')), address);
      await t.tap(find.byKey(const Key('saveAddress')));
    case PaidCash():
      await t.tap(find.byKey(const Key('payKind-cash')));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const Key('saveAddress')));
  }
  await settle(t);
}

/// From New bill: creates [name] with [people] added, and goes back to the
/// screen New bill was opened from when [back].
Future<void> newBillOnScreen(
  WidgetTester t, {
  required String name,
  required String me,
  String? currency,
  List<(String, PaidBy?)> people = const [],
  bool back = true,
}) async {
  await fillNewBill(t, name: name, me: me, currency: currency);
  for (final (n, paid) in people) {
    await addSomeone(t, n, paid);
  }
  if (back) {
    await t.pageBack();
    await t.pumpAndSettle();
  }
}
