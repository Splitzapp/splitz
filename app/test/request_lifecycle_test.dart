// How a request to the wallet starts and ends (CONNECT §6.7, §5.4; SWAP §2):
// the wallet confirms the pairing first, each request carries an end time,
// a cancelled or expired one stays pending until the wallet answers it, and
// a wallet that disconnects is read to the end. Real core and mailbox, the
// test playing the wallet.
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:splitz_app/src/bills/bill_book.dart';
import 'package:splitz_app/src/bills/prices.dart';
import 'package:splitz_app/src/bills/wallet_quote.dart';
import 'package:splitz_app/src/connect/controller.dart';
import 'package:splitz_app/src/connect/native.dart';
import 'package:splitz_app/src/connect/wallet_handoff.dart';
import 'package:splitz_app/src/ffi/zeconnect_ffi.dart';
import 'package:splitz_app/ui/home.dart';
import 'package:splitz_app/ui/settle.dart';
import 'package:splitz_core/splitz_core.dart' as protocol;
import 'package:splitz_host/splitz_host.dart' hide SwapQuote;

import 'bill_ui_test.dart' show settle, tall, textOf;
import 'fault_mailbox.dart';
import 'fixtures.dart';
import 'local_mailbox.dart';
import 'swap_test.dart' show usdcBase;
import 'test_wallet.dart';

const port = int.fromEnvironment('SPLITZ_LIFECYCLE_PORT', defaultValue: 18854);
const deposit = 't1ZGyMmS4GN1CmUixCXrKgpfB7RuUDGsrRe';
const details = SwapDetails(
    provider: 'near-intents', depositAddress: deposit, depositMemo: '', reference: 'corr-1', quoted: '9.98');
const zec = PaymentSpec(address: mainOrchardUa2, amountZat: 5000, label: null);

Uint8List txid(int byte) => Uint8List.fromList(List.filled(32, byte));

/// Calls [after] once, when the frame at [watch] is first read and every GET
/// started before it has answered: what is stored then arrived too late for
/// that read.
class LateMailbox extends FaultMailbox {
  LateMailbox(super.route);
  String? watch;
  Future<void> Function()? after;

  @override
  Future<Uint8List?> get(Uint8List id) async {
    final frame = await super.get(id);
    final then = after;
    if (frame != null && then != null && hexOf(id) == watch) {
      after = null;
      await Future<void>.delayed(const Duration(milliseconds: 300));
      await then();
    }
    return frame;
  }
}

/// One install: what survives the app being killed.
class Install {
  Install(this.mailbox);
  final LateMailbox mailbox;
  final sessions = MemorySessionStore();
  final storage = InMemoryBillStorage();
  final secrets = InMemorySecretStore();
}

void main() {
  late LocalMailbox server;
  const start = 1800000000;
  var now = start;

  setUpAll(() async {
    loadConnectLibrary();
    server = await startLocalMailbox(const String.fromEnvironment('SPLITZ_MAILBOX_BIN'), port);
  });
  tearDownAll(() => server.kill());
  setUp(() {
    now = start;
    HttpOverrides.global = null;
  });

  /// Controllers not yet stopped; each is disposed once.
  final live = <ConnectController>{};
  void kill(ConnectController c) {
    if (live.remove(c)) c.dispose();
  }

  tearDown(() => live.toList().forEach(kill));

  Future<(ConnectController, BillBook)> open(Install i) async {
    final c = ConnectController(
      route: server.route,
      store: i.sessions,
      mailbox: i.mailbox,
      clock: () => now,
      pollEvery: const Duration(hours: 1),
    );
    live.add(c);
    final book = BillBook(storage: i.storage, secrets: i.secrets, network: Network.main);
    book.attach(c);
    await book.load();
    await c.open();
    return (c, book);
  }

  /// A pairing whose codes match here; on the wallet too unless [confirmed]
  /// is false.
  Future<(Install, ConnectController, BillBook, TestWallet)> paired({
    bool lifecycle = true,
    bool confirmed = true,
    int maxPayments = 0,
  }) async {
    final i = Install(LateMailbox(server.route));
    final (c, book) = await open(i);
    await c.startPairing();
    final w = TestWallet(
      multi: true,
      now: () => now,
      network: Network.main,
      queries: true,
      swaps: true,
      maxPayments: maxPayments,
      lifecycle: lifecycle,
    );
    await w.pair(c.offerText!, () => c.poll());
    await c.confirmCodes();
    expect(c.phase, Phase.paired);
    if (lifecycle && confirmed) {
      await w.confirm();
      await c.poll();
      expect(c.awaitingWallet, isFalse);
    }
    return (i, c, book, w);
  }

  /// This device owing [people] 10 each in [currency].
  Future<String> bill(BillBook book,
      {String currency = 'USD', protocol.Payout? payout, bool close = true, int people = 1}) async {
    const addresses = [mainOrchardUa2, mainOrchardUa4, mainOrchardUa2];
    final id = await book.createBill(
      name: 'Dinner',
      myName: 'Ann',
      currency: currency,
      people: [
        for (var p = 0; p < people; p++) ('P$p', payout == null ? addresses[p] : ''),
      ],
      payoutAt: {0: ?payout},
    );
    await book.setRate(billId: id, typed: '1391.88');
    final ids = [for (final p in book.view(id)!.bill.participants) if (p.id != book.me) p.id];
    for (final p in ids) {
      await book.addExpense(billId: id, paidBy: p, amount: '10', among: {book.me});
    }
    if (close) await book.close(id);
    return id;
  }

  String payeeOf(BillBook book, String id) => book.view(id)!.swapsToPay.single.id;

  Future<void> until(ConnectController c, bool Function() done, String what) async {
    for (var n = 0; n < 100 && !done(); n++) {
      await c.poll();
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(done(), isTrue, reason: what);
  }

  /// Polls long enough for anything still on its way to arrive.
  Future<void> quiet(ConnectController c) async {
    for (var n = 0; n < 5; n++) {
      await c.poll();
    }
  }

  /// The next thing the wallet is asked, past a rekey (due after a day); null
  /// when nothing waits.
  Future<Event?> asked(TestWallet w) async {
    for (;;) {
      final ev = await w.tryEvent();
      if (ev is! EventRekeyed) return ev;
      if (ev.reply case final out?) await w.store(out);
    }
  }

  group('the wallet confirms the pairing first', () {
    test('no payment of any kind is sealed until it does; then each goes out', () async {
      final (i, c, book, w) = await paired(confirmed: false);
      expect(c.awaitingWallet, isTrue);
      final id = await bill(book, close: false);
      final swap = await bill(book, close: false, payout: usdcBase);
      final before = i.sessions.bytes;
      final puts = i.mailbox.puts.length;
      expect(await book.settleUp(id, c), walletUnconfirmedWords);
      expect(await book.swapThroughWallet(billId: swap, to: payeeOf(book, swap), connect: c),
          walletUnconfirmedWords);
      expect(await book.requestDirectPay(c, const [zec]), walletUnconfirmedWords);
      expect(await c.requestPayment(const [zec]), walletUnconfirmedWords);
      expect(
          await c.requestSwapPayment(const SwapPaymentSpec(
              zat: 1000, asset: 'eip155:8453/erc20:0x833589fcd6edb6e08f4c7c32d4f71b54bda02913',
              recipient: '0x1111111111111111111111111111111111111111', label: '', expires: 0)),
          walletUnconfirmedWords);
      expect((book.view(id)!.closed, book.view(swap)!.closed), (false, false),
          reason: 'refused before the bill is closed');
      expect((book.sendOut(id), book.sendOut(swap), book.directPays.length), (false, false, 0));
      expect(i.sessions.bytes, before);
      expect(i.mailbox.puts.length, puts);

      await w.confirm();
      await c.poll();
      expect(c.awaitingWallet, isFalse);
      expect(await book.settleUp(id, c), isNull);
      expect(await w.nextEvent(), isA<EventPaymentRequest>());
    });

    test('still refused after a restart; any other frame of the wallet\'s confirms', () async {
      final (i, c, _, w) = await paired(confirmed: false);
      kill(c);
      final (c2, book2) = await open(i);
      expect(c2.awaitingWallet, isTrue);
      expect(await book2.requestDirectPay(c2, const [zec]), walletUnconfirmedWords);
      await w.startRekey();
      await c2.poll();
      expect(c2.awaitingWallet, isFalse);
      expect(await book2.requestDirectPay(c2, const [zec]), isNull);
    });

    test('a wallet without lifecycle is paid at once, with no end time and nothing to cancel',
        () async {
      final (i, c, book, w) = await paired(lifecycle: false);
      expect(c.awaitingWallet, isFalse);
      final id = await bill(book, payout: usdcBase);
      expect(await book.requestDirectPay(c, const [zec]), isNull);
      final r = await w.nextRequest();
      expect(r.expires, 0);
      expect(await book.swapThroughWallet(billId: id, to: payeeOf(book, id), connect: c), isNull);
      final s = await w.nextSwapRequest();
      expect((s.payment.expires, s.payment.owed), (0, ''));
      expect(c.cancellable, isEmpty);
      expect((c.canCancel(r.requestId), c.canCancel(s.requestId)), (false, false));
      final puts = i.mailbox.puts.length;
      expect(await c.cancelRequest(r.requestId), isNotNull);
      expect(i.mailbox.puts.length, puts);
      now += 10 * 86400;
      expect(c.pastEnd(r.requestId), isFalse);
      await quiet(c);
      expect(await w.tryEvent(), isNull, reason: 'nothing is asked by itself');
    });
  });

  group('end time', () {
    test('a day for ZEC; for a swap as long as a live price stands', () async {
      final (_, c, book, w) = await paired();
      final id = await bill(book);
      final swap = await bill(book, payout: usdcBase);
      expect(await book.settleUp(id, c), isNull);
      expect((await w.nextRequest()).expires, start + 86400);
      expect(await book.swapThroughWallet(billId: swap, to: payeeOf(book, swap), connect: c), isNull);
      final e = (await w.nextSwapRequest()).payment.expires;
      expect(e, start + 600);
      expect(e - start, LivePrices.liveFor.inSeconds);
    });

    for (final (said, paid) in [(ResultStatus.notBuilt, false), (ResultStatus.broadcast, true)]) {
      test('past it the debt is not payable again until the wallet says $said', () async {
        final (_, c, book, w) = await paired();
        final id = await bill(book);
        expect(await book.settleUp(id, c), isNull);
        final req = await w.nextRequest();
        now = start + 86400;
        await quiet(c);
        expect(c.pastEnd(req.requestId), isFalse, reason: 'expires itself is in time');
        expect(await asked(w), isNull);
        now++;
        await quiet(c);
        expect(c.pastEnd(req.requestId), isTrue);
        expect(book.statusOf(id, c), SendStatus.waiting);
        expect(await book.settleUp(id, c), isNotNull);
        expect(book.view(id)!.payments, isEmpty);
        // asked once, however often it polls
        expect((await asked(w) as EventRequestStatusQuery).requestId, req.requestId);
        expect(await asked(w), isNull);

        await w.answer(req.requestId, said, txid: paid ? txid(7) : null);
        await until(c, () => book.statusOf(id, c) == SendStatus.none, 'answered');
        expect(book.view(id)!.payments.length, paid ? 1 : 0);
        expect(book.view(id)!.toPay.length, paid ? 0 : 1);
        expect(c.paidAnyway, isEmpty, reason: 'nobody cancelled it');
      });
    }

    test('one that never reached the wallet ends by its answer, asked after a restart', () async {
      final (i, c, book, w) = await paired();
      final id = await bill(book);
      expect(await book.settleUp(id, c), isNull);
      expect(await w.dropNext(), isTrue);
      kill(c);
      now = start + 86401;
      final (c2, book2) = await open(i);
      expect(book2.statusOf(id, c2), SendStatus.waiting);
      expect(c2.pastEnd(book2.requestOf(id)!), isTrue);
      await w.answerRequestStatus(await asked(w) as EventRequestStatusQuery, RequestState.unknown);
      await until(c2, () => book2.statusOf(id, c2) == SendStatus.none, 'unknown clears it');
      expect(book2.view(id)!.toPay, hasLength(1));
    });
  });

  group('cancel', () {
    test('the debt is payable again only after the wallet\'s answer; a late second '
        'answer does not touch the next request', () async {
      final (_, c, book, w) = await paired();
      final id = await bill(book);
      expect(await book.settleUp(id, c), isNull);
      final req = await w.nextRequest();
      expect(c.canCancel(req.requestId), isTrue);
      expect(await c.cancelRequest(req.requestId), isNull);
      expect(c.cancelling(req.requestId), isTrue);
      expect(await c.cancelRequest(req.requestId), isNotNull, reason: 'once');
      expect((await w.nextWithdrawal()).requestId, req.requestId);
      final q = await w.nextRequestStatusQuery();
      await quiet(c);
      expect(book.statusOf(id, c), SendStatus.waiting);
      expect(await book.settleUp(id, c), isNotNull);

      await w.answer(req.requestId, ResultStatus.notBuilt);
      await until(c, () => book.statusOf(id, c) == SendStatus.none, 'not built');
      expect(book.view(id)!.payments, isEmpty);
      expect(await book.settleUp(id, c), isNull, reason: 'payable again');
      final next = await w.nextRequest();
      await w.answerRequestStatus(q, RequestState.notBuilt);
      await quiet(c);
      expect(book.statusOf(id, c), SendStatus.waiting);
      expect(book.requestOf(id), next.requestId);
      expect(c.paidAnyway, isEmpty);
    });

    test('one that comes back paid is recorded and told, also after a restart; no later '
        'request of its settle-up goes out', () async {
      final (i, c, book, w) = await paired(maxPayments: 2);
      final id = await bill(book, people: 3);
      expect(await book.settleUp(id, c), isNull);
      final req = await w.nextRequest();
      expect(req.payments, hasLength(2));
      expect(await c.cancelRequest(req.requestId), isNull);
      await w.nextWithdrawal();
      await w.nextRequestStatusQuery();
      await w.answer(req.requestId, ResultStatus.broadcast, txid: txid(7));
      await until(c, () => book.statusOf(id, c) == SendStatus.none, 'recorded');
      expect(book.view(id)!.payments, hasLength(2));
      await quiet(c);
      expect(await w.tryEvent(), isNull, reason: 'the rest is not sent');
      expect(book.view(id)!.toPay, hasLength(1));
      expect(c.paidAnyway, {hexOf(req.requestId)});
      kill(c);
      final (c2, _) = await open(i);
      expect(c2.paidAnyway, {hexOf(req.requestId)});
      await c2.dismissPaidAnyway();
      kill(c2);
      final (c3, _) = await open(i);
      expect(c3.paidAnyway, isEmpty);
    });

    test('without a cancel the next request of the settle-up does go out', () async {
      final (_, c, book, w) = await paired(maxPayments: 2);
      final id = await bill(book, people: 3);
      expect(await book.settleUp(id, c), isNull);
      final req = await w.nextRequest();
      await w.answer(req.requestId, ResultStatus.broadcast, txid: txid(7));
      await until(c, () => book.requestOf(id) != null && hexOf(book.requestOf(id)!) != hexOf(req.requestId),
          'the second request');
      expect((await w.nextRequest()).payments, hasLength(1));
      expect(c.paidAnyway, isEmpty);
    });

    test('built and not sent holds the debt; mined later, it is recorded and told', () async {
      final (_, c, book, w) = await paired();
      final id = await bill(book);
      expect(await book.settleUp(id, c), isNull);
      final req = await w.nextRequest();
      expect(await c.cancelRequest(req.requestId), isNull);
      await w.nextWithdrawal();
      await w.answerRequestStatus(await w.nextRequestStatusQuery(), RequestState.builtUnsent,
          txid: txid(9));
      await until(c, () => book.statusOf(id, c) == SendStatus.builtUnsent, 'held');
      expect(c.canCancel(req.requestId), isFalse);
      expect(await book.settleUp(id, c), isNotNull);
      final tq = await w.nextTxStatusQuery();
      expect(c.paidAnyway, isEmpty);
      await w.answerTxStatus(tq, (_) => (TxState.mined, 100, 0));
      await until(c, () => book.statusOf(id, c) == SendStatus.none, 'mined');
      expect(book.view(id)!.payments, hasLength(1));
      expect(c.paidAnyway, {hexOf(req.requestId)});
    });

    test('kept over a restart and sent again: an answer of unknown ends it', () async {
      final (i, c, book, w) = await paired();
      final id = await bill(book);
      expect(await book.settleUp(id, c), isNull);
      final req = await w.nextRequest();
      expect(await c.cancelRequest(req.requestId), isNull);
      expect(await w.dropNext(), isTrue, reason: 'the withdrawal is lost');
      expect(await w.dropNext(), isTrue, reason: 'and the question');
      kill(c);
      final (c2, book2) = await open(i);
      expect(c2.cancelling(req.requestId), isTrue);
      expect(book2.statusOf(id, c2), SendStatus.waiting);
      expect((await w.nextWithdrawal()).requestId, req.requestId);
      final q = await w.nextRequestStatusQuery();
      await w.answer(req.requestId, ResultStatus.notBuilt);
      await w.answerRequestStatus(q, RequestState.notBuilt);
      await until(c2, () => book2.statusOf(id, c2) == SendStatus.none, 'ended');
      expect(c2.cancelling(req.requestId), isFalse);
    });

    test('out of reach of the mailbox: the request, then the cancel, once it answers', () async {
      final (i, c, book, w) = await paired();
      i.mailbox.putsDown = true;
      expect(await book.requestDirectPay(c, const [zec]), isNull);
      final r = c.requests.single;
      expect(r.state, RequestPhase.sendFailed);
      expect(await c.cancelRequest(r.id), isNull);
      expect(await w.tryEvent(), isNull);
      i.mailbox.putsDown = false;
      await c.poll();
      expect((await w.nextRequest()).requestId, r.id);
      expect((await w.nextWithdrawal()).requestId, r.id);
      expect(r.state, RequestPhase.waiting);
      await w.answer(r.id, ResultStatus.notBuilt);
      await until(c, () => r.state == RequestPhase.notBuilt, 'ended');
      expect(await c.cancelRequest(r.id), isNotNull, reason: 'answered');
    });

    test('a swap: not built clears it, broadcast records it and is told', () async {
      for (final paid in [false, true]) {
        final (_, c, book, w) = await paired();
        final id = await bill(book, payout: usdcBase);
        expect(await book.swapThroughWallet(billId: id, to: payeeOf(book, id), connect: c), isNull);
        final req = await w.nextSwapRequest();
        expect(book.requestOf(id), req.requestId);
        expect(await c.cancelRequest(req.requestId), isNull);
        final gone = await w.nextWithdrawal();
        expect(gone.requestId, req.requestId);
        expect(gone.swap, isTrue);
        await quiet(c);
        expect(book.swapSendHeld(id), isTrue);
        if (paid) {
          await w.answerSwap(req.requestId, ResultStatus.broadcast,
              txid: txid(7), provider: 'p', depositAddress: deposit, reference: 'r');
        } else {
          await w.answerSwap(req.requestId, ResultStatus.notBuilt);
        }
        await until(c, () => !book.swapSendHeld(id), 'answered');
        expect(book.view(id)!.payments.length, paid ? 1 : 0);
        expect(c.paidAnyway.length, paid ? 1 : 0);
      }
    });
  });

  group('waiting (state 7)', () {
    test('an open request goes on waiting; one with a transaction keeps it', () async {
      final (_, c, book, w) = await paired();
      final id = await bill(book);
      expect(await book.settleUp(id, c), isNull);
      final req = await w.nextRequest();
      expect(await c.queryRequestStatus(req.requestId), isNull);
      final late = await w.nextRequestStatusQuery();
      expect(await c.queryRequestStatus(req.requestId), isNull);
      await w.answerRequestStatus(await w.nextRequestStatusQuery(), RequestState.waiting);
      await until(c, () => c.pendingQueries == 1, 'one answer read');
      expect(book.statusOf(id, c), SendStatus.waiting);
      expect(c.requests.single.state, RequestPhase.waiting);
      expect(c.canCancel(req.requestId), isTrue);

      // sealed as waiting before the wallet built it, and read after
      final waiting = w.sealed((s) => s.answerRequestStatus(RequestStatusAnswer(
          queryId: late.queryId, requestId: late.requestId,
          state: RequestState.waiting, txid: Uint8List(32), height: 0)));
      expect(await c.queryRequestStatus(req.requestId), isNull);
      await w.answerRequestStatus(await w.nextRequestStatusQuery(), RequestState.builtUnsent,
          txid: txid(9));
      now += 61; // the poll that reads past an empty id
      await until(c, () => book.statusOf(id, c) == SendStatus.builtUnsent, 'built');
      await w.store(waiting);
      now += 61;
      await w.nextTxStatusQuery();
      await until(c, () => c.pendingQueries == 1, 'the late answer is read');
      expect(book.statusOf(id, c), SendStatus.builtUnsent);
      expect(book.heldTxid(id), hexOf(txid(9)));
      expect(c.requests.single.state, RequestPhase.builtUnsent);
    });
  });

  group('swap amounts', () {
    /// The pairing [swapOut] uses when one is given, so a test can restart it.
    (Install, ConnectController, BillBook, TestWallet)? last;
    Future<(ConnectController, BillBook, String, EventSwapPaymentRequest, TestWallet)> swapOut(
        {String currency = 'USD'}) async {
      final (_, c, book, w) = last ?? await paired();
      last = null;
      final id = await bill(book, currency: currency, payout: usdcBase);
      expect(await book.swapThroughWallet(billId: id, to: payeeOf(book, id), connect: c), isNull);
      return (c, book, id, await w.nextSwapRequest(), w);
    }

    test('the debt is sent as owed; a quote of less is shown on the payment, and kept', () async {
      final (i, _, _, _) = last = await paired();
      final (c, book, id, req, w) = await swapOut();
      expect(req.payment.owed, '10.00');
      await w.answerSwap(req.requestId, ResultStatus.broadcast,
          txid: txid(7), provider: 'p', depositAddress: deposit, quoted: '9.98');
      await until(c, () => !book.swapSendHeld(id), 'recorded');
      final p = book.view(id)!.payments.single;
      expect(p.note, 'USDC on base', reason: 'the shared record says nothing of it');
      expect(quoteWords(book.quoteFor(p.id)!),
          'Your wallet\'s quote delivers 9.98 of the 10.00 USDC owed, 0.02 less.');
      kill(c);
      final (_, book2) = await open(i);
      expect(book2.quoteFor(p.id)?.shortBy, '0.02', reason: 'after a restart');
    });

    test('a quote of all of it, of more, or none given is not shown', () async {
      for (final quoted in ['10', '10.01', '']) {
        final (c, book, id, req, w) = await swapOut();
        await w.answerSwap(req.requestId, ResultStatus.broadcast,
            txid: txid(7), provider: 'p', depositAddress: deposit, quoted: quoted);
        await until(c, () => !book.swapSendHeld(id), 'recorded');
        expect(book.quoteFor(book.view(id)!.payments.single.id), isNull, reason: quoted);
      }
    });

    test('a bill in another currency states no owed amount', () async {
      final (_, _, _, req, _) = await swapOut(currency: 'EUR');
      expect(req.payment.owed, '');
    });

    test('a lost result is recovered from a status answer with the swap in it', () async {
      final (c, book, id, req, w) = await swapOut();
      await w.answerSwap(req.requestId, ResultStatus.broadcast,
          txid: txid(7), provider: details.provider, depositAddress: deposit,
          reference: details.reference, quoted: details.quoted, deliver: false);
      expect(await book.checkSwapWithWallet(id, c), isNull);
      await w.answerRequestStatus(await w.nextRequestStatusQuery(), RequestState.broadcast,
          txid: txid(7), swap: details);
      now += 61;
      await until(c, () => !book.swapSendHeld(id), 'recorded');
      final p = book.view(id)!.payments.single;
      expect(p.reference, 'corr-1');
      expect(book.quoteFor(p.id)!.shortBy, '0.02');
    });

    test('a status answer without it stays held for a person', () async {
      final (c, book, id, req, w) = await swapOut();
      expect(await book.checkSwapWithWallet(id, c), isNull);
      await w.answerRequestStatus(await w.nextRequestStatusQuery(), RequestState.broadcast,
          txid: txid(7));
      await until(c, () => book.heardFor(id) != null, 'heard');
      expect(book.heardFor(id), contains('was lost'));
      expect((book.swapSendHeld(id), book.view(id)!.payments.length), (true, 0));
      expect(hexOf(req.requestId), book.swapSendOf(id)!.requestId);
    });

    test('the swap details received first are kept', () {
      const other = SwapDetails(
          provider: 'x', depositAddress: 't1other', depositMemo: 'm', reference: 'y', quoted: '1');
      final s = SwapSend(
        billId: 'b', to: 't', minor: 1000, zatoshi: 5, asset: 'USDC', chain: 'base',
        recipient: 'r', at: 'a', owed: '10.00',
        rate: const protocol.ExchangeRate(currency: 'USD', minorUnitsPerZec: 100, at: '2026-01-01T00:00:00.000Z'),
      );
      final first = s.detailed(details);
      final then = first.detailed(other).detailed(null);
      expect((then.depositAddress, then.reference, then.quoted), (deposit, 'corr-1', '9.98'));
      final back = SwapSend.decode(then.encode())!;
      expect((back.owed, back.quoted, back.quote.shortBy), ('10.00', '9.98', '0.02'));
    });

    test('amounts are compared as numbers, digit for digit', () {
      for (final (owed, quoted, short) in [
        ('10.00', '10', null),
        ('1', '1.00', null),
        ('10.00', '9.999999', '0.000001'),
        ('10', '9', '1'),
        ('100', '9.5', '90.5'),
        ('0.3', '0.1', '0.2'),
        ('9007199254740993.000000000000000001', '9007199254740993', '0.000000000000000001'),
        ('', '5', null),
        ('5', '', null),
        ('5', '1e3', null),
        ('5', '01', null),
        ('5', '.5', null),
      ]) {
        expect(WalletQuote(owed, quoted).shortBy, short, reason: '$owed / $quoted');
      }
      expect(usdcOwed(1, 'USD'), '0.01');
      expect(usdcOwed(123456, 'USD'), '1234.56');
      expect((usdcOwed(0, 'USD'), usdcOwed(1000, 'EUR')), ('', ''));
    });
  });

  test('a result of the epoch before is read ahead of the rekey that ends that epoch', () async {
    final (_, c, book, w) = await paired();
    final id = await bill(book);
    expect(await book.settleUp(id, c), isNull);
    final req = await w.nextRequest();
    await w.startRekey();
    final result = w.sealed((s) => s.sendResult(PaymentResult(
        requestId: req.requestId, status: ResultStatus.broadcast, txid: txid(7), reason: '')));
    await c.poll();
    expect(await w.nextEvent(), isA<EventRekeyed>());
    // one poll finds both: the result in the previous epoch, a rekey in this one
    await w.startRekey();
    await w.store(result);
    await until(c, () => book.view(id)!.payments.isNotEmpty, 'recorded');
    expect(await w.nextEvent(), isA<EventRekeyed>(), reason: 'the rekey went through as well');
  });

  group('the wallet disconnects with frames before its Revoke unread', () {
    /// A settle-up the wallet paid, whose result is sealed and not stored, and
    /// the Revoke behind it. With [queued], a payment not yet at the mailbox
    /// waits to be sent.
    Future<(Install, String, Outgoing, Outgoing)> paidThenGone({bool queued = false}) async {
      final (i, c, book, w) = await paired();
      final id = await bill(book);
      expect(await book.settleUp(id, c), isNull);
      final req = await w.nextRequest();
      if (queued) {
        i.mailbox.putsDown = true;
        expect(await book.requestDirectPay(c, const [zec]), isNull);
      }
      kill(c);
      final result = w.sealed((s) => s.sendResult(PaymentResult(
          requestId: req.requestId, status: ResultStatus.broadcast, txid: txid(7), reason: '')));
      return (i, id, result, w.sealed((s) => s.revoke()));
    }

    test('a result that arrives as the Revoke is read is recorded first', () async {
      final (i, id, result, revoke) = await paidThenGone();
      await i.mailbox.put(revoke.id, revoke.frame);
      i.mailbox
        ..watch = hexOf(revoke.id)
        ..after = () => i.mailbox.put(result.id, result.frame);
      final (c, book) = await open(i);
      expect(i.mailbox.after, isNull, reason: 'the Revoke was read before the result was stored');
      expect(c.phase, Phase.unpaired);
      expect(c.error, 'The wallet disconnected.');
      expect(book.view(id)!.payments, hasLength(1));
      expect(i.sessions.encoded, isNull);
    });

    test('stopped halfway: nothing is sent, and a restart finds the Revoke and the result',
        () async {
      final (i, id, result, revoke) = await paidThenGone(queued: true);
      i.mailbox.putsDown = false;
      await i.mailbox.put(revoke.id, revoke.frame);
      i.mailbox
        ..watch = hexOf(revoke.id)
        ..after = () async => i.mailbox.getsDown = true;
      final puts = i.mailbox.puts.length;
      final (c, book) = await open(i);
      expect((c.phase, c.walletLeaving), (Phase.paired, true));
      expect(book.view(id)!.payments, isEmpty);
      final unsent = c.requests.firstWhere((r) => !listEquals(r.id, book.requestOf(id)));
      await c.retry(unsent);
      expect(await book.requestDirectPay(c, const [zec]), walletLeavingWords);
      expect(await c.queryRequestStatus(book.requestOf(id)!), walletLeavingWords);
      expect(await c.cancelRequest(book.requestOf(id)!), walletLeavingWords);
      expect(await c.askAddress(), isNotNull);
      now += 2 * 86400; // a rekey is due
      await c.poll();
      expect(i.mailbox.puts.length, puts);
      expect(c.phase, Phase.paired);
      kill(c);

      i.mailbox.getsDown = false;
      await i.mailbox.put(result.id, result.frame);
      expect(await i.mailbox.get(revoke.id), isNull, reason: 'only the saved copy is left');
      final (c2, book2) = await open(i);
      expect(c2.phase, Phase.unpaired);
      expect(book2.view(id)!.payments, hasLength(1));
      expect(i.sessions.encoded, isNull);
    });

    test('stopped with the result fetched and not yet acted on', () async {
      final (i, id, result, revoke) = await paidThenGone();
      final st = StoredSession.decode(i.sessions.encoded!);
      for (final order in [
        [revoke, result],
        [result, revoke],
      ]) {
        final j = Install(LateMailbox(server.route));
        for (final k in await i.storage.keys('')) {
          await j.storage.write(k, (await i.storage.read(k))!);
        }
        await j.sessions.save(StoredSession(st.session,
            sessionId: st.sessionId,
            terms: st.terms,
            inbox: [for (final f in order) StoredFrame(f.id, f.frame)]));
        final book = BillBook(storage: j.storage, secrets: i.secrets, network: Network.main);
        final c = ConnectController(
            route: server.route, store: j.sessions, mailbox: j.mailbox,
            clock: () => now, pollEvery: const Duration(hours: 1));
        live.add(c);
        book.attach(c);
        await book.load();
        await c.open();
        await until(c, () => c.phase == Phase.unpaired, 'gone');
        expect(book.view(id)!.payments, hasLength(1));
      }
    });

    test('a result that cannot be kept holds the Revoke until it is', () async {
      final (i, _, result, revoke) = await paidThenGone();
      await i.mailbox.put(revoke.id, revoke.frame);
      i.mailbox
        ..watch = hexOf(revoke.id)
        ..after = () => i.mailbox.put(result.id, result.frame);
      final c = ConnectController(
          route: server.route, store: i.sessions, mailbox: i.mailbox,
          clock: () => now, pollEvery: const Duration(hours: 1));
      live.add(c);
      var tries = 0;
      final got = <ResultStatus>[];
      c.onResult = (r) async {
        if (tries++ < 2) throw const FileSystemException('full');
        got.add(r.status);
      };
      await c.open();
      expect((c.phase, c.walletLeaving, got.length), (Phase.paired, true, 0));
      expect(await c.requestPayment(const [zec]), walletLeavingWords);
      await until(c, () => c.phase == Phase.unpaired, 'gone');
      expect((tries, got.single), (3, ResultStatus.broadcast));
    });

    test('a result of the previous epoch that cannot be kept, once nothing else is missing',
        () async {
      final (i, c, _, w) = await paired();
      final got = <int>[];
      var full = true;
      Outgoing? late;
      c.onResult = (r) async {
        // stored only once the current epoch misses nothing
        if (r.txid.first == 3) await i.mailbox.put(late!.id, late.frame);
        if (r.txid.first == 1 && full) {
          full = false;
          throw const FileSystemException('full');
        }
        got.add(r.txid.first);
      };
      Future<Uint8List> ask() async {
        expect(await c.requestPayment(const [zec]), isNull);
        return (await w.nextRequest()).requestId;
      }

      Outgoing paid(Uint8List id, int n) => w.sealed((s) => s.sendResult(PaymentResult(
          requestId: id, status: ResultStatus.broadcast, txid: txid(n), reason: '')));
      late = paid(await ask(), 1); // withheld; the next one passes it over
      await w.answer(await ask(), ResultStatus.broadcast, txid: txid(2));
      now += 61;
      await until(c, () => got.isNotEmpty, 'the second result');
      await w.startRekey();
      await c.poll();
      expect(await w.nextEvent(), isA<EventRekeyed>());
      final second = paid(await ask(), 3);
      final revoke = w.sealed((s) => s.revoke());
      await i.mailbox.put(revoke.id, revoke.frame);
      i.mailbox
        ..watch = hexOf(revoke.id)
        ..after = () => i.mailbox.put(second.id, second.frame);
      now += 61;
      await until(c, () => c.phase == Phase.unpaired, 'gone');
      expect(full, isFalse, reason: 'it failed once');
      expect(got, [2, 3, 1]);
    });

    test('under the previous epoch, with the result in the current one', () async {
      final (i, c, book, w) = await paired();
      final id = await bill(book);
      expect(await book.settleUp(id, c), isNull);
      final req = await w.nextRequest();
      now += 2 * 86400;
      await c.poll(); // the app offers a rekey; the wallet accepts in it
      EventRekeyed? moved;
      while (moved == null) {
        final ev = await w.nextEvent();
        if (ev is EventRekeyed) moved = ev;
      }
      await w.answer(req.requestId, ResultStatus.broadcast, txid: txid(7));
      await w.revoke();
      await until(c, () => c.phase == Phase.unpaired, 'gone');
      expect(book.view(id)!.payments, hasLength(1));
      expect(i.sessions.encoded, isNull);
    });

    test('a result lost for good, or a frame that opens to nothing, does not hold it', () async {
      for (final junk in [false, true]) {
        final (i, id, result, revoke) = await paidThenGone();
        await i.mailbox.put(revoke.id, revoke.frame);
        if (junk) await i.mailbox.put(result.id, Uint8List(result.frame.length));
        final (c, book) = await open(i);
        expect(c.phase, Phase.unpaired);
        expect(book.view(id)!.payments, isEmpty);
        expect(book.statusOf(id, c), SendStatus.interrupted, reason: 'never taken for unpaid');
      }
    });

    test('with nothing before it, a Revoke ends the session at once', () async {
      final (_, c, _, w) = await paired();
      await w.revoke();
      await c.poll();
      expect((c.phase, c.walletLeaving), (Phase.unpaired, false));
    });
  });

  group('screens', () {
    Future<void> home(WidgetTester t, ConnectController c, BillBook book) async {
      tall(t);
      await t.pumpWidget(MaterialApp(
          home: Home(controller: c, book: book, handoff: WalletHandoff(platform: HandoffPlatform.none))));
      await settle(t);
    }

    Future<T> real<T>(WidgetTester t, Future<T> Function() f) async =>
        (await t.runAsync(() async {
          HttpOverrides.global = null;
          return f();
        })) as T;

    /// Runs out the idle timer of a connection a tap opened.
    Future<void> idle(WidgetTester t) => t.pump(const Duration(seconds: 16));

    bool enabled(WidgetTester t, String key) =>
        (t.widget(find.byKey(Key(key))) as ButtonStyleButton).enabled;

    testWidgets('unconfirmed: a state of its own, and nothing to pay with', (t) async {
      final (c, book, w, id, swap) = await real(t, () async {
        final (_, c, book, w) = await paired(confirmed: false);
        return (c, book, w, await bill(book), await bill(book, payout: usdcBase));
      });
      await home(t, c, book);
      expect(textOf(t, const Key('walletName')), 'Waiting for Test Wallet to confirm the connection');
      expect(textOf(t, const Key('walletUnconfirmed')), walletUnconfirmedWords);
      expect(enabled(t, 'request'), isFalse);
      await t.pumpWidget(MaterialApp(home: SettleScreen(book: book, controller: c, billId: id)));
      await t.pump();
      expect(enabled(t, 'settleUp'), isFalse);
      expect(textOf(t, const Key('walletNotReady')), walletUnconfirmedWords);
      final v = book.view(swap)!;
      Widget sheet() => MaterialApp(
          home: Scaffold(body: SwapSheet(book: book, bill: v, line: v.swapsToPay.single, controller: c)));
      await t.pumpWidget(sheet());
      expect(enabled(t, 'swapWithWallet'), isFalse);

      await real(t, () async {
        await w.confirm();
        await c.poll();
      });
      await t.pump();
      expect(enabled(t, 'swapWithWallet'), isTrue);
      expect(find.byKey(const Key('swapNotReady')), findsNothing);
      await t.pumpWidget(MaterialApp(home: SettleScreen(book: book, controller: c, billId: id)));
      await t.pump();
      expect(enabled(t, 'settleUp'), isTrue);
      await home(t, c, book);
      expect(textOf(t, const Key('walletName')), contains('Test Wallet connected'));
      expect(enabled(t, 'request'), isTrue);
    });

    testWidgets('settle screen: cancel, its words, then payable again; past its end', (t) async {
      final (c, book, w, id) = await real(t, () async {
        final (_, c, book, w) = await paired();
        final id = await bill(book);
        expect(await book.settleUp(id, c), isNull);
        return (c, book, w, id);
      });
      tall(t);
      await t.pumpWidget(MaterialApp(home: SettleScreen(book: book, controller: c, billId: id)));
      await t.pump();
      expect(textOf(t, const Key('settleWaiting')), startsWith('Open your wallet to approve it.'));
      now = start + 86401;
      await real(t, c.poll);
      await t.pump();
      expect(textOf(t, const Key('settleWaiting')),
          'This request is too old to approve now. Open your wallet so it can confirm that nothing was sent.');
      now = start + 60;
      // in the real zone: a poll there waits for the send the tap begins
      await real(t, () async {
        await t.tap(find.byKey(const Key('cancelRequest')));
        await Future<void>.delayed(const Duration(milliseconds: 200));
      });
      await t.pump();
      expect(textOf(t, const Key('settleWaiting')), 'Cancelling. Open your wallet to finish.');
      expect(find.byKey(const Key('cancelRequest')), findsNothing);
      expect(find.byKey(const Key('settleUp')), findsNothing);
      await real(t, () async {
        final req = await w.nextRequest();
        await w.answer(req.requestId, ResultStatus.notBuilt);
        await until(c, () => book.statusOf(id, c) == SendStatus.none, 'answered');
      });
      await t.pump();
      expect(find.byKey(const Key('settleWaiting')), findsNothing);
      expect(enabled(t, 'settleUp'), isTrue);
    });

    testWidgets('without lifecycle there is no cancel, and disconnecting offers none', (t) async {
      final (c, book, id) = await real(t, () async {
        final (_, c, book, _) = await paired(lifecycle: false);
        final id = await bill(book);
        expect(await book.settleUp(id, c), isNull);
        return (c, book, id);
      });
      await t.pumpWidget(MaterialApp(home: SettleScreen(book: book, controller: c, billId: id)));
      await t.pump();
      expect(find.byKey(const Key('settleWaiting')), findsOneWidget);
      expect(find.byKey(const Key('cancelRequest')), findsNothing);
      await home(t, c, book);
      await t.ensureVisible(find.byKey(const Key('disconnect')));
      await t.tap(find.byKey(const Key('disconnect')));
      await t.pumpAndSettle();
      expect(find.byKey(const Key('disconnectCancelFirst')), findsNothing);
    });

    for (final anyway in [false, true]) {
      testWidgets(
          'disconnecting with a payment out offers to cancel it first'
          '${anyway ? '; anyway, it disconnects' : ', and stays connected'}', (t) async {
        final (c, book, w) = await real(t, () async {
          final (_, c, book, w) = await paired();
          final id = await bill(book);
          expect(await book.settleUp(id, c), isNull);
          return (c, book, w);
        });
        await home(t, c, book);
        await t.ensureVisible(find.byKey(const Key('disconnect')));
        await t.tap(find.byKey(const Key('disconnect')));
        await t.pumpAndSettle();
        expect(textOf(t, const Key('disconnectWords')), contains('never learns whether it was paid'));
        await t.tap(find.byKey(Key(anyway ? 'disconnectYes' : 'disconnectCancelFirst')));
        await real(t, () => Future<void>.delayed(const Duration(milliseconds: 200)));
        await settle(t);
        expect(c.phase, anyway ? Phase.unpaired : Phase.paired);
        final seen = await real(t, () async => [await w.nextEvent(), await w.nextEvent()]);
        expect(seen.first, isA<EventPaymentRequest>());
        expect(seen.last, anyway ? isA<EventRevoked>() : isA<EventRequestWithdrawn>());
        await idle(t);
      });
    }

    testWidgets('a cancelled payment that was paid is told until it is read', (t) async {
      final (c, book, w) = await real(t, () async {
        final (_, c, book, w) = await paired();
        expect(await book.requestDirectPay(c, const [zec]), isNull);
        expect(await c.cancelRequest(c.requests.single.id), isNull);
        return (c, book, w);
      });
      await home(t, c, book);
      expect(find.text('Cancelling'), findsOneWidget);
      expect(find.byKey(const Key('paidAnyway')), findsNothing);
      await real(t, () async {
        final req = await w.nextRequest();
        await w.answer(req.requestId, ResultStatus.broadcast, txid: txid(7));
        await until(c, () => c.paidAnyway.isNotEmpty, 'paid');
      });
      await t.pumpAndSettle();
      expect(textOf(t, const Key('paidAnyway')), paidAnywayWords);
      await t.tap(find.byKey(const Key('paidAnywayOk')));
      await t.pumpAndSettle();
      await real(t, () => Future<void>.delayed(const Duration(milliseconds: 50)));
      await t.pump();
      expect(find.byKey(const Key('paidAnyway')), findsNothing);
      expect(c.paidAnyway, isEmpty);
      expect(find.text('Sent'), findsOneWidget);
    });

    testWidgets('a swap that delivers less says so on the payment', (t) async {
      final (c, book, id) = await real(t, () async {
        final (_, c, book, w) = await paired();
        final id = await bill(book, payout: usdcBase);
        expect(await book.swapThroughWallet(billId: id, to: payeeOf(book, id), connect: c), isNull);
        await w.answerSwap((await w.nextSwapRequest()).requestId, ResultStatus.broadcast,
            txid: txid(7), provider: 'p', depositAddress: deposit, quoted: '9.5');
        await until(c, () => !book.swapSendHeld(id), 'recorded');
        return (c, book, id);
      });
      tall(t);
      await t.pumpWidget(MaterialApp(home: SettleScreen(book: book, controller: c, billId: id)));
      await t.pump();
      expect(textOf(t, const Key('swapShort0')), contains('9.5 of the 10.00 USDC owed, 0.5 less'));
    });
  });

  test('a stored record keeps what §6.7 needs, and refuses one that is not ours', () {
    final id = 'ab' * 16;
    final kept = StoredSession(Uint8List(4),
        returned: true,
        terms: {id: const RequestTerms(9, cancelled: true), 'cd' * 16: const RequestTerms(8)},
        paidAnyway: {id});
    final back = StoredSession.decode(kept.encode());
    expect((back.returned, back.paidAnyway.single), (true, id));
    expect((back.terms[id]!.expires, back.terms[id]!.cancelled), (9, true));
    expect((back.terms['cd' * 16]!.expires, back.terms['cd' * 16]!.cancelled), (8, false));
    final bare = StoredSession.decode(StoredSession(Uint8List(4)).encode());
    expect((bare.returned, bare.terms.length, bare.paidAnyway.length), (false, 0, 0));
    for (final (from, to) in [
      ('"returned":true', '"returned":1'),
      ('"expires":9', '"expires":"9"'),
      ('"$id":{', '"xy":{'),
      ('"paidAnyway":["$id"]', '"paidAnyway":["zz"]'),
    ]) {
      final bad = kept.encode().replaceFirst(from, to);
      expect(bad, isNot(kept.encode()), reason: from);
      expect(() => StoredSession.decode(bad), throwsFormatException, reason: to);
    }
  });
}
