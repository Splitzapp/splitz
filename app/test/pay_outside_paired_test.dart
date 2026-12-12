// Paying outside Splitz beside a zeconnect pairing, through the real core
// and mailbox. Kept apart from pay_outside_test.dart: its widget test's
// binding answers every real HTTP request with 400.

import 'package:flutter_test/flutter_test.dart';
import 'package:splitz_app/src/bills/bill_book.dart';
import 'package:splitz_app/src/connect/controller.dart';
import 'package:splitz_app/src/connect/mailbox.dart';
import 'package:splitz_app/src/connect/native.dart';

import 'pay_outside_test.dart' show annOwes, lineTo, pay;
import 'test_wallet.dart';
import 'local_mailbox.dart';

const port = int.fromEnvironment('SPLITZ_OUTSIDE_PORT', defaultValue: 18851);

void main() {
  setUpAll(loadConnectLibrary);

  group('beside a connected wallet', () {
    late LocalMailbox server;
    const now = 1800000000;
    setUpAll(() async {
      const bin = String.fromEnvironment('SPLITZ_MAILBOX_BIN');
      server = await startLocalMailbox(bin, port);
    });
    tearDownAll(() => server.kill());

    Future<(ConnectController, BillBook, String)> pairedBook() async {
      final (book, id) = await annOwes();
      final c = ConnectController(
        route: server.route,
        store: MemorySessionStore(),
        mailbox: Mailbox(server.route),
        clock: () => now,
        pollEvery: const Duration(hours: 1),
      );
      book.attach(c);
      await c.open();
      await c.startPairing();
      final w = TestWallet(multi: true, now: () => now);
      await w.pair(c.offerText!, () => c.poll());
      await c.confirmCodes();
      expect(c.phase, Phase.paired);
      return (c, book, id);
    }

    test('while a wallet is connected, settle-up goes through it', () async {
      final (c, book, id) = await pairedBook();
      final bob = lineTo(book.view(id)!, 'bob');
      expect(await pay(book, id, bob), 'Settle up from your connected wallet.');
      expect(book.view(id)!.payments, isEmpty);
      c.dispose();
    });

    test('a request still out to a disconnected wallet blocks paying again elsewhere', () async {
      final (c, book, id) = await pairedBook();
      final v = book.view(id)!;
      expect(await book.settleUp(id, c, reviewedUri: v.owed!.uri), isNull);
      await c.disconnect();
      await settleBook(book);
      expect(c.phase, Phase.unpaired);
      final bob = lineTo(book.view(id)!, 'bob');
      expect(await pay(book, id, bob),
          'An earlier send from this bill is not resolved yet.');
      expect(book.view(id)!.payments, isEmpty);
      c.dispose();
    });
  });

}

Future<void> settleBook(BillBook book) async {
  await Future<void>.delayed(const Duration(milliseconds: 50));
  await book.refresh();
}
