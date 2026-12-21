// On a simulator or emulator: Ann, the app on the device, creates a bill
// and shares it from the bill screen; Bob, a second BillBook in this
// process, joins with the code shown and adds an expense through the same
// relay; Ann's own sync timer brings it onto her screen. Cat then joins by
// the invite alone, from the relay. No wallet is paired and the mailbox is
// not used, but buildController parses SPLITZ_KEYS_HASH, so any 64 hex
// digits are given:
//
//   python3 ../protocol/tools/relay/server.py --port 39300
//   flutter test integration_test/bill_sync_test.dart -d <device> \
//     --dart-define=SPLITZ_KEYS_HASH=<64 hex digits> \
//     --dart-define=SPLITZ_BILL_RELAY=http://127.0.0.1:39300   # iOS simulator
//     --dart-define=SPLITZ_BILL_RELAY=http://10.0.2.2:39300    # Android emulator
import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:integration_test/integration_test.dart';
import 'package:splitz_app/main.dart';
import 'package:splitz_app/ui/sharing.dart' show ShareCode;
import 'package:splitz_app/src/bills/bill_book.dart';
import 'package:splitz_app/src/bills/bill_relay.dart';
import 'package:splitz_app/src/bills/prices.dart';
import 'package:splitz_app/src/connect/controller.dart';
import 'package:splitz_host/splitz_host.dart';

import '../test/fake_prices.dart';
import '../test/fixtures.dart';
import '../test/paid_by.dart';
import 'pair_settle_test.dart' show addSomeoneShown, backShown, enterShown, pumpUntil, tapShown, textOf;

const relayOrigin = String.fromEnvironment('SPLITZ_BILL_RELAY');

// A non-debug build checks addresses on mainnet (main.dart payNetwork), which refuses a
// testnet payee.
const danAddress = kDebugMode ? orchardUa4 : mainOrchardUa4;
const bobAddress = kDebugMode ? orchardUa2 : mainOrchardUa2;
const catAddress = kDebugMode ? orchardUa4 : mainOrchardUa4;

Future<BillBook> peer() async {
  final b = BillBook(
    storage: InMemoryBillStorage(),
    secrets: InMemorySecretStore(),
    relay: chooseBillRelay(defined: relayOrigin, client: http.Client(), debug: true),
  );
  await b.load();
  return b;
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('share on the device, join and write from another, see it arrive', (t) async {
    expect(relayOrigin, isNotEmpty, reason: 'run with --dart-define=SPLITZ_BILL_RELAY');
    await SecureSessionStore().delete();
    final controller = buildController();
    final prices = LivePrices(get: CapturedPrices().get);
    final book = await buildBillBook(prices: prices);
    expect(book.relay, isNotNull);
    await start(controller, book);
    await t.pumpWidget(SplitzApp(controller: controller, book: book));
    await t.pumpAndSettle();

    final name = 'Shared ${DateTime.now().microsecondsSinceEpoch}';
    await tapShown(t, find.byKey(const Key('newBill')));
    await t.pumpAndSettle();
    await enterShown(t, find.byKey(const Key('billName')), name);
    await enterShown(t, find.byKey(const Key('myName')), 'Ann');
    await enterShown(t, find.byKey(const Key('billCurrency')), 'USD');
    await tapShown(t, find.byKey(const Key('createBill')));
    await pumpUntil(t, find.byKey(const Key('addSomeone')));
    await addSomeoneShown(t, 'Dan', PaidZec(danAddress));
    await backShown(t);
    final tile = find.text(name);
    await pumpUntil(t, tile, scroll: true);
    await t.pumpAndSettle();
    await tapShown(t, tile);
    await t.pumpAndSettle();
    final id = book.bills.firstWhere((b) => b.bill.name == name).id;

    await tapShown(t, find.byKey(const Key('shareBill')));
    await pumpUntil(t, find.byKey(const Key('shareCode')));
    final code = t.widget<ShareCode>(find.byKey(const Key('shareCode'))).code;
    // A relay is set, so the screen shows the short invite; the bill
    // reaches Bob through the relay once Ann has pushed it.
    expect(code, startsWith('splitz://join?'));
    await book.syncAll();
    expect(book.syncError, isNull);

    final bob = await peer();
    expect(await bob.joinScanned(code, myName: 'Bob', payTo: bobAddress), id);
    await bob.addExpense(billId: id, paidBy: bob.me, amount: '12', among: {book.me, bob.me});
    await bob.syncAll();
    expect(bob.syncError, isNull);

    // Ann's timer (relaySyncSeconds) pulls it; nothing here asks her to sync.
    final deadline = DateTime.now().add(const Duration(seconds: relaySyncSeconds * 2 + 10));
    while (book.view(id)!.bill.expenses.isEmpty && DateTime.now().isBefore(deadline)) {
      await t.pump(const Duration(milliseconds: 500));
    }
    expect(book.syncError, isNull);
    expect(book.view(id)!.bill.expenses.single.amount, 1200);
    expect([for (final p in book.view(id)!.bill.participants) p.name], containsAll(['Ann', 'Bob', 'Dan']));
    await t.pageBack();
    await t.pumpAndSettle();
    await t.pageBack();
    await t.pumpAndSettle();
    expect(textOf(t, const Key('syncStatus')), startsWith('Shared bills synced at '));

    // Cat holds only the invite: the bill comes from the relay.
    final cat = await peer();
    final invite = (await book.shareBill(id)).invite;
    expect(await cat.joinScanned(invite, myName: 'Cat', payTo: catAddress), id);
    expect(cat.view(id)!.bill.expenses.single.amount, 1200);
  });
}
