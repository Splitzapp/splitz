/// §14.6: the obligation of a host that says nothing of the addresses it
/// pays carries only §8.6 `payable` recipients. The same cases as
/// `rust/splitz-core/tests/payable_reader.rs`.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:splitz_core/host.dart';
import 'package:test/test.dart';

/// `vectors/address.json`, by case name: one address a request may carry,
/// alone or beside others, and one of each kind it may not.
const carried = ['unified_orchard_main', 'zip316_vector_p2pkh_sapling_orchard'];
const leftOut = [
  'sapling_main',
  'zip316_vector_sapling',
  'zip316_vector_p2pkh_sapling',
  'p2pkh_main',
  'p2sh_main',
  'tex_main',
];

final List<dynamic> _cases =
    (jsonDecode(File('../vectors/address.json').readAsStringSync())
        as Map)['cases'] as List;

String address(String name) =>
    _cases.firstWhere((c) => (c as Map)['name'] == name)['address'] as String;

/// States only what the class requires.
class Silent extends BillHost {
  Silent(this.me, this.minute);

  @override
  final String me;
  final int minute;

  @override
  Clock get now => () => DateTime.utc(2026, 10, 28, 19, 30 + minute);
  @override
  Randomness get randomBytes =>
      (n) => Uint8List.fromList([for (var i = 0; i < n; i++) i]);
  @override
  Broadcast get broadcast => (_) => throw StateError('nothing is sent');
}

/// Pays whatever a bill names.
class Every extends Silent {
  Every(super.me, super.minute);
  @override
  ReadsAddress? get readsAddress => null;
}

/// Ana owes Ben, paid at [ben], and Cai, paid at [cai], 10.00 each.
PayerObligation owed(BillHost host, String ben, String cai) {
  Map<String, dynamic> spent(String id, String who) => addExpense(
        host: Silent(who, 4),
        expenseId: id,
        paidBy: who,
        amount: 1000,
        split: const {
          'type': 'exact',
          'amounts': {'ana': 1000},
        },
      );
  final log = BillLog(host);
  final refused = log.add([
    createBill(
      host: Silent('ana', 0),
      name: 'Trip',
      currency: 'EUR',
      creatorKey: base64UrlNoPad([for (var i = 0; i < creatorKeyBytes; i++) i]),
    ),
    joinBill(host: Silent('ana', 1), name: 'Ana'),
    joinBill(host: Silent('ben', 2), name: 'Ben', payTo: ben),
    joinBill(host: Silent('cai', 2), name: 'Cai', payTo: cai),
    spent('x1', 'ben'),
    spent('x2', 'cai'),
    setRate(host: Silent('ana', 5), currency: 'EUR', minorUnitsPerZec: 50000),
  ]);
  expect(refused, isEmpty);
  return obligationFor(host, log.fold())!;
}

void main() {
  for (final name in leftOut) {
    test('a host that says nothing leaves out $name', () {
      final bad = address(name);
      final good = address(carried.first);
      final o = owed(Silent('ana', 9), bad, good);
      expect(o.request.payments.single.address, good);
      expect(
        [for (final u in o.unpayable) (u.id, u.reason)],
        [('ben', 'bad_address')],
      );
      expect(o.uri, isNot(contains(bad)));
    });

    test('a host that pays every address is handed $name', () {
      final bad = address(name);
      final o = owed(Every('ana', 9), bad, address(carried.first));
      expect(o.unpayable, isEmpty);
      expect(o.uri, contains(bad));
    });
  }

  test('an Orchard receiver is carried alone or beside others', () {
    final o = owed(
      Silent('ana', 9),
      address(carried.first),
      address(carried.last),
    );
    expect(o.request.payments, hasLength(2));
    expect(o.unpayable, isEmpty);
  });
}
