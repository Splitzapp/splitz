// The bill screen and the request card for a settle-up paid in several
// requests, with a wallet paired over the real core and the real mailbox
// (test_wallet.dart): the review says how many requests and who the first
// pays, the bill shows which request is out and its code, and the code is
// the one the wallet computes.
//
//   flutter test test/split_ui_test.dart \
//     --dart-define=SPLITZ_LIBRARY=$PWD/../../zeconnect/ffi/target/debug/libzeconnect_ffi.dylib \
//     --dart-define=SPLITZ_MAILBOX_BIN=$PWD/../../zeconnect/mailbox/target/debug/zeconnect-mailbox
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:splitz_app/src/bills/bill_book.dart';
import 'package:splitz_app/src/connect/controller.dart';
import 'package:splitz_app/src/connect/mailbox.dart';
import 'package:splitz_app/src/connect/native.dart';
import 'package:splitz_app/src/connect/wallet_handoff.dart';
import 'package:splitz_app/src/ffi/zeconnect_ffi.dart';
import 'package:splitz_app/ui/bills.dart';
import 'package:splitz_app/ui/home.dart';
import 'package:splitz_host/splitz_host.dart';

import 'bill_ui_test.dart' show tall, textOf, visibleText;
import 'fixtures.dart';
import 'test_wallet.dart';
import 'local_mailbox.dart';

const port = int.fromEnvironment('SPLITZ_SPLIT_UI_PORT', defaultValue: 18805);

void main() {
  late LocalMailbox server;
  final now = 1800000000;

  setUpAll(() async {
    loadConnectLibrary();
    const bin = String.fromEnvironment('SPLITZ_MAILBOX_BIN');
    server = await startLocalMailbox(bin, port);
  });
  tearDownAll(() => server.kill());

  /// Lets the app and the wallet take turns until [done].
  Future<void> until(
    WidgetTester t,
    ConnectController c,
    bool Function() done,
  ) async {
    for (var i = 0; i < 100 && !done(); i++) {
      await t.runAsync(() async {
        await c.poll();
        await Future<void>.delayed(const Duration(milliseconds: 20));
      });
    }
    await t.pump();
    expect(done(), isTrue);
  }

  testWidgets(
    'five payees, a wallet taking two: "Paid in 3 requests", then which '
    'request is out, who it pays, and no code to compare',
    (t) async {
      // The test binding answers every HTTP request with 400; the mailbox
      // here is real.
      HttpOverrides.global = null;
      tall(t);
      late ConnectController c;
      late BillBook book;
      late TestWallet w;
      late String id;
      await t.runAsync(() async {
        c = ConnectController(
          route: server.route,
          store: MemorySessionStore(),
          mailbox: Mailbox(server.route),
          clock: () => now,
          pollEvery: const Duration(hours: 1),
        );
        book = BillBook(
          storage: InMemoryBillStorage(),
          secrets: InMemorySecretStore(),
        );
        book.attach(c);
        await book.load();
        await c.open();
        await c.startPairing();
        w = TestWallet(multi: true, maxPayments: 2, now: () => now);
        await w.pair(c.offerText!, () => c.poll());
        await c.confirmCodes();
        id = await book.createBill(
          name: 'Trip',
          myName: 'Ann',
          currency: 'USD',
          people: [
            ('Bob', orchardUa2),
            ('Cat', orchardUa4),
            ('Dan', orchardUa3),
            ('Eve', orchardUa5),
            ('Fay', orchardUa6),
          ],
        );
        await book.setRate(billId: id, typed: '1391.88');
        for (final who in ['bob', 'cat', 'dan', 'eve', 'fay']) {
          await book.addExpense(
            billId: id,
            paidBy: who,
            amount: '10',
            among: {book.me, who},
          );
        }
        await book.close(id);
      });
      // The paired wallet's card: one line says the session and the wallet.
      await t.pumpWidget(MaterialApp(
        home: Home(controller: c, book: book, handoff: WalletHandoff(platform: HandoffPlatform.none)),
      ));
      await t.pump();
      expect(
        textOf(t, const Key('walletName')),
        'Post-quantum session | ${c.wallet!.walletName} connected',
      );
      expect(find.text('Post-quantum session'), findsNothing);
      await t.pumpWidget(
        MaterialApp(home: SettleScreen(book: book, controller: c, billId: id)),
      );
      await t.pump();
      expect(
        find.descendant(of: find.byKey(const Key('settleUp')), matching: find.text('Review payment')),
        findsOneWidget,
      );

      final v = book.view(id)!;
      final names = v.requests;
      expect([for (final g in names) g.length], [2, 2, 1]);
      expect(
        textOf(t, const Key('splitReview')),
        'Paid in 3 requests: this one pays ${names[0].join(', ')}.',
      );
      expect(
        textOf(t, const Key('splitRest')),
        'Then, one at a time, each once the wallet has sent the one before: '
        '${names[1].join(', ')}; then ${names[2].single}. Your wallet allows '
        '2 payments in one request, and each request is its own transaction.',
      );
      // §14.2 still holds on the review: every output, the rate.
      const words = {...unpayableWords, replacedAddressWords: replacedWords};
      expect(
        checkPayerReview(
          obligation: v.owed!,
          folded: v.folded,
          visibleText: visibleText(t),
          reasonWords: words,
        ),
        isEmpty,
      );

      expect(find.byKey(const Key('settleUp')), findsOneWidget);
      late EventPaymentRequest req;
      await t.runAsync(() async {
        expect(await book.settleUp(id, c, reviewedUri: v.owed!.uri), isNull);
        req = await w.nextRequest();
      });
      await until(t, c, () => book.view(id)!.pending != null);
      await t.pump();
      expect(find.byKey(const Key('splitReview')), findsNothing);
      expect(
        textOf(t, const Key('splitProgress')),
        'Request 1 of 3: pays ${names[0].join(', ')}.',
      );
      expect(find.textContaining('code'), findsNothing,
          reason: 'no request code to compare (Vizor shows none)');

      // The request card on the home screen shows the same code.
      final tracked = c.requests.single;
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(body: RequestTile(request: tracked, controller: c)),
        ),
      );
      // The row opens on a tap, and shows no code there either.
      await t.tap(find.byKey(Key('request-${hexOf(req.requestId)}')));
      await t.pumpAndSettle();
      expect(find.byKey(Key('code-${hexOf(req.requestId)}')), findsNothing);

      // Broadcast: the second request goes, and the bill says so.
      await t.pumpWidget(
        MaterialApp(home: SettleScreen(book: book, controller: c, billId: id)),
      );
      await t.runAsync(
        () => w.answer(
          req.requestId,
          ResultStatus.broadcast,
          txid: Uint8List.fromList(List.filled(32, 0x51)),
        ),
      );
      await until(t, c, () => book.view(id)!.run?.part == 2);
      late EventPaymentRequest second;
      await t.runAsync(() async => second = await w.nextRequest());
      await t.pump();
      expect(
        textOf(t, const Key('splitProgress')),
        'Request 2 of 3: pays ${names[1].join(', ')}.',
      );
      expect(find.textContaining('code'), findsNothing);
      expect(find.byKey(const Key('sendUnpaid')), findsNothing);

      // Declined: the bill says so, with the wallet's reason, and can be
      // settled again.
      await t.runAsync(
        () => w.answer(second.requestId, ResultStatus.declined, reason: 'not today'),
      );
      await until(t, c, () => book.view(id)!.pending == null);
      await t.pump();
      expect(
        textOf(t, const Key('sendUnpaid')),
        allOf(
          startsWith('Declined in the wallet.'),
          contains('“not today”'),
          contains('The rest of this settle-up was not sent.'),
        ),
      );
      expect(find.byKey(const Key('settleUp')), findsOneWidget);
      c.dispose();
    },
  );
}
