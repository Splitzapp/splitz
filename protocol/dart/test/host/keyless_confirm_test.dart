/// §10.5, §14.11: a payment to somebody bound to no key is confirmed by the
/// creator, as the creator. Under a verifier an entry written as that payee
/// is anybody's and settles nothing.
library;

import 'package:test/test.dart';
import 'package:splitz_core/host.dart';
import 'package:splitz_core/splitz_core.dart' as splitz;

import 'identity_test.dart' show signed, signing;
import 'support/fake_host.dart';

void main() {
  final anaKey = fakeKey('ana');
  final benKey = fakeKey('ben');
  final benId = splitz.participantId(benKey)!;

  late FakeHost ana;
  late FakeHost ben;
  late FakeHost josh;
  late BillLog log;
  late String toJosh;
  late String toBen;

  // Ana creates and signs; Ben joins under his key; Ana adds Josh, who has
  // no key, written as him and unsigned. Ben owes Josh 10.00 and records
  // paying it; Ana records paying Ben 5.00.
  setUp(() async {
    ana = signing('ana', anaKey, payTo: 'u1ana');
    ben = signing(benId, benKey, payTo: 'u1ben');
    josh = FakeHost(me: 'josh', payToAddress: 'u1josh');
    log = BillLog(ana);
    Future<void> put(FakeHost h, Map<String, dynamic> e, [String? key]) async {
      h.tick(Duration(minutes: log.entries.length + 1));
      log.add([key == null ? e : await signed(e, key)]);
    }

    ana.tick();
    await put(
        ana,
        createBill(
            host: ana, name: 'Trip', currency: 'USD', creatorKey: anaKey),
        anaKey);
    await put(ana, joinBill(host: ana, name: 'Ana', payTo: 'u1ana'), anaKey);
    await put(
        ben,
        joinBill(host: ben, name: 'Ben', payTo: 'u1ben', identityKey: benKey),
        benKey);
    josh.tick(const Duration(minutes: 10));
    await put(josh, joinBill(host: josh, name: 'Josh', payTo: 'u1josh'));
    await put(
        ana,
        addExpense(
            host: ana,
            expenseId: 'x1',
            paidBy: 'josh',
            amount: 3000,
            split: {
              'type': 'equal',
              'among': ['ana', benId, 'josh'],
            }),
        anaKey);
    await put(
        ben,
        recordPayment(
            host: ben,
            paymentId: 'p1',
            to: 'josh',
            amount: 1000,
            method: 'cash'),
        benKey);
    await put(
        ana,
        recordPayment(
            host: ana, paymentId: 'p2', to: benId, amount: 500, method: 'cash'),
        anaKey);
    final f = log.fold();
    expect(f.identities.bound.keys.toSet(), {'ana', benId});
    toJosh = f.bill.payments.singleWhere((p) => p.to == 'josh').id;
    toBen = f.bill.payments.singleWhere((p) => p.to == benId).id;
  });

  Map<String, dynamic> confirm(FakeHost h, String paymentId,
      {String method = 'recipientConfirmed', String? reference}) {
    h.tick(const Duration(hours: 1));
    return confirmPayment(
      host: h,
      paymentId: paymentId,
      method: method,
      record: log.fold().paymentDigests[paymentId]!,
      reference: reference,
    );
  }

  (bool, String?) outcome(Map<String, dynamic> e) {
    log.add([e]);
    final f = log.fold();
    final aside = f.setAside.where((a) => a.id == e['id']).firstOrNull;
    final paid = e['confirmation']['paymentId'] as String;
    return (f.bill.confirmedPayments.contains(paid), aside?.code);
  }

  test('the debtor writing as the keyless payee settles nothing', () {
    // Ben, who owes the debt, writes the confirmation as Josh, unsigned.
    final forged = confirm(FakeHost(me: 'josh'), toJosh);
    expect(outcome(forged), (false, splitz.SplitCode.unauthorizedConfirmation));
  });

  test('variants: as the payee with another method, or signed by the debtor',
      () async {
    for (final e in [
      confirm(FakeHost(me: 'josh'), toJosh,
          method: 'onChain', reference: 'ab' * 32),
      confirm(FakeHost(me: 'josh'), toJosh, method: 'walletReceived'),
      await signed(confirm(FakeHost(me: 'josh'), toJosh), benKey),
      await signed(confirm(ben, toJosh), benKey),
    ]) {
      expect(outcome(e), (false, splitz.SplitCode.unauthorizedConfirmation),
          reason: '$e');
    }
  });

  test('the creator unsigned settles nothing', () {
    final e = confirm(FakeHost(me: 'ana'), toJosh);
    expect(outcome(e).$1, isFalse);
  });

  test('honest: the creator confirms for the keyless payee, signed', () async {
    final e = await signed(confirm(ana, toJosh), anaKey);
    expect(outcome(e), (true, null));
  });

  test('honest: a payee with a bound key confirms their own payment', () async {
    final e = await signed(confirm(ben, toBen), benKey);
    expect(outcome(e), (true, null));
  });

  test('the creator does not confirm for a payee with a bound key', () async {
    final e = await signed(confirm(ana, toBen), anaKey);
    expect(outcome(e), (false, splitz.SplitCode.unauthorizedConfirmation));
  });

  test(
      'a payer attesting their own payment is unchanged: recorded, not settling',
      () async {
    final e =
        await signed(confirm(ben, toJosh, method: 'payerAttested'), benKey);
    expect(outcome(e), (false, null));
  });

  test('without a verifier: the payee and the creator both still confirm', () {
    final plain = BillLog(FakeHost(me: 'ana'), entries: log.entries);
    for (final author in ['josh', 'ana']) {
      final e = confirm(FakeHost(me: author), toJosh);
      final trial =
          BillLog(FakeHost(me: 'ana'), entries: [...plain.entries, e]).fold();
      expect(trial.bill.confirmedPayments, contains(toJosh), reason: author);
    }
    // and nobody else
    final e = confirm(FakeHost(me: benId), toJosh);
    final trial =
        BillLog(FakeHost(me: 'ana'), entries: [...plain.entries, e]).fold();
    expect(trial.bill.confirmedPayments, isNot(contains(toJosh)));
  });
}
