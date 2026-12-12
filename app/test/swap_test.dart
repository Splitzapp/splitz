// Paying somebody who asked for USDC (a `swap` payout, SPEC §9.1) or
// cash: the payouts written, the rate warnings, the cash record, and the
// chains a USDC payout may name. The swap itself is the connected wallet's
// (swap_wallet_test.dart); Splitz asks no swap provider.
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:splitz_app/src/bills/bill_book.dart';
import 'package:splitz_app/src/connect/native.dart';
import 'package:splitz_app/src/ffi/zeconnect_ffi.dart' show Network;
import 'package:splitz_app/ui/payouts.dart' show usdcChains;
import 'package:splitz_core/splitz_core.dart' as protocol;
import 'package:splitz_host/splitz_host.dart';

import 'bill_sync_test.dart' show CountingRelay, device;
import 'fixtures.dart';
import 'swap_fixtures.dart' show tokensBody;

const usdcBase = protocol.Payout(
  type: 'swap',
  asset: 'USDC',
  chain: 'base',
  address: '0x1111111111111111111111111111111111111111',
);

/// A USD bill at 1391.88 on mainnet where Ann (this device) owes Bob 10.00,
/// Bob paid by [bob]; Cat is paid in ZEC and owed nothing.
Future<(BillBook, String)> annOwesBob({
  protocol.Payout bob = usdcBase,
  InMemoryBillStorage? storage,
  InMemorySecretStore? secrets,
}) async {
  final book = BillBook(
    storage: storage ?? InMemoryBillStorage(),
    secrets: secrets ?? InMemorySecretStore(),
    network: Network.main,
  );
  await book.load();
  final id = await book.createBill(
    name: 'Trip',
    myName: 'Ann',
    currency: 'USD',
    people: [('Bob', ''), ('Cat', mainSapling4)],
    payoutAt: {0: bob},
  );
  await book.setRate(billId: id, typed: '1391.88');
  await book.addExpense(
    billId: id,
    paidBy: 'bob',
    amount: '20',
    among: {book.me, 'bob'},
  );
  return (book, id);
}

Future<String?> refusal(Future<void> Function() f) async {
  try {
    await f();
    return null;
  } on BillRefusal catch (e) {
    return e.words;
  }
}

const held = 'Held until Bob confirms the payment you already sent.';

void main() {
  setUpAll(loadConnectLibrary);

  group('a USDC payout', () {
    test('is its own lane: never in the request, nobody else paid in cash by it', () async {
      final (book, id) = await annOwesBob();
      final v = book.view(id)!;
      expect(v.toPay, isEmpty);
      expect(v.unpayable, isEmpty);
      expect((v.swapsToPay.single.id, v.swapsToPay.single.minor), ('bob', 1000));
      expect(
        await refusal(() => book.recordCash(billId: id, to: 'bob')),
        'The bill changed. Check the amounts.',
      );
    });

    test('the chains offered are those 1Click lists USDC on exactly once', () {
      final tokens = (jsonDecode(tokensBody) as List).cast<Map<String, dynamic>>();
      final perChain = <String, int>{};
      for (final t in tokens.where((t) => t['symbol'] == 'USDC')) {
        perChain.update(t['blockchain'] as String, (n) => n + 1, ifAbsent: () => 1);
      }
      final once = {for (final e in perChain.entries) if (e.value == 1) e.key};
      expect(usdcChains.toSet(), once);
      expect(usdcChains, hasLength(15));
      expect(usdcChains, contains('base'));
      expect(usdcChains, isNot(contains('hypercore')), reason: 'listed twice');
    });
  });

  group('a payout', () {
    for (final (p, words) in [
      (
        const protocol.Payout(type: 'swap', asset: 'USDC', chain: '', address: '0x1'),
        'Pick the chain USDC arrives on.',
      ),
      (
        const protocol.Payout(type: 'swap', asset: 'USDT', chain: 'base', address: '0x1'),
        'Pick the chain USDC arrives on.',
      ),
      (
        const protocol.Payout(type: 'swap', asset: 'USDC', chain: 'base', address: '0x1 2'),
        'Enter the USDC address on base.',
      ),
      (
        const protocol.Payout(type: 'swap', asset: 'USDC', chain: 'base', address: '  '),
        'Enter the USDC address on base.',
      ),
      (
        const protocol.Payout(type: 'zec', address: ''),
        'Nobody can be paid without an address.',
      ),
    ]) {
      test('${p.type} ${p.asset}/${p.chain}/"${p.address}" is refused', () async {
        expect(await refusal(() => annOwesBob(bob: p)), words);
      });
    }

    test('moves a person between lanes and keeps the others ranked', () async {
      final (book, id) = await annOwesBob(
        bob: const protocol.Payout(type: 'zec', address: mainSapling4),
      );
      List<String> types() => [
        for (final p in book.view(id)!.bill.participant('bob')!.payouts) p.type,
      ];
      expect(book.view(id)!.toPay.single.id, 'bob');
      await book.setPayout(billId: id, id: 'bob', payout: usdcBase);
      expect(types(), ['swap', 'zec']);
      expect(book.view(id)!.toPay, isEmpty);
      expect(book.view(id)!.swapsToPay.single.id, 'bob');
      await book.setPayout(
        billId: id,
        id: 'bob',
        payout: const protocol.Payout(type: 'cash'),
      );
      expect(types(), ['cash', 'swap', 'zec']);
      expect(book.view(id)!.cashToPay.single.id, 'bob');
      await book.setAddress(billId: id, id: 'bob', address: mainSapling4);
      expect(types(), ['zec', 'cash', 'swap']);
      expect(book.view(id)!.toPay.single.id, 'bob');
    });
  });

  group('the rate set by somebody this device pays', () {
    /// Bob creates the bill, prices it, and is paid by [bobPaid]; Ann joins
    /// and owes him 10.00. The creator's rate decides (SPEC §10.1).
    Future<BillView> bobPricedIt(protocol.Payout bobPaid) async {
      final relay = CountingRelay();
      final bob = await device(relay);
      final id = await bob.createBill(name: 'Trip', myName: 'Bob', currency: 'USD', people: const []);
      await bob.setRate(billId: id, typed: '1391.88');
      await bob.setPayout(billId: id, id: bob.me, payout: bobPaid);
      final share = await bob.shareBill(id);
      await bob.syncAll();
      final ann = await device(relay);
      await ann.joinScanned(share.invite, myName: 'Ann', payTo: sapling4);
      await ann.syncAll();
      await bob.syncAll();
      await bob.addExpense(billId: id, paidBy: bob.me, amount: '20', among: {bob.me, ann.me});
      await bob.syncAll();
      await ann.syncAll();
      final v = ann.view(id)!;
      expect(v.folded.rateAuthor, bob.me);
      return v;
    }

    const warning = 'The rate was set by Bob, who this request pays.';

    test('a swap payee who set the rate is warned of: the deposit is priced at it', () async {
      final v = await bobPricedIt(usdcBase);
      expect(v.swapsToPay.single.to, 'Bob');
      expect(v.rateWarnings, contains(warning));
    });

    test('a ZEC payee who set the rate is warned of, as before', () async {
      final v = await bobPricedIt(const protocol.Payout(type: 'zec', address: orchardUa2));
      expect(v.toPay.single.to, 'Bob');
      expect(v.rateWarnings, contains(warning));
    });

    test('a cash payee who set the rate is not: cash is paid in dollars', () async {
      final v = await bobPricedIt(const protocol.Payout(type: 'cash'));
      expect(v.cashToPay.single.to, 'Bob');
      expect(v.rateWarnings, isNot(contains(warning)));
    });

    test('a rate this device set warns of nobody', () async {
      final (book, id) = await annOwesBob();
      expect(book.view(id)!.folded.rateAuthor, book.me);
      expect(book.view(id)!.rateWarnings.where((w) => w.startsWith('The rate was set by')), isEmpty);
    });
  });

  group('cash', () {
    test('asked for, recorded once, and held for confirmation', () async {
      final (book, id) = await annOwesBob(
        bob: const protocol.Payout(type: 'cash'),
      );
      var v = book.view(id)!;
      expect(v.cashToPay.single.minor, 1000);
      expect(v.swapsToPay, isEmpty);
      expect(v.unpayable, isEmpty);
      await book.recordCash(billId: id, to: 'bob');
      v = book.view(id)!;
      expect(v.payments.single.method, 'cash');
      expect(v.payments.single.amount, 1000);
      expect(v.closed, isTrue);
      expect(v.cashToPay, isEmpty);
      expect(await refusal(() => book.recordCash(billId: id, to: 'bob')), held);
    });

    test('records the amount the person confirmed handing over, not the debt '
        'as it moved since', () async {
      final (book, id) = await annOwesBob(bob: const protocol.Payout(type: 'cash'));
      final shown = book.view(id)!.cashToPay.single;
      await book.addExpense(billId: id, paidBy: 'bob', amount: '10', among: {book.me, 'bob'});
      expect(book.view(id)!.cashToPay.single.minor, 1500);
      await book.recordCash(billId: id, to: 'bob', shownMinor: shown.minor);
      expect(book.view(id)!.payments.single.amount, 1000);
    });

    test('with the debt unchanged the shown amount is the debt', () async {
      final (book, id) = await annOwesBob(bob: const protocol.Payout(type: 'cash'));
      final shown = book.view(id)!.cashToPay.single;
      await book.recordCash(billId: id, to: 'bob', shownMinor: shown.minor);
      expect(book.view(id)!.payments.single.amount, shown.minor);
      expect(book.view(id)!.cashToPay, isEmpty);
    });
  });

}
