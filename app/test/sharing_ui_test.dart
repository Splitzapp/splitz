// Sharing a bill and joining it through the screens (SPEC §11): Ann's bill
// screen shows the code, Bob's bills list joins with it, and each list says
// how the shared bills last synced (§15.5). Two BillBooks share one
// in-memory relay.
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:splitz_app/src/bills/bill_book.dart';
import 'package:splitz_app/src/connect/controller.dart';
import 'package:splitz_app/src/ffi/zeconnect_ffi.dart' show MailboxRoute;
import 'package:splitz_app/ui/bills.dart';
import 'package:splitz_app/ui/sharing.dart';
import 'package:splitz_host/splitz_host.dart';

import 'fixtures.dart';

ConnectController unpaired() => ConnectController(
    route: MailboxRoute(relay: 'http://127.0.0.1:1', ohttpRelay: 'http://127.0.0.1:1/', keysHash: Uint8List(32)),
    store: MemorySessionStore());

Future<void> settle(WidgetTester t) async {
  for (var i = 0; i < 20; i++) {
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    await t.pump();
  }
  await t.pumpAndSettle();
}

void tall(WidgetTester t) {
  t.view.physicalSize = const Size(1200, 4000);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
}

/// A BillBook that counts the merges asked of it.
class _CountingMerges extends BillBook {
  _CountingMerges({required super.storage, required super.secrets, super.relay});
  int merges = 0;
  @override
  Future<void> merge(String billId,
      {required String from, required String into, required RemovalPlan reviewed}) {
    merges++;
    return super.merge(billId, from: from, into: into, reviewed: reviewed);
  }
}

Future<BillBook> device(WidgetTester t, SplitsRelay? relay) async {
  final b = BillBook(storage: InMemoryBillStorage(), secrets: InMemorySecretStore(), relay: relay);
  await t.runAsync(b.load);
  return b;
}

String textOf(WidgetTester t, Key k) {
  final w = t.widget(find.byKey(k));
  return w is SelectableText ? w.data! : (w as Text).data!;
}

void main() {
  testWidgets('Ann shares from the bill screen; Bob joins from the bills list', (t) async {
    tall(t);
    final relay = InMemorySplitsRelay();
    final ann = await device(t, relay);
    final bob = await device(t, relay);
    final id = (await t.runAsync(
        () => ann.createBill(name: 'Dinner', myName: 'Ann', currency: 'USD', people: const [])))!;

    await t.pumpWidget(MaterialApp(home: BillScreen(book: ann, controller: unpaired(), billId: id)));
    await t.tap(find.byKey(const Key('shareBill')));
    await settle(t);
    expect(find.byKey(const Key('shareQr')), findsOneWidget);
    final shown = t.widget<ShareCode>(find.byKey(const Key('shareCode')));
    expect(shown.whole, isFalse, reason: 'a relay is set: the short invite');
    final code = shown.code;
    await t.runAsync(ann.syncAll);

    await t.pumpWidget(MaterialApp(key: const Key('bob'), home: Scaffold(body: BillsPanel(book: bob, controller: unpaired()))));
    await settle(t);
    expect(textOf(t, const Key('syncStatus')), 'Shared bills have not synced yet.');
    await t.tap(find.byKey(const Key('joinBill')));
    await settle(t);
    await t.enterText(find.byKey(const Key('joinCode')), code);
    await t.enterText(find.byKey(const Key('joinName')), 'Bob');
    await t.enterText(find.byKey(const Key('joinAddress')), sapling4);
    await t.tap(find.byKey(const Key('joinScanned')));
    await settle(t);
    expect(textOf(t, const Key('joinRefusal')), notPayableHereWords);
    await t.enterText(find.byKey(const Key('joinAddress')), orchardUa4);
    await t.tap(find.byKey(const Key('joinScanned')));
    await settle(t);
    // Joined by the invite: the bill came through the relay, so there is no
    // answer for Ann to take; the bill opens.
    expect(find.byKey(const Key('answerQr')), findsNothing);
    expect(find.byKey(const Key('billHeadline')), findsOneWidget);
    expect(find.text('Dinner'), findsWidgets);
    expect([for (final p in bob.view(id)!.bill.participants) p.name], containsAll(['Ann', 'Bob']));
  });

  testWidgets('a code that is not a bill is refused on the join screen', (t) async {
    tall(t);
    final bob = await device(t, InMemorySplitsRelay());
    await t.pumpWidget(MaterialApp(home: Scaffold(body: BillsPanel(book: bob, controller: unpaired()))));
    await settle(t);
    await t.tap(find.byKey(const Key('joinBill')));
    await settle(t);
    await t.enterText(find.byKey(const Key('joinCode')), 'zcash:t1abc');
    await t.enterText(find.byKey(const Key('joinName')), 'Bob');
    await t.enterText(find.byKey(const Key('joinAddress')), orchardUa4);
    await t.tap(find.byKey(const Key('joinScanned')));
    await settle(t);
    expect(find.byKey(const Key('joinRefusal')), findsOneWidget);
    expect(bob.bills, isEmpty);
  });

  testWidgets('no relay: no sync line in the list', (t) async {
    final book = await device(t, null);
    await t.pumpWidget(MaterialApp(home: Scaffold(body: BillsPanel(book: book, controller: unpaired()))));
    await settle(t);
    expect(find.byKey(const Key('syncStatus')), findsNothing);
    expect(find.byKey(const Key('joinBill')), findsOneWidget);
  });

  testWidgets('the creator merges a name added by hand into who joined', (t) async {
    tall(t);
    final relay = InMemorySplitsRelay();
    final ann = await device(t, relay);
    final bob = await device(t, relay);
    final id = (await t.runAsync(() async {
      final id = await ann.createBill(
          name: 'Dinner', myName: 'Ann', currency: 'USD', people: const [('Bob', orchardUa4)]);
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
    expect(find.byKey(const Key('mergeConfirm')), findsOneWidget);
    // two Bobs: each is shown qualified (displayNameOf), so they can be told apart
    final v = ann.view(id)!;
    final added = v.nameOf('bob');
    final joined = v.nameOf(bob.me);
    expect(added, isNot(joined));
    expect([added, joined].every((n) => n.startsWith('Bob (')), isTrue);
    await t.tap(find.byKey(const Key('mergeFrom')));
    await settle(t);
    await t.tap(find.text(added).last);
    await settle(t);
    await t.tap(find.byKey(const Key('mergeInto')));
    await settle(t);
    await t.tap(find.text(joined).last);
    await settle(t);
    expect(textOf(t, const Key('mergeChange-bob')), '$added: share down by 5.00 USD');
    expect(textOf(t, Key('mergeChange-${bob.me}')), '$joined: share up by 5.00 USD');
    await t.tap(find.byKey(const Key('mergeConfirm')));
    await settle(t);
    expect(find.byKey(const Key('billHeadline')), findsOneWidget);
    expect(ann.view(id)!.bill.participant('bob'), isNull);
    await t.tap(find.byKey(const Key('billMenu')));
    await settle(t);
    expect(find.byKey(const Key('menuMerge')), findsNothing, reason: 'nothing left to merge');
    expect(find.byKey(const Key('closeBill')), findsOneWidget, reason: 'the creator may still close it');
  });

  for (final taps in [1, 2]) {
    testWidgets('Merge tapped $taps time(s) merges once', (t) async {
      tall(t);
      final relay = InMemorySplitsRelay();
      final ann = _CountingMerges(storage: InMemoryBillStorage(), secrets: InMemorySecretStore(), relay: relay);
      await t.runAsync(ann.load);
      final bob = await device(t, relay);
      final id = (await t.runAsync(() async {
        final id = await ann.createBill(
            name: 'Dinner', myName: 'Ann', currency: 'USD', people: const [('Bob', orchardUa4)]);
        await ann.addExpense(billId: id, paidBy: ann.me, amount: '10', among: {ann.me, 'bob'});
        final invite = (await ann.shareBill(id)).invite;
        await ann.syncAll();
        await bob.joinScanned(invite, myName: 'Bob', payTo: orchardUa2);
        await bob.syncAll();
        await ann.syncAll();
        return id;
      }))!;
      await t.pumpWidget(MaterialApp(home: MergeScreen(book: ann, billId: id)));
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
      for (var i = 0; i < taps; i++) {
        await t.tap(find.byKey(const Key('mergeConfirm')), warnIfMissed: false);
      }
      await settle(t);
      expect(ann.merges, 1);
      expect(ann.view(id)!.bill.participant('bob'), isNull);
    });
  }

  testWidgets('a creator owed money and owing nothing closes the bill from the menu', (t) async {
    tall(t);
    final relay = InMemorySplitsRelay();
    final ann = await device(t, relay);
    final bob = await device(t, relay);
    final id = (await t.runAsync(() async {
      final id = await ann.createBill(name: 'Dinner', myName: 'Ann', currency: 'USD', people: const []);
      final invite = (await ann.shareBill(id)).invite;
      await ann.syncAll();
      await bob.joinScanned(invite, myName: 'Bob', payTo: orchardUa2);
      await bob.syncAll();
      await ann.syncAll();
      await ann.addExpense(billId: id, paidBy: ann.me, amount: '10', among: {ann.me, bob.me});
      await ann.syncAll();
      await bob.syncAll();
      return id;
    }))!;
    expect(ann.view(id)!.closed, isFalse);
    expect(ann.view(id)!.toPay, isEmpty, reason: 'Ann owes nothing: no pay action would close it');

    // Bob, who did not create the bill, is offered no close.
    await t.pumpWidget(MaterialApp(home: BillScreen(book: bob, controller: unpaired(), billId: id)));
    await settle(t);
    if (find.byKey(const Key('billMenu')).evaluate().isNotEmpty) {
      await t.tap(find.byKey(const Key('billMenu')));
      await settle(t);
    }
    expect(find.byKey(const Key('closeBill')), findsNothing);
    // Settle up is greyed until the close, and the screen says who closes it.
    expect((t.widget(find.byKey(const Key('settleWaitsForClose'))) as Text).data,
        'Settling waits for Ann to close the bill.');

    await t.pumpWidget(MaterialApp(home: BillScreen(book: ann, controller: unpaired(), billId: id)));
    await settle(t);
    expect((t.widget(find.byKey(const Key('settleWaitsForClose'))) as Text).data,
        'Close the bill from the ⋯ menu to settle up.');
    await t.tap(find.byKey(const Key('billMenu')));
    await settle(t);
    expect(find.byKey(const Key('reopen')), findsNothing, reason: 'an open bill is not reopened');
    await t.tap(find.byKey(const Key('closeBill')));
    await settle(t);
    expect(ann.view(id)!.closed, isTrue);
    expect(find.byKey(const Key('closedNotice')), findsOneWidget);
    expect(find.byKey(const Key('settleWaitsForClose')), findsNothing);

    // Closed: the menu offers Reopen, not Close.
    await t.tap(find.byKey(const Key('billMenu')));
    await settle(t);
    expect(find.byKey(const Key('closeBill')), findsNothing);
    expect(find.byKey(const Key('reopen')), findsOneWidget);

    // Bob can now pay: his settle screen no longer waits for the close.
    await t.runAsync(() async {
      await ann.syncAll();
      await bob.syncAll();
    });
    expect(bob.view(id)!.closed, isTrue);
  });

  testWidgets('no relay: Ann takes Bob\'s answer on her share screen', (t) async {
    tall(t);
    final ann = await device(t, null);
    final bob = await device(t, null);
    final id = (await t.runAsync(
        () => ann.createBill(name: 'Dinner', myName: 'Ann', currency: 'USD', people: const [])))!;
    final answer = (await t.runAsync(() async {
      await bob.joinScanned((await ann.shareBill(id)).whole!, myName: 'Bob', payTo: orchardUa4);
      return bob.answerFor(id);
    }))!;
    await t.pumpWidget(MaterialApp(home: ShareBillScreen(book: ann, billId: id)));
    await settle(t);
    await t.enterText(find.byKey(const Key('answerCode')), 'nonsense');
    await t.tap(find.byKey(const Key('takeAnswer')));
    await settle(t);
    expect(textOf(t, const Key('answerWords')), isNot('Their answer is on the bill.'));
    await t.enterText(find.byKey(const Key('answerCode')), answer);
    await t.tap(find.byKey(const Key('takeAnswer')));
    await settle(t);
    expect(textOf(t, const Key('answerWords')), 'Their answer is on the bill.');
    expect([for (final p in ann.view(id)!.bill.participants) p.name], containsAll(['Ann', 'Bob']));
  });

  testWidgets('the bill menu shows the answer again; a bill joined by invite '
      'offers no such item', (t) async {
    tall(t);
    final ann = await device(t, null);
    final bob = await device(t, null);
    final id = (await t.runAsync(
        () => ann.createBill(name: 'Dinner', myName: 'Ann', currency: 'USD', people: const [])))!;
    final answer = (await t.runAsync(() async {
      await bob.joinScanned((await ann.shareBill(id)).whole!, myName: 'Bob', payTo: orchardUa4);
      return bob.answerFor(id);
    }))!;
    await t.pumpWidget(MaterialApp(home: BillScreen(book: bob, controller: unpaired(), billId: id)));
    await settle(t);
    await t.tap(find.byKey(const Key('billMenu')));
    await settle(t);
    await t.tap(find.byKey(const Key('menuAnswer')));
    await settle(t);
    expect(textOf(t, const Key('answerText')), answer);

    await t.pumpWidget(MaterialApp(home: BillScreen(book: ann, controller: unpaired(), billId: id, key: UniqueKey())));
    await settle(t);
    expect(find.byKey(const Key('menuAnswer')), findsNothing);
  });
}
