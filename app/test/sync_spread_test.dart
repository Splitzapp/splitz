// The timer tick's spread (BillBook.syncSpread): the shared bills are pulled
// in random order with a random pause before each, inside half the sync
// interval; pushes follow the pulls (SPEC §15.5); pushAll cuts the pauses.
import 'dart:async';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:splitz_app/src/bills/bill_book.dart';
import 'package:splitz_host/splitz_host.dart';

import 'bill_sync_test.dart' show CountingRelay, annsBill;

void main() {
  late CountingRelay relay;
  late List<Duration> pauses;

  Future<BillBook> book({required int seed, Future<void> Function(Duration)? pause}) async {
    final b = BillBook(
      storage: InMemoryBillStorage(),
      secrets: InMemorySecretStore(),
      relay: relay,
      random: Random(seed),
      pause: pause ??
          (d) async {
            pauses.add(d);
          },
    );
    await b.load();
    return b;
  }

  Future<List<String>> shareThree(BillBook ann) async {
    final ids = [for (var i = 0; i < 3; i++) await annsBill(ann)];
    for (final id in ids) {
      await ann.shareBill(id);
    }
    relay.order.clear();
    relay.fetched.clear();
    pauses.clear();
    return ids;
  }

  setUp(() {
    relay = CountingRelay();
    pauses = [];
  });

  test('a spread tick pauses before each pull, within half the interval, and pushes after every pull', () async {
    final ann = await book(seed: 1);
    await shareThree(ann);
    await ann.syncSpread();
    expect(pauses.length, 3);
    const share = relaySyncSeconds * 1000 ~/ 2 ~/ 3;
    for (final d in pauses) {
      expect(d.inMilliseconds, inInclusiveRange(0, share));
    }
    expect(relay.order.take(3), ['fetch', 'fetch', 'fetch']);
    expect(relay.order.skip(3).every((o) => o == 'push'), isTrue);
    expect(ann.syncError, isNull);
  });

  test('the pull order is drawn anew: ticks of one book stray from the stored order', () async {
    final ann = await book(seed: 7);
    await shareThree(ann);
    await ann.syncAll();
    final stored = relay.fetched.join(',');
    final orders = <String>{};
    for (var i = 0; i < 8; i++) {
      relay.fetched.clear();
      await ann.syncSpread();
      orders.add(relay.fetched.join(','));
    }
    expect(orders.length, greaterThan(1), reason: '$orders');
    expect(orders.any((o) => o != stored), isTrue);
  });

  test('syncAll and pushAll never pause', () async {
    final ann = await book(seed: 2);
    await shareThree(ann);
    await ann.syncAll();
    await ann.pushAll();
    expect(pauses, isEmpty);
    expect(relay.fetched.length, 3);
  });

  test('pushAll cuts a spread tick\'s pauses short and still pushes', () async {
    final never = Completer<void>();
    final ann = await book(seed: 3, pause: (_) => never.future);
    await shareThree(ann);
    final tick = ann.syncSpread();
    await Future<void>.delayed(Duration.zero);
    expect(relay.fetched, isEmpty, reason: 'held at the first pause');
    await ann.pushAll().timeout(const Duration(seconds: 5));
    await tick.timeout(const Duration(seconds: 5));
    expect(relay.fetched.length, 3);
  });
}
