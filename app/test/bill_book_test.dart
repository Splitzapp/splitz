// The bill flow through splitz_host and splitz_core, with no wallet: create a
// bill in a currency, price it, add expenses, read balances, the plan, this
// payer's obligation and what a payee confirms; and the encrypted store
// underneath.
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:splitz_app/src/bills/bill_book.dart';
import 'package:splitz_app/src/bills/prices.dart';
import 'package:splitz_app/src/bills/sealed_storage.dart';
import 'package:splitz_app/src/connect/controller.dart' show paymentsPerRequest;
import 'package:splitz_app/src/connect/native.dart';
import 'package:splitz_app/src/ffi/zeconnect_ffi.dart' show WalletHello, Network;
import 'package:splitz_core/host.dart' as splitz;
import 'package:splitz_core/splitz_core.dart' as protocol;
import 'package:splitz_host/splitz_host.dart';

import 'fake_prices.dart';
import 'fixtures.dart';

/// Ann (me) owes Bob and Cat, in USD at 1391.88 a ZEC: Bob paid 10.00 for
/// all three, Cat paid 10.00 for Ann and Cat. 10.00 over three leaves a
/// remainder of one cent.
Future<(BillBook, String)> annOwesTwo(
  BillStorage storage,
  SecretStore secrets, {
  LivePrices? prices,
  String rate = '1391.88',
}) async {
  final book = BillBook(storage: storage, secrets: secrets, prices: prices);
  await book.load();
  final id = await book.createBill(
    name: 'Dinner',
    myName: 'Ann',
    currency: 'USD',
    people: [('Bob', orchardUa2), ('Cat', sapling4)],
  );
  if (prices == null) await book.setRate(billId: id, typed: rate);
  final me = book.me;
  await book.addExpense(
    billId: id,
    paidBy: 'bob',
    amount: '10',
    among: {me, 'bob', 'cat'},
    description: 'food',
  );
  await book.addExpense(
    billId: id,
    paidBy: 'cat',
    amount: '10.00',
    among: {me, 'cat'},
  );
  return (book, id);
}

/// A secret store holding a fixed identity seed, so the participant id —
/// and with it §3's order, which decides who takes a remainder — is fixed.
Future<SecretStore> seeded([int byte = 7]) async {
  final s = InMemorySecretStore();
  await s.write(
    'splitz_identity_seed_v2_splitz-app',
    SplitsSigner.encode(List.filled(32, byte)),
  );
  return s;
}

/// Writes as somebody added by hand, unsigned, as a device of theirs would:
/// the host splitz_core's entry builders take, with no signer.
class AddedPerson implements splitz.BillHost {
  AddedPerson(this.me);
  @override
  final String me;
  @override
  splitz.Clock get now => DateTime.now;
  @override
  splitz.Randomness get randomBytes => (n) => Uint8List(n);
  @override
  splitz.Broadcast get broadcast =>
      (_) async => const splitz.Sent.failed(detail: 'not a wallet');
  @override
  splitz.SignEntry? get sign => null;
  @override
  splitz.VerifyEntry? get verify => null;
  @override
  splitz.ReadsAddress? get readsAddress => null;
}

const txA = 'a0a1a2a3a4a5a6a7a8a9aaabacadaeafa0a1a2a3a4a5a6a7a8a9aaabacadaeaf';
const txB = 'b0b1b2b3b4b5b6b7b8b9babbbcbdbebfb0b1b2b3b4b5b6b7b8b9babbbcbdbebf';

/// Bob (me) is owed by Ann and Cat, both added by hand: Bob paid 10.00 for
/// himself and Ann, and 4.00 for himself and Cat. Ann then records paying
/// Bob 5.00 at the bill's rate under [txA], and Cat records paying Ann 1.00
/// under [txB] — a payment Bob is not the payee of.
Future<(BillBook, String, BillStorage)> bobIsOwed() async {
  final storage = InMemoryBillStorage();
  final book = BillBook(storage: storage, secrets: await seeded(9));
  await book.load();
  final id = await book.createBill(
    name: 'Lunch',
    myName: 'Bob',
    currency: 'USD',
    people: [('Ann', orchardUa2), ('Cat', sapling4)],
  );
  await book.setRate(billId: id, typed: '1391.88');
  await book.addExpense(
    billId: id,
    paidBy: book.me,
    amount: '10',
    among: {book.me, 'ann'},
  );
  await book.addExpense(
    billId: id,
    paidBy: book.me,
    amount: '4',
    among: {book.me, 'cat'},
  );
  final rate = book.view(id)!.rate!;
  Map<String, dynamic> record(String from, String to, int amount, String tx) =>
      splitz.recordPayment(
        host: AddedPerson(from),
        paymentId: tx,
        to: to,
        amount: amount,
        reference: tx,
        zatoshi: protocol.fiatToZatoshi(amount, rate),
        paidAtRate: protocol.rateToJson(rate),
      );
  await BillStore(storage).merge(id, [
    record('ann', book.me, 500, txA),
    record('cat', 'ann', 100, txB),
  ]);
  await book.refresh();
  return (book, id, storage);
}

void main() {
  test(
    'balances, plan and obligation in USD, priced at the bill rate, from splitz_core',
    () async {
      final (book, id) = await annOwesTwo(InMemoryBillStorage(), await seeded());
      final v = book.view(id)!;
      final me = book.me;
      expect(v.currency, 'USD');
      expect(v.rate!.minorUnitsPerZec, 139188);
      expect(v.rate!.source, 'typed');

      // The core's own allocation of the two expenses, asked directly.
      final first = protocol.splitExpense(1000, {
        'type': 'equal',
        'among': ([me, 'bob', 'cat']..sort()),
      });
      final second = protocol.splitExpense(1000, {
        'type': 'equal',
        'among': ([me, 'cat']..sort()),
      });
      expect(first.values.fold<int>(0, (a, b) => a + b), 1000);
      expect(second, {me: 500, 'cat': 500});

      final net = {
        me: -first[me]! - second[me]!,
        'bob': 1000 - first['bob']!,
        'cat': 1000 - first['cat']! - second['cat']!,
      };
      expect(net.values.fold<int>(0, (a, b) => a + b), 0);
      expect(protocol.netBalances(v.bill), net);
      for (final b in v.balances) {
        expect(b.minor, net[b.id]!.abs(), reason: b.name);
        expect(b.owes, net[b.id]! < 0, reason: b.name);
      }

      // For this fixed identity: splitz_core hands the one-cent remainder to
      // "bob", first in byte order of the three ids.
      expect(me, 'qf2D6VFYbdkASj5AeBO04w');
      expect(first, {'bob': 334, 'cat': 333, me: 333});
      expect(net, {me: -833, 'bob': 666, 'cat': 167});

      // Settled in ZEC at the bill's rate, rounded up (§7.1): 666 × 10^8 /
      // 139188 = 478489 remainder 73068, so 478490; 167 × 10^8 / 139188 =
      // 119981 remainder 84572, so 119982.
      expect(protocol.fiatToZatoshi(666, v.rate!), 478490);
      expect(protocol.fiatToZatoshi(167, v.rate!), 119982);
      final owed = v.owed!;
      expect(owed.isComplete, isTrue);
      expect(owed.carriedTo, {'bob': 666, 'cat': 167});
      expect(owed.carriedZatoshi, {'bob': 478490, 'cat': 119982});
      expect(
        {for (final d in v.toPay) d.to: (d.minor, d.zat, d.address)},
        {
          'Bob': (666, 478490, orchardUa2),
          'Cat': (167, 119982, sapling4),
        },
      );
      expect(v.awaiting, isEmpty);
      expect(fiatText(666, 'USD'), '6.66 USD');
      expect(rateText(v.rate!), '1 ZEC = 1391.88 USD');
    },
  );

  test(
    'amounts are read at the bill currency exponent; refused text writes nothing',
    () async {
      final (book, id) = await annOwesTwo(
        InMemoryBillStorage(),
        InMemorySecretStore(),
      );
      final me = book.me;
      final before = book.view(id)!.bill.expenses.length;
      for (final bad in [
        '0',
        '-1',
        'abc',
        '',
        '0.001',
        '1,000',
        '1e3',
        '0.1.2',
        '１',
      ]) {
        await expectLater(
          book.addExpense(billId: id, paidBy: me, amount: bad, among: {me}),
          throwsA(
            isA<BillRefusal>().having(
              (e) => e.words,
              'words',
              contains('not an amount in USD'),
            ),
          ),
          reason: bad,
        );
      }
      // nobody to split among: the core's refusal
      await expectLater(
        book.addExpense(billId: id, paidBy: me, amount: '1', among: {}),
        throwsA(isA<BillRefusal>()),
      );
      // somebody not on the bill
      await expectLater(
        book.addExpense(billId: id, paidBy: me, amount: '1', among: {'zed'}),
        throwsA(isA<BillRefusal>()),
      );
      expect(book.view(id)!.bill.expenses.length, before);
      // honest: the smallest unit and a figure with 2 decimals
      await book.addExpense(billId: id, paidBy: me, amount: '0.01', among: {me});
      await book.addExpense(
        billId: id,
        paidBy: me,
        amount: ' 12.34 ',
        among: {me},
      );
      expect(book.view(id)!.bill.expenses.map((e) => e.amount).skip(before), [
        1,
        1234,
      ]);

      // Another exponent: yen has none, the Kuwaiti dinar three.
      for (final (code, bad, good, minor) in [
        ('JPY', '1.5', '1500', 1500),
        ('KWD', '1.2345', '1.234', 1234),
      ]) {
        final bill = await book.createBill(
          name: code,
          myName: 'Ann',
          currency: code,
          people: [('Bob', orchardUa2)],
        );
        await expectLater(
          book.addExpense(billId: bill, paidBy: me, amount: bad, among: {me}),
          throwsA(isA<BillRefusal>()),
          reason: '$code $bad',
        );
        await book.addExpense(
          billId: bill,
          paidBy: me,
          amount: good,
          among: {me},
        );
        expect(book.view(bill)!.bill.expenses.single.amount, minor);
      }
    },
  );

  test('a bill currency is three letters the register gives an exponent', () async {
    final book = BillBook(
      storage: InMemoryBillStorage(),
      secrets: InMemorySecretStore(),
    );
    await book.load();
    // 'ınr' and 'ſek' upper-case to INR and SEK under Unicode case mapping
    // (dotless i, long s); only ASCII letters are folded here.
    for (final bad in [
      'XAU',
      'ZEC',
      'US',
      'USDT',
      '',
      'U\$D',
      'ＵＳＤ',
      'ınr',
      'ſek',
    ]) {
      expect(billCurrencyFrom(bad), isNull, reason: bad);
      await expectLater(
        book.createBill(
          name: 'x',
          myName: 'Ann',
          currency: bad,
          people: [('Bob', orchardUa2)],
        ),
        throwsA(isA<BillRefusal>()),
        reason: bad,
      );
    }
    expect(book.bills, isEmpty);
    // honest: any case of ASCII letters, trimmed
    expect(billCurrencyFrom(' eur '), 'EUR');
    expect(billCurrencyFrom('Jpy'), 'JPY');
    final id = await book.createBill(
      name: 'x',
      myName: 'Ann',
      currency: 'inr',
      people: [('Bob', orchardUa2)],
    );
    expect(book.view(id)!.currency, 'INR');
  });

  test('a typed rate is read at the currency exponent', () async {
    final book = BillBook(
      storage: InMemoryBillStorage(),
      secrets: InMemorySecretStore(),
    );
    await book.load();
    final id = await book.createBill(
      name: 'x',
      myName: 'Ann',
      currency: 'USD',
      people: [('Bob', orchardUa2)],
    );
    // 90071992547409.92 USD is 2^53 cents, one past maxMinorUnitsPerZec.
    for (final bad in ['0', '-1', 'abc', '', '1391.888', '90071992547409.92']) {
      await expectLater(
        book.setRate(billId: id, typed: bad),
        throwsA(
          isA<BillRefusal>().having(
            (e) => e.words,
            'words',
            contains('not a price of one ZEC in USD'),
          ),
        ),
        reason: bad,
      );
    }
    expect(book.view(id)!.rate, isNull);
    await book.setRate(billId: id, typed: '90071992547409.91');
    expect(book.view(id)!.rate!.minorUnitsPerZec, maxMinorUnitsPerZec);
    await book.setRate(billId: id, typed: '1391.88');
    expect(book.view(id)!.rate!.minorUnitsPerZec, 139188);

    final yen = await book.createBill(
      name: 'y',
      myName: 'Ann',
      currency: 'JPY',
      people: [('Bob', orchardUa2)],
    );
    await expectLater(
      book.setRate(billId: yen, typed: '218716.8'),
      throwsA(isA<BillRefusal>()),
    );
    await book.setRate(billId: yen, typed: '218717');
    expect(book.view(yen)!.rate!.minorUnitsPerZec, 218717);
  });

  test(
    'a bill with no live price opens unpriced and asks its creator for a rate',
    () async {
      final book = BillBook(
        storage: InMemoryBillStorage(),
        secrets: InMemorySecretStore(),
      );
      await book.load();
      final id = await book.createBill(
        name: 'x',
        myName: 'Ann',
        currency: 'EUR',
        people: [('Bob', orchardUa2)],
      );
      await book.addExpense(
        billId: id,
        paidBy: 'bob',
        amount: '3',
        among: {book.me, 'bob'},
      );
      var v = book.view(id)!;
      expect(v.rate, isNull);
      expect(v.rateMissing, isTrue);
      expect(v.owed, isNull);
      expect(v.toPay, isEmpty);
      expect(v.rateWarnings, isEmpty);
      await expectLater(
        book.useLiveRate(id),
        throwsA(
          isA<BillRefusal>().having(
            (e) => e.words,
            'words',
            contains('No live price'),
          ),
        ),
      );
      await book.setRate(billId: id, typed: '1227.19');
      v = book.view(id)!;
      expect(v.rateMissing, isFalse);
      expect(v.toPay.single.minor, 150);
    },
  );

  group('live prices', () {
    group('a snapshot older than LivePrices.liveFor', () {
      late DateTime now;
      late LivePrices prices;
      setUp(() async {
        now = DateTime.utc(2026, 11, 26, 12);
        prices = LivePrices(get: CapturedPrices().get, clock: () => now);
        await prices.refresh();
      });

      test('is no price, and live again after a refresh', () async {
        expect(prices.of('USD'), 139188);
        now = now.add(LivePrices.liveFor);
        expect(prices.of('USD'), 139188, reason: 'the bound itself is live');
        now = now.add(const Duration(seconds: 1));
        expect(prices.stale, isTrue);
        expect(prices.of('USD'), isNull);
        expect(prices.of('EUR'), isNull);
        await prices.refresh();
        expect(prices.of('USD'), 139188);
      });

      test('a price never read is stale', () {
        final unread = LivePrices(get: CapturedPrices().get, clock: () => now);
        expect(unread.stale, isTrue);
        expect(unread.of('USD'), isNull);
      });

      test('does not become a new bill\'s rate, nor a live rate', () async {
        now = now.add(const Duration(hours: 3));
        final book = BillBook(
          storage: InMemoryBillStorage(),
          secrets: InMemorySecretStore(),
          prices: prices,
        );
        await book.load();
        final id = await book.createBill(
          name: 'e',
          myName: 'Ann',
          currency: 'USD',
          people: [('Bob', orchardUa2)],
        );
        expect(book.view(id)!.rate, isNull);
        expect(book.view(id)!.rateMissing, isTrue);
        await expectLater(
          book.useLiveRate(id),
          throwsA(isA<BillRefusal>()),
        );
        // A fresh read prices it.
        await prices.refresh();
        await book.useLiveRate(id);
        expect(book.view(id)!.rate!.minorUnitsPerZec, 139188);
      });

      test('is not what a rate is compared with', () async {
        final book = BillBook(
          storage: InMemoryBillStorage(),
          secrets: InMemorySecretStore(),
          prices: prices,
        );
        await book.load();
        final id = await book.createBill(
          name: 'e',
          myName: 'Ann',
          currency: 'USD',
          people: [('Bob', orchardUa2)],
        );
        await book.addExpense(
          billId: id,
          paidBy: 'bob',
          amount: '10',
          among: {book.me, 'bob'},
        );
        expect(book.view(id)!.rateWarnings, isEmpty);
        now = now.add(const Duration(hours: 3));
        await book.refresh();
        expect(
          book.view(id)!.rateWarnings,
          contains('No live price to compare the rate with.'),
        );
      });
    });

    test(
      'two requests per refresh, whatever the bills use; none to create or price a bill',
      () async {
        final markets = CapturedPrices();
        final prices = LivePrices(get: markets.get);
        await prices.refresh();
        expect(markets.asked.map((u) => u.toString()).toSet(), {
          coinbaseRequest,
          binanceRequest,
        });
        expect(markets.asked.length, 2);
        // USD: both markets agree within 200 bp (283 of 138905), so the
        // figure is the second's, Binance's. Others: Coinbase alone.
        expect(prices.of('USD'), 139188);
        expect(prices.of('EUR'), 122719);
        expect(prices.of('JPY'), 218717);
        expect(prices.of('XAU'), isNull);
        expect(prices.error, isNull);

        final (book, usd) = await annOwesTwo(
          InMemoryBillStorage(),
          InMemorySecretStore(),
          prices: prices,
        );
        expect(book.view(usd)!.rate!.minorUnitsPerZec, 139188);
        expect(book.view(usd)!.rate!.source, 'coinbase+binance');
        expect(book.view(usd)!.rateMissing, isFalse);
        final eur = await book.createBill(
          name: 'e',
          myName: 'Ann',
          currency: 'EUR',
          people: [('Bob', orchardUa2)],
        );
        expect(book.view(eur)!.rate!.minorUnitsPerZec, 122719);
        expect(book.view(eur)!.rate!.source, 'coinbase');
        expect(book.view(usd)!.owed!.request.payments, hasLength(2));
        expect(markets.asked.length, 2, reason: 'no request since the refresh');

        await prices.refresh();
        expect(markets.asked.length, 4);
      },
    );

    test(
      'markets that disagree leave USD unpriced; one down defers to the other',
      () async {
        // In the captured ticker's shape, 1500.00 is 776 bp above Coinbase.
        final apart = CapturedPrices(
          binance: binanceTickerBody.replaceFirst('1391.88', '1500.00'),
        );
        var prices = LivePrices(get: apart.get);
        await prices.refresh();
        expect(prices.of('USD'), isNull);
        expect(prices.of('EUR'), 122719);

        prices = LivePrices(get: CapturedPrices(binanceDown: true).get);
        await prices.refresh();
        expect(prices.of('USD'), 138905, reason: 'Coinbase alone');
        expect(prices.error, isNull);

        final coinbaseDown = CapturedPrices(coinbaseDown: true);
        prices = LivePrices(get: coinbaseDown.get);
        await prices.refresh();
        expect(prices.of('USD'), 139188, reason: 'Binance alone');
        expect(prices.of('EUR'), isNull);
        expect(prices.error, contains('could not be read'));
        expect(coinbaseDown.asked.length, 2);

        prices = LivePrices(
          get: CapturedPrices(coinbaseDown: true, binanceDown: true).get,
        );
        await prices.refresh();
        expect(prices.of('USD'), isNull);
        expect(prices.error, isNotNull);
      },
    );

    test('useLiveRate prices a bill only while the creator rate is missing', () async {
      final prices = LivePrices(get: CapturedPrices().get);
      final book = BillBook(
        storage: InMemoryBillStorage(),
        secrets: InMemorySecretStore(),
        prices: prices,
      );
      await book.load();
      // Created before any refresh: unpriced.
      final id = await book.createBill(
        name: 'x',
        myName: 'Ann',
        currency: 'USD',
        people: [('Bob', orchardUa2)],
      );
      expect(book.view(id)!.rateMissing, isTrue);
      await prices.refresh();
      await book.refresh();
      expect(book.view(id)!.liveRateText, '1 ZEC = 1391.88 USD');
      await book.useLiveRate(id);
      expect(book.view(id)!.rate!.minorUnitsPerZec, 139188);
      // The creator types a rate; the live price never replaces it.
      await book.setRate(billId: id, typed: '1400');
      await book.useLiveRate(id);
      expect(book.view(id)!.rate!.minorUnitsPerZec, 140000);
      expect(book.view(id)!.rate!.source, 'typed');
    });

    test('a rate 5% or more from the live price warns the payer', () async {
      Future<List<String>> warnings(String rate, {bool live = true}) async {
        LivePrices? prices;
        if (live) {
          prices = LivePrices(get: CapturedPrices().get);
          await prices.refresh();
        }
        final storage = InMemoryBillStorage();
        final book = BillBook(
          storage: storage,
          secrets: InMemorySecretStore(),
          prices: prices,
        );
        await book.load();
        final id = await book.createBill(
          name: 'x',
          myName: 'Ann',
          currency: 'USD',
          people: [('Bob', orchardUa2)],
        );
        await book.setRate(billId: id, typed: rate);
        return book.view(id)!.rateWarnings;
      }

      // (150000 - 139188) × 100 / 139188 = 7.77, truncated to 7.
      expect(await warnings('1500'), [
        'The rate is 7% above the live price, 1 ZEC = 1391.88 USD.',
      ]);
      // (132000 - 139188) × 100 / 139188 = -5.16, truncated to -5.
      expect(await warnings('1320'), [
        'The rate is 5% below the live price, 1 ZEC = 1391.88 USD.',
      ]);
      // (140000 - 139188) × 100 / 139188 = 0.58: no warning.
      expect(await warnings('1400'), isEmpty);
      expect(await warnings('1400', live: false), [
        'No live price to compare the rate with.',
      ]);
    });

    test('the default currency comes from the locale, else USD', () {
      expect(defaultCurrency('en_US'), 'USD');
      expect(defaultCurrency('en_IN'), 'INR');
      expect(defaultCurrency('ja_JP'), 'JPY');
      expect(defaultCurrency('de_DE'), 'EUR');
      expect(defaultCurrency('xx_YY'), 'USD');
      expect(defaultCurrency(''), 'USD');
      expect(defaultCurrency(null), 'USD');
    });

    test('a release build reads prices only over https', () {
      for (final bad in ['http://proxy', ' http://proxy ', 'ftp://proxy']) {
        expect(
          () => choosePriceOrigin(
            defined: bad,
            fallback: coinbaseOrigin,
            debug: false,
          ),
          throwsStateError,
          reason: bad,
        );
      }
      expect(
        () => choosePriceOrigin(
          defined: '',
          fallback: 'http://127.0.0.1:1',
          debug: false,
        ),
        throwsStateError,
      );
      expect(
        choosePriceOrigin(defined: '', fallback: coinbaseOrigin, debug: false),
        coinbaseOrigin,
      );
      expect(
        choosePriceOrigin(
          defined: ' https://proxy ',
          fallback: coinbaseOrigin,
          debug: false,
        ),
        'https://proxy',
      );
      expect(
        choosePriceOrigin(
          defined: 'http://127.0.0.1:9',
          fallback: binanceOrigin,
          debug: true,
        ),
        'http://127.0.0.1:9',
      );
    });
  });

  group('payee confirmation', () {
    test(
      'a payee confirms a payment to them after its review; the debt reaches zero',
      () async {
        final (book, id, _) = await bobIsOwed();
        var v = book.view(id)!;
        expect(protocol.netBalances(v.bill), {
          book.me: 700,
          'ann': -500,
          'cat': -200,
        });
        final line = v.toConfirm.firstWhere((l) => l.payment.to == book.me);
        expect(line.confirmer, book.me);
        expect(v.vouching(line), isFalse);
        final p = line.payment;
        expect((p.from, p.to, p.amount), ('ann', book.me, 500));
        // 500 × 10^8 / 139188 = 359226.4, rounded up.
        expect(p.zatoshi, 359227);
        expect(p.paidAtRate!.minorUnitsPerZec, 139188);
        expect(p.reference, txA);
        expect(line.digest, v.folded.paymentDigests[p.id]);
        expect(line.concerns, isEmpty);

        await book.confirmReceived(
          billId: id,
          paymentId: p.id,
          reviewedDigest: line.digest,
          confirmer: line.confirmer,
        );
        v = book.view(id)!;
        expect(v.bill.confirmedPayments, {p.id});
        // Cat's payment to Ann, added by hand, is still the creator's to
        // confirm for her (SPEC §14.11).
        expect([for (final l in v.toConfirm) l.payment.to], ['ann']);
        expect(protocol.netBalances(v.bill), {
          book.me: 200,
          'ann': 0,
          'cat': -200,
        });
        expect(v.balances.firstWhere((b) => b.id == 'ann').minor, 0);
        expect(v.plan.map((d) => (d.from, d.minor)), [('Cat', 200)]);
      },
    );

    test('a confirmation is refused unless it is the payee confirming what they were shown', () async {
      final (book, id, _) = await bobIsOwed();
      final v = book.view(id)!;
      final line = v.toConfirm.firstWhere((l) => l.payment.to == book.me);
      Future<void> refused(
        String paymentId,
        String? digest,
        String words, {
        String? confirmer,
      }) =>
          expectLater(
            book.confirmReceived(
              billId: id,
              paymentId: paymentId,
              reviewedDigest: digest,
              confirmer: confirmer ?? book.me,
            ),
            throwsA(
              isA<BillRefusal>().having((e) => e.words, 'words', contains(words)),
            ),
          );

      await refused(line.payment.id, 'not-the-digest', 'changed');
      await refused(line.payment.id, null, 'changed');
      // Shown as my own, but it is Ann's: the screen did not say who it
      // confirms for, so it is refused.
      final toAnn = v.bill.payments.firstWhere((p) => p.to == 'ann');
      await refused(toAnn.id, v.folded.paymentDigests[toAnn.id], 'changed');
      // My own payment to me, shown as Ann's: refused the same way.
      await refused(line.payment.id, line.digest, 'changed', confirmer: 'ann');
      await refused('nobody:nothing', null, 'not on this bill');
      expect(book.view(id)!.bill.confirmedPayments, isEmpty);

      // honest, then once is enough
      await book.confirmReceived(
        billId: id,
        paymentId: line.payment.id,
        reviewedDigest: line.digest,
        confirmer: line.confirmer,
      );
      await refused(line.payment.id, line.digest, 'already confirmed');
    });

    test('a record rewritten after it was shown is not confirmed', () async {
      final (book, id, storage) = await bobIsOwed();
      final line = book.view(id)!.toConfirm.firstWhere(
        (l) => l.payment.to == book.me,
      );
      // Ann withdraws her record and writes a smaller one under the same id.
      final entryId = book.view(id)!.folded.paymentEntries[line.payment.id]!;
      final rate = book.view(id)!.rate!;
      await BillStore(storage).merge(id, [
        splitz.voidEntry(host: AddedPerson('ann'), targetId: entryId),
        splitz.recordPayment(
          host: AddedPerson('ann'),
          paymentId: txA,
          to: book.me,
          amount: 1,
          reference: txA,
          zatoshi: protocol.fiatToZatoshi(1, rate),
          paidAtRate: protocol.rateToJson(rate),
        ),
      ]);
      await book.refresh();
      final now = book.view(id)!.toConfirm.firstWhere(
        (l) => l.payment.to == book.me,
      );
      expect(now.payment.id, line.payment.id);
      expect(now.payment.amount, 1);
      expect(now.digest, isNot(line.digest));
      await expectLater(
        book.confirmReceived(
          billId: id,
          paymentId: line.payment.id,
          reviewedDigest: line.digest,
          confirmer: line.confirmer,
        ),
        throwsA(isA<BillRefusal>()),
      );
      expect(book.view(id)!.bill.confirmedPayments, isEmpty);
    });

    test(
      'the creator confirms for somebody added by hand, as the creator and signed',
      () async {
        final (book, id, storage) = await bobIsOwed();
        var v = book.view(id)!;
        final line = v.toConfirm.firstWhere((l) => l.payment.to == 'ann');
        expect(line.confirmer, 'ann');
        expect(v.vouching(line), isTrue);
        expect((line.payment.from, line.payment.amount), ('cat', 100));
        await book.confirmReceived(
          billId: id,
          paymentId: line.payment.id,
          reviewedDigest: line.digest,
          confirmer: 'ann',
        );
        final written = (await BillStore(storage).read(id))
            .where((e) => e['kind'] == 'confirmPayment')
            .single;
        expect(written['author'], book.me);
        expect(written['sig'], isA<String>());
        expect(
          (written['confirmation'] as Map)['method'],
          'recipientConfirmed',
        );
        v = book.view(id)!;
        expect(v.bill.confirmedPayments, {line.payment.id});
        // splitz_core's balances: Cat's 1.00 to Ann now counts.
        expect(protocol.netBalances(v.bill), {
          book.me: 700,
          'ann': -600,
          'cat': -100,
        });
      },
    );

    test(
      'a confirmation written as somebody added by hand settles nothing (§10.5)',
      () async {
        final (book, id, storage) = await bobIsOwed();
        final v = book.view(id)!;
        final line = v.toConfirm.firstWhere((l) => l.payment.to == 'ann');
        // Cat, who owes it, writes Ann's confirmation, unsigned, as anybody
        // holding the invite can; and the same as Cat for Ann.
        for (final as in ['ann', 'cat']) {
          await BillStore(storage).merge(id, [
            splitz.confirmPayment(
              host: AddedPerson(as),
              paymentId: line.payment.id,
              method: 'recipientConfirmed',
              record: line.digest!,
            ),
          ]);
        }
        await book.refresh();
        final after = book.view(id)!;
        expect(after.bill.confirmedPayments, isEmpty);
        expect(after.toConfirm.map((l) => l.payment.id), contains(line.payment.id));
        expect(protocol.netBalances(after.bill)['cat'], -200);
      },
    );

    test(
      'only the creator confirms for an added person, and never for one who states a key',
      () async {
        final (book, id, storage) = await bobIsOwed();
        // Another identity reading the same bill: on it as nobody, not its
        // creator.
        final other = BillBook(storage: storage, secrets: await seeded(3));
        await other.load();
        final ov = other.view(id)!;
        expect(ov.iCreated, isFalse);
        expect(ov.toConfirm, isEmpty);
        final toAnn = ov.bill.payments.firstWhere((p) => p.to == 'ann');
        await expectLater(
          other.confirmReceived(
            billId: id,
            paymentId: toAnn.id,
            reviewedDigest: ov.folded.paymentDigests[toAnn.id],
            confirmer: 'ann',
          ),
          throwsA(
            isA<BillRefusal>().having((e) => e.words, 'w', contains('Only the person paid')),
          ),
        );

        // Dee states a key (unbound: her join is unsigned), and Cat records
        // paying her.
        final key = base64Url.encode(List.filled(32, 5)).replaceAll('=', '');
        final dee = protocol.participantId(key)!;
        await BillStore(storage).merge(id, [
          splitz.joinBill(host: AddedPerson(dee), name: 'Dee', identityKey: key),
        ]);
        await BillStore(storage).merge(id, [
          splitz.recordPayment(
            host: AddedPerson('cat'),
            paymentId: 'to-dee',
            to: dee,
            amount: 50,
            method: 'cash',
          ),
        ]);
        await book.refresh();
        final v = book.view(id)!;
        expect(v.bill.participant(dee)?.identityKey, key);
        expect(v.folded.identities.bound.containsKey(dee), isFalse);
        final toDee = v.bill.payments.firstWhere((p) => p.to == dee);
        expect(v.toConfirm.map((l) => l.payment.id), isNot(contains(toDee.id)));
        await expectLater(
          book.confirmReceived(
            billId: id,
            paymentId: toDee.id,
            reviewedDigest: v.folded.paymentDigests[toDee.id],
            confirmer: dee,
          ),
          throwsA(
            isA<BillRefusal>().having((e) => e.words, 'w', contains('Only the person paid')),
          ),
        );
        expect(book.view(id)!.bill.confirmedPayments, isEmpty);
        // honest, beside it: the payment to Ann still confirms.
        final line = v.toConfirm.firstWhere((l) => l.payment.to == 'ann');
        await book.confirmReceived(
          billId: id,
          paymentId: line.payment.id,
          reviewedDigest: line.digest,
          confirmer: 'ann',
        );
        expect(book.view(id)!.bill.confirmedPayments, {line.payment.id});
      },
    );
  });

  group('a payment made to me outside the app', () {
    /// Bob (me) paid 10.00 for himself and Ann, added by hand: Ann owes 5.00.
    Future<(BillBook, String, BillStorage)> annOwesBob() async {
      final storage = InMemoryBillStorage();
      final book = BillBook(storage: storage, secrets: await seeded(9));
      await book.load();
      final id = await book.createBill(
        name: 'Taxi',
        myName: 'Bob',
        currency: 'USD',
        people: [('Ann', orchardUa2)],
      );
      await book.setRate(billId: id, typed: '1391.88');
      await book.addExpense(
        billId: id,
        paidBy: book.me,
        amount: '10',
        among: {book.me, 'ann'},
      );
      return (book, id, storage);
    }

    for (final (how, ref) in [(PaidHow.shieldedZec, txA), (PaidHow.cash, '')]) {
      test(
        'Ann paid me (${how.method}); once I confirm, the bill reaches zero',
        () async {
          final (book, id, storage) = await annOwesBob();
          expect(protocol.netBalances(book.view(id)!.bill), {
            book.me: 500,
            'ann': -500,
          });
          expect(book.view(id)!.canRecordFrom, ['ann']);
          expect(book.view(id)!.closed, isFalse);
          await book.recordReceived(
            billId: id,
            from: 'ann',
            amount: '5',
            how: how,
            reference: ref.toUpperCase(),
          );
          var v = book.view(id)!;
          expect(v.closed, isTrue, reason: 'SPEC §14.9: recorded on a closed bill');
          final p = v.payments.single;
          expect(
            (p.from, p.to, p.amount, p.method, p.reference, p.zatoshi),
            ('ann', book.me, 500, how.method, ref.isEmpty ? null : ref, null),
          );
          final written = (await BillStore(storage).read(id))
              .where((e) => e['kind'] == 'recordPayment')
              .single;
          expect(written['author'], 'ann');
          expect(written.containsKey('sig'), isFalse);
          // A claim: nothing moved yet.
          expect(protocol.netBalances(v.bill), {book.me: 500, 'ann': -500});
          final line = v.toConfirm.single;
          expect((line.confirmer, v.vouching(line)), (book.me, false));

          await book.confirmReceived(
            billId: id,
            paymentId: p.id,
            reviewedDigest: line.digest,
            confirmer: line.confirmer,
          );
          v = book.view(id)!;
          expect(protocol.netBalances(v.bill), {book.me: 0, 'ann': 0});
          expect(protocol.settleBill(v.bill).settlements, isEmpty);
          expect(v.toConfirm, isEmpty);
          expect(v.plan, isEmpty);
        },
      );
    }

    test('what recordReceived refuses, and the honest record beside it', () async {
      final (book, id, storage) = await annOwesBob();
      Future<void> refused(
        String words, {
        String from = 'ann',
        String amount = '5',
        PaidHow how = PaidHow.shieldedZec,
        String reference = '',
        BillBook? by,
      }) => expectLater(
        (by ?? book).recordReceived(
          billId: id,
          from: from,
          amount: amount,
          how: how,
          reference: reference,
        ),
        throwsA(isA<BillRefusal>().having((e) => e.words, 'w', contains(words))),
      );
      for (final a in ['0', '-1', 'abc', '0.001', '']) {
        await refused('not an amount in USD', amount: a);
      }
      await refused('not on this bill', from: book.me);
      await refused('not on this bill', from: 'zed');
      await refused('no transaction id', how: PaidHow.cash, reference: txA);
      await refused('64 hex digits', reference: 'not-a-txid');
      await refused('64 hex digits', reference: txA.substring(1));
      // Not the creator, and the bill open: only the creator closes it.
      final other = BillBook(storage: storage, secrets: await seeded(3));
      await other.load();
      await refused('isn\'t closed', by: other);
      // Somebody who states a key writes their own record.
      final key = base64Url.encode(List.filled(32, 6)).replaceAll('=', '');
      final dee = protocol.participantId(key)!;
      await BillStore(storage).merge(id, [
        splitz.joinBill(host: AddedPerson(dee), name: 'Dee', identityKey: key),
      ]);
      await book.refresh();
      expect(book.view(id)!.canRecordFrom, ['ann']);
      await refused('records their own payments', from: dee);
      expect(book.view(id)!.payments, isEmpty);
      expect(book.view(id)!.closed, isFalse, reason: 'a refusal closes nothing');

      // honest
      await book.recordReceived(
        billId: id,
        from: 'ann',
        amount: '2',
        how: PaidHow.shieldedZec,
        reference: txA,
      );
      expect(book.view(id)!.payments.single.amount, 200);
      // The same transaction again is the fold's duplicate_payment; refused
      // on a reopened bill, it leaves the bill open: the close and the
      // record are one write.
      await book.reopen(id);
      expect(book.view(id)!.closed, isFalse);
      await refused('already recorded', reference: txA);
      expect(book.view(id)!.closed, isFalse);
      expect(book.view(id)!.payments.length, 1);
      // On a closed bill, an identity that is not on it is paid nothing:
      // the fold's unknown_participant.
      await book.close(id);
      await other.refresh();
      await refused('isn\'t on this bill', by: other, how: PaidHow.cash, amount: '1');
      expect(book.view(id)!.payments.length, 1);
    });
  });

  test('a closed bill takes no expense until it is reopened', () async {
    final (book, id) = await annOwesTwo(
      InMemoryBillStorage(),
      InMemorySecretStore(),
    );
    final me = book.me;
    // Close the way settle-up closes, through the protocol's closeFor.
    await book.reopen(id); // open bill: nothing to reopen, nothing written
    expect(book.view(id)!.closed, isFalse);
    await book.close(id);
    expect(book.view(id)!.closed, isTrue);
    await expectLater(
      book.addExpense(billId: id, paidBy: me, amount: '1', among: {me}),
      throwsA(isA<BillRefusal>()),
    );
    await book.reopen(id);
    expect(book.view(id)!.closed, isFalse);
    await book.addExpense(billId: id, paidBy: me, amount: '1', among: {me});
  });

  test('bills, identity and balances survive a restart', () async {
    final storage = InMemoryBillStorage();
    final secrets = InMemorySecretStore();
    final (book, id) = await annOwesTwo(storage, secrets);
    final again = BillBook(storage: storage, secrets: secrets);
    await again.load();
    expect(again.me, book.me);
    expect(again.bills.map((b) => b.id), [id]);
    expect(again.view(id)!.owed!.request.uri, book.view(id)!.owed!.request.uri);
    // no identity is drawn anew over stored bills
    final empty = InMemorySecretStore();
    await expectLater(
      BillBook(storage: storage, secrets: empty).load(),
      throwsA(isA<IdentityLost>()),
    );
    expect(await empty.read('splitz_identity_seed_v2_splitz-app'), isNull);
    // a different identity reads the same log but owes nothing as itself
    final theirs = InMemorySecretStore();
    await BillBook(storage: InMemoryBillStorage(), secrets: theirs).load();
    final stranger = BillBook(storage: storage, secrets: theirs);
    await stranger.load();
    expect(stranger.me, isNot(book.me));
    expect(stranger.view(id)!.owed!.settlements, isEmpty);
  });

  test(
    'a person needs a name and an address; duplicates get their own id',
    () async {
      final book = BillBook(
        storage: InMemoryBillStorage(),
        secrets: InMemorySecretStore(),
      );
      await book.load();
      for (final people in [
        [('Bob', '')],
        [('', orchardUa2)],
      ]) {
        await expectLater(
          book.createBill(
            name: 'x',
            myName: 'Ann',
            currency: 'USD',
            people: people,
          ),
          throwsA(isA<BillRefusal>()),
        );
      }
      await expectLater(
        book.createBill(
          name: ' ',
          myName: 'Ann',
          currency: 'USD',
          people: const [],
        ),
        throwsA(isA<BillRefusal>()),
      );
      expect(book.bills, isEmpty);
      final id = await book.createBill(
        name: 'x',
        myName: 'Ann',
        currency: 'USD',
        people: [('Bob', orchardUa2), ('Bob', sapling4)],
      );
      final ids = book.view(id)!.bill.participants.map((p) => p.id).toSet();
      expect(ids, containsAll(['bob', 'bob-2']));
    },
  );

  Future<(BillBook, String)> billOfOne() async {
    final book = BillBook(
      storage: InMemoryBillStorage(),
      secrets: InMemorySecretStore(),
    );
    await book.load();
    final id = await book.createBill(
      name: 'Goa',
      myName: 'Ann',
      currency: 'USD',
      people: const [],
    );
    return (book, id);
  }

  test('addPerson refuses an empty name and writes nothing', () async {
    final (book, id) = await billOfOne();
    await expectLater(
      book.addPerson(billId: id, name: ''),
      throwsA(isA<BillRefusal>()),
    );
    expect(book.view(id)!.bill.participants, hasLength(1));
  });

  test('addPerson refuses a name of spaces, and a bill not on the device',
      () async {
    final (book, id) = await billOfOne();
    await expectLater(
      book.addPerson(billId: id, name: '   '),
      throwsA(isA<BillRefusal>()),
    );
    expect(book.view(id)!.bill.participants, hasLength(1));
    await expectLater(
      book.addPerson(billId: 'no-such-bill', name: 'Cat'),
      throwsA(anything),
    );
  });

  test(
    'addPerson puts somebody on with no way to be paid, each under an id '
    'of their own; setAddress then says where they are paid',
    () async {
      final (book, id) = await billOfOne();
      final bob = await book.addPerson(billId: id, name: ' Bob ');
      final bob2 = await book.addPerson(billId: id, name: 'Bob');
      final odd = await book.addPerson(billId: id, name: '!!');
      final ann = await book.addPerson(billId: id, name: 'Ann');
      expect([bob, bob2, odd], ['bob', 'bob-2', 'person']);
      expect(ann, isNot(book.me));
      expect(book.view(id)!.bill.participants, hasLength(5));
      final b = book.view(id)!.bill.participant(bob)!;
      expect(b.name, 'Bob');
      expect(b.payTo, isNull);
      expect(b.payouts, isEmpty);
      await book.setAddress(billId: id, id: bob, address: orchardUa2);
      expect(book.view(id)!.bill.participant(bob)!.payTo, orchardUa2);
    },
  );

  test(
    'addPerson with a payout writes one record: no address shows as '
    'replaced, for a Zcash, USDC or cash payout',
    () async {
      final (book, id) = await billOfOne();
      final bob = await book.addPerson(
        billId: id,
        name: 'Bob',
        payout: const protocol.Payout(type: 'zec', address: orchardUa2),
      );
      final cat = await book.addPerson(
        billId: id,
        name: 'Cat',
        payout: const protocol.Payout(
          type: 'swap',
          asset: 'USDC',
          chain: 'base',
          address: '0x1111111111111111111111111111111111111111',
        ),
      );
      final dan = await book.addPerson(
        billId: id,
        name: 'Dan',
        payout: const protocol.Payout(type: 'cash'),
      );
      final v = book.view(id)!;
      expect(v.bill.participant(bob)!.payTo, orchardUa2);
      expect(v.bill.participant(cat)!.payouts.single.chain, 'base');
      expect(v.bill.participant(dan)!.payouts.single.type, 'cash');
      expect(v.replaced, isEmpty);
    },
  );

  test('addPerson refuses a payout it cannot pay, and adds nobody', () async {
    loadConnectLibrary();
    final book = BillBook(
      storage: InMemoryBillStorage(),
      secrets: InMemorySecretStore(),
      network: Network.test,
    );
    await book.load();
    final id = await book.createBill(
      name: 'Goa',
      myName: 'Ann',
      currency: 'USD',
      people: const [],
    );
    for (final bad in [
      const protocol.Payout(type: 'zec', address: ''),
      const protocol.Payout(type: 'zec', address: transparent7),
      const protocol.Payout(type: 'swap', asset: 'USDC', chain: '', address: '0x1'),
    ]) {
      await expectLater(
        book.addPerson(billId: id, name: 'Bob', payout: bad),
        throwsA(isA<BillRefusal>()),
        reason: '${bad.type} ${bad.address} ${bad.chain}',
      );
    }
    expect(book.view(id)!.bill.participants, hasLength(1));
  });

  test(
    'addPerson refuses a TEX address, another asset and a spaced USDC '
    'address; takes a padded Sapling address and names differing in case',
    () async {
      loadConnectLibrary();
      final book = BillBook(
        storage: InMemoryBillStorage(),
        secrets: InMemorySecretStore(),
        network: Network.test,
      );
      await book.load();
      final id = await book.createBill(
        name: 'Goa',
        myName: 'Ann',
        currency: 'USD',
        people: const [],
      );
      for (final bad in [
        const protocol.Payout(type: 'zec', address: tex9),
        const protocol.Payout(
          type: 'swap',
          asset: 'DAI',
          chain: 'base',
          address: '0x1111111111111111111111111111111111111111',
        ),
        const protocol.Payout(
          type: 'swap',
          asset: 'USDC',
          chain: 'base',
          address: '0x1111 1111111111111111111111111111111111111',
        ),
      ]) {
        await expectLater(
          book.addPerson(billId: id, name: 'Bob', payout: bad),
          throwsA(isA<BillRefusal>()),
          reason: '${bad.type} ${bad.asset} ${bad.address}',
        );
      }
      expect(book.view(id)!.bill.participants, hasLength(1));
      final bob = await book.addPerson(
        billId: id,
        name: 'bob',
        payout: const protocol.Payout(type: 'zec', address: ' $sapling4 '),
      );
      final bob2 = await book.addPerson(billId: id, name: 'BOB');
      expect([bob, bob2], ['bob', 'bob-2']);
      final v = book.view(id)!;
      expect(v.bill.participant(bob)!.payTo, sapling4);
      expect(v.bill.participant(bob2)!.name, 'BOB');
      expect(v.replaced, isEmpty);
    },
  );

  test('setAddress replaces where a person is paid', () async {
    final (book, id) = await annOwesTwo(
      InMemoryBillStorage(),
      InMemorySecretStore(),
    );
    await book.setAddress(billId: id, id: 'bob', address: orchardUa3);
    final v = book.view(id)!;
    expect(v.bill.participant('bob')!.publishedAddress, orchardUa3);
    expect(v.owed!.request.payments.map((p) => p.address).toSet(), {
      orchardUa3,
      sapling4,
    });
    expect(v.replaced, ['Bob']);
    await expectLater(
      book.setAddress(billId: id, id: 'bob', address: '  '),
      throwsA(isA<BillRefusal>()),
    );
    // My record is bound to my key, so my address is a join I sign.
    await book.setAddress(billId: id, id: book.me, address: orchardUa2);
    expect(book.view(id)!.bill.participant(book.me)!.payTo, orchardUa2);
    expect(book.view(id)!.folded.identities.bound.containsKey(book.me), isTrue);
    await expectLater(
      book.setAddress(billId: id, id: 'zed', address: orchardUa2),
      throwsA(isA<BillRefusal>()),
    );
  });

  group('SealedBillStorage', () {
    test(
      'stores ciphertext, reads back, refuses tampered or moved values',
      () async {
        final inner = InMemoryBillStorage();
        final secrets = InMemorySecretStore();
        final (book, id) = await annOwesTwo(
          SealedBillStorage(inner, secrets),
          secrets,
        );
        final keys = await inner.keys('');
        expect(keys, isNotEmpty);
        for (final k in keys) {
          final raw = (await inner.read(k))!;
          expect(raw, startsWith('v1:'));
          // As the plain JSON holds them, quoted: a quote is not a base64
          // character, so a ciphertext cannot hold one by chance.
          for (final clear in ['"Dinner"', '"Bob"', orchardUa2, '"createBill"']) {
            expect(raw.contains(clear), isFalse, reason: '$k holds $clear');
          }
        }
        final sealed = SealedBillStorage(inner, secrets);
        final billKey = keys.firstWhere((k) => k.contains(id));
        expect(jsonDecode((await sealed.read(billKey))!), isA<List>());

        // one flipped byte
        final raw = (await inner.read(billKey))!;
        final bytes = base64Decode(raw.substring(3));
        bytes[bytes.length - 1] ^= 1;
        await inner.write('tampered', 'v1:${base64Encode(bytes)}');
        await expectLater(
          sealed.read('tampered'),
          throwsA(isA<BillStorageUnreadable>()),
        );
        // the same value under another name
        await inner.write('moved', raw);
        await expectLater(
          sealed.read('moved'),
          throwsA(isA<BillStorageUnreadable>()),
        );
        // plaintext or garbage
        await inner.write('plain', '[]');
        await expectLater(
          sealed.read('plain'),
          throwsA(isA<BillStorageUnreadable>()),
        );
        await inner.write('short', 'v1:AAAA');
        await expectLater(
          sealed.read('short'),
          throwsA(isA<BillStorageUnreadable>()),
        );
        // another key
        final otherKeys = InMemorySecretStore();
        await otherKeys.write(
          SealedBillStorage.keyName,
          base64Encode(List<int>.filled(32, 7)),
        );
        final other = SealedBillStorage(inner, otherKeys);
        await expectLater(
          other.read(billKey),
          throwsA(isA<BillStorageUnreadable>()),
        );
        // honest: absent is null, and the book reloads through the same key
        expect(await sealed.read('absent'), isNull);
        final again = BillBook(storage: sealed, secrets: secrets);
        await again.load();
        expect(
          again.view(id)!.owed!.request.uri,
          book.view(id)!.owed!.request.uri,
        );
      },
    );
  });

  group('SendLink', () {
    test('carries the pairing and the built txid through storage', () {
      final link = SendLink('r', '2027-01-01T00:00:00.000Z', 'zcash:x',
          session: 'ab' * 16, txid: 'cd' * 32)
          .answered(WalletAnswer.builtUnsent);
      final back = SendLink.decode(link.encode())!;
      expect(back.session, 'ab' * 16);
      expect(back.txid, 'cd' * 32);
      expect(back.answer, WalletAnswer.builtUnsent);
      expect(back.sentOver('ab' * 16), isTrue);
      expect(back.sentOver('ef' * 16), isFalse);
      expect(back.sentOver(null), isFalse);
    });

    test('a link without a pairing was sent over none', () {
      final old = SendLink.decode(jsonEncode({'requestId': 'r', 'at': 'a', 'uri': 'u'}))!;
      expect(old.session, isNull);
      expect(old.sentOver(null), isFalse);
      expect(old.sentOver('ab' * 16), isFalse);
    });

    test('refuses a txid that is not 64 lower-case hex digits, or a pairing '
        'that is not text', () {
      for (final bad in [
        {'txid': 'CD' * 32},
        {'txid': 'cd' * 31},
        {'txid': 7},
        {'session': 7},
      ]) {
        expect(
          SendLink.decode(jsonEncode({'requestId': 'r', 'at': 'a', 'uri': 'u', ...bad})),
          isNull,
          reason: '$bad',
        );
      }
    });

    test('carries the request code through storage and through an answer; '
        'refuses one that is not four code symbols', () {
      final link = SendLink('r', 'a', 'u', code: '7KQ3');
      expect(SendLink.decode(link.encode())!.code, '7KQ3');
      expect(link.answered(WalletAnswer.builtUnsent).code, '7KQ3');
      expect(SendLink.decode(jsonEncode({'requestId': 'r', 'at': 'a', 'uri': 'u'}))!.code,
          isNull, reason: 'a link from before codes were kept');
      expect(SendLink.decode(jsonEncode({'requestId': 'r', 'at': 'a', 'uri': 'u', 'code': 'ZZ00'}))!.code,
          'ZZ00');
      // I, L, O and U are not code symbols; lower case, length and type.
      for (final bad in ['7KQI', '7KQL', '7KQO', '7KQU', '7kq3', '7KQ', '7KQ33', 7]) {
        expect(
          SendLink.decode(jsonEncode({'requestId': 'r', 'at': 'a', 'uri': 'u', 'code': bad})),
          isNull,
          reason: '$bad',
        );
      }
    });

    test('every answer but built-not-sent lets the note go', () {
      expect(
        {for (final a in WalletAnswer.values) a: a.noteMayGo},
        {
          WalletAnswer.declined: true,
          WalletAnswer.notBuilt: true,
          WalletAnswer.unknown: true,
          WalletAnswer.expired: true,
          WalletAnswer.builtUnsent: false,
        },
      );
    });
  });

  group('requestGroups', () {
    test('no limit, or a limit not below the count, is one request', () {
      expect(requestGroups(5, null), [[0, 1, 2, 3, 4]]);
      expect(requestGroups(5, 5), [[0, 1, 2, 3, 4]]);
      expect(requestGroups(5, 6), [[0, 1, 2, 3, 4]]);
      expect(requestGroups(1, 2), [[0]]);
      expect(requestGroups(0, 2), isEmpty);
    });
    test('a limit below the count groups in order, the last one shorter', () {
      expect(requestGroups(5, 2), [[0, 1], [2, 3], [4]]);
      expect(requestGroups(4, 2), [[0, 1], [2, 3]]);
      expect(requestGroups(3, 1), [[0], [1], [2]]);
    });
    test('a limit below one is read as none, never as an empty request', () {
      expect(requestGroups(3, 0), [[0, 1, 2]]);
      expect(requestGroups(3, -1), [[0, 1, 2]]);
    });
  });

  group('SplitRun', () {
    test('round-trips; the last request carries no rest', () {
      const mid = SplitRun(session: 's', part: 1, parts: 3, at: 'a', rest: 'zcash:r');
      final back = SplitRun.decode(mid.encode())!;
      expect((back.session, back.part, back.parts, back.at, back.rest),
          ('s', 1, 3, 'a', 'zcash:r'));
      const last = SplitRun(session: 's', part: 3, parts: 3, at: 'a');
      expect(SplitRun.decode(last.encode())!.rest, isNull);
    });
    test('refuses a part outside 1..parts, or a rest that disagrees with it', () {
      Map<String, Object?> m(int part, int parts, String? rest) => {
        'session': 's', 'part': part, 'parts': parts, 'at': 'a', 'rest': ?rest,
      };
      for (final bad in [
        m(0, 3, 'r'),
        m(4, 3, null),
        m(1, 3, null),
        m(3, 3, 'r'),
        {'session': 's', 'part': '1', 'parts': 3, 'at': 'a', 'rest': 'r'},
        {'part': 1, 'parts': 3, 'at': 'a', 'rest': 'r'},
      ]) {
        expect(SplitRun.decode(jsonEncode(bad)), isNull, reason: '$bad');
      }
      expect(SplitRun.decode('not json'), isNull);
    });
  });

  group('paymentsPerRequest', () {
    WalletHello hello({required bool multi, required int max}) => WalletHello(
      walletName: 'w',
      network: Network.test,
      multiRecipient: multi,
      nu63: true,
      queries: false,
      maxPayments: max,
      swaps: false,
      handoffReturn: false,
    );
    test('the declared max_payments, or none', () {
      expect(paymentsPerRequest(hello(multi: true, max: 2)), 2);
      expect(paymentsPerRequest(hello(multi: true, max: 65535)), 65535);
      expect(paymentsPerRequest(hello(multi: true, max: 0)), isNull);
      expect(paymentsPerRequest(null), isNull);
    });
    test('a wallet without multiRecipient takes one payment per request '
        '(rule 4)', () {
      expect(paymentsPerRequest(hello(multi: false, max: 0)), 1);
      // A limit without multiRecipient: the core refuses such a hello on the
      // wire (zeconnect core/src/messages.rs); one payment per request still.
      expect(paymentsPerRequest(hello(multi: false, max: 5)), 1);
    });
  });
}
