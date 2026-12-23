// The wallet side of zeconnect, driven through the same binding and the
// real mailbox. Stands in for a wallet that adopts the protocol; it builds no
// transaction and its answers are whatever the test tells it to say.
import 'dart:typed_data';

import 'package:splitz_app/src/connect/mailbox.dart';
import 'package:splitz_app/src/ffi/zeconnect_ffi.dart';

class TestWallet {
  TestWallet({
    required this.multi,
    required this.now,
    this.nu63 = true,
    this.queries = false,
    this.maxPayments = 0,
    this.network = Network.test,
    this.swaps = false,
    this.name = 'Test Wallet',
    this.handoffReturn = false,
    this.access = false,
    this.lifecycle = false,
  });

  /// Declares `lifecycle` (CONNECT §6.7), which needs [queries]: confirms the
  /// pairing ([confirm]), and takes end times and withdrawals.
  final bool lifecycle;

  /// Declares `access` (ACCESS §1): takes AccessRequest and the messages
  /// of the modules it grants.
  final bool access;

  /// Declares `handoffReturn` (CONNECT §2.2, §6.1).
  final bool handoffReturn;

  /// Set after [pair] when the pairing is one of §2.2: the app shows no
  /// code, and [approve] gives the return.
  bool handoff = false;
  WalletPairing? _pairing;

  /// The return of §2.2 once the person approves.
  HandoffReturn approve() => _pairing!.approveHandoff();

  /// The `walletName` this wallet declares (CONNECT §6.1).
  final String name;

  /// Declares `swaps` (CONNECT §6.1; SWAP §2).
  final bool swaps;

  /// The network this wallet declares (CONNECT §6.1).
  final Network network;

  /// Declares `maxPayments` (CONNECT §6.1) with this many payments per
  /// request when 2 or more; 0 declares no limit.
  final int maxPayments;

  final bool nu63;

  /// Declares `queries` (CONNECT §6.1): answers §6.4 and §6.5.
  final bool queries;

  final bool multi;
  final int Function() now;
  late final Mailbox _mailbox;
  Session? session;

  /// Pairs from the app's offer text. [appPoll] lets the app take its turn
  /// between messages. Returns the wallet's confirmation code.
  Future<String> pair(String offerText, Future<void> Function() appPoll) async {
    final p = WalletPairing.fromOfferText(
      offerText,
      now(),
      WalletHello(
        walletName: name,
        network: network,
        multiRecipient: multi,
        nu63: nu63,
        queries: queries,
        maxPayments: maxPayments,
        swaps: swaps,
        handoffReturn: handoffReturn,
        access: access,
        lifecycle: lifecycle,
      ),
    );
    final scanned = p.offer();
    _mailbox = Mailbox(scanned.route);
    final m0 = await _mailbox.get(scanned.msg0Id);
    if (m0 == null) throw StateError('no message 0 at the mailbox');
    final m1 = p.onMsg0(Fetched(id: scanned.msg0Id, frame: m0), now());
    await _mailbox.put(m1.id, m1.frame);
    for (var i = 0; i < 100; i++) {
      await appPoll();
      final m2 = await _mailbox.get(scanned.msg2Id);
      if (m2 != null) {
        final paired = p.onMsg2(Fetched(id: scanned.msg2Id, frame: m2), now());
        session = p.session();
        handoff = paired.handoff;
        _pairing = p;
        return paired.confirmationCode;
      }
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    throw StateError('no message 2');
  }

  /// The person confirms the pairing on the wallet (CONNECT §6.7).
  Future<void> confirm() async {
    final out = session!.confirmPairing();
    await _mailbox.put(out.id, out.frame);
  }

  /// Seals and never stores [seal]'s frame, as one the directory lost, or
  /// gives it to store later.
  Outgoing sealed(Outgoing Function(Session s) seal) => seal(session!);
  Future<void> store(Outgoing out) => _mailbox.put(out.id, out.frame);

  Future<EventRequestWithdrawn> nextWithdrawal() async {
    final ev = await nextEvent();
    if (ev is! EventRequestWithdrawn) throw StateError('expected a withdrawal, got $ev');
    return ev;
  }

  Future<Event> nextEvent() async {
    final s = session!;
    final until = DateTime.now().add(const Duration(seconds: 30));
    while (DateTime.now().isBefore(until)) {
      for (final id in s.pollIds(4).ids) {
        final f = await _mailbox.get(id);
        if (f == null) continue;
        final ev = s.receive(Fetched(id: id, frame: f));
        if (ev is EventRekeyed && ev.reply != null) {
          await _mailbox.put(ev.reply!.id, ev.reply!.frame);
        }
        return ev;
      }
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    throw StateError('no event');
  }

  /// One pass over the ids the wallet polls; null when nothing is waiting.
  Future<Event?> tryEvent() async {
    final s = session!;
    for (final id in s.pollIds(4).ids) {
      final f = await _mailbox.get(id);
      if (f != null) return s.receive(Fetched(id: id, frame: f));
    }
    return null;
  }

  /// Takes the next frame from the mailbox without handing it to the
  /// session, as a frame lost in transit: true when there was one.
  Future<bool> dropNext() async {
    for (var i = 0; i < 100; i++) {
      for (final id in session!.pollIds(4).ids) {
        if (await _mailbox.get(id) != null) {
          // Gone from the mailbox unread (CONNECT §3: only a DELETE removes it).
          await _mailbox.delete(id);
          return true;
        }
      }
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    return false;
  }

  /// Answers [req] granting [granted] (ACCESS §2), with `address` as the
  /// one module this wallet supports.
  Future<void> grant(EventAccessRequest req, int granted) async {
    final out = session!.grantAccess(AccessDecision(
      requestId: req.requestId,
      supported: 1,
      granted: granted,
      since: 0,
    ));
    await _mailbox.put(out.id, out.frame);
  }

  /// Answers [q] with [address] (ACCESS §4); the binding refuses one
  /// that is not shielded-only.
  Future<void> answerAddress(EventAddressQuery q, String address) async {
    final out = session!.answerAddress(AddressAnswer(queryId: q.queryId, address: address));
    await _mailbox.put(out.id, out.frame);
  }

  /// Offers a rekey from the wallet side.
  Future<void> startRekey() async {
    final out = session!.startRekey(now());
    await _mailbox.put(out.id, out.frame);
  }

  /// The request code (CONNECT §6.2.1) this side shows on its approval
  /// screen for the request [requestId] it received.
  String requestCode(Uint8List requestId) =>
      session!.requestCode(RequestId(requestId: requestId)).code;

  Future<EventPaymentRequest> nextRequest() async {
    final ev = await nextEvent();
    if (ev is! EventPaymentRequest) throw StateError('expected a request, got $ev');
    return ev;
  }

  /// The next payment request, answering [state] to each request status
  /// query that comes before it: the app also asks about a held send on its
  /// own timer (BillBook.startAsking), so such a query can arrive between
  /// the last answered one and the next request.
  Future<EventPaymentRequest> nextRequestAnswering(RequestState state) async {
    while (true) {
      final ev = await nextEvent();
      if (ev is EventRequestStatusQuery) {
        await answerRequestStatus(ev, state);
        continue;
      }
      if (ev is! EventPaymentRequest) throw StateError('expected a request, got $ev');
      return ev;
    }
  }

  /// Seals the result and stores it at the mailbox; with [deliver] false
  /// the frame is sealed and never stored, as one the directory lost.
  Future<void> answer(
    Uint8List requestId,
    ResultStatus status, {
    Uint8List? txid,
    String reason = '',
    bool deliver = true,
  }) async {
    final out = session!.sendResult(PaymentResult(
      requestId: requestId,
      status: status,
      txid: txid ?? Uint8List(32),
      reason: reason,
    ));
    if (deliver) await _mailbox.put(out.id, out.frame);
  }

  Future<EventSwapPaymentRequest> nextSwapRequest() async {
    final ev = await nextEvent();
    if (ev is! EventSwapPaymentRequest) throw StateError('expected a swap request, got $ev');
    return ev;
  }

  /// Answers a swap payment request (SWAP §2); the binding refuses an
  /// answer that breaks its rules.
  Future<void> answerSwap(
    Uint8List requestId,
    ResultStatus status, {
    Uint8List? txid,
    String provider = '',
    String depositAddress = '',
    String depositMemo = '',
    String reference = '',
    String reason = '',
    String quoted = '',
    bool deliver = true,
  }) async {
    final out = session!.sendSwapResult(SwapPaymentResult(
      requestId: requestId,
      status: status,
      txid: txid ?? Uint8List(32),
      provider: provider,
      depositAddress: depositAddress,
      depositMemo: depositMemo,
      reference: reference,
      reason: reason,
      quoted: quoted,
    ));
    if (deliver) await _mailbox.put(out.id, out.frame);
  }

  Future<EventRequestStatusQuery> nextRequestStatusQuery() async {
    final ev = await nextEvent();
    if (ev is! EventRequestStatusQuery) {
      throw StateError('expected a request status query, got $ev');
    }
    return ev;
  }

  /// The request status query and the transaction status query that one
  /// "Check with wallet" sends, in whichever order the mailbox hands them
  /// over (a session takes frames out of order). Anything else among the
  /// next four events is an error naming what was seen.
  Future<(EventRequestStatusQuery, EventTxStatusQuery)> nextStatusQueries() async {
    EventRequestStatusQuery? q;
    EventTxStatusQuery? tq;
    final seen = <Event>[];
    while ((q == null || tq == null) && seen.length < 4) {
      final ev = await nextEvent();
      seen.add(ev);
      switch (ev) {
        case EventRequestStatusQuery():
          q = ev;
        case EventTxStatusQuery():
          tq = ev;
        default:
          throw StateError('expected status queries, got $seen');
      }
    }
    if (q == null || tq == null) {
      throw StateError('expected both status queries, got $seen');
    }
    return (q, tq);
  }

  Future<EventTxStatusQuery> nextTxStatusQuery() async {
    final ev = await nextEvent();
    if (ev is! EventTxStatusQuery) {
      throw StateError('expected a transaction status query, got $ev');
    }
    return ev;
  }

  /// Answers [q] from what the test says the wallet's record holds; the
  /// binding refuses an answer that breaks CONNECT §6.4's table.
  Future<void> answerRequestStatus(
    EventRequestStatusQuery q,
    RequestState state, {
    Uint8List? txid,
    int height = 0,
    SwapDetails? swap,
  }) async {
    final out = session!.answerRequestStatus(RequestStatusAnswer(
      queryId: q.queryId,
      requestId: q.requestId,
      state: state,
      txid: txid ?? Uint8List(32),
      height: height,
      swap: swap,
    ));
    await _mailbox.put(out.id, out.frame);
  }

  /// Answers [q], one entry per queried txid in its order, each from
  /// [entry] (state, height, received zatoshi).
  Future<void> answerTxStatus(
    EventTxStatusQuery q,
    (TxState, int, int) Function(Uint8List txid) entry,
  ) async {
    final out = session!.answerTxStatus(TxStatusAnswer(
      queryId: q.queryId,
      entries: [
        for (final t in q.txids)
          () {
            final (state, height, received) = entry(t);
            return TxStatus(
              txid: t,
              state: state,
              height: height,
              receivedZat: received,
            );
          }(),
      ],
    ));
    await _mailbox.put(out.id, out.frame);
  }

  Future<void> revoke() async {
    final out = session!.revoke();
    await _mailbox.put(out.id, out.frame);
  }
}
