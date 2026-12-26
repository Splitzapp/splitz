// A USDC debt paid by the connected wallet's own swap (SWAP §2),
// through the real core and mailbox: the request carries exactly the debt
// in zatoshi at the bill's rate, the wallet's answer records the payment or
// clears the send, and a held send blocks paying again.
import 'dart:io' show FileSystemException, HttpOverrides;
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:splitz_app/src/bills/bill_book.dart';
import 'package:splitz_app/src/connect/controller.dart';
import 'package:splitz_app/src/connect/mailbox.dart';
import 'package:splitz_app/src/connect/native.dart';
import 'package:splitz_app/ui/settle.dart' show SettleScreen, SwapSheet;
import 'package:splitz_app/src/ffi/zeconnect_ffi.dart';
import 'package:splitz_core/splitz_core.dart' as protocol;
import 'package:splitz_host/splitz_host.dart';

import 'bill_ui_test.dart' show settle, tall, textOf, visibleText;
import 'fixtures.dart';
import 'swap_test.dart' show annOwesBob, held, refusal, usdcBase;
import 'package:splitz_app/src/bills/usdc_assets.dart';
import 'package:splitz_app/ui/payouts.dart' show swapAssetName, usdcChains;
import 'test_wallet.dart';
import 'local_mailbox.dart';

const port = int.fromEnvironment('SPLITZ_SWAP_WALLET_PORT', defaultValue: 18873);
const deposit = 't1ZGyMmS4GN1CmUixCXrKgpfB7RuUDGsrRe';

void main() {
  setUpAll(loadConnectLibrary);
  // The SwapSheet widget tests bring in the widget binding, which answers
  // every HTTP request 400; the mailbox here is real.
  setUp(() => HttpOverrides.global = null);
  late LocalMailbox server;
  const now = 1800000000;
  setUpAll(() async {
    const bin = String.fromEnvironment('SPLITZ_MAILBOX_BIN');
    server = await startLocalMailbox(bin, port);
  });
  tearDownAll(() => server.kill());

  Future<(ConnectController, BillBook, String, TestWallet)> paired({
    bool swaps = true,
    bool queries = false,
    Network walletNetwork = Network.main,
    MemorySessionStore? store,
    InMemoryBillStorage? storage,
    InMemorySecretStore? secrets,
  }) async {
    final (book, id) = await annOwesBob(storage: storage, secrets: secrets);
    final c = ConnectController(
      route: server.route,
      store: store ?? MemorySessionStore(),
      mailbox: Mailbox(server.route),
      clock: () => now,
      pollEvery: const Duration(hours: 1),
    );
    book.attach(c);
    await c.open();
    await c.startPairing();
    final w = TestWallet(
      multi: true,
      now: () => now,
      network: walletNetwork,
      swaps: swaps,
      queries: queries,
    );
    await w.pair(c.offerText!, () => c.poll());
    await c.confirmCodes();
    expect(c.phase, Phase.paired);
    return (c, book, id, w);
  }

  Future<void> answered(ConnectController c) async {
    for (var i = 0; i < 40; i++) {
      await c.poll();
      await Future<void>.delayed(const Duration(milliseconds: 25));
    }
  }

  test('a held wallet swap holds a reopen, a rate and a payout on its bill', () async {
    final (c, book, id, w) = await paired();
    expect(book.sendOut(id), isFalse, reason: 'nothing sent yet');
    expect(await book.swapThroughWallet(billId: id, to: 'bob', connect: c), isNull);
    await w.nextSwapRequest();
    expect(book.swapSendHeld(id), isTrue);
    expect(book.sendOut(id), isTrue, reason: 'a held swap is a send out: Settle up stays reachable');
    const wait = 'Wait for the send from this bill to finish.';
    expect(await refusal(() => book.reopen(id)), wait);
    expect(await refusal(() => book.setRate(billId: id, typed: '1500')), wait);
    expect(
        await refusal(() => book.setPayout(
            billId: id, id: 'bob', payout: const protocol.Payout(type: 'cash'))),
        wait);
    expect(book.view(id)!.closed, isTrue, reason: 'still closed: nothing was written');
  });

  test('with no send from the bill, a reopen, a rate and a payout are written', () async {
    final (book, id) = await annOwesBob();
    expect(await refusal(() => book.setRate(billId: id, typed: '1500')), isNull);
    expect(
        await refusal(() => book.setPayout(
            billId: id, id: 'bob', payout: const protocol.Payout(type: 'cash'))),
        isNull);
    await book.close(id);
    expect(await refusal(() => book.reopen(id)), isNull);
    expect(book.view(id)!.closed, isFalse);
  });

  test('the wallet is asked for exactly the debt, and its broadcast is recorded and followed', () async {
    final (c, book, id, w) = await paired();
    expect(c.takesSwaps, isTrue);
    expect(await book.swapThroughWallet(billId: id, to: 'bob', connect: c), isNull);
    expect(book.view(id)!.closed, isTrue, reason: 'closed before the request');
    final req = await w.nextSwapRequest();
    // ceil(1000 * 10^8 / 139188) = 718453, as the QR path quotes it
    expect(req.payment.zat, 718453);
    expect((req.payment.asset, req.payment.recipient), ('eip155:8453/erc20:0x833589fcd6edb6e08f4c7c32d4f71b54bda02913', usdcBase.address));
    expect(req.payment.label, 'Bob');
    expect(book.swapSendOf(id)!.requestId, hexOf(req.requestId));
    // held: nothing else pays Bob meanwhile
    expect(await book.swapThroughWallet(billId: id, to: 'bob', connect: c),
        'Wait for the send from this bill to finish.');
    expect(await refusal(() => book.recordCash(billId: id, to: 'bob')),
        'Wait for the send from this bill to finish.');

    await w.answerSwap(req.requestId, ResultStatus.broadcast,
        txid: Uint8List.fromList(List.filled(32, 7)),
        provider: 'near-intents', depositAddress: deposit, reference: 'corr-1');
    await answered(c);
    expect(book.swapSendHeld(id), isFalse);
    expect(book.sendOut(id), isFalse, reason: 'broadcast: nothing left to recover');
    final v = book.view(id)!;
    final p = v.payments.single;
    expect((p.method, p.reference, p.zatoshi, p.amount), ('swap', 'corr-1', 718453, 1000));
    expect(p.note, 'USDC on base');
    expect(v.awaiting.single.to, 'bob');
    expect(await book.swapThroughWallet(billId: id, to: 'bob', connect: c), held);
    c.dispose();
  });

  test('with no reference the deposit address is the record\'s id', () async {
    final (c, book, id, w) = await paired();
    await book.swapThroughWallet(billId: id, to: 'bob', connect: c);
    final req = await w.nextSwapRequest();
    await w.answerSwap(req.requestId, ResultStatus.broadcast,
        txid: Uint8List.fromList(List.filled(32, 7)), provider: 'p', depositAddress: deposit);
    await answered(c);
    expect(book.view(id)!.payments.single.reference, deposit);
    c.dispose();
  });

  for (final status in [ResultStatus.declined, ResultStatus.notBuilt]) {
    test('$status clears the send and the debt stays owed', () async {
      final (c, book, id, w) = await paired();
      await book.swapThroughWallet(billId: id, to: 'bob', connect: c);
      final req = await w.nextSwapRequest();
      await w.answerSwap(req.requestId, status, reason: 'no');
      await answered(c);
      expect(book.swapSendHeld(id), isFalse);
      expect(book.view(id)!.payments, isEmpty);
      expect(book.view(id)!.swapsToPay.single.minor, 1000);
      expect(
        book.unpaidFor(id),
        '${status == ResultStatus.declined ? 'Declined in the wallet.' : 'The wallet did not build it. Nothing was sent.'}'
        ' The wallet says: “no” What you owe is unchanged.',
      );
      // honest: it can be sent again
      expect(await book.swapThroughWallet(billId: id, to: 'bob', connect: c), isNull);
      expect(book.unpaidFor(id), isNull);
      c.dispose();
    });
  }

  test('an address is checked at entry on the paired wallet\'s network', () async {
    final (c, book, id, _) = await paired(walletNetwork: Network.test);
    expect(book.network, Network.main);
    await book.setAddress(billId: id, id: 'cat', address: orchardUa4);
    expect(book.view(id)!.bill.participant('cat')!.payTo, orchardUa4);
    await expectLater(book.setAddress(billId: id, id: 'cat', address: mainOrchardUa4),
        throwsA(isA<BillRefusal>().having((e) => e.words, 'words', startsWith('That is not a Unified Address with an Orchard receiver'))));
    c.dispose();
  });

  test('a debt that grew after it was shown is refused before the wallet is '
      'asked; nothing is sent or held', () async {
    final (c, book, id, w) = await paired();
    final shown = book.view(id)!.swapsToPay.single;
    expect(shown.minor, 1000);
    await book.addExpense(billId: id, paidBy: 'bob', amount: '10', among: {book.me, 'bob'});
    expect(book.view(id)!.swapsToPay.single.minor, 1500);
    expect(
        await book.swapThroughWallet(
            billId: id, to: 'bob', connect: c, shown: shown),
        'The bill changed. Check the amounts.');
    expect(await w.tryEvent(), isNull, reason: 'nothing reached the wallet');
    expect(book.swapSendHeld(id), isFalse);
    c.dispose();
  });

  test('a payout address that changed after it was shown is refused', () async {
    final (c, book, id, w) = await paired();
    final shown = book.view(id)!.swapsToPay.single;
    await book.setPayout(
      billId: id,
      id: 'bob',
      payout: const protocol.Payout(
          type: 'swap', asset: 'USDC', chain: 'base', address: '0x2222222222222222222222222222222222222222'),
    );
    expect(
        await book.swapThroughWallet(
            billId: id, to: 'bob', connect: c, shown: shown),
        'The bill changed. Check the amounts.');
    expect(await w.tryEvent(), isNull);
    c.dispose();
  });

  test('a payout chain that changed after it was shown is refused, the address '
      'the same', () async {
    final (c, book, id, w) = await paired();
    final shown = book.view(id)!.swapsToPay.single;
    expect(shown.payout.chain, 'base');
    final other = usdcChains.firstWhere((x) => x != 'base');
    await book.setPayout(
      billId: id,
      id: 'bob',
      payout: protocol.Payout(type: 'swap', asset: 'USDC', chain: other, address: shown.payout.address),
    );
    expect(book.view(id)!.swapsToPay.single.payout.address, shown.payout.address);
    expect(
        await book.swapThroughWallet(
            billId: id, to: 'bob', connect: c, shown: shown),
        'The bill changed. Check the amounts.');
    expect(await w.tryEvent(), isNull);
    expect(book.swapSendHeld(id), isFalse);
    c.dispose();
  });

  test('a payout that differs from the shown one only in asset is refused', () async {
    final (c, book, id, w) = await paired();
    final shown = book.view(id)!.swapsToPay.single;
    final reshown = OtherLaneLine(
        shown.id,
        shown.to,
        shown.minor,
        protocol.Payout(
            type: shown.payout.type, asset: 'USDT', chain: shown.payout.chain, address: shown.payout.address),
        shown.rate,
        shown.zat);
    expect(
        await book.swapThroughWallet(
            billId: id, to: 'bob', connect: c, shown: reshown),
        'The bill changed. Check the amounts.');
    expect(await w.tryEvent(), isNull);
    c.dispose();
  });

  test('a payout on a chain with no USDC identifier is refused before '
      'anything is kept or sent', () async {
    final (c, book, id, w) = await paired();
    expect(usdcAssetByChain.containsKey('tron'), isFalse, reason: 'control: tron has no entry');
    await book.setPayout(
      billId: id,
      id: 'bob',
      payout: const protocol.Payout(
          type: 'swap', asset: 'USDC', chain: 'tron', address: 'TQn9Y2khEsLJW1ChVWFMSMeRDow5KcbLSE'),
    );
    expect(book.view(id)!.closed, isFalse);
    expect(await book.swapThroughWallet(billId: id, to: 'bob', connect: c),
        'Splitz cannot pay USDC on tron through a swap.');
    expect(await w.tryEvent(), isNull);
    expect(book.swapSendHeld(id), isFalse);
    expect(book.swapSendOf(id), isNull);
    await book.refresh();
    expect(book.view(id)!.closed, isFalse, reason: 'refused before the close');
    // the same bill on a listed chain goes
    await book.setPayout(
      billId: id,
      id: 'bob',
      payout: const protocol.Payout(
          type: 'swap', asset: 'USDC', chain: 'sui', address: '0x1111111111111111111111111111111111111111111111111111111111111111'),
    );
    expect(await book.swapThroughWallet(billId: id, to: 'bob', connect: c), isNull);
    expect((await w.nextSwapRequest()).payment.asset, usdcAssetByChain['sui']);
    expect(book.view(id)!.closed, isTrue, reason: 'a payable swap closes the bill');
    c.dispose();
  });

  test('a chain named in another case has no identifier either, and is '
      'refused before the bill is closed', () async {
    final (c, book, id, w) = await paired();
    await book.setPayout(
      billId: id,
      id: 'bob',
      payout: const protocol.Payout(
          type: 'swap', asset: 'USDC', chain: 'Base', address: '0x1111111111111111111111111111111111111111'),
    );
    expect(usdcAssetByChain.containsKey('Base'), isFalse);
    expect(await book.swapThroughWallet(billId: id, to: 'bob', connect: c),
        'Splitz cannot pay USDC on Base through a swap.');
    await book.refresh();
    expect(book.view(id)!.closed, isFalse);
    expect(book.swapSendHeld(id), isFalse);
    expect(await w.tryEvent(), isNull);
    c.dispose();
  });

  test('every chain a USDC payout may name has one identifier, and each '
      'reaches the wallet as sent', () async {
    expect(usdcAssetByChain.keys.toSet(), usdcChains.toSet());
    expect(usdcAssetByChain.values.toSet().length, usdcAssetByChain.length, reason: 'one token per chain');
    final (c, _, _, w) = await paired();
    for (final asset in usdcAssetByChain.values) {
      expect(
          await c.requestSwapPayment(
              SwapPaymentSpec(zat: 1000, asset: asset, recipient: 'r1', label: '', expires: 0), onSealed: (_) async {}),
          isNull,
          reason: asset);
      final got = await w.nextSwapRequest();
      expect(got.payment.asset, asset);
      await w.answerSwap(got.requestId, ResultStatus.declined);
      await c.poll();
    }
    c.dispose();
  });

  test('a swap reads as USDC on its chain; an identifier the app does not '
      'hold reads as itself', () {
    expect(swapAssetName(usdcAssetByChain['base']!), 'USDC on Base');
    expect(swapAssetName(usdcAssetByChain['sui']!), 'USDC on Sui');
    const other = 'eip155:1/erc20:0xdac17f958d2ee523a2206206994597c13d831ec7';
    expect(swapAssetName(other), other);
  });

  test('a recipient travels CAIP-escaped: only bytes outside [-.a-zA-Z0-9]', () async {
    expect(caipEscaped('0xf842d34A6Ee667a6aDa37791dCc030e6c0eC2Eb2'), '0xf842d34A6Ee667a6aDa37791dCc030e6c0eC2Eb2');
    expect(caipEscaped('alice_bob.near'), 'alice%5Fbob.near');
    expect(caipEscaped('alice-bob.near'), 'alice-bob.near');
    expect(caipEscaped('a b:c/é'), 'a%20b%3Ac%2F%C3%A9');
    // shown decoded when that reads as printable ASCII, else as sent
    expect(caipShown(caipEscaped('alice_bob.near')), 'alice_bob.near');
    expect(caipShown('a%20b'), 'a%20b');
    expect(caipShown('a%E2%80%AEb'), 'a%E2%80%AEb');
    final (c, book, id, w) = await paired();
    await book.setPayout(
      billId: id,
      id: 'bob',
      payout: const protocol.Payout(type: 'swap', asset: 'USDC', chain: 'near', address: 'alice_bob.near'),
    );
    expect(await book.swapThroughWallet(billId: id, to: 'bob', connect: c), isNull);
    final got = await w.nextSwapRequest();
    expect((got.payment.asset, got.payment.recipient), (usdcAssetByChain['near'], 'alice%5Fbob.near'));
    // the bill keeps the address as the person wrote it
    expect(book.swapSendOf(id)!.recipient, 'alice_bob.near');
    c.dispose();
  });

  // A poll while the swap request is kept consumes an earlier request's
  // answer whose handler throws; its undo rebuilds the session from the
  // same state, the swap's frame still queued. The session did not end, so
  // the swap is not reported withdrawn, and it goes.
  test('a handler undone while the swap request is kept: the request goes', () async {
    final (c, _, _, w) = await paired();
    expect(await c.requestPayment([const PaymentSpec(address: mainOrchardUa2, amountZat: 1, label: null)]), isNull);
    final r0 = await w.nextRequest();
    await w.answer(r0.requestId, ResultStatus.declined);
    var thrown = 0;
    c.onResult = (_) async {
      thrown++;
      throw Exception('handler failed');
    };
    final why = await c.requestSwapPayment(
      const SwapPaymentSpec(zat: 1000, asset: 'eip155:8453/erc20:0x833589fcd6edb6e08f4c7c32d4f71b54bda02913', recipient: '0x1111111111111111111111111111111111111111', label: 'Bob', expires: 0),
      onSealed: (_) => c.poll(),
    );
    expect(thrown, 1, reason: 'the answer reached the handler while the swap was kept');
    expect(why, isNull);
    expect((await w.nextSwapRequest()).payment.zat, 1000);
    c.dispose();
  });

  test('a disconnect while the swap request is kept withdraws it: nothing '
      'is left sending, nothing held', () async {
    final (c, book, id, w) = await paired();
    final why = await c.requestSwapPayment(
      const SwapPaymentSpec(zat: 1000, asset: 'eip155:8453/erc20:0x833589fcd6edb6e08f4c7c32d4f71b54bda02913', recipient: '0x1111111111111111111111111111111111111111', label: 'Bob', expires: 0),
      onSealed: (_) => c.disconnect(),
    );
    expect(why, 'The wallet was disconnected before the request was sent.');
    expect(c.requests, isEmpty);
    expect(c.phase, Phase.unpaired);
    expect(book.swapSendHeld(id), isFalse);
    c.dispose();
  });

  // The sheet opened, then Bob's payout changed (a sync): the header and
  // the wallet's request both carry the payout as it is now.
  for (final (what, address) in [
    ('unchanged', usdcBase.address!),
    ('changed', '0x2222222222222222222222222222222222222222'),
  ]) {
    testWidgets('the swap sheet sends the payout it shows ($what while open)', (t) async {
      final (c, book, id, w) = (await t.runAsync(() => paired()))!;
      final v = book.view(id)!;
      await t.pumpWidget(MaterialApp(
        home: Scaffold(body: SwapSheet(book: book, bill: v, line: v.swapsToPay.single, controller: c)),
      ));
      await t.runAsync(() => book.setPayout(
            billId: id,
            id: 'bob',
            payout: protocol.Payout(type: 'swap', asset: 'USDC', chain: 'base', address: address),
          ));
      await t.pumpAndSettle();
      final header = (t.widget(find.byKey(const Key('swapFor'))) as Text).data!;
      expect(header, endsWith('to ${shortForm(address)}'));
      await t.tap(find.byKey(const Key('swapWithWallet')));
      // The send runs in the test's zone: pumped while real time passes.
      for (var i = 0; i < 100 && find.byKey(const Key('swapFor')).evaluate().isNotEmpty; i++) {
        await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
        await t.pump();
      }
      final req = (await t.runAsync(() => w.nextSwapRequest().timeout(const Duration(seconds: 10))))!;
      expect(req.payment.recipient, address);
      await t.pumpAndSettle();
      expect(find.byKey(const Key('swapFor')), findsNothing, reason: 'the sheet closes once sent');
      c.dispose();
    });
  }

  testWidgets('the swap sheet sends the debt it shows (changed while open)', (t) async {
    final (c, book, id, w) = (await t.runAsync(() => paired()))!;
    final v = book.view(id)!;
    final opened = v.swapsToPay.single;
    await t.pumpWidget(MaterialApp(
      home: Scaffold(body: SwapSheet(book: book, bill: v, line: opened, controller: c)),
    ));
    await t.runAsync(() => book.addExpense(
        billId: id, paidBy: 'bob', amount: '4', among: {book.me, 'bob'}));
    await t.pumpAndSettle();
    final now = book.view(id)!.swapsToPay.single;
    expect(now.minor, isNot(opened.minor));
    final header = (t.widget(find.byKey(const Key('swapFor'))) as Text).data!;
    expect(header, startsWith('${fiatText(now.minor, v.currency)} as USDC'));
    await t.tap(find.byKey(const Key('swapWithWallet')));
    for (var i = 0; i < 100 && find.byKey(const Key('swapFor')).evaluate().isNotEmpty; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await t.pump();
    }
    final req = (await t.runAsync(() => w.nextSwapRequest().timeout(const Duration(seconds: 10))))!;
    // 718453 is the debt as opened ('what was shown is sent'); Bob's
    // 4.00 among two adds 2.00 to it.
    expect(now.minor, opened.minor + 200);
    expect(req.payment.zat, greaterThan(718453));
    c.dispose();
  });

  test('what was shown is sent when nothing changed', () async {
    final (c, book, id, w) = await paired();
    final shown = book.view(id)!.swapsToPay.single;
    expect(
        await book.swapThroughWallet(
            billId: id, to: 'bob', connect: c, shown: shown),
        isNull);
    final req = await w.nextSwapRequest();
    expect((req.payment.zat, req.payment.recipient), (718453, shown.payout.address));
    c.dispose();
  });

  const notYours = 'Your wallet can still answer for this swap. '
      'Wait for it, or ask it with "Check with wallet".';

  test('a swap waiting for the wallet\'s answer is not cleared on the person\'s '
      'word; the answer records it once', () async {
    final (c, book, id, w) = await paired();
    await book.swapThroughWallet(billId: id, to: 'bob', connect: c);
    final req = await w.nextSwapRequest();
    expect(book.swapSendClearable(id), isFalse);
    expect(await refusal(() => book.clearSwapSend(id)), notYours);
    expect(book.swapSendHeld(id), isTrue);
    // so no second request can go out while the first may still be sent
    expect(await book.swapThroughWallet(billId: id, to: 'bob', connect: c),
        'Wait for the send from this bill to finish.');
    await w.answerSwap(req.requestId, ResultStatus.broadcast,
        txid: Uint8List.fromList(List.filled(32, 7)),
        provider: 'near-intents', depositAddress: deposit, reference: 'corr-1');
    await answered(c);
    expect(book.view(id)!.payments.map((p) => p.reference), ['corr-1']);
    c.dispose();
  });

  for (final state in [
    RequestState.declined,
    RequestState.notBuilt,
    RequestState.unknown,
  ]) {
    test('${state.name} after the wallet named a swap\'s transaction holds the '
        'swap for the person; expired clears it. With none named it clears', () async {
      final named = Uint8List.fromList(List.filled(32, 7));
      final (c, book, id, w) = await paired(queries: true);
      Future<Uint8List> send() async {
        expect(await book.swapThroughWallet(billId: id, to: 'bob', connect: c), isNull);
        // The wallet's core answers unknown only for a request it never read.
        if (state == RequestState.unknown) {
          expect(await w.dropNext(), isTrue);
        } else {
          await w.nextSwapRequest();
        }
        return bytesOfHex(book.swapSendOf(id)!.requestId!);
      }

      Future<void> status(Uint8List request, RequestState s, {Uint8List? txid}) async {
        expect(await c.queryRequestStatus(request), isNull);
        await w.answerRequestStatus(await w.nextRequestStatusQuery(), s, txid: txid);
        await answered(c);
      }

      var request = await send();
      await status(request, RequestState.builtUnsent, txid: named);
      expect(book.swapSendOf(id)!.txid, hexOf(named));
      expect(book.swapSendClearable(id), isFalse);
      await status(request, state);
      expect(book.swapSendHeld(id), isTrue);
      expect(book.heardFor(id), contradictedWords);
      expect(book.unpaidFor(id), isNull, reason: 'it may still land');
      expect(c.tracked(request)!.state, RequestPhase.builtUnsent);
      expect(await book.swapThroughWallet(billId: id, to: 'bob', connect: c),
          'Wait for the send from this bill to finish.');
      expect(book.swapSendClearable(id), isTrue,
          reason: 'the person may clear it, having checked their wallet');
      await status(request, RequestState.expired, txid: named);
      expect(book.swapSendHeld(id), isFalse);
      expect(book.unpaidFor(id), startsWith(unpaidWords(WalletAnswer.expired)));
      expect(book.view(id)!.swapsToPay.single.minor, 1000);

      request = await send();
      await status(request, RequestState.builtUnsent);
      expect(book.swapSendHeld(id), isTrue);
      await status(request, state);
      expect(book.swapSendHeld(id), isFalse);
      expect(book.unpaidFor(id), startsWith(unpaidWords(WalletAnswer.values.byName(state.name))));
      c.dispose();
    });
  }

  test('a declined swap result after a status answer named its transaction '
      'holds the swap', () async {
    final (c, book, id, w) = await paired(queries: true);
    await book.swapThroughWallet(billId: id, to: 'bob', connect: c);
    final req = await w.nextSwapRequest();
    expect(await c.queryRequestStatus(req.requestId), isNull);
    await w.answerRequestStatus(await w.nextRequestStatusQuery(),
        RequestState.builtUnsent, txid: Uint8List.fromList(List.filled(32, 7)));
    await answered(c);
    await w.answerSwap(req.requestId, ResultStatus.declined, reason: 'no');
    await answered(c);
    expect(book.swapSendHeld(id), isTrue);
    expect(book.heardFor(id), contradictedWords);
    c.dispose();
  });

  test('built, not sent on this pairing is not cleared on the person\'s word', () async {
    final (c, book, id, w) = await paired(queries: true);
    await book.swapThroughWallet(billId: id, to: 'bob', connect: c);
    final req = await w.nextSwapRequest();
    await w.answerSwap(req.requestId, ResultStatus.builtUnsent,
        provider: 'near-intents', depositAddress: deposit, reason: 'timed out');
    await answered(c);
    expect(book.swapSendOf(id)!.answer, WalletAnswer.builtUnsent);
    expect(await refusal(() => book.clearSwapSend(id)), notYours);
    expect(book.swapSendHeld(id), isTrue);
    c.dispose();
  });

  for (final (what, provider, address, unnamed) in [
    ('both unknown', 'unknown', 'unknown', true),
    ('a named deposit', 'near-intents', deposit, false),
    ('only the provider unknown', 'unknown', deposit, false),
    ('only the deposit unknown', 'near-intents', 'unknown', false),
  ]) {
    testWidgets('built, not sent with $what: the screen says '
        '${unnamed ? 'it may have been sent' : 'it was not sent'}, now and '
        'after a restart', (t) async {
      tall(t);
      final storage = InMemoryBillStorage();
      final secrets = InMemorySecretStore();
      final (c, book, id, w) = (await t.runAsync(
          () => paired(storage: storage, secrets: secrets)))!;
      await t.runAsync(() async {
        await book.swapThroughWallet(billId: id, to: 'bob', connect: c);
        final req = await w.nextSwapRequest();
        await w.answerSwap(req.requestId, ResultStatus.builtUnsent,
            provider: provider, depositAddress: address, reason: 'disconnected');
        await answered(c);
      });
      final s = book.swapSendOf(id)!;
      expect(s.depositUnnamed, unnamed);
      expect(book.view(id)!.payments, isEmpty);
      final again = BillBook(
          storage: storage, secrets: secrets, network: Network.main);
      await t.runAsync(again.load);
      expect(again.heardFor(id), isNull);
      for (final b in [book, again]) {
        await t.pumpWidget(MaterialApp(
            home: SettleScreen(
                key: ObjectKey(b), book: b, controller: c, billId: id)));
        await settle(t);
        final said = textOf(t, const Key('swapHeld'));
        expect(said, contains(unnamed ? 'It may have.' : 'has not sent it'));
        expect(said.contains('has not sent it'), !unnamed);
      }
      await t.runAsync(c.disconnect);
      expect(book.swapSendClearable(id), isTrue);
      expect(book.swapSendHeld(id), isTrue);
      await t.runAsync(() async => c.dispose());
    });
  }

  test('a waiting swap whose pairing is gone may be cleared: no answer can '
      'come', () async {
    final (c, book, id, w) = await paired();
    await book.swapThroughWallet(billId: id, to: 'bob', connect: c);
    await w.nextSwapRequest();
    expect(book.swapSendClearable(id), isFalse);
    await c.disconnect();
    expect(c.sessionId, isNull);
    expect(book.swapSendClearable(id), isTrue);
    await book.clearSwapSend(id);
    expect(book.swapSendHeld(id), isFalse);
    expect(book.view(id)!.swapsToPay.single.minor, 1000);
    c.dispose();
  });

  test('a swap sealed from a session state never saved may be cleared on the '
      'same pairing: that pairing never sent it', () async {
    final store = MemorySessionStore();
    final (c, book, id, w) = await paired(store: store, queries: true);
    final before = await store.load();
    await book.swapThroughWallet(billId: id, to: 'bob', connect: c);
    await w.nextSwapRequest();
    expect(book.swapSendClearable(id), isFalse, reason: 'sent on this pairing');
    // the app stops after the send was held and before the session was saved
    await store.save(before!);
    c.dispose();
    final c2 = ConnectController(
      route: server.route,
      store: store,
      mailbox: Mailbox(server.route),
      clock: () => now,
      pollEvery: const Duration(hours: 1),
    );
    book.attach(c2);
    await c2.open();
    expect(c2.sessionId, book.swapSendOf(id)!.session, reason: 'same pairing');
    expect(await book.checkSwapWithWallet(id, c2), contains('never reached your wallet'));
    expect(book.swapSendClearable(id), isTrue);
    await book.clearSwapSend(id);
    expect(book.swapSendHeld(id), isFalse);
    expect(book.view(id)!.swapsToPay.single.minor, 1000);
    c2.dispose();
  });

  test('a swap the restored session did send is still not cleared on the '
      'person\'s word', () async {
    final store = MemorySessionStore();
    final (c, book, id, w) = await paired(store: store, queries: true);
    await book.swapThroughWallet(billId: id, to: 'bob', connect: c);
    await w.nextSwapRequest();
    c.dispose();
    final c2 = ConnectController(
      route: server.route,
      store: store,
      mailbox: Mailbox(server.route),
      clock: () => now,
      pollEvery: const Duration(hours: 1),
    );
    book.attach(c2);
    await c2.open();
    expect(c2.sentRequest(bytesOfHex(book.swapSendOf(id)!.requestId!)), isTrue);
    expect(book.swapSendClearable(id), isFalse);
    expect(await refusal(() => book.clearSwapSend(id)), notYours);
    expect(await book.checkSwapWithWallet(id, c2), isNull, reason: 'asked');
    c2.dispose();
  });

  test('a swap interrupted before its request was sealed may be cleared', () async {
    final storage = InMemoryBillStorage();
    final secrets = InMemorySecretStore();
    final (book, id) = await annOwesBob(storage: storage, secrets: secrets);
    final s = SwapSend(
      billId: id, to: 'bob', minor: 1000, zatoshi: 718453,
      rate: const protocol.ExchangeRate(currency: 'USD', minorUnitsPerZec: 139188, at: '2026-11-26T00:00:00.000Z'),
      asset: 'USDC', chain: 'base', recipient: usdcBase.address!, at: '2026-11-26T00:00:00Z',
    );
    await storage.write('zeconnect_swap/${Uri.encodeComponent(id)}', s.encode());
    final again = BillBook(storage: storage, secrets: secrets, network: Network.main);
    await again.load();
    expect(again.swapSendOf(id)!.requestId, isNull);
    expect(again.swapSendClearable(id), isTrue);
    await again.clearSwapSend(id);
    expect(again.swapSendHeld(id), isFalse);
  });

  test('built, not sent stays held with its deposit; a status answer of mined records it', () async {
    final (c, book, id, w) = await paired(queries: true);
    await book.swapThroughWallet(billId: id, to: 'bob', connect: c);
    final req = await w.nextSwapRequest();
    await w.answerSwap(req.requestId, ResultStatus.builtUnsent,
        provider: 'near-intents', depositAddress: deposit, reason: 'timed out');
    await answered(c);
    final s = book.swapSendOf(id)!;
    expect(s.answer, WalletAnswer.builtUnsent);
    expect(s.depositAddress, deposit);
    expect(book.view(id)!.payments, isEmpty);
    expect(await book.swapThroughWallet(billId: id, to: 'bob', connect: c),
        'Wait for the send from this bill to finish.');
    expect(await book.checkSwapWithWallet(id, c), isNull);
    final q = await w.nextRequestStatusQuery();
    expect(q.requestId, req.requestId);
    await w.answerRequestStatus(q, RequestState.mined,
        txid: Uint8List.fromList(List.filled(32, 9)), height: 3000000);
    await answered(c);
    expect(book.swapSendHeld(id), isFalse);
    expect(book.view(id)!.payments.single.reference, deposit);
    c.dispose();
  });

  test('a status answer of broadcast without the deposit keeps it held for a person', () async {
    final (c, book, id, w) = await paired(queries: true);
    await book.swapThroughWallet(billId: id, to: 'bob', connect: c);
    final req = await w.nextSwapRequest();
    expect(await book.checkSwapWithWallet(id, c), isNull);
    final q = await w.nextRequestStatusQuery();
    await w.answerRequestStatus(q, RequestState.broadcast,
        txid: Uint8List.fromList(List.filled(32, 9)));
    await answered(c);
    expect(book.swapSendHeld(id), isTrue);
    expect(book.view(id)!.payments, isEmpty);
    expect(book.heardFor(id), contains('was lost'));
    // the person clears it on their word
    await book.clearSwapSend(id);
    expect(book.swapSendHeld(id), isFalse);
    expect(req.requestId, isNotEmpty);
    c.dispose();
  });

  test('a swap send that cannot be kept at the seal is withdrawn: nothing '
      'sent, nothing held, and the bill can be paid again', () async {
    final storage = _SecondSwapWriteFails();
    final (book, id) = await annOwesBob(storage: storage);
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
    final w = TestWallet(multi: true, now: () => now, network: Network.main, swaps: true);
    await w.pair(c.offerText!, () => c.poll());
    await c.confirmCodes();
    final why = await book.swapThroughWallet(billId: id, to: 'bob', connect: c);
    expect(why, contains('not sent'));
    expect(await w.tryEvent(), isNull, reason: 'no frame reached the mailbox');
    expect(book.swapSendHeld(id), isFalse);
    expect(await storage.keys('zeconnect_swap/'), isEmpty);
    // Paid again: the wallet receives this one, with the withdrawn id.
    expect(await book.swapThroughWallet(billId: id, to: 'bob', connect: c), isNull);
    final req = await w.nextSwapRequest();
    expect(book.swapSendOf(id)!.requestId, hexOf(req.requestId));
    c.dispose();
  });

  test('a wallet without swaps is not asked, and nothing is held', () async {
    final (c, book, id, _) = await paired(swaps: false);
    expect(c.takesSwaps, isFalse);
    expect(await book.swapThroughWallet(billId: id, to: 'bob', connect: c),
        'The connected wallet does not pay people in other currencies.');
    expect(book.swapSendHeld(id), isFalse);
    expect(book.view(id)!.closed, isFalse);
    c.dispose();
  });

  test('a held send survives a restart and still holds the bill; a record that will not read holds it too', () async {
    final storage = InMemoryBillStorage();
    final secrets = InMemorySecretStore();
    final (book, id) = await annOwesBob(storage: storage, secrets: secrets);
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
    final w = TestWallet(multi: true, now: () => now, network: Network.main, swaps: true);
    await w.pair(c.offerText!, () => c.poll());
    await c.confirmCodes();
    await book.swapThroughWallet(billId: id, to: 'bob', connect: c);
    final sent = book.swapSendOf(id)!;
    c.dispose();

    BillBook reopen() => BillBook(
          storage: storage,
          secrets: secrets,
          network: Network.main,
        );
    final again = reopen();
    await again.load();
    expect(again.swapSendOf(id)!.encode(), sent.encode());
    expect(await refusal(() => again.recordCash(billId: id, to: 'bob')),
        'Wait for the send from this bill to finish.');
    // a stored send that will not read still holds the bill
    await storage.write('zeconnect_swap/${Uri.encodeComponent(id)}', '{"billId":1}');
    final damaged = reopen();
    await damaged.load();
    expect(damaged.swapSendHeld(id), isTrue);
    expect(damaged.swapSendOf(id), isNull);
    expect(await refusal(() => damaged.recordCash(billId: id, to: 'bob')),
        'Wait for the send from this bill to finish.');
    await damaged.clearSwapSend(id);
    // honest: once cleared, Bob is owed again and nothing holds the bill
    expect(damaged.swapSendHeld(id), isFalse);
    expect(damaged.view(id)!.swapsToPay.single.id, 'bob');
    expect(await refusal(() => damaged.recordCash(billId: id, to: 'bob')),
        'The bill changed. Check the amounts.');
  });

  /// Pairs, sends Bob's swap and has the wallet answer broadcast: the
  /// record this device then holds, unconfirmed.
  Future<(ConnectController, BillBook, String, protocol.PaymentRecord)> broadcastSwap() async {
    final (c, book, id, w) = await paired();
    await book.swapThroughWallet(billId: id, to: 'bob', connect: c);
    final req = await w.nextSwapRequest();
    await w.answerSwap(req.requestId, ResultStatus.broadcast,
        txid: Uint8List.fromList(List.filled(32, 7)),
        provider: 'near-intents', depositAddress: deposit, reference: 'corr-w');
    await answered(c);
    final p = book.view(id)!.payments.single;
    expect((p.method, p.reference), ('swap', 'corr-w'));
    return (c, book, id, p);
  }

  test('a swap the wallet says failed is withdrawn on the person\'s word: '
      'Bob is owed again, and it is gone', () async {
    final (c, book, id, p) = await broadcastSwap();
    expect(book.view(id)!.swapsToPay, isEmpty);
    expect(book.swapWithdrawalRefusal(book.view(id)!.folded, p), isNull);
    expect(await refusal(() => book.withdrawOwnSwap(id, p.id)), isNull);
    final v = book.view(id)!;
    expect(v.payments, isEmpty);
    expect(v.swapsToPay.single.id, 'bob');
    expect(v.swapsToPay.single.minor, 1000);
    // a second withdrawal finds nothing
    expect(await refusal(() => book.withdrawOwnSwap(id, p.id)),
        'That payment is not on this bill.');
    c.dispose();
  });

  test('a confirmed swap is not withdrawn', () async {
    final (c, book, id, p) = await broadcastSwap();
    final line = book.view(id)!.toConfirm.single;
    await book.confirmReceived(
        billId: id, paymentId: p.id, reviewedDigest: line.digest, confirmer: line.confirmer);
    expect(await refusal(() => book.withdrawOwnSwap(id, p.id)),
        'A confirmed payment is not withdrawn.');
    expect(book.view(id)!.payments.single.id, p.id);
    c.dispose();
  });

  test('only a swap is withdrawn this way: a cash record and an unknown id are refused', () async {
    final (book, id) = await annOwesBob(bob: const protocol.Payout(type: 'cash'));
    await book.recordCash(billId: id, to: 'bob');
    final cash = book.view(id)!.payments.single;
    expect(await refusal(() => book.withdrawOwnSwap(id, cash.id)),
        'Only a swap you recorded can be withdrawn here.');
    expect(book.view(id)!.payments.single.id, cash.id);
    expect(await refusal(() => book.withdrawOwnSwap(id, 'no-such-payment')),
        'That payment is not on this bill.');
  });

  testWidgets('the creator confirms a wallet swap for Bob with what §14.2 asks', (t) async {
    tall(t);
    final (c, book, id, p) = (await t.runAsync(broadcastSwap))!;
    await t.pumpWidget(MaterialApp(home: SettleScreen(book: book, controller: c, billId: id)));
    await settle(t);
    final line = book.view(id)!.toConfirm.single;
    expect(line.payment.method, swapMethod);
    expect(textOf(t, const Key('confirmTx0')),
        startsWith('Swap corr-w, not a Zcash transaction · '));
    expect(find.byKey(const Key('askArrival0')), findsNothing);
    expect(find.byKey(const Key('withdrawSwap0')), findsOneWidget);
    final shown = visibleText(t);
    expect(checkPayeeReview(payment: line.payment, visibleText: shown, absentWords: notStatedWords),
        isEmpty);
    // Control: without the swap line the check finds its ZEC and reference
    // missing.
    expect(
      checkPayeeReview(
        payment: line.payment,
        visibleText: [for (final s in shown) if (!s.contains('corr-w')) s],
        absentWords: notStatedWords,
      ).map((f) => f.rule),
      [ReviewRule.payeeZec, ReviewRule.payeeReference],
    );
    // "My wallet says the swap failed", confirmed: the record goes.
    await t.tap(find.byKey(const Key('withdrawSwap0')));
    await settle(t);
    await t.tap(find.byKey(const Key('withdrawSwapYes')));
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 200)));
    await settle(t);
    expect(book.view(id)!.payments, isEmpty);
    expect(book.view(id)!.swapsToPay.single.id, 'bob');
    await t.runAsync(() async => c.dispose());
  });

  test('a stored send reads back as written; anything else is refused', () {
    final s = SwapSend(
      billId: 'b1', to: 'bob', minor: 1000, zatoshi: 718453,
      rate: const protocol.ExchangeRate(currency: 'USD', minorUnitsPerZec: 139188, at: '2026-11-26T00:00:00.000Z'),
      asset: 'USDC', chain: 'base', recipient: usdcBase.address!, at: '2026-11-26T00:00:00Z',
      requestId: 'ab' * 16, session: 's', code: 'ABCD',
    );
    expect(SwapSend.decode(s.encode())!.encode(), s.encode());
    for (final bad in ['{"billId":"b1"}', 'not json', '[]',
        s.encode().replaceFirst('"minor":1000', '"minor":0'),
        s.encode().replaceFirst('"zatoshi":718453', '"zatoshi":"718453"'),
        s.encode().replaceFirst('"code":"ABCD"', '"code":7'),
        s.encode().replaceFirst('"code":"ABCD"', '"answer":"maybe"')]) {
      expect(SwapSend.decode(bad), isNull, reason: bad);
    }
  });

  test('a deposit address the wallet repeats with no reference: both swaps are '
      'recorded, and later answers are read', () async {
    final (c, book, _, w) = await paired();
    final id = await book.createBill(
      name: 'Trip',
      myName: 'Ann',
      currency: 'USD',
      people: [('Bob', ''), ('Cat', '')],
      payoutAt: {
        0: usdcBase,
        1: const protocol.Payout(
            type: 'swap', asset: 'USDC', chain: 'base',
            address: '0x3333333333333333333333333333333333333333'),
      },
    );
    await book.setRate(billId: id, typed: '1391.88');
    await book.addExpense(billId: id, paidBy: 'bob', amount: '20', among: {book.me, 'bob'});
    await book.addExpense(billId: id, paidBy: 'cat', amount: '20', among: {book.me, 'cat'});
    for (final (who, n) in [('bob', 7), ('cat', 8)]) {
      expect(await book.swapThroughWallet(billId: id, to: who, connect: c), isNull);
      final r = await w.nextSwapRequest();
      await w.answerSwap(r.requestId, ResultStatus.broadcast,
          txid: Uint8List.fromList(List.filled(32, n)), provider: 'p', depositAddress: deposit);
      await answered(c);
      expect(book.swapSendHeld(id), isFalse, reason: who);
    }
    final payments = book.view(id)!.payments;
    expect(payments.map((p) => p.to).toSet(), {'bob', 'cat'});
    expect(payments.map((p) => p.id).toSet().length, 2);
    expect(payments.map((p) => p.reference).toSet(), {deposit});
    expect(payments.every((p) => p.id.contains(':$deposit:')), isTrue,
        reason: 'each id is the deposit address and its request id');
    expect(c.error, isNull);
    // a later answer, on another bill, is read
    final id3 = await book.createBill(
        name: 'Two', myName: 'Ann', currency: 'USD', people: [('Bob', '')], payoutAt: {0: usdcBase});
    await book.setRate(billId: id3, typed: '1391.88');
    await book.addExpense(billId: id3, paidBy: 'bob', amount: '20', among: {book.me, 'bob'});
    expect(await book.swapThroughWallet(billId: id3, to: 'bob', connect: c), isNull);
    final r3 = await w.nextSwapRequest();
    await w.answerSwap(r3.requestId, ResultStatus.declined, reason: 'no');
    await answered(c);
    expect(book.swapSendHeld(id3), isFalse);
    c.dispose();
  });

  test('a swap recorded before its send was cleared is not recorded again '
      'when the wallet answers once more', () async {
    final storage = _SwapClearFails();
    final secrets = InMemorySecretStore();
    final (book, id) = await annOwesBob(storage: storage, secrets: secrets);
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
    final w = TestWallet(
        multi: true, now: () => now, network: Network.main, swaps: true, queries: true);
    await w.pair(c.offerText!, () => c.poll());
    await c.confirmCodes();
    expect(await book.swapThroughWallet(billId: id, to: 'bob', connect: c), isNull);
    final req = await w.nextSwapRequest();
    await w.answerSwap(req.requestId, ResultStatus.builtUnsent,
        provider: 'p', depositAddress: deposit, reason: 'timed out');
    await answered(c);
    expect(book.swapSendOf(id)!.depositAddress, deposit);
    Future<void> mined(BillBook b) async {
      expect(await b.checkSwapWithWallet(id, c), isNull);
      final q = await w.nextRequestStatusQuery();
      await w.answerRequestStatus(q, RequestState.mined,
          txid: Uint8List.fromList(List.filled(32, 9)), height: 3000000);
      await answered(c);
      await b.refresh();
    }
    await mined(book);
    expect(book.view(id)!.payments, hasLength(1));
    expect(storage.failed, isTrue, reason: 'the clear failed after the record');
    // The app starts again with the send still held; the wallet says mined
    // once more.
    final again = BillBook(storage: storage, secrets: secrets, network: Network.main);
    await again.load();
    again.attach(c);
    expect(again.swapSendHeld(id), isTrue);
    await mined(again);
    expect(again.swapSendHeld(id), isFalse);
    expect(again.view(id)!.payments, hasLength(1), reason: 'one deposit, one record');
    c.dispose();
  });

  group('one send at a time from a bill (§14.8)', () {
    const underWay = 'A send from this bill is under way.';

    test('two swaps started together: one reaches the wallet, the other is '
        'refused', () async {
      final (c, book, id, w) = await paired();
      final rs = await Future.wait([
        book.swapThroughWallet(billId: id, to: 'bob', connect: c),
        book.swapThroughWallet(billId: id, to: 'bob', connect: c),
      ]);
      expect(rs.where((r) => r == null).length, 1, reason: '$rs');
      expect(rs.where((r) => r != null).single, underWay);
      await w.nextSwapRequest();
      expect(await w.tryEvent(), isNull);
      c.dispose();
    });

    // Bob is paid by swap, Cat in cash: one send from the bill at a time.
    Future<String> bobSwapCatCash(BillBook book) async {
      final id = await book.createBill(
        name: 'Trip',
        myName: 'Ann',
        currency: 'USD',
        people: [('Bob', ''), ('Cat', '')],
        payoutAt: {0: usdcBase, 1: const protocol.Payout(type: 'cash')},
      );
      await book.setRate(billId: id, typed: '1391.88');
      await book.addExpense(billId: id, paidBy: 'bob', amount: '20', among: {book.me, 'bob'});
      await book.addExpense(billId: id, paidBy: 'cat', amount: '20', among: {book.me, 'cat'});
      return id;
    }

    test('a cash record started with a swap is refused, either order', () async {
      for (final cashFirst in [false, true]) {
        final (c, book, _, w) = await paired();
        final id = await bobSwapCatCash(book);
        Future<String?> swap() =>
            book.swapThroughWallet(billId: id, to: 'bob', connect: c);
        Future<String?> cash() =>
            refusal(() => book.recordCash(billId: id, to: 'cat'));
        final rs = await Future.wait(cashFirst ? [cash(), swap()] : [swap(), cash()]);
        final (s, k) = cashFirst ? (rs[1], rs[0]) : (rs[0], rs[1]);
        if (cashFirst) {
          expect(k, isNull, reason: 'cash first');
          expect(s, underWay);
          expect(await w.tryEvent(), isNull);
          expect(book.view(id)!.payments.single.method, 'cash');
        } else {
          expect(s, isNull, reason: 'swap first');
          expect(k, underWay);
          await w.nextSwapRequest();
          expect(book.view(id)!.payments, isEmpty);
        }
        c.dispose();
      }
    });

    test('two cash records started together: one is written', () async {
      final (book, id) = await annOwesBob(bob: const protocol.Payout(type: 'cash'));
      final rs = await Future.wait([
        refusal(() => book.recordCash(billId: id, to: 'bob')),
        refusal(() => book.recordCash(billId: id, to: 'bob')),
      ]);
      expect(rs.where((r) => r == null).length, 1, reason: '$rs');
      expect(rs.where((r) => r != null).single, underWay);
      expect(book.view(id)!.payments.length, 1);
    });

    test('the lock is let go after a refusal and after a send', () async {
      final (c, book, id, w) = await paired();
      // refused inside the lock: the amount shown is not the debt
      final d = book.view(id)!.swapsToPay.single;
      final other = OtherLaneLine(d.id, d.to, 1, d.payout, d.rate, d.zat);
      expect(await book.swapThroughWallet(billId: id, to: 'bob', connect: c, shown: other),
          'The bill changed. Check the amounts.');
      expect(await book.swapThroughWallet(billId: id, to: 'bob', connect: c), isNull);
      final req = await w.nextSwapRequest();
      await w.answerSwap(req.requestId, ResultStatus.declined, reason: 'no');
      await answered(c);
      expect(book.swapSendHeld(id), isFalse);
      expect(await book.swapThroughWallet(billId: id, to: 'bob', connect: c), isNull);
      c.dispose();
    });

    test('a swap on one bill does not hold another bill', () async {
      final (c, book, id, w) = await paired();
      final id3 = await book.createBill(
        name: 'Other',
        myName: 'Ann',
        currency: 'USD',
        people: [('Bob', '')],
        payoutAt: {0: usdcBase},
      );
      await book.setRate(billId: id3, typed: '1391.88');
      await book.addExpense(billId: id3, paidBy: 'bob', amount: '20', among: {book.me, 'bob'});
      final rs = await Future.wait([
        book.swapThroughWallet(billId: id, to: 'bob', connect: c),
        book.swapThroughWallet(billId: id3, to: 'bob', connect: c),
      ]);
      expect(rs, [null, null]);
      await w.nextSwapRequest();
      await w.nextSwapRequest();
      c.dispose();
    });
  });
}

/// Bill storage whose second swap-send write (the one at the seal) throws.
class _SwapClearFails extends InMemoryBillStorage {
  var failed = false;
  @override
  Future<void> delete(String key) async {
    if (key.startsWith('zeconnect_swap/') && !failed) {
      failed = true;
      throw const FileSystemException('disk full');
    }
    return super.delete(key);
  }
}

class _SecondSwapWriteFails extends InMemoryBillStorage {
  var _writes = 0;
  @override
  Future<void> write(String key, String value) async {
    if (key.startsWith('zeconnect_swap/') && ++_writes == 2) {
      throw const FileSystemException('disk full');
    }
    return super.write(key, value);
  }
}
