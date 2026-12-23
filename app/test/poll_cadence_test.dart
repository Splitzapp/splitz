// How often a paired app polls and how many ids it reads (CONNECT §5.2):
// every GET costs 9511 bytes whether or not a frame is there. Pairing runs
// against the real mailbox; the cadence then runs on the test clock against
// a directory held in memory.
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:splitz_app/main.dart' show watchLifecycle;
import 'package:splitz_app/src/bills/bill_book.dart';
import 'package:splitz_app/src/connect/controller.dart';
import 'package:splitz_app/src/connect/mailbox.dart';
import 'package:splitz_app/src/connect/native.dart';
import 'package:splitz_app/src/ffi/zeconnect_ffi.dart';
import 'package:splitz_host/splitz_host.dart';

import 'fixtures.dart';
import 'local_mailbox.dart';
import 'test_wallet.dart';

const port = int.fromEnvironment('SPLITZ_CADENCE_PORT', defaultValue: 18852);

/// A directory as CONNECT §3 has it: a PUT is exactly [frameLen] bytes and
/// refused (409) at an id that holds a frame, a GET leaves the frame, a
/// DELETE of an empty id answers as any other.
class MemoryDirectory extends Mailbox {
  MemoryDirectory(super.route);
  final held = <String, Uint8List>{};

  /// `get` and `put`, as each starts.
  final log = <String>[];

  /// Ids of every GET, in order.
  final gets = <String>[];
  int puts = 0;

  /// PUTs fail as a lost answer.
  bool putsDown = false;

  /// Answered for every id, whatever was stored or deleted.
  Uint8List? always;

  @override
  Future<int> putStatus(Uint8List id, Uint8List frame) async {
    puts++;
    log.add('put');
    if (putsDown) throw MailboxException(0, 'PUT', cause: 'no connection');
    if (frame.length != frameLen) return 400;
    if (held.containsKey(hexOf(id))) return 409;
    held[hexOf(id)] = Uint8List.fromList(frame);
    return 201;
  }

  @override
  Future<Uint8List?> get(Uint8List id) async {
    gets.add(hexOf(id));
    log.add('get');
    return always ?? held[hexOf(id)];
  }

  @override
  Future<void> delete(Uint8List id) async => held.remove(hexOf(id));
}

void main() {
  late LocalMailbox server;
  const start = 1800000000;

  setUpAll(() async {
    loadConnectLibrary();
    server = await startLocalMailbox(const String.fromEnvironment('SPLITZ_MAILBOX_BIN'), port);
  });
  tearDownAll(() => server.kill());
  // The test binding answers every HTTP request 400.
  setUp(() => HttpOverrides.global = null);

  const one = PaymentSpec(address: orchardUa2, amountZat: 1000, label: null);

  /// A pairing saved in a store, its wallet, and a directory holding nothing.
  Future<(MemorySessionStore, TestWallet, MemoryDirectory)> pairedStore(WidgetTester t) async =>
      (await t.runAsync(() async {
        HttpOverrides.global = null;
        final store = MemorySessionStore();
        final c = ConnectController(
          route: server.route,
          store: store,
          mailbox: Mailbox(server.route),
          clock: () => start,
          pollEvery: const Duration(hours: 1),
        );
        await c.startPairing();
        final w = TestWallet(multi: true, now: () => start);
        await w.pair(c.offerText!, () => c.poll());
        await c.confirmCodes();
        c.dispose();
        return (store, w, MemoryDirectory(server.route));
      }))!;

  /// Seconds on the test's clock, starting at [start].
  int Function() clockOf(WidgetTester t) {
    final zero = t.binding.clock.now();
    return () => start + t.binding.clock.now().difference(zero).inSeconds;
  }

  ConnectController controller(WidgetTester t, SessionStore store, Mailbox m) =>
      ConnectController(route: server.route, store: store, mailbox: m, clock: clockOf(t));

  /// GETs in each of the next [seconds] seconds.
  Future<List<int>> perSecond(WidgetTester t, MemoryDirectory m, int seconds) async {
    final out = <int>[];
    for (var i = 0; i < seconds; i++) {
      final before = m.gets.length;
      await t.pump(const Duration(seconds: 1));
      out.add(m.gets.length - before);
    }
    return out;
  }

  Future<void> store(MemoryDirectory m, Outgoing o) async =>
      expect(await m.putStatus(o.id, o.frame), 201);

  /// The wallet's answer to [id], sealed as its next frame.
  Outgoing answer(TestWallet w, Uint8List id, [int fill = 7]) => w.session!.sendResult(PaymentResult(
        requestId: id,
        status: ResultStatus.broadcast,
        txid: Uint8List.fromList(List.filled(32, fill)),
        reason: '',
      ));

  /// Sends [n] requests from [c] and hands each to [w]; their ids in order.
  Future<List<Uint8List>> requests(
      ConnectController c, TestWallet w, MemoryDirectory m, int n) async {
    final ids = <Uint8List>[];
    for (var i = 0; i < n; i++) {
      expect(await c.requestPayment([one]), isNull);
      final id = w.session!.pollIds(1).ids.single;
      final ev = w.session!.receive(Fetched(id: id, frame: m.held.remove(hexOf(id))!));
      ids.add((ev as EventPaymentRequest).requestId);
    }
    return ids;
  }

  RequestPhase stateOf(ConnectController c, Uint8List id) => c.tracked(id)!.state;

  testWidgets('every 2 s for 120 s after open, then every 5 s; one id a poll, four each 60 s',
      (t) async {
    final (s, _, m) = await pairedStore(t);
    final c = controller(t, s, m);
    await c.open();
    expect(m.gets, hasLength(65), reason: 'the first poll of a run reads every id');
    expect(c.pollInterval, const Duration(seconds: 2));
    final first = await perSecond(t, m, 120);
    for (var i = 0; i < 119; i++) {
      final at = i + 1;
      expect(first[i], at.isOdd ? 0 : at == 60 ? 4 : 1, reason: 'second $at');
    }
    expect(first[119], 4, reason: 'second 120 reads four ids');
    expect(c.pollInterval, const Duration(seconds: 5));
    final idle = await perSecond(t, m, 300);
    for (var i = 0; i < 300; i++) {
      final at = i + 1;
      expect(idle[i], at % 60 == 0 ? 4 : at % 5 == 0 ? 1 : 0, reason: 'idle second $at');
    }
    c.dispose();
  });

  testWidgets('an idle hour reads 1022 ids, and twice that with a previous epoch kept', (t) async {
    final (s, w, m) = await pairedStore(t);
    final c = controller(t, s, m);
    await c.open();
    // Past the active minutes, to the next wide poll.
    await t.pump(const Duration(seconds: 1800));
    expect(m.gets.length, greaterThan(65 * 2));
    m.gets.clear();
    await perSecond(t, m, 3600);
    expect(m.gets, hasLength(1022), reason: '660 of one id, 58 of four, 2 of 65');

    await store(m, w.session!.startRekey(start + 5400));
    await t.pump(const Duration(seconds: 5));
    // The epoch is new, so the previous one stays live until the next.
    expect(Session.fromBytes(SessionBytes(bytes: s.bytes!)).pollIds(1).ids, hasLength(2));
    await t.pump(const Duration(seconds: 1795));
    m.gets.clear();
    await perSecond(t, m, 3600);
    expect(m.gets, hasLength(2 * 1022));
    c.dispose();
  });

  testWidgets('a frame sent or received, and coming to the front, poll every 2 s for 120 s more',
      (t) async {
    final (s, w, m) = await pairedStore(t);
    final c = controller(t, s, m);
    final book = BillBook(storage: InMemoryBillStorage(), secrets: InMemorySecretStore());
    await c.open();
    const fast = Duration(seconds: 2), slow = Duration(seconds: 5);
    await t.pump(const Duration(seconds: 130));
    expect(c.pollInterval, slow);

    final [id] = await requests(c, w, m, 1);
    expect(c.pollInterval, fast, reason: 'after a frame was sent');
    m.gets.clear();
    await t.pump(const Duration(seconds: 2));
    expect(m.gets, isNotEmpty, reason: 'the running timer moved to 2 s');
    await t.pump(const Duration(seconds: 117));
    expect(c.pollInterval, fast);
    await t.pump(const Duration(seconds: 1));
    expect(c.pollInterval, slow);

    await t.pump(const Duration(seconds: 10));
    await store(m, answer(w, id));
    await t.pump(const Duration(seconds: 5));
    expect(stateOf(c, id), RequestPhase.broadcast);
    expect(c.pollInterval, fast, reason: 'after a frame was received');
    await t.pump(const Duration(seconds: 121));
    expect(c.pollInterval, slow);

    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final l = watchLifecycle(c, book);
    for (final at in [AppLifecycleState.inactive, AppLifecycleState.hidden, AppLifecycleState.inactive]) {
      t.binding.handleAppLifecycleStateChanged(at);
    }
    m.gets.clear();
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await t.pump();
    expect(m.gets, isNotEmpty, reason: 'polled as it came to the front');
    expect(c.pollInterval, fast);
    l.dispose();
    c.dispose();
  });

  testWidgets('a request while idle leaves at once, and one that fails is sent again in 2 s',
      (t) async {
    final (s, _, m) = await pairedStore(t);
    final c = controller(t, s, m);
    await c.open();
    await t.pump(const Duration(seconds: 201)); // a second into an idle interval
    expect(c.pollInterval, const Duration(seconds: 5));
    expect(await c.requestPayment([one]), isNull);
    expect(m.puts, 1, reason: 'no time passed');
    expect(c.requests.first.state, RequestPhase.waiting);

    await t.pump(const Duration(seconds: 200));
    m.putsDown = true;
    expect(await c.requestPayment([one]), isNull);
    expect(c.requests.first.state, RequestPhase.sendFailed);
    await t.pump(const Duration(seconds: 300));
    expect(c.pollInterval, const Duration(seconds: 2), reason: 'a frame still waits to be sent');
    m.putsDown = false;
    await t.pump(const Duration(seconds: 2));
    expect(c.requests.first.state, RequestPhase.waiting);
    c.dispose();
  });

  testWidgets('one id a regular poll; two waiting frames are both read in it', (t) async {
    final (s, w, m) = await pairedStore(t);
    final c = controller(t, s, m);
    await c.open();
    final ids = await requests(c, w, m, 2);
    m.gets.clear();
    await c.poll();
    expect(m.gets, hasLength(1));
    await store(m, answer(w, ids[0], 1));
    await store(m, answer(w, ids[1], 2));
    m.gets.clear();
    await c.poll();
    expect([for (final id in ids) stateOf(c, id)], everyElement(RequestPhase.broadcast));
    expect(m.gets, hasLength(3), reason: 'each frame, then the empty id that ends the poll');
    expect(m.gets.toSet(), hasLength(3));
    expect(m.held, isEmpty, reason: 'both deleted once saved');
    c.dispose();
  });

  testWidgets('a frame lost at the directory is passed within 60 s, and read then if it arrives',
      (t) async {
    final (s, w, m) = await pairedStore(t);
    final c = controller(t, s, m);
    await c.open();
    final ids = await requests(c, w, m, 2);
    final lost = answer(w, ids[0], 1);
    await store(m, answer(w, ids[1], 2));
    await t.pump(const Duration(seconds: 59));
    expect(stateOf(c, ids[1]), RequestPhase.waiting);
    await t.pump(const Duration(seconds: 1));
    expect(stateOf(c, ids[1]), RequestPhase.broadcast);
    expect(stateOf(c, ids[0]), RequestPhase.waiting);

    m.gets.clear();
    await c.poll();
    expect(m.gets, hasLength(1), reason: 'the skipped id is not read by a regular poll');
    expect(m.gets.single, isNot(hexOf(lost.id)));
    await store(m, lost);
    await t.pump(const Duration(seconds: 60));
    expect(stateOf(c, ids[0]), RequestPhase.broadcast);
    c.dispose();
  });

  testWidgets('a frame stored after its id was read is taken in the same poll as the later one',
      (t) async {
    final (s, w, m) = await pairedStore(t);
    final late = _LateDirectory(server.route);
    final c = controller(t, s, late);
    await c.open();
    final ids = await requests(c, w, late, 2);
    final a = answer(w, ids[0], 1), b = answer(w, ids[1], 2);
    await t.pump(const Duration(seconds: 58));
    // Read empty, then both frames are stored, in order, before the next GET.
    late.afterGet[hexOf(a.id)] = [a, b];
    await t.pump(const Duration(seconds: 2)); // the poll of four ids
    expect([for (final id in ids) stateOf(c, id)], everyElement(RequestPhase.broadcast));
    expect(late.held, isEmpty);
    c.dispose();
  });

  testWidgets('a stored id is read once more in the poll that passed it, and not again after later frames',
      (t) async {
    final (s, w, m) = await pairedStore(t);
    final c = controller(t, s, m);
    await c.open();
    final ids = await requests(c, w, m, 4);
    final lost = hexOf(answer(w, ids[0], 1).id);
    await store(m, answer(w, ids[1], 2));
    await t.pump(const Duration(seconds: 58));
    m.gets.clear();
    await t.pump(const Duration(seconds: 2)); // the poll of four ids
    expect(stateOf(c, ids[1]), RequestPhase.broadcast);
    expect(m.gets.where((id) => id == lost), hasLength(2));
    expect(m.gets, hasLength(5));

    await store(m, answer(w, ids[2], 3));
    m.gets.clear();
    await c.poll();
    expect(stateOf(c, ids[2]), RequestPhase.broadcast);
    expect(m.gets, hasLength(2));
    expect(m.gets, isNot(contains(lost)));
    c.dispose();
  });

  testWidgets('what a frame makes the app send goes out before the next id is read', (t) async {
    final (s, w, m) = await pairedStore(t);
    final c = controller(t, s, m);
    await c.open();
    await store(m, w.session!.startRekey(start));
    m.log.clear();
    await c.poll();
    // The offer, the accept, then the next id of both epochs.
    expect(m.log, ['get', 'put', 'get', 'get']);
    c.dispose();
  });

  testWidgets('confirming a pairing counts as activity', (t) async {
    final m = MemoryDirectory(server.route);
    final c = controller(t, MemorySessionStore(), m);
    await c.startPairing();
    final p = WalletPairing.fromOfferText(
        c.offerText!,
        start,
        const WalletHello(
            walletName: 'W',
            network: Network.test,
            multiRecipient: true,
            nu63: true,
            queries: false,
            maxPayments: 0,
            swaps: false,
            handoffReturn: false,
            access: false));
    final m1 = p.onMsg0(
        Fetched(id: p.offer().msg0Id, frame: (await m.get(p.offer().msg0Id))!), start);
    await store(m, m1);
    await t.pump(const Duration(seconds: 2));
    expect(c.phase, Phase.confirming);
    await t.pump(const Duration(seconds: 200)); // the person compares the codes
    await c.confirmCodes();
    expect(c.phase, Phase.paired);
    await t.pump(const Duration(seconds: 119));
    expect(c.pollInterval, const Duration(seconds: 2));
    await t.pump(const Duration(seconds: 1));
    expect(c.pollInterval, const Duration(seconds: 5));
    c.dispose();
  });

  testWidgets('a directory that answers every id with a frame that does not open ends the poll',
      (t) async {
    final (s, _, m) = await pairedStore(t);
    final c = controller(t, s, m);
    await c.open();
    await t.pump(const Duration(seconds: 130));
    m
      ..always = Uint8List(frameLen)
      ..gets.clear();
    await c.poll();
    expect(m.gets, hasLength(1));
    expect(c.pollInterval, const Duration(seconds: 5), reason: 'it counts as no activity');
    c.dispose();
  });

  testWidgets('every id once each 1800 s, and at once after a clock set back', (t) async {
    final (s, _, m) = await pairedStore(t);
    var now = start;
    final c = ConnectController(
      route: server.route,
      store: s,
      mailbox: m,
      clock: () => now,
      pollEvery: const Duration(hours: 1),
    );
    await c.open();
    Future<int> gets() async {
      m.gets.clear();
      await c.poll();
      return m.gets.length;
    }

    expect(await gets(), ConnectController.nextPollWindow);
    now += 1799;
    expect(await gets(), ConnectController.shortPollWindow);
    now += 1;
    expect(await gets(), 65);
    now += 59;
    expect(await gets(), ConnectController.nextPollWindow);
    now += 1;
    expect(await gets(), ConnectController.shortPollWindow);
    now -= 100;
    expect(await gets(), 65);
    c.dispose();
  });

  testWidgets('a pairing polls every 2 s however long it takes', (t) async {
    final m = MemoryDirectory(server.route);
    final c = controller(t, MemorySessionStore(), m);
    await c.startPairing();
    final n = await perSecond(t, m, 290);
    for (var i = 0; i < 290; i++) {
      expect(n[i], (i + 1).isEven ? 1 : 0, reason: 'second ${i + 1}');
    }
    expect(c.phase, Phase.offering);
    c.dispose();
  });
}

/// A directory where frames are stored just after a given id was read.
class _LateDirectory extends MemoryDirectory {
  _LateDirectory(super.route);
  final afterGet = <String, List<Outgoing>>{};

  @override
  Future<Uint8List?> get(Uint8List id) {
    final got = super.get(id);
    // Stored before the caller can start its next GET.
    for (final o in afterGet.remove(hexOf(id)) ?? const <Outgoing>[]) {
      held[hexOf(o.id)] = o.frame;
    }
    return got;
  }
}
