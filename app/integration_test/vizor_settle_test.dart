// Splitz's half of the two-device lane with Vizor on regtest: Splitz offers a
// pairing, a USD bill where I owe Bob and Cat is settled in one request, and
// Vizor pays it from its own review screen. Vizor runs
// regtest_mobile_zeconnect_splitz_test.dart on another device, reading the
// offer, the code and the recorded txid from the coordinator
// (tool/zc_coord.py) in place of a camera. Both apps use the same mailbox and
// relay; the payees are testnet-HRP addresses the regtest chain accepts.
//
//   tool/zc_coord.py 0.0.0.0:8799
//   flutter test integration_test/vizor_settle_test.dart -d <device> \
//     --dart-define=SPLITZ_RELAY=… --dart-define=SPLITZ_OHTTP_RELAY=… \
//     --dart-define=SPLITZ_KEYS_HASH=<64 hex> --dart-define=ZC_COORD=<coordinator> \
//     --dart-define=ZC_PAYEE_A=<payee> --dart-define=ZC_PAYEE_B=<payee>
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:splitz_app/main.dart';
import 'package:splitz_app/src/bills/prices.dart';
import 'package:splitz_app/src/connect/controller.dart';

import '../test/fake_prices.dart';
import 'bill_settle_test.dart' show openOwingBill;
import 'pair_settle_test.dart' show pumpUntil, tapShown, tapWhenEnabled, textOf, waitForMailbox;

const coord = String.fromEnvironment('ZC_COORD');
const payeeA = String.fromEnvironment('ZC_PAYEE_A');
const payeeB = String.fromEnvironment('ZC_PAYEE_B');

/// Stores [value] under [key] at the coordinator.
Future<void> publish(String key, String value) async {
  final client = HttpClient();
  try {
    final req = await client.putUrl(Uri.parse('$coord/$key'));
    final body = utf8.encode(value);
    req.headers.contentLength = body.length;
    req.add(body);
    final res = await req.close();
    await res.drain<void>();
    if (res.statusCode != 204) {
      throw StateError('the coordinator refused $key: ${res.statusCode}');
    }
  } finally {
    client.close();
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(waitForMailbox);

  testWidgets('Vizor pays a settle-up and the bill records its txid', (t) async {
    expect([coord, payeeA, payeeB].every((d) => d.isNotEmpty), isTrue,
        reason: 'ZC_COORD, ZC_PAYEE_A and ZC_PAYEE_B are required');
    final store = SecureSessionStore();
    await store.delete();
    final controller = buildController();
    final prices = LivePrices(get: CapturedPrices().get);
    final book = await buildBillBook(prices: prices);
    await start(controller, book);
    await prices.refresh();
    await t.pumpWidget(SplitzApp(controller: controller, book: book));

    await t.tap(find.byKey(const Key('pair')));
    await pumpUntil(t, find.byKey(const Key('connectTitle')));
    await publish('offer', controller.offerText!);
    await pumpUntil(t, find.byKey(const Key('confirmCode')), seconds: 600);
    await publish('code', textOf(t, const Key('confirmCode')));
    for (var i = 0; i < 600 && find.byKey(const Key('msg2Pending')).evaluate().isNotEmpty; i++) {
      await t.pump(const Duration(milliseconds: 100));
    }
    expect(find.byKey(const Key('msg2Pending')), findsNothing);
    await tapWhenEnabled(t, find.byKey(const Key('codesMatch')));
    await pumpUntil(t, find.byKey(const Key('walletName')), seconds: 120);

    final id = await openOwingBill(t, book, bob: payeeA, cat: payeeB);
    // What the request carries, as the core reports it before the send.
    final owed = {
      for (final l in book.view(id)!.toPay) l.id: (l.minor, l.zat, l.address),
    };
    expect(owed.keys.toSet(), {'bob', 'cat'});
    expect(owed['bob']!.$3, payeeA);
    expect(owed['cat']!.$3, payeeB);
    expect(owed.values.every((o) => o.$1 > 0 && o.$2 > 0), isTrue);
    await tapShown(t, find.byKey(const Key('settleUp')));
    await pumpUntil(t, find.byKey(const Key('settleWaiting')), scroll: true);

    // Vizor's broadcast answer records both payments under one txid.
    await pumpUntil(t, find.byKey(const Key('awaiting1')), seconds: 1200, scroll: true);
    final payments = book.view(id)!.payments;
    final refs = {for (final p in payments) p.reference};
    expect(payments.length, 2);
    // Each recorded payment settles what was owed to its payee, in the
    // bill's currency, and states the ZEC the request carried to them.
    expect({for (final p in payments) p.to: (p.amount, p.zatoshi)},
        {for (final e in owed.entries) e.key: (e.value.$1, e.value.$2)});
    expect(payments.every((p) => p.currency == 'USD' && p.from == book.view(id)!.me), isTrue);
    expect(refs.length, 1);
    final txid = refs.single!;
    expect(txid, matches(RegExp(r'^[0-9a-f]{64}$')));
    // ignore: avoid_print
    print('vizor-settle: recorded $txid');
    await publish('txid', txid);
  }, timeout: const Timeout(Duration(minutes: 25)));
}
