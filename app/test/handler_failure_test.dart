// A wallet answer whose handler failed is not consumed: it is handed over
// again, unless a frame was sealed or a save began while the handler ran.
import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:splitz_app/src/connect/controller.dart';
import 'package:splitz_app/src/connect/mailbox.dart';
import 'package:splitz_app/src/connect/native.dart';
import 'package:splitz_app/src/ffi/zeconnect_ffi.dart';

import 'fixtures.dart';
import 'test_wallet.dart';
import 'local_mailbox.dart';

const port = int.fromEnvironment('SPLITZ_HANDLER_PORT', defaultValue: 18822);

void main() {
  late LocalMailbox server;
  var now = 1800000000;

  setUpAll(() async {
    loadConnectLibrary();
    const bin = String.fromEnvironment('SPLITZ_MAILBOX_BIN');
    server = await startLocalMailbox(bin, port);
  });
  tearDownAll(() => server.kill());

  ConnectController controller(SessionStore store, {Mailbox? mailbox}) =>
      ConnectController(
        route: server.route,
        store: store,
        mailbox: mailbox ?? Mailbox(server.route),
        clock: () => now,
        pollEvery: const Duration(hours: 1),
      );

  Future<(ConnectController, TestWallet, MemorySessionStore)> paired(
      {bool queries = false, Mailbox? mailbox}) async {
    final store = MemorySessionStore();
    final c = controller(store, mailbox: mailbox);
    await c.startPairing();
    final w = TestWallet(multi: true, queries: queries, now: () => now);
    await w.pair(c.offerText!, () => c.poll());
    await c.confirmCodes();
    expect(c.phase, Phase.paired);
    return (c, w, store);
  }

  const pay = [PaymentSpec(address: orchardUa2, amountZat: 5, label: null)];
  final txid = Uint8List.fromList(List.filled(32, 7));

  Future<void> pollUntil(ConnectController c, bool Function() done) async {
    for (var i = 0; i < 50 && !done(); i++) {
      await c.poll();
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
  }

  test('a result whose handler failed is delivered again, here and after a restart', () async {
    final (c, w, store) = await paired();
    await c.requestPayment(pay);
    final req = await w.nextRequest();
    var tries = 0;
    c.onResult = (_) async {
      tries++;
      throw const FileSystemException('No space left on device');
    };
    await w.answer(req.requestId, ResultStatus.broadcast, txid: txid);
    await pollUntil(c, () => tries > 0);
    expect(tries, 1);
    expect(c.error, contains('Could not record'));
    await c.poll();
    expect(tries, 2, reason: 'the next poll hands the same result over again');

    final c2 = controller(store);
    final got = <PaymentResult>[];
    c2.onResult = (r) async => got.add(r);
    await c2.open();
    expect(got, hasLength(1), reason: 'not saved as consumed');
    expect(listEquals(got.single.txid, txid), isTrue);
    await c2.poll();
    expect(got, hasLength(1), reason: 'delivered twice once recorded');
    expect((await store.load())!.inbox, isEmpty);
  });

  test('a request status answer whose handler failed is delivered again', () async {
    final (c, w, _) = await paired(queries: true);
    await c.requestPayment(pay);
    final req = await w.nextRequest();
    expect(await c.queryRequestStatus(req.requestId), isNull);
    final q = await w.nextRequestStatusQuery();
    var fail = true;
    final got = <RequestStatusAnswer>[];
    c.onRequestStatus = (a, _) async {
      if (fail) throw const FileSystemException('write failed');
      got.add(a);
    };
    await w.answerRequestStatus(q, RequestState.broadcast, txid: txid);
    await pollUntil(c, () => c.error != null);
    expect(got, isEmpty);
    fail = false;
    await c.poll();
    expect(got, hasLength(1));
    expect(got.single.state, RequestState.broadcast);
  });

  test('an answer recorded at once is delivered once and saved as consumed', () async {
    final (c, w, store) = await paired();
    await c.requestPayment(pay);
    final req = await w.nextRequest();
    final got = <PaymentResult>[];
    c.onResult = (r) async => got.add(r);
    await w.answer(req.requestId, ResultStatus.declined, reason: 'no');
    await pollUntil(c, () => got.isNotEmpty);
    await c.poll();
    expect(got, hasLength(1));
    expect(c.error, isNull);
    expect((await store.load())!.inbox, isEmpty);
    expect(c.requests.single.state, RequestPhase.declined);
  });

  test('a request sealed while the handler ran: no rollback, nothing reused', () async {
    final (c, w, _) = await paired();
    await c.requestPayment(pay);
    final req = await w.nextRequest();
    final gate = Completer<void>();
    var tries = 0;
    c.onResult = (_) async {
      tries++;
      await gate.future;
      throw const FileSystemException('write failed');
    };
    await w.answer(req.requestId, ResultStatus.broadcast, txid: txid);
    final polling = c.poll();
    for (var i = 0; i < 100 && tries == 0; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(tries, 1);
    // the person makes another request while the handler is still running
    expect(await c.requestPayment(
        [const PaymentSpec(address: orchardUa4, amountZat: 6, label: null)]), isNull);
    gate.complete();
    await polling;
    expect(c.error, contains('Could not record'));
    // the wallet receives the second request exactly once and it opens
    final second = await w.nextRequest();
    expect(second.payments.single.amountZat, 6);
    expect(await w.tryEvent(), isNull);
    // the session keeps working: a third request goes through
    expect(await c.requestPayment(
        [const PaymentSpec(address: orchardUa4, amountZat: 7, label: null)]), isNull);
    expect((await w.nextRequest()).payments.single.amountZat, 7);
    expect(tries, 1, reason: 'consumed: not handed over again');
  });

  test('a save begun while the handler ran: the store and this run agree on '
      'whether the answer comes again', () async {
    final mailbox = _FailingPuts(server.route);
    final (c, w, store) = await paired(mailbox: mailbox);
    await c.requestPayment(pay);
    final req = await w.nextRequest();
    // A second request whose send fails, left to be retried.
    mailbox.fails = 1;
    expect(await c.requestPayment(
        [const PaymentSpec(address: orchardUa4, amountZat: 6, label: null)]), isNull);
    final unsent = c.requests.firstWhere((r) => r.state == RequestPhase.sendFailed);
    final gate = Completer<void>();
    var tries = 0;
    c.onResult = (_) async {
      tries++;
      await gate.future;
      throw const FileSystemException('write failed');
    };
    await w.answer(req.requestId, ResultStatus.broadcast, txid: txid);
    final polling = c.poll();
    for (var i = 0; i < 100 && tries == 0; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(tries, 1);
    // the person retries the unsent request while the handler runs: its
    // send saves the session
    await c.retry(unsent);
    expect((await w.nextRequest()).payments.single.amountZat, 6);
    gate.complete();
    await polling;
    expect(c.error, contains('Could not record'));

    final storedAgain = (await store.load())!.inbox.isNotEmpty;
    c.onResult = (_) async => tries++;
    await c.poll();
    expect(tries > 1, storedAgain,
        reason: 'this run hands the answer over again only if the store '
            'still holds it');
    expect(tries, 1, reason: 'consumed: not handed over again');
  });
}

/// A mailbox whose next [fails] stores fail as unreachable.
class _FailingPuts extends Mailbox {
  _FailingPuts(super.route);
  var fails = 0;

  @override
  Future<void> put(Uint8List id, Uint8List frame) async {
    if (fails > 0) {
      fails--;
      throw MailboxException(0, 'PUT', cause: 'no connection');
    }
    return super.put(id, frame);
  }
}
