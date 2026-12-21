// A send note that will not read is recorded or cleared from the copy its
// request link carries (SPEC §14.3), and a send that ends before its request
// is sealed leaves no note.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:splitz_app/src/bills/bill_book.dart';
import 'package:splitz_app/src/connect/controller.dart';
import 'package:splitz_app/src/connect/mailbox.dart';
import 'package:splitz_app/src/connect/native.dart';
import 'package:splitz_app/src/ffi/zeconnect_ffi.dart';
import 'package:splitz_host/splitz_host.dart';

import 'fixtures.dart';
import 'test_wallet.dart';
import 'local_mailbox.dart';

const port = int.fromEnvironment('SPLITZ_DAMAGED_PORT', defaultValue: 18891);

/// Storage whose writes under [failPrefix] throw while [failing] holds.
class FlakyStorage extends InMemoryBillStorage {
  FlakyStorage(this.failPrefix);
  final String failPrefix;
  bool failing = false;
  @override
  Future<void> write(String key, String value) async {
    if (failing && key.startsWith(failPrefix)) {
      throw const FileSystemException('disk full');
    }
    return super.write(key, value);
  }
}

void main() {
  late LocalMailbox server;
  var now = 1800000000;

  setUpAll(() async {
    loadConnectLibrary();
    const bin = String.fromEnvironment('SPLITZ_MAILBOX_BIN');
    server = await startLocalMailbox(bin, port);
  });
  tearDownAll(() => server.kill());

  late MemorySessionStore sessions;
  late InMemoryBillStorage storage;
  late InMemorySecretStore secrets;

  Future<(ConnectController, BillBook)> open() async {
    final c = ConnectController(
      route: server.route,
      store: sessions,
      mailbox: Mailbox(server.route),
      clock: () => now,
      pollEvery: const Duration(hours: 1),
    );
    final book = BillBook(storage: storage, secrets: secrets);
    book.attach(c);
    await book.load();
    await c.open();
    return (c, book);
  }

  Future<(ConnectController, BillBook, TestWallet)> paired({
    int maxPayments = 0,
    InMemoryBillStorage? bills,
  }) async {
    sessions = MemorySessionStore();
    storage = bills ?? InMemoryBillStorage();
    secrets = InMemorySecretStore();
    final (c, book) = await open();
    await c.startPairing();
    final w = TestWallet(multi: true, maxPayments: maxPayments, now: () => now);
    await w.pair(c.offerText!, () => c.poll());
    await c.confirmCodes();
    expect(c.phase, Phase.paired);
    return (c, book, w);
  }

  Future<String> annOwes(BillBook book, List<(String, String)> people) async {
    final id = await book.createBill(
      name: 'Trip',
      myName: 'Ann',
      currency: 'USD',
      people: people,
    );
    await book.setRate(billId: id, typed: '1391.88');
    for (final (name, _) in people) {
      final pid = name.toLowerCase();
      await book.addExpense(
        billId: id,
        paidBy: pid,
        amount: '10',
        among: {book.me, pid},
      );
    }
    return id;
  }

  Future<void> pump(ConnectController c, [int n = 20]) async {
    for (var i = 0; i < n; i++) {
      await c.poll();
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
  }

  String noteKey(String id) => 'pendingsend/${Uri.encodeComponent(id)}';
  String linkKey(String id) => 'zeconnect_send/${Uri.encodeComponent(id)}';

  final txid = Uint8List.fromList(List.generate(32, (i) => 0xb0 + (i % 16)));

  /// Settles [id] up and returns the request the wallet received, with the
  /// bill's note then made unreadable.
  Future<EventPaymentRequest> sentThenDamaged(
    BillBook book,
    ConnectController c,
    TestWallet w,
    String id,
  ) async {
    final v = book.view(id)!;
    expect(await book.settleUp(id, c, reviewedUri: v.owed!.uri), isNull);
    final req = await w.nextRequest();
    expect(await storage.read(noteKey(id)), isNotNull);
    await storage.write(noteKey(id), 'not json');
    await book.refresh();
    expect(book.view(id)!.pending!.damaged, isTrue);
    return req;
  }

  group('a note that will not read', () {
    test('a broadcast answer records from the link copy and clears it',
        () async {
      final (c, book, w) = await paired();
      final id = await annOwes(book, [('Bob', orchardUa2), ('Cat', orchardUa4)]);
      final req = await sentThenDamaged(book, c, w, id);
      await w.answer(req.requestId, ResultStatus.broadcast, txid: txid);
      await pump(c);
      final after = book.view(id)!;
      expect(after.pending, isNull);
      expect(after.payments.length, 2);
      expect(
        after.payments.every((p) => p.reference == hexOf(txid)),
        isTrue,
      );
      expect(await storage.read(linkKey(id)), isNull);
    });

    test('a declined answer clears it and records nothing', () async {
      final (c, book, w) = await paired();
      final id = await annOwes(book, [('Bob', orchardUa2)]);
      final req = await sentThenDamaged(book, c, w, id);
      await w.answer(req.requestId, ResultStatus.declined);
      await pump(c);
      expect(book.view(id)!.pending, isNull);
      expect(book.view(id)!.payments, isEmpty);
      expect(book.view(id)!.owed, isNotNull);
    });

    test('a built-not-sent answer keeps it, naming the transaction', () async {
      final (c, book, w) = await paired();
      final id = await annOwes(book, [('Bob', orchardUa2)]);
      final req = await sentThenDamaged(book, c, w, id);
      await w.answer(req.requestId, ResultStatus.builtUnsent, txid: txid);
      await pump(c);
      expect(book.view(id)!.pending, isNotNull);
      expect(book.heldTxid(id), hexOf(txid));
      expect(book.statusOf(id, c), SendStatus.builtUnsent);
      expect(book.view(id)!.payments, isEmpty);
    });

    test('the copy is read back after a restart', () async {
      final (c, book, w) = await paired();
      final id = await annOwes(book, [('Bob', orchardUa2)]);
      final req = await sentThenDamaged(book, c, w, id);
      c.dispose();
      final (c2, book2) = await open();
      expect(book2.view(id)!.pending!.damaged, isTrue);
      await w.answer(req.requestId, ResultStatus.broadcast, txid: txid);
      await pump(c2);
      expect(book2.view(id)!.pending, isNull);
      expect(book2.view(id)!.payments.length, 1);
    });

    test('without a copy it still blocks the bill and records nothing',
        () async {
      final (c, book, w) = await paired();
      final id = await annOwes(book, [('Bob', orchardUa2)]);
      final req = await sentThenDamaged(book, c, w, id);
      final m = jsonDecode((await storage.read(linkKey(id)))!) as Map;
      expect(m['note'], isNotNull);
      m.remove('note');
      await storage.write(linkKey(id), jsonEncode(m));
      c.dispose();
      final (c2, book2) = await open();
      await w.answer(req.requestId, ResultStatus.broadcast, txid: txid);
      await pump(c2);
      expect(book2.view(id)!.pending, isNotNull);
      expect(book2.view(id)!.payments, isEmpty);
      expect(await book2.settleUp(id, c2), isNotNull);
    });

    test('a copy naming another request is not used', () async {
      final (c, book, w) = await paired();
      final id = await annOwes(book, [('Bob', orchardUa2)]);
      final req = await sentThenDamaged(book, c, w, id);
      final m = jsonDecode((await storage.read(linkKey(id)))!) as Map;
      (m['note'] as Map)['at'] = '2000-01-01T00:00:00Z';
      await storage.write(linkKey(id), jsonEncode(m));
      c.dispose();
      final (c2, book2) = await open();
      await w.answer(req.requestId, ResultStatus.broadcast, txid: txid);
      await pump(c2);
      expect(book2.view(id)!.pending, isNotNull);
      expect(book2.view(id)!.payments, isEmpty);
    });

    test('a readable note is still recorded on broadcast', () async {
      final (c, book, w) = await paired();
      final id = await annOwes(book, [('Bob', orchardUa2)]);
      final v = book.view(id)!;
      expect(await book.settleUp(id, c, reviewedUri: v.owed!.uri), isNull);
      final req = await w.nextRequest();
      await w.answer(req.requestId, ResultStatus.broadcast, txid: txid);
      await pump(c);
      expect(book.view(id)!.pending, isNull);
      expect(book.view(id)!.payments.length, 1);
    });
  });

  test('a link left from a resolved send is dropped by the next send',
      () async {
    final flaky = FlakyStorage('zeconnect_send/');
    final (c, book, w) = await paired(bills: flaky);
    final id = await annOwes(book, [('Bob', orchardUa2)]);
    final first = book.view(id)!.owed!.uri;
    expect(await book.settleUp(id, c, reviewedUri: first), isNull);
    final req = await w.nextRequest();
    final old = await flaky.read(linkKey(id));
    expect(old, isNotNull);
    await w.answer(req.requestId, ResultStatus.declined);
    await pump(c);
    expect(book.view(id)!.pending, isNull);
    // A delete that did not land leaves the resolved send's link behind.
    await flaky.write(linkKey(id), old!);
    c.dispose();
    final (c2, book2) = await open();
    flaky.failing = true;
    // The new link cannot be written, so the send is withdrawn; the stale
    // link is dropped all the same.
    expect(
      await book2.settleUp(id, c2, reviewedUri: book2.view(id)!.owed!.uri),
      contains('not sent'),
    );
    flaky.failing = false;
    expect(await flaky.read(linkKey(id)), isNull);
  });

  group('a send that ends before its request is sealed', () {
    test('a run record that cannot be stored leaves no note', () async {
      final flaky = FlakyStorage('zeconnect_split/');
      final (c, book, w) = await paired(maxPayments: 2, bills: flaky);
      final id = await annOwes(book, [
        ('Bob', orchardUa2),
        ('Cat', orchardUa4),
        ('Dan', orchardUa3),
      ]);
      final v = book.view(id)!;
      expect(v.requests.length, 2);
      flaky.failing = true;
      await expectLater(
        book.settleUp(id, c, reviewedUri: v.owed!.uri),
        throwsA(anything),
      );
      flaky.failing = false;
      await book.refresh();
      expect(await w.tryEvent(), isNull);
      expect(book.view(id)!.pending, isNull);
      expect(await flaky.keys('zeconnect_split/'), isEmpty);
      // The bill can be settled again, and the wallet receives it.
      expect(await book.settleUp(id, c, reviewedUri: v.owed!.uri), isNull);
      expect(await w.nextRequest(), isNotNull);
    });

    test('a link write that fails after the seal withdraws the request',
        () async {
      final flaky = FlakyStorage('zeconnect_send/');
      final (c, book, w) = await paired(bills: flaky);
      final id = await annOwes(book, [('Bob', orchardUa2)]);
      final v = book.view(id)!;
      flaky.failing = true;
      final why = await book.settleUp(id, c, reviewedUri: v.owed!.uri);
      flaky.failing = false;
      expect(why, contains('not sent'));
      expect(await w.tryEvent(), isNull, reason: 'no frame reached the mailbox');
      await book.refresh();
      expect(book.view(id)!.pending, isNull);
      expect(await flaky.keys('zeconnect_send/'), isEmpty);
      // The bill can be settled again; the wallet receives that request.
      expect(await book.settleUp(id, c, reviewedUri: v.owed!.uri), isNull);
      expect(await w.nextRequest(), isNotNull);
      expect(await flaky.keys('zeconnect_send/'), hasLength(1));
    });
  });
}
