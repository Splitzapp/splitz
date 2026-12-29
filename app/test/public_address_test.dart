// Transparent Zcash addresses: taken only by the person's choice, kept after
// a shielded one, shown as public where they are entered and before they are
// paid, and paid by the wallet beside shielded ones, on testnet and mainnet
// (SPEC §9.1, §14.2; CONNECT §6.2 rules 1 and 13).
import 'dart:io' show HttpOverrides;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:splitz_app/src/bills/bill_book.dart';
import 'package:splitz_app/src/bills/direct_pays.dart';
import 'package:splitz_app/src/connect/controller.dart';
import 'package:splitz_app/src/connect/mailbox.dart';
import 'package:splitz_app/src/connect/native.dart';
import 'package:splitz_app/src/connect/payee.dart';
import 'package:splitz_app/src/ffi/zeconnect_ffi.dart';
import 'package:splitz_app/src/settle_form.dart';
import 'package:splitz_app/ui/bills.dart';
import 'package:splitz_app/ui/home.dart';
import 'package:splitz_app/ui/payouts.dart';
import 'package:splitz_core/splitz_core.dart' as protocol;
import 'package:splitz_host/splitz_host.dart';

import 'bill_book_test.dart' show seeded;
import 'bill_ui_test.dart' show settle, tall, textOf, unpaired, visibleText;
import 'fixtures.dart';
import 'join_scan_test.dart' show annShares, device, launcher;
import 'local_mailbox.dart';
import 'test_wallet.dart';

const port = int.fromEnvironment('SPLITZ_PUBLIC_PORT', defaultValue: 18823);

Matcher refusedWith(String words) => throwsA(
  isA<BillRefusal>().having((e) => e.words, 'words', words),
);

protocol.Payout zec(String a) => protocol.Payout(type: 'zec', address: a);

void main() {
  late LocalMailbox server;
  const now = 1800000000;

  setUpAll(() async {
    loadConnectLibrary();
    const bin = String.fromEnvironment('SPLITZ_MAILBOX_BIN');
    server = await startLocalMailbox(bin, port);
  });
  tearDownAll(() => server.kill());

  Future<(ConnectController, TestWallet)> paired(Network network) async {
    // The widget tests in this file replace HTTP for all of it.
    HttpOverrides.global = null;
    final c = ConnectController(
      route: server.route,
      store: MemorySessionStore(),
      mailbox: Mailbox(server.route),
      clock: () => now,
      pollEvery: const Duration(hours: 1),
    );
    await c.open();
    await c.startPairing();
    final w = TestWallet(multi: true, network: network, now: () => now);
    await w.pair(c.offerText!, () => c.poll());
    await c.confirmCodes();
    return (c, w);
  }

  Future<(BillBook, String)> bill([Network? network = Network.test]) async {
    final book = BillBook(
      storage: InMemoryBillStorage(),
      secrets: await seeded(),
      network: network,
    );
    await book.load();
    final id = await book.createBill(
      name: 'Dinner',
      myName: 'Ann',
      currency: 'USD',
      people: const [],
    );
    return (book, id);
  }

  test('the kind of an address follows its receivers', () {
    for (final a in [
      transparent7,
      publicTestP2pkh,
      publicTestP2sh,
      publicMainP2pkh,
      publicMainP2sh,
    ]) {
      expect(payeeKind(a), PayeeKind.public, reason: a);
    }
    for (final a in [orchardUa2, mainOrchardUa4, saplingOrchardUa8]) {
      expect(payeeKind(a), PayeeKind.shielded, reason: a);
    }
    for (final a in [
      tex9,
      sapling4,
      mainSapling4,
      saplingOnlyUa4,
      p2pkhSaplingUa4,
      '',
      't1',
      // One character changed: the checksum fails.
      '${publicMainP2pkh.substring(0, 10)}X${publicMainP2pkh.substring(11)}',
      ' $transparent7',
    ]) {
      expect(payeeKind(a), isNull, reason: a);
    }
  });

  test('a choice holds for the address it was made for', () {
    final c = PublicChoice();
    expect(c.allows(transparent7), isFalse);
    expect(c.allows(''), isFalse);
    c.set(transparent7, true);
    expect(c.allows(' $transparent7 '), isTrue);
    expect(c.allows(publicTestP2sh), isFalse);
    c.set(transparent7, false);
    expect(c.allows(transparent7), isFalse);
  });

  test('a public address is taken only when chosen, and on its network', () async {
    for (final (network, own, other) in [
      (Network.test, [transparent7, publicTestP2sh], publicMainP2pkh),
      (Network.main, [publicMainP2pkh, publicMainP2sh], transparent7),
    ]) {
      final (book, id) = await bill(network);
      for (final (i, a) in own.indexed) {
        await expectLater(
          book.addPerson(billId: id, name: 'P$i', payout: zec(a)),
          refusedWith(publicUnchosenWords),
        );
        final who = await book.addPerson(billId: id, name: 'P$i', payout: zec(a), public: true);
        expect(book.view(id)!.bill.participant(who)!.publishedAddress, a);
      }
      // The choice opens no other address.
      for (final bad in [other, tex9, sapling4, saplingOnlyUa4, p2pkhSaplingUa4]) {
        await expectLater(
          book.addPerson(billId: id, name: 'Bad', payout: zec(bad), public: true),
          refusedWith(notPayableHereWords),
          reason: bad,
        );
      }
      expect(book.view(id)!.bill.participants, hasLength(3));
    }
  });

  test('a shielded address stays first, whichever was given first', () async {
    final (book, id) = await bill();
    protocol.Participant bob() => book.view(id)!.bill.participant('bob')!;
    await book.addPerson(billId: id, name: 'Bob', payout: zec(orchardUa2));
    await book.setPayout(billId: id, id: 'bob', payout: zec(transparent7), public: true);
    expect(bob().payouts.map((p) => p.address), [orchardUa2, transparent7]);
    expect((bob().payTo, bob().publishedAddress), (orchardUa2, orchardUa2));

    await book.addPerson(billId: id, name: 'Cat', payout: zec(transparent7), public: true);
    await book.setPayout(billId: id, id: 'cat', payout: zec(orchardUa4));
    final cat = book.view(id)!.bill.participant('cat')!;
    expect(cat.payouts.map((p) => p.address), [orchardUa4, transparent7]);
    expect((cat.payTo, cat.publishedAddress), (orchardUa4, orchardUa4));

    // USDC first keeps the order of the two behind it.
    await book.setPayout(
      billId: id,
      id: 'bob',
      payout: const protocol.Payout(type: 'swap', asset: 'USDC', chain: 'base', address: '0x1'),
    );
    expect(bob().payouts.map((p) => p.address), ['0x1', orchardUa2, transparent7]);
  });

  for (final (network, shielded, publics) in [
    (Network.test, orchardUa2, [transparent7, publicTestP2sh]),
    (Network.main, mainOrchardUa2, [publicMainP2pkh, publicMainP2sh]),
  ]) {
    test('on ${network.name}net one request pays shielded and public payees, each marked', () async {
      final (c, w) = await paired(network);
      final book = BillBook(storage: InMemoryBillStorage(), secrets: await seeded(), network: network);
      book.attach(c);
      await book.load();
      final id = await book.createBill(name: 'D', myName: 'Ann', currency: 'USD', people: const []);
      await book.addPerson(billId: id, name: 'Bob', payout: zec(shielded));
      await book.addPerson(billId: id, name: 'Key', payout: zec(publics[0]), public: true);
      await book.addPerson(billId: id, name: 'Script', payout: zec(publics[1]), public: true);
      await book.setRate(billId: id, typed: '1391.88');
      for (final who in ['bob', 'key', 'script']) {
        await book.addExpense(billId: id, paidBy: who, amount: '10', among: {book.me});
      }
      final v = book.view(id)!;
      expect(v.unpayable, isEmpty);
      expect(await book.settleUp(id, c, reviewedUri: v.owed!.uri), isNull);
      final req = await w.nextRequest();
      expect(
        {for (final p in req.payments) p.address: (p.label, p.transparent, p.memo)},
        {
          shielded: ('Bob', false, null),
          publics[0]: ('Key', true, null),
          publics[1]: ('Script', true, null),
        },
      );
      c.dispose();
    });
  }

  test('an address made public after the review is not paid', () async {
    final (c, _) = await paired(Network.test);
    final (book, id) = await bill();
    book.attach(c);
    await book.addPerson(billId: id, name: 'Bob', payout: zec(orchardUa2));
    await book.setRate(billId: id, typed: '1391.88');
    await book.addExpense(billId: id, paidBy: 'bob', amount: '10', among: {book.me});
    final reviewed = book.view(id)!.owed!.uri;
    await book.setPayout(billId: id, id: 'bob', payout: const protocol.Payout(type: 'cash'));
    await book.addPerson(billId: id, name: 'Cat', payout: zec(transparent7), public: true);
    await book.addExpense(billId: id, paidBy: 'cat', amount: '10', among: {book.me});
    expect(await book.settleUp(id, c, reviewedUri: reviewed), 'The bill changed. Check the amounts.');
    expect(c.requests, isEmpty);
    c.dispose();
  });

  test('a direct payment needs the choice for each address, and names the row', () async {
    final (c, w) = await paired(Network.test);
    const rows = [(orchardUa2, '0.1'), (transparent7, '0.2')];
    final (unchosen, _) = paymentSpecs(rows);
    expect(
      await c.requestPayment(unchosen!),
      'Payee 2 (${shortForm(transparent7)}): $publicUnchosenWords',
    );
    expect(c.requests, isEmpty);
    final (chosen, _) = paymentSpecs(rows, public: (i) => i == 1);
    expect(await c.requestPayment(chosen!), isNull);
    final req = await w.nextRequest();
    expect(req.payments.map((p) => p.transparent), [false, true]);
    // The choice opens no address that is not paid at all.
    for (final bad in [tex9, sapling4, saplingOnlyUa4]) {
      expect(
        await c.requestPayment([PaymentSpec(address: bad, amountZat: 1, label: null, transparent: true)]),
        notPayableWords,
        reason: bad,
      );
    }
    c.dispose();
  });

  test('a direct payment read back from storage is still marked', () {
    final kept = DirectPay(
      id: '5a' * 16,
      at: now,
      payments: const [
        PaymentSpec(address: orchardUa2, amountZat: 1, label: null),
        PaymentSpec(address: transparent7, amountZat: 2, label: 'Shop', transparent: true),
      ],
    );
    expect(DirectPay.decode(kept.encode()).payments, kept.payments);
  });

  testWidgets('the settle screen says a public payee is public, as §14.2 asks', (t) async {
    tall(t);
    late BillBook book;
    late String id;
    await t.runAsync(() async {
      (book, id) = await bill();
      await book.addPerson(billId: id, name: 'Bob', payout: zec(orchardUa2));
      await book.addPerson(billId: id, name: 'Key', payout: zec(transparent7), public: true);
      await book.addPerson(billId: id, name: 'Script', payout: zec(publicTestP2sh), public: true);
      await book.setRate(billId: id, typed: '1391.88');
      for (final who in ['bob', 'key', 'script']) {
        await book.addExpense(billId: id, paidBy: who, amount: '10', among: {book.me});
      }
    });
    await t.pumpWidget(MaterialApp(home: SettleScreen(book: book, controller: unpaired(), billId: id)));
    await settle(t);
    final v = book.view(id)!;
    for (final (i, l) in v.toPay.indexed) {
      expect(
        find.byKey(Key('toPayPublic$i')),
        l.to == 'Bob' ? findsNothing : findsOneWidget,
        reason: l.to,
      );
    }
    List<String> failing(List<String> shown) => [
      for (final f in checkPayerReview(
        obligation: v.owed!,
        folded: v.folded,
        visibleText: shown,
        reasonWords: unpayableWords,
        publicWords: publicWords,
      ))
        f.rule.name,
    ];
    final shown = visibleText(t);
    final before = failing(shown);
    expect(before, isNot(contains(ReviewRule.publicOutput.name)));
    // Control: with one of the two notes gone, the check asks for it.
    final less = [...shown]..remove(publicWords);
    expect(failing(less), contains(ReviewRule.publicOutput.name));
  });

  testWidgets('the payout dialog takes a public address once its box is ticked', (t) async {
    tall(t);
    late BillBook book;
    late String id;
    await t.runAsync(() async {
      (book, id) = await bill();
      await book.addPerson(billId: id, name: 'Bob');
    });
    await t.pumpWidget(MaterialApp(home: BillScreen(book: book, controller: unpaired(), billId: id)));
    Future<void> openBob() async {
      await t.tap(find.byKey(const Key('editAddress-bob')));
      await settle(t);
    }

    Future<void> save() async {
      await t.tap(find.byKey(const Key('saveAddress')));
      await settle(t);
    }

    String? paidAt() => book.view(id)!.bill.participant('bob')!.publishedAddress;
    const field = Key('editAddress');

    await openBob();
    expect(find.byKey(const Key('usePublic')), findsNothing);
    await t.enterText(find.byKey(field), orchardUa2);
    await t.pump();
    expect(find.byKey(const Key('usePublic')), findsNothing, reason: 'shielded');
    await t.enterText(find.byKey(field), transparent7);
    await t.pump();
    expect(textOf(t, const Key('public')), publicWords);
    await save();
    expect(paidAt(), isNull, reason: 'not ticked');
    expect(find.text(publicUnchosenWords), findsOneWidget);

    await openBob();
    await t.enterText(find.byKey(field), transparent7);
    await t.pump();
    await t.tap(find.byKey(const Key('usePublic')));
    await t.pump();
    // Another public address in its place is asked about again.
    await t.enterText(find.byKey(field), publicTestP2sh);
    await t.pump();
    expect(t.widget<CheckboxListTile>(find.byKey(const Key('usePublic'))).value, isFalse);
    await t.tap(find.byKey(const Key('usePublic')));
    await t.pump();
    await save();
    expect(paidAt(), publicTestP2sh);
    expect(payoutText(book.view(id)!.bill.participant('bob')!), endsWith(' (public)'));

    // A shielded one goes ahead of it, and a public one then says so.
    await openBob();
    await t.enterText(find.byKey(field), orchardUa2);
    await save();
    expect(paidAt(), orchardUa2);
    await openBob();
    await t.enterText(find.byKey(field), transparent7);
    await t.pump();
    expect(textOf(t, const Key('public')), contains('The shielded address already on the bill is paid first.'));
  });

  testWidgets('joining with a public address asks for the choice', (t) async {
    tall(t);
    final ann = await device(t);
    final bob = await device(t);
    final code = await annShares(t, ann);
    final joined = <(String, String?)>[];
    await t.pumpWidget(launcher(bob, (_) async => code, joined));
    await t.tap(find.byKey(const Key('openJoin')));
    await settle(t);
    await t.tap(find.byKey(const Key('scanJoinCode')));
    await settle(t);
    await t.enterText(find.byKey(const Key('joinName')), 'Bob');
    await t.enterText(find.byKey(const Key('joinAddress')), transparent7);
    await t.tap(find.byKey(const Key('joinScanned')));
    await settle(t);
    expect(textOf(t, const Key('joinRefusal')), publicUnchosenWords);
    expect(bob.bills, isEmpty);
    await t.tap(find.byKey(const Key('usePublic')));
    await t.pump();
    await t.tap(find.byKey(const Key('joinScanned')));
    await settle(t);
    expect(joined, hasLength(1));
    expect(bob.view(joined.single.$1)!.bill.participant(bob.me)!.publishedAddress, transparent7);
  });

  testWidgets('paying addresses directly: each public row has its own box, and a sent form is empty', (t) async {
    tall(t);
    late ConnectController c;
    late TestWallet w;
    await t.runAsync(() async => (c, w) = await paired(Network.test));
    await t.pumpWidget(MaterialApp(home: Scaffold(body: DirectPayPanel(controller: c))));
    await t.tap(find.byKey(const Key('addPayee')));
    await t.pump();
    for (final (i, a) in [transparent7, publicTestP2sh].indexed) {
      await t.enterText(find.byKey(Key('address$i')), a);
      await t.enterText(find.byKey(Key('amount$i')), '0.5');
    }
    await t.pump();
    await t.tap(find.byKey(const Key('usePublic0')));
    await t.pump();
    await t.tap(find.byKey(const Key('request')));
    await settle(t);
    expect(textOf(t, const Key('refusal')), startsWith('Payee 2 ('));
    expect(c.requests, isEmpty);
    await t.tap(find.byKey(const Key('usePublic1')));
    await t.pump();
    await t.tap(find.byKey(const Key('request')));
    await settle(t);
    expect(c.requests, hasLength(1));
    final req = (await t.runAsync(w.nextRequest))!;
    expect(req.payments.every((p) => p.transparent), isTrue);
    // The address typed again is asked about again.
    await t.enterText(find.byKey(const Key('address0')), transparent7);
    await t.pump();
    expect(t.widget<CheckboxListTile>(find.byKey(const Key('usePublic0'))).value, isFalse);
    final sent = c.requests.single;
    await t.pumpWidget(MaterialApp(home: Scaffold(body: RequestDetails(request: sent, controller: c))));
    expect(find.textContaining(' (public)'), findsNWidgets(2));
    c.dispose();
  });
}
