import 'package:test/test.dart';
import 'package:splitz_core/host.dart' as splitz;
import 'package:splitz_core/splitz_core.dart' as protocol;
import 'package:splitz_host/splitz_host.dart';

import 'support/fake_wallet.dart';

void main() {
  test('a bill opened through the seam passes the protocol\'s own ingress', () {
    final wallet = FakeWallet();
    final host = WalletBillHost(wallet);

    final create = splitz.createBill(
      host: host,
      name: 'Dinner',
      currency: 'EUR',
      creatorKey: fakeKey('ana'),
    );

    // §9.4: the bill's id IS the digest of the entry that opens it.
    expect(create['id'], protocol.deriveBillId(create));
    expect(create['author'], 'ana');
    protocol.checkEntry(create);
  });

  test('the clock and the randomness come from the wallet', () {
    final wallet = FakeWallet();
    final host = WalletBillHost(wallet);

    final first = splitz.joinBill(host: host, name: 'Ana');
    wallet.tick();
    final second = splitz.joinBill(host: host, name: 'Ana');

    expect(first['at'], '2026-10-28T19:30:00.000Z');
    expect(second['at'], isNot(first['at']));

    // Two bills opened at one instant by one person are two bills: §9.4's
    // nonce is the only thing separating them.
    final a = splitz.createBill(
      host: host,
      name: 'D',
      currency: 'EUR',
      creatorKey: fakeKey('ana'),
    );
    final b = splitz.createBill(
      host: host,
      name: 'D',
      currency: 'EUR',
      creatorKey: fakeKey('ana'),
    );
    expect(a['at'], b['at']);
    expect(a['nonce'], isNot(b['nonce']));
    expect(a['id'], isNot(b['id']));
  });

  test('a wallet that does not sign says so rather than supplying nothing', () {
    final host = WalletBillHost(FakeWallet());
    expect(host.sign, isNull);
    expect(host.verify, isNull);
  });

  test(
    'a send that landed carries its transaction id into the record',
    () async {
      final wallet = FakeWallet(
        outcome: const WalletSendOutcome(
          phase: WalletSendPhase.succeeded,
          txid: 'tx-abc',
        ),
      );
      final host = WalletBillHost(wallet);

      final sent = await host.broadcast('zcash:u1ben?amount=0.045');
      expect(sent.result, splitz.SendResult.sent);
      expect(sent.txid, 'tx-abc');
      expect(wallet.sender.sent.single, 'zcash:u1ben?amount=0.045');
    },
  );

  test(
    'a send that was built but not broadcast is neither paid nor unpaid',
    () async {
      final host = WalletBillHost(
        FakeWallet(
          outcome: const WalletSendOutcome(
            phase: WalletSendPhase.pendingBroadcast,
            statusMessage: 'created, not broadcast',
          ),
        ),
      );

      final sent = await host.broadcast('zcash:u1ben?amount=0.045');
      expect(sent.result, splitz.SendResult.pending);
      expect(
        sent.txid,
        isNull,
        reason: 'nothing may be recorded from a send that has not landed',
      );
      expect(sent.detail, 'created, not broadcast');
    },
  );

  test(
    'aborted and failed are one answer to a bill: nothing was spent',
    () async {
      for (final phase in [WalletSendPhase.failed, WalletSendPhase.aborted]) {
        final host = WalletBillHost(
          FakeWallet(
            outcome: WalletSendOutcome(phase: phase, error: 'no funds'),
          ),
        );
        final sent = await host.broadcast('zcash:u1ben?amount=0.045');
        expect(sent.result, splitz.SendResult.failed, reason: '$phase');
        expect(sent.detail, 'no funds');
      }
    },
  );

  test('a send reporting success with no transaction id is pending', () async {
    // `WalletSendOutcome` cannot enforce this — a wallet is free to answer
    // `succeeded` with nothing. Recording a payment whose id is absent would
    // put an entry on the bill that no transaction backs, and calling it
    // failed would let a retry pay it again.
    final host = WalletBillHost(
      FakeWallet(
        outcome: const WalletSendOutcome(phase: WalletSendPhase.succeeded),
      ),
    );

    final sent = await host.broadcast('zcash:u1ben?amount=0.045');
    expect(sent.result, splitz.SendResult.pending);
    expect(sent.detail, contains('no transaction id'));
  });

  test('a bill folds, and what it refuses travels with it', () {
    final wallet = FakeWallet();
    final host = WalletBillHost(wallet);

    final log = splitz.BillLog(host)
      ..add([
        splitz.createBill(
          host: host,
          name: 'Dinner',
          currency: 'EUR',
          creatorKey: fakeKey('ana'),
        ),
      ]);
    wallet.tick();
    log.add([splitz.joinBill(host: host, name: 'Ana', payTo: 'u1ana')]);

    final folded = log.fold();
    expect(folded.bill.participants.single.id, 'ana');
    expect(folded.setAside, isEmpty);

    // No rate yet, so there is nothing to price. That is an ordinary bill and
    // not an error: there is no §12 code for unpriced.
    expect(splitz.obligationFor(host, folded), isNull);
  });

  group('the addresses a wallet is handed (§14.6)', () {
    const orchard =
        'u1dkexuffyluxzxpxmf57xnr7m29hnregt05cgv7kcfds48qdl7pwz8q6qppqtparrmdykzh88a2x34qmmf0z4znz858pzlsy60utnnevj';
    const saplingOnlyUa =
        'u187vrwl4ampyxd5m6aj38n4ndkmj8v6gs97hkt23aps3sn5k89a0gk2smluexgdprcrtm56ezc5c7tjwlrnnl79tjtrxmqd42c5mpyz7g';
    const sapling =
        'zs17mwa3genzw087ngxjxyahwjwlpjt2xyl362h0d8trm9mugwcw2d2560l5dzgfczqgfpg7scqy6l';
    const p2pkh = 't1LYEqM7JNuDdrX9WJFWHjNzpUt8qAZG26W';

    /// Ana owes Ben, paid at [benPaid], 45.00 EUR, as [host] reads it.
    splitz.PayerObligation owed(
      String benPaid,
      WalletBillHost Function(FakeWallet) host,
    ) {
      final ana = FakeWallet();
      final ben = FakeWallet(id: 'ben');
      final a = host(ana);
      final b = WalletBillHost(ben);
      final entries = [
        splitz.createBill(
          host: a,
          name: 'Dinner',
          currency: 'EUR',
          creatorKey: fakeKey('ana'),
        ),
      ];
      ana.tick();
      ben.tick();
      entries.addAll([
        splitz.joinBill(host: a, name: 'Ana'),
        splitz.joinBill(host: b, name: 'Ben', payTo: benPaid),
      ]);
      ana.tick();
      ben.tick();
      entries.addAll([
        splitz.addExpense(
          host: b,
          expenseId: 'x1',
          paidBy: 'ben',
          amount: 9000,
          split: const {
            'type': 'equal',
            'among': ['ana', 'ben'],
          },
        ),
        splitz.setRate(host: a, currency: 'EUR', minorUnitsPerZec: 50000),
      ]);
      final log = splitz.BillLog(a);
      expect(log.add(entries), isEmpty);
      return splitz.obligationFor(a, log.fold())!;
    }

    test('a wallet that states no reader pays only payable addresses', () {
      final o = owed(orchard, WalletBillHost.new);
      expect(o.request.payments.single.address, orchard);
      expect(o.unpayable, isEmpty);
      for (final bad in [saplingOnlyUa, sapling, p2pkh]) {
        final o = owed(bad, WalletBillHost.new);
        expect(o.request.payments, isEmpty, reason: bad);
        expect(o.uri, isNull, reason: bad);
        expect(o.unpayable.single.reason, 'bad_address', reason: bad);
      }
    });

    test('a wallet\'s own reader decides in its place', () {
      WalletBillHost transparentToo(FakeWallet w) => WalletBillHost(
        w,
        readsAddress: (a) =>
            protocol.isPayableAddress(a) || protocol.isTransparentAddress(a),
      );
      final o = owed(p2pkh, transparentToo);
      expect(o.request.payments.single.address, p2pkh);
      expect(
        owed(sapling, transparentToo).unpayable.single.reason,
        'bad_address',
      );
      WalletBillHost none(FakeWallet w) =>
          WalletBillHost(w, readsAddress: (_) => false);
      expect(owed(orchard, none).unpayable.single.reason, 'bad_address');
    });
  });
}
