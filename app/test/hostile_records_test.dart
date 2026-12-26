// Records a member writes with amounts at the 64-bit bound leave every bill
// readable (protocol/SPEC.md §14.4).
import 'package:flutter_test/flutter_test.dart';
import 'package:splitz_app/src/bills/bill_book.dart';
import 'package:splitz_core/host.dart' as splitz;
import 'package:splitz_core/splitz_core.dart' as protocol;
import 'package:splitz_host/splitz_host.dart';

import 'bill_sync_test.dart' show CountingRelay, Planter, annsBill, device;
import 'fixtures.dart';

const top = protocol.maxAmount;

/// A [Planter] with an Ed25519 key of its own, whose entries are signed.
class Signing extends Planter {
  Signing(super.me, this.sign, this.key);
  @override
  final splitz.SignEntry? sign;
  final String key;

  static Future<Signing> make() async {
    final signer = SplitsSigner();
    final seed = List<int>.generate(32, (k) => k * 11 + 5 & 255);
    final key = await signer.publicKeyFromSeed(seed);
    return Signing(splitz.participantId(key)!, signer.signerFor(seed), key);
  }
}

void main() {
  late BillBook ann, bob, mal;
  late InMemoryBillStorage store;

  setUp(() async {
    final relay = CountingRelay();
    ann = await device(relay);
    bob = await device(relay);
    store = InMemoryBillStorage();
    mal = BillBook(
      storage: store,
      secrets: InMemorySecretStore(),
      relay: relay,
    );
    await mal.load();
  });

  /// Ann's bill, on which Bob owes her 50.00, and Mallory has joined.
  Future<String> sharedBill() async {
    final id = await annsBill(ann);
    await ann.setPayout(
      billId: id,
      id: ann.me,
      payout: protocol.Payout(type: 'zec', address: orchardUa2),
    );
    final invite = (await ann.shareBill(id)).invite;
    await ann.syncAll();
    await bob.joinScanned(invite, myName: 'Bob', payTo: orchardUa4);
    await bob.syncAll();
    await ann.syncAll();
    await ann.setRate(billId: id, typed: '500');
    await ann.addExpense(
      billId: id,
      paidBy: ann.me,
      amount: '100',
      among: {ann.me, bob.me},
    );
    await ann.close(id);
    await ann.syncAll();
    await bob.syncAll();
    await mal.joinScanned(invite, myName: 'Mallory', payTo: orchardUa3);
    await mal.syncAll();
    return id;
  }

  Future<void> plant(String id, List<Map<String, dynamic>> entries) async {
    await BillStore(store).merge(id, entries);
    await mal.syncAll();
    await ann.syncAll();
    await bob.syncAll();
  }

  /// One unconfirmed cash record to [to] from each new payer named.
  List<Map<String, dynamic>> records(String to, Map<String, int> amounts) => [
    for (final MapEntry(key: who, value: amount) in amounts.entries) ...[
      splitz.joinBill(host: Planter(who), name: who.toUpperCase()),
      splitz.recordPayment(
        host: Planter(who),
        paymentId: 'a',
        to: to,
        amount: amount,
        method: 'cash',
      ),
    ],
  ];

  void readable(String id) {
    for (final b in [ann, bob]) {
      expect(b.error, isNull);
      expect(b.view(id), isNotNull);
    }
  }

  test('small records leave the bill readable', () async {
    final id = await sharedBill();
    await plant(id, records(ann.me, {'x': 1, 'y': 1}));
    readable(id);
    expect(bob.view(id)!.awaiting.single.othersPaid, 2);
  });

  for (final (name, amounts) in [
    ('two one below the bound', {'x': top - 1, 'y': top - 1}),
    ('one past the bound by one', {'x': top, 'y': 1}),
    ('three at the bound', {'x': top, 'y': top, 'z': top}),
  ]) {
    test('records to one payee, $name, leave the bill readable', () async {
      final id = await sharedBill();
      await plant(id, records(ann.me, amounts));
      readable(id);
      expect(bob.view(id)!.awaiting.single.othersPaid, top);
      await ann.syncAll();
      await ann.refresh();
      readable(id);
      expect(standings(ann.bills), isNotEmpty);
    });
  }

  test(
    'balances past the bound on two bills leave the home totals readable',
    () async {
      final m = await Signing.make();
      final ids = [await sharedBill(), await sharedBill()];
      for (final id in ids) {
        Future<Map<String, dynamic>> by(Map<String, dynamic> e) =>
            splitz.signEntry(host: m, entry: e, billId: id);
        final p = splitz.recordPayment(
          host: m,
          paymentId: 'a',
          to: 'nobody',
          amount: top - 100000,
          method: 'cash',
        );
        (p['payment'] as Map)
          ..['from'] = ann.me
          ..['to'] = m.me;
        p['id'] = protocol.deriveEntryId(p);
        await plant(id, [
          await by(splitz.joinBill(host: m, name: 'M', identityKey: m.key)),
          await by(p),
          await by(
            splitz.confirmPayment(
              host: m,
              paymentId: '${m.me}:a',
              method: 'recipientConfirmed',
              record: protocol.paymentDigest(
                (p['payment'] as Map).cast<String, dynamic>(),
              ),
            ),
          ),
        ]);
      }
      readable(ids.first);
      readable(ids.last);
      for (final id in ids) {
        expect(ann.view(id)!.mine!.minor, top - 95000);
      }
      final only = standings(ann.bills).single;
      expect((only.owedToMe, only.iOwe, only.unsettled), (top, 0, 2));
      final bobs = standings(bob.bills).single;
      expect((bobs.owedToMe, bobs.iOwe), (0, 10000));
    },
  );

  test(
    'a payment to confirm with its figures at the bound is still listed',
    () async {
      final id = await sharedBill();
      for (final (i, (amount, zat, price)) in [
        (top, 1, 1),
        (top, top, 1),
        (1, top, top),
        (top, 1, top),
        (top, top, top),
        (1, 1, 1),
      ].indexed) {
        final x = Planter('x$i');
        await plant(id, [
          splitz.joinBill(host: x, name: 'X$i'),
          splitz.recordPayment(
            host: x,
            paymentId: 'c',
            to: ann.me,
            amount: amount,
            method: 'shieldedZec',
            reference: 'ab' * 32,
            zatoshi: zat,
            paidAtRate: {
              'currency': 'USD',
              'minorUnitsPerZec': price,
              'at': '2026-12-26T00:00:00.000Z',
            },
          ),
        ]);
        readable(id);
        expect(ann.view(id)!.toConfirm.length, i + 1);
      }
    },
  );
}
