// Bills shared, joined and synced between two devices (SPEC §11, §15.5),
// each a BillBook with its own storage and secrets, through an in-memory
// relay and through the reference relay server (tools/relay/server.py).
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:splitz_app/src/bills/bill_book.dart';
import 'package:splitz_app/src/connect/controller.dart';
import 'package:splitz_core/host.dart' as splitz;
import 'package:splitz_core/splitz_core.dart' as protocol;
import 'package:splitz_host/splitz_host.dart';

import 'fixtures.dart';

/// Writes unsigned entries as [me], as anybody holding the invite can.
class Planter extends splitz.BillHost {
  Planter(this.me);
  @override
  final String me;
  @override
  splitz.Clock get now => () => DateTime.now().toUtc();
  @override
  splitz.Randomness get randomBytes => (n) => Uint8List.fromList(List.generate(n, (i) => 7 + i));
  @override
  splitz.Broadcast get broadcast => (_) => throw UnsupportedError('no wallet');
}

/// A [Planter] whose clock reads [at]: an entry dated where the forger likes.
class DatedPlanter extends Planter {
  DatedPlanter(super.me, this.at);
  final DateTime at;
  @override
  splitz.Clock get now => () => at;
}

/// A relay that records calls by channel and can be switched off.
class CountingRelay implements SplitsRelay {
  CountingRelay([SplitsRelay? inner]) : inner = inner ?? InMemorySplitsRelay();
  final SplitsRelay inner;
  bool down = false;
  final fetched = <String>[];
  final pushed = <String>[];
  final order = <String>[];

  @override
  Future<void> push(String channel, List<String> blobs) async {
    if (down) throw const SplitsRelayException('switched off by the test');
    pushed.add(channel);
    order.add('push');
    await inner.push(channel, blobs);
  }

  @override
  Future<List<String>> fetch(String channel) async {
    if (down) throw const SplitsRelayException('switched off by the test');
    fetched.add(channel);
    order.add('fetch');
    return inner.fetch(channel);
  }

  final froms = <int>[];

  @override
  Future<List<String>> fetchFrom(String channel, int from) async {
    if (down) throw const SplitsRelayException('switched off by the test');
    fetched.add(channel);
    froms.add(from);
    order.add('fetchFrom');
    return inner.fetchFrom(channel, from);
  }

  @override
  Stream<List<String>> fetchPages(String channel, int from) =>
      Stream.fromFuture(from == 0 ? fetch(channel) : fetchFrom(channel, from));
}

/// Never consulted: the withdrawal is refused or looked up first.
class NoController implements ConnectController {
  @override
  dynamic noSuchMethod(Invocation i) => throw StateError('not reached: ${i.memberName}');
}

class _TakesSwaps extends NoController {
  @override
  String? get requestRefusal => null;
  @override
  bool get takesSwaps => true;
}

/// Secrets a test can lock, as a keychain refuses while the phone is.
class LockableSecrets implements SecretStore {
  final inner = InMemorySecretStore();
  bool locked = false;
  @override
  Future<String?> read(String key) async {
    if (locked) throw StateError('locked by the test');
    return inner.read(key);
  }

  @override
  Future<void> write(String key, String value) => inner.write(key, value);
  @override
  Future<void> delete(String key) => inner.delete(key);
}

Future<BillBook> device(SplitsRelay? relay, {SecretStore? secrets}) async {
  final book = BillBook(
    storage: InMemoryBillStorage(),
    secrets: secrets ?? InMemorySecretStore(),
    relay: relay,
  );
  await book.load();
  return book;
}

Future<String> annsBill(BillBook ann) => ann.createBill(
      name: 'Dinner',
      myName: 'Ann',
      currency: 'USD',
      people: const [],
    );

List<String?> names(BillBook b, String id) => [for (final p in b.view(id)!.bill.participants) p.name];

void main() {
  group('in memory', () {
    late CountingRelay relay;
    late BillBook ann;
    late BillBook bob;
    setUp(() async {
      relay = CountingRelay();
      ann = await device(relay);
      bob = await device(relay);
    });

    test('joined by invite: each side sees the other\'s writes after a tick', () async {
      final id = await annsBill(ann);
      final shared = await ann.shareBill(id);
      expect(shared.invite, startsWith('splitz://join?'));
      await ann.syncAll();
      expect(ann.syncError, isNull);
      expect(await bob.joinScanned(shared.invite, myName: 'Bob', payTo: orchardUa4), id);
      expect(names(bob, id), containsAll(['Ann', 'Bob']));
      await bob.syncAll();
      await ann.syncAll();
      expect(names(ann, id), containsAll(['Ann', 'Bob']));
      await bob.addExpense(billId: id, paidBy: bob.me, amount: '12', among: {ann.me, bob.me});
      await bob.syncAll();
      await ann.syncAll();
      expect(ann.view(id)!.bill.expenses.single.amount, 1200);
      expect(ann.lastSync, isNotNull);
    });

    test('joined by the whole-bill scan, with no relay at all', () async {
      final a = await device(null);
      final b = await device(null);
      final id = await annsBill(a);
      final shared = await a.shareBill(id);
      expect(shared.whole, startsWith('splitz1:'));
      expect(await b.joinScanned(shared.whole!, myName: 'Bob', payTo: orchardUa4), id);
      expect(names(b, id), containsAll(['Ann', 'Bob']));
      await b.syncAll();
      expect(b.syncError, isNull);
    });

    test('no relay: the joiner\'s answer scan brings their join back to the creator', () async {
      final a = await device(null);
      final b = await device(null);
      final id = await annsBill(a);
      final whole = (await a.shareBill(id)).whole!;
      await b.joinScanned(whole, myName: 'Bob', payTo: orchardUa4);
      final answer = await b.answerFor(id);
      expect(answer, startsWith('splitzd1:'));
      await expectLater(a.takeAnswer(id, whole), throwsA(isA<BillRefusal>()), reason: 'an invite is no answer');
      await expectLater(a.takeAnswer(id, 'hello'), throwsA(isA<BillRefusal>()));
      final other = await annsBill(a);
      await expectLater(a.takeAnswer(other, answer!), throwsA(isA<BillRefusal>()), reason: 'never shared');
      await a.takeAnswer(id, answer);
      expect(names(a, id), containsAll(['Ann', 'Bob']));
      expect(await a.answerFor(id), isNull, reason: 'the creator joined from no scan');
    });

    test('no relay: the answer can be shown again after a restart, and still '
        'brings the join back', () async {
      final a = await device(null);
      final storage = InMemoryBillStorage();
      final secrets = InMemorySecretStore();
      final b = BillBook(storage: storage, secrets: secrets);
      await b.load();
      final id = await annsBill(a);
      await b.joinScanned((await a.shareBill(id)).whole!, myName: 'Bob', payTo: orchardUa4);
      final first = await b.answerFor(id);
      expect(b.joinedByScan(id), isTrue);
      final again = BillBook(storage: storage, secrets: secrets);
      await again.load();
      expect(again.joinedByScan(id), isTrue);
      expect(await again.answerFor(id), first);
      await a.takeAnswer(id, (await again.answerFor(id))!);
      expect(names(a, id), containsAll(['Ann', 'Bob']));
    });

    test('a bill joined by invite has no answer to show', () async {
      final id = await annsBill(ann);
      final invite = (await ann.shareBill(id)).invite;
      await ann.syncAll();
      await bob.joinScanned(invite, myName: 'Bob', payTo: orchardUa4);
      expect(await bob.answerFor(id), isNull);
      expect(bob.joinedByScan(id), isFalse);
    });

    test('a bill never shared never reaches the relay', () async {
      final id = await annsBill(ann);
      await ann.syncAll();
      await ann.pushAll();
      expect(ann.syncError, isNull);
      expect(relay.fetched, isEmpty);
      expect(relay.pushed, isEmpty);
      await ann.shareBill(id);
      await ann.syncAll();
      expect(relay.fetched, [SplitsChannel.forBill(id)]);
      expect(relay.pushed, [SplitsChannel.forBill(id)]);
      expect(relay.fetched.single, isNot(contains(id)), reason: 'the channel is the id\'s hash');
    });

    test('a tick after the first reads each channel from where the last left off', () async {
      final paged = CountingRelay();
      final a = await device(paged);
      final b = await device(paged);
      final id = await annsBill(a);
      final shared = await a.shareBill(id);
      await a.syncAll();
      expect(await b.joinScanned(shared.invite, myName: 'Bob', payTo: orchardUa4), id);
      await b.syncAll();
      await a.syncAll();
      await a.addExpense(billId: id, paidBy: a.me, amount: '12', among: {a.me, b.me});
      await a.syncAll();
      paged.froms.clear();
      paged.order.clear();
      paged.pushed.clear();
      await b.syncAll();
      expect(paged.froms, hasLength(1));
      expect(paged.order, ['fetchFrom'], reason: 'one read from an index, no whole read, no push');
      expect(paged.pushed, isEmpty, reason: 'nothing Bob holds is missing from the channel');
      expect(b.view(id)!.bill.expenses.single.amount, 1200);
    });

    test('a tick pulls every shared bill before it pushes any', () async {
      final one = await annsBill(ann);
      final two = await annsBill(ann);
      await ann.shareBill(one);
      await ann.shareBill(two);
      relay.order.clear();
      await ann.syncAll();
      expect(relay.order, ['fetch', 'fetch', 'push', 'push']);
    });

    test('a relay that cannot be reached is reported, and the next tick clears it', () async {
      final id = await annsBill(ann);
      await ann.shareBill(id);
      relay.down = true;
      await ann.syncAll();
      expect(ann.syncError, startsWith('Could not reach the bill relay'));
      expect(ann.lastSync, isNull);
      relay.down = false;
      await ann.syncAll();
      expect(ann.syncError, isNull);
      expect(ann.lastSync, isNotNull);
    });

    test('a withdrawal waits for a pull: refused when the relay cannot be read', () async {
      final id = await annsBill(ann);
      await ann.shareBill(id);
      relay.down = true;
      await expectLater(
        ann.withdrawOwnPayment(id, 'x' * 32, NoController()),
        throwsA(isA<BillRefusal>()
            .having((e) => e.words, 'words', startsWith('Could not read this bill from the relay'))),
      );
      // A bill not shared is never pulled, so the same call reaches the lookup.
      final local = await annsBill(ann);
      await expectLater(
        ann.withdrawOwnPayment(local, 'x' * 32, NoController()),
        throwsA(isA<BillRefusal>().having((e) => e.words, 'words', 'That payment is not on this bill.')),
      );
      relay.down = false;
      await expectLater(
        ann.withdrawOwnPayment(id, 'x' * 32, NoController()),
        throwsA(isA<BillRefusal>().having((e) => e.words, 'words', 'That payment is not on this bill.')),
      );
    });

    test('a locked keychain: no withdrawal without a pull, and the tick says why', () async {
      final secrets = LockableSecrets();
      final a = await device(relay, secrets: secrets);
      final id = await annsBill(a);
      await a.shareBill(id);
      secrets.locked = true;
      await expectLater(
        a.withdrawOwnPayment(id, 'x' * 32, NoController()),
        throwsA(isA<BillRefusal>()
            .having((e) => e.words, 'words', startsWith('Could not read this bill from the relay'))),
      );
      await a.syncAll();
      expect(a.syncError, 'Bills sync once the phone is unlocked.');
      expect(relay.fetched, isEmpty);
      secrets.locked = false;
      await a.syncAll();
      expect(a.syncError, isNull);
      expect(relay.fetched, [SplitsChannel.forBill(id)]);
    });

    group('a forged unsigned record decides nothing a verified bill would not (§10.7)', () {
      final t0 = DateTime.utc(2026, 6, 1, 12);
      late InMemoryBillStorage annStore;
      late BillBook a;
      late BillBook b;
      late String id;

      // Ann is owed 5 by Bob, who has joined with his key and recorded
      // handing it over in cash.
      setUp(() async {
        annStore = InMemoryBillStorage();
        var annNow = t0;
        var bobNow = t0;
        a = BillBook(storage: annStore, secrets: InMemorySecretStore(), relay: relay,
            clock: () => annNow = annNow.add(const Duration(seconds: 1)));
        await a.load();
        b = BillBook(storage: InMemoryBillStorage(), secrets: InMemorySecretStore(), relay: relay,
            clock: () => bobNow = bobNow.add(const Duration(seconds: 1)));
        await b.load();
        id = await annsBill(a);
        await a.setPayout(billId: id, id: a.me, payout: const protocol.Payout(type: 'cash'));
        final invite = (await a.shareBill(id)).invite;
        await a.syncAll();
        await b.joinScanned(invite, myName: 'Bob', payTo: orchardUa4);
        await b.syncAll();
        await a.syncAll();
        await a.setRate(billId: id, typed: '1391.88');
        await a.addExpense(billId: id, paidBy: a.me, amount: '10', among: {a.me, b.me});
        await a.close(id);
        await a.syncAll();
        await b.syncAll();
        bobNow = t0.add(const Duration(hours: 2));
      });

      Future<void> plant(Map<String, dynamic> e) async {
        await BillStore(annStore).merge(id, [e]);
        await a.refresh();
      }

      test('the payee confirms through a backdated copy of the record', () async {
        // ignore: avoid_print

        await b.recordCash(billId: id, to: a.me);
        await b.syncAll();
        await a.syncAll();
        final line = a.view(id)!.toConfirm.single;
        expect(line.payment.amount, 500);
        final raw = line.payment.id.substring(b.me.length + 1);
        await plant(splitz.recordPayment(
            host: DatedPlanter(b.me, t0.add(const Duration(hours: 1))),
            paymentId: raw, to: a.me, amount: 1, method: 'cash'));
        final shown = a.view(id)!.toConfirm.single;
        expect(shown.payment.amount, 500, reason: 'the verified bill sets the forgery aside');
        await a.confirmReceived(billId: id, paymentId: shown.payment.id,
            reviewedDigest: shown.digest, confirmer: a.me);
        expect(a.view(id)!.toConfirm, isEmpty);
        expect(a.view(id)!.bill.confirmedPayments, contains(shown.payment.id));
      });

      test('the payee confirms through a forged void of the record', () async {
        await b.recordCash(billId: id, to: a.me);
        await b.syncAll();
        await a.syncAll();
        final line = a.view(id)!.toConfirm.single;
        final target = a.view(id)!.folded.paymentEntries[line.payment.id]!;
        await plant(splitz.voidEntry(
            host: DatedPlanter(b.me, t0.add(const Duration(hours: 3))), targetId: target));
        final shown = a.view(id)!.toConfirm.single;
        expect(shown.payment.id, line.payment.id, reason: 'the forged void is set aside');
        await a.confirmReceived(billId: id, paymentId: shown.payment.id,
            reviewedDigest: shown.digest, confirmer: a.me);
        expect(a.view(id)!.bill.confirmedPayments, contains(shown.payment.id));
      });

      test('honest: a record nobody forged is confirmed', () async {
        await b.recordCash(billId: id, to: a.me);
        await b.syncAll();
        await a.syncAll();
        final line = a.view(id)!.toConfirm.single;
        await a.confirmReceived(billId: id, paymentId: line.payment.id,
            reviewedDigest: line.digest, confirmer: a.me);
        expect(a.view(id)!.bill.confirmedPayments, contains(line.payment.id));
      });

      test('honest: a forged void of my close leaves it closed, and my reopen is written', () async {
        final close = (await BillStore(annStore).read(id))
            .lastWhere((e) => e['kind'] == 'closeBill')['id'] as String;
        await plant(splitz.voidEntry(
            host: DatedPlanter(a.me, t0.add(const Duration(hours: 1))), targetId: close));
        expect(splitz.settleRefusal(a.view(id)!.folded), isNull,
            reason: 'the verified bill sets the forged void aside: still closed');
        await a.reopen(id);
        expect(splitz.settleRefusal(a.view(id)!.folded), isNotNull, reason: 'reopened');
      });
    });

    test('an unsigned join planted under my id does not make me joined', () async {
      final id = await annsBill(ann);
      final whole = (await ann.shareBill(id)).whole!;
      final scanned = protocol.decodePayload(whole);
      final planted = splitz.joinBill(host: Planter(bob.me), name: 'Bob', payTo: orchardUa2);
      final tampered = protocol.encodePayload(protocol.billPrefix, {
        'v': 1,
        'invite': scanned.invite,
        'log': [...scanned.log, planted],
      });
      await bob.joinScanned(tampered, myName: 'Bob', payTo: orchardUa4);
      final me = bob.view(id)!.bill.participant(bob.me)!;
      expect(me.payTo, orchardUa4, reason: 'the signed join sets the planted one aside');
      expect(bob.view(id)!.folded.identities.bound.containsKey(bob.me), isTrue);
    });

    test('my own address is my signed join; nobody else sets it', () async {
      final id = await annsBill(ann);
      final invite = (await ann.shareBill(id)).invite;
      await ann.setPayout(billId: id, id: ann.me, payout: const protocol.Payout(type: 'zec', address: orchardUa2));
      expect(ann.view(id)!.bill.participant(ann.me)!.payTo, orchardUa2);
      expect(ann.view(id)!.folded.identities.bound.containsKey(ann.me), isTrue);
      await ann.syncAll();
      await bob.joinScanned(invite, myName: 'Bob', payTo: orchardUa4);
      expect(bob.view(id)!.bill.participant(ann.me)!.payTo, orchardUa2);
      await expectLater(
        bob.setPayout(billId: id, id: ann.me, payout: const protocol.Payout(type: 'zec', address: orchardUa4)),
        throwsA(isA<BillRefusal>().having((e) => e.words, 'words', 'Ann sets their own address.')),
      );
      await bob.setPayout(billId: id, id: bob.me, payout: const protocol.Payout(type: 'zec', address: orchardUa2));
      await bob.syncAll();
      await ann.syncAll();
      expect(ann.view(id)!.bill.participant(bob.me)!.payTo, orchardUa2);
    });

    group('a name added by hand, merged into who joined (SPEC §14.11)', () {
      /// Ann's bill with Bob added by hand and an expense Ann paid between
      /// them; Bob then joins from his own device.
      Future<String> twoBobs() async {
        final id = await ann.createBill(
            name: 'Dinner', myName: 'Ann', currency: 'USD', people: const [('Bob', orchardUa4)]);
        await ann.addExpense(billId: id, paidBy: ann.me, amount: '10', among: {ann.me, 'bob'});
        final invite = (await ann.shareBill(id)).invite;
        await ann.syncAll();
        await bob.joinScanned(invite, myName: 'Bob', payTo: orchardUa2);
        await bob.syncAll();
        await ann.syncAll();
        expect(names(ann, id).where((n) => n == 'Bob').length, 2);
        return id;
      }

      test('the creator merges; both devices then hold one Bob, owing what the added name owed', () async {
        final id = await twoBobs();
        final plan = await ann.mergePlan(id, from: 'bob', into: bob.me);
        expect(plan.complete, isTrue);
        expect(plan.shareChanges, {'bob': -500, bob.me: 500});
        await ann.merge(id, from: 'bob', into: bob.me, reviewed: plan);
        expect(ann.view(id)!.bill.participant('bob'), isNull);
        expect(ann.view(id)!.bill.expenses.single.split['among'], containsAll([ann.me, bob.me]));
        await ann.syncAll();
        await bob.syncAll();
        expect(names(bob, id).where((n) => n == 'Bob').length, 1);
        expect(bob.view(id)!.mine!.owes, isTrue);
        expect(bob.view(id)!.mine!.minor, 500);
      });

      test('refused: anybody but the creator, a person who joined themselves, and a bill changed since review', () async {
        final id = await twoBobs();
        await expectLater(bob.mergePlan(id, from: bob.me, into: ann.me), throwsA(isA<BillRefusal>()));
        final bobsView = await bob.mergePlan(id, from: 'bob', into: bob.me);
        expect(bobsView.mayWithdrawJoins, isFalse);
        await expectLater(
          bob.merge(id, from: 'bob', into: bob.me, reviewed: bobsView),
          throwsA(isA<BillRefusal>().having((e) => e.words, 'words', contains('created the bill'))),
        );
        final plan = await ann.mergePlan(id, from: 'bob', into: bob.me);
        await ann.addExpense(billId: id, paidBy: 'bob', amount: '4', among: {ann.me, 'bob'});
        await expectLater(
          ann.merge(id, from: 'bob', into: bob.me, reviewed: plan),
          throwsA(isA<BillRefusal>().having((e) => e.words, 'words', contains('changed'))),
        );
        // The fresh plan, reviewed again, goes through, payer included.
        final again = await ann.mergePlan(id, from: 'bob', into: bob.me);
        await ann.merge(id, from: 'bob', into: bob.me, reviewed: again);
        expect(ann.view(id)!.bill.participant('bob'), isNull);
        expect(ann.view(id)!.bill.expenses.map((e) => e.paidBy), contains(bob.me));
      });
    });

    group('joining refuses', () {
      test('text that is not an invite', () async {
        await expectLater(bob.joinScanned('hello', myName: 'Bob', payTo: orchardUa4), throwsA(isA<BillRefusal>()));
        expect(bob.bills, isEmpty);
      });

      test('an invite with no relay to bring the bill', () async {
        final id = await annsBill(ann);
        final invite = (await ann.shareBill(id)).invite;
        final offline = await device(null);
        await expectLater(
          offline.joinScanned(invite, myName: 'Bob', payTo: orchardUa4),
          throwsA(isA<BillRefusal>().having((e) => e.words, 'words', contains('only through a relay'))),
        );
        expect(offline.bills, isEmpty);
      });

      test('an invite whose bill is not on the relay yet, and joining once it is', () async {
        final id = await annsBill(ann);
        final invite = (await ann.shareBill(id)).invite;
        await expectLater(
          bob.joinScanned(invite, myName: 'Bob', payTo: orchardUa4),
          throwsA(isA<BillRefusal>().having((e) => e.words, 'words', contains('not on the relay yet'))),
        );
        expect(bob.bills, isEmpty);
        await ann.syncAll();
        expect(await bob.joinScanned(invite, myName: 'Bob', payTo: orchardUa4), id);
      });

      test('a second, different key for a bill already held; the same invite again joins once', () async {
        final id = await annsBill(ann);
        final invite = (await ann.shareBill(id)).invite;
        await ann.syncAll();
        await bob.joinScanned(invite, myName: 'Bob', payTo: orchardUa4);
        final k = RegExp(r'k=([^&]+)').firstMatch(invite)!.group(1)!;
        final other = invite.replaceFirst('k=$k', 'k=${k[0] == 'A' ? 'B' : 'A'}${k.substring(1)}');
        await expectLater(
          bob.joinScanned(other, myName: 'Bob', payTo: orchardUa4),
          throwsA(isA<BillRefusal>().having((e) => e.words, 'words', contains('another key'))),
        );
        await bob.joinScanned(invite, myName: 'Bob', payTo: orchardUa4);
        expect(names(bob, id).where((n) => n == 'Bob').length, 1);
      });

      test('no name, and an address no wallet pays; no address is taken', () async {
        final id = await annsBill(ann);
        final invite = (await ann.shareBill(id)).invite;
        await ann.syncAll();
        await expectLater(bob.joinScanned(invite, myName: ' ', payTo: orchardUa4), throwsA(isA<BillRefusal>()));
        await expectLater(bob.joinScanned(invite, myName: 'Bob', payTo: sapling4), throwsA(isA<BillRefusal>()));
        expect(bob.bills, isEmpty);
        await bob.joinScanned(invite, myName: 'Bob', payTo: ' ');
        expect(bob.view(id)!.bill.participant(bob.me)!.payTo, isNull);
      });
    });
  });

  group('through tools/relay/server.py', () {
    late Process server;
    late HttpSplitsRelay relay;
    setUpAll(() async {
      final script = '${Directory.current.path}/../protocol/tools/relay/server.py';
      server = await Process.start('python3', [script, '--port', '0']);
      final port = Completer<int>();
      for (final s in [server.stdout, server.stderr]) {
        s.transform(utf8.decoder).transform(const LineSplitter()).listen((line) {
          final m = RegExp(r'http://127\.0\.0\.1:(\d+)').firstMatch(line);
          if (m != null && !port.isCompleted) port.complete(int.parse(m.group(1)!));
        });
      }
      final client = http.Client();
      relay = HttpSplitsRelay(
        origin: Uri.parse('http://127.0.0.1:${await port.future.timeout(const Duration(seconds: 10))}'),
        post: (url, body) async =>
            (await client.post(url, headers: {'Content-Type': 'application/json'}, body: body)).body,
        get: (url) async => (await client.get(url)).body,
      );
    });
    tearDownAll(() => server.kill());

    test('an invite, a join and an expense cross the real relay both ways', () async {
      final ann = await device(relay);
      final bob = await device(relay);
      final id = await annsBill(ann);
      final invite = (await ann.shareBill(id)).invite;
      await ann.syncAll();
      expect(ann.syncError, isNull);
      await bob.joinScanned(invite, myName: 'Bob', payTo: orchardUa4);
      await bob.addExpense(billId: id, paidBy: bob.me, amount: '7.50', among: {ann.me, bob.me});
      await bob.syncAll();
      expect(bob.syncError, isNull);
      await ann.syncAll();
      expect(names(ann, id), containsAll(['Ann', 'Bob']));
      expect(ann.view(id)!.bill.expenses.single.amount, 750);
    });
  });

  group('a send pulls first', () {
    /// Ann's shared bill, joined by Bob, who then writes an expense Ann has
    /// not pulled.
    Future<(BillBook, String)> bobWroteSinceAnnPulled() async {
      final relay = CountingRelay();
      final ann = await device(relay);
      final id = await annsBill(ann);
      final share = await ann.shareBill(id);
      await ann.syncAll();
      final bob = await device(relay);
      await bob.joinScanned(share.invite, myName: 'Bob', payTo: orchardUa4);
      await bob.addExpense(billId: id, paidBy: bob.me, amount: '7', among: {bob.me});
      await bob.syncAll();
      expect(ann.view(id)!.bill.expenses.where((e) => e.amount == 700), isEmpty);
      return (ann, id);
    }

    test('a settle-up reads the relay before it reaches the wallet', () async {
      final (ann, id) = await bobWroteSinceAnnPulled();
      try {
        await ann.settleUp(id, NoController());
      } on StateError {
        // the stub wallet: reached only after the pull
      }
      expect(ann.view(id)!.bill.expenses.where((e) => e.amount == 700), hasLength(1));
    });

    test('a wallet swap reads the relay before it reaches the wallet', () async {
      final (ann, id) = await bobWroteSinceAnnPulled();
      try {
        await ann.swapThroughWallet(billId: id, to: 'bob', connect: _TakesSwaps());
      } on StateError {
        // the stub wallet: reached only after the pull
      }
      expect(ann.view(id)!.bill.expenses.where((e) => e.amount == 700), hasLength(1));
    });
  });

  group('a join that does not carry a whole bill keeps nothing', () {
    /// A splitz1 code for [id] carrying [key] and [log].
    String forged(String id, String key, List<Map<String, dynamic>> log) =>
        protocol.encodePayload(protocol.billPrefix, {
          'v': 1,
          'invite': {'v': 1, 'b': id, 'k': key},
          'log': log,
        });

    for (final withRelay in [true, false]) {
      test('a code with the log but not its start, relay=$withRelay: refused, '
          'no key or entry kept, and the real code then joins', () async {
        final relay = withRelay ? CountingRelay() : null;
        final ann = await device(relay ?? CountingRelay());
        final id = await annsBill(ann);
        final real = await ann.shareBill(id);
        await ann.syncAll();
        final malStorage = InMemoryBillStorage();
        final mallory = BillBook(storage: malStorage, secrets: InMemorySecretStore(), relay: relay ?? ann.relay);
        await mallory.load();
        await mallory.joinScanned(real.invite, myName: 'Mal', payTo: orchardUa4);
        final log = (await BillStore(malStorage).read(id)).where((e) => e['kind'] != 'createBill').toList();
        expect(log, isNotEmpty);
        final fake = SplitsKeys(store: InMemorySecretStore()).generateKey();

        final carolStorage = InMemoryBillStorage();
        final carolSecrets = InMemorySecretStore();
        final carol = BillBook(storage: carolStorage, secrets: carolSecrets, relay: relay);
        await carol.load();
        String? why;
        try {
          await carol.joinScanned(forged(id, fake, log), myName: 'Carol', payTo: orchardUa4);
        } on BillRefusal catch (e) {
          why = e.words;
        }
        expect(why, isNotNull);
        expect(await SplitsKeys(store: carolSecrets).readBillKey(id), isNull);
        expect(await BillStore(carolStorage).read(id), isEmpty);
        expect(await carolStorage.keys('scanned_from/'), isEmpty, reason: 'no answer record kept');
        expect(carol.joinedByScan(id), isFalse);
        expect(await carol.joinScanned(real.whole ?? real.invite, myName: 'Carol', payTo: orchardUa4), id);
        expect(names(carol, id), contains('Carol'));
      });
    }

    test('an invite whose key does not open the bill on the relay says so, '
        'keeps nothing, and the real invite then joins', () async {
      final relay = CountingRelay();
      final ann = await device(relay);
      final id = await annsBill(ann);
      final real = await ann.shareBill(id);
      await ann.syncAll();
      final fake = SplitsKeys(store: InMemorySecretStore()).generateKey();
      final carolSecrets = InMemorySecretStore();
      final carol = await device(relay, secrets: carolSecrets);
      String? why;
      try {
        await carol.joinScanned(protocol.renderInvite(protocol.Invite(billId: id, key: fake)),
            myName: 'Carol', payTo: orchardUa4);
      } on BillRefusal catch (e) {
        why = e.words;
      }
      expect(why, "That code's key does not open the bill on the relay. Ask for a new code.");
      expect(await SplitsKeys(store: carolSecrets).readBillKey(id), isNull);
      expect(await carol.joinScanned(real.invite, myName: 'Carol', payTo: orchardUa4), id);
    });

    test('an invite for a bill not yet on the relay keeps the old words', () async {
      final relay = CountingRelay();
      final ann = await device(relay);
      final id = await annsBill(ann);
      final real = await ann.shareBill(id);
      final carol = await device(relay);
      String? why;
      try {
        await carol.joinScanned(real.invite, myName: 'Carol', payTo: orchardUa4);
      } on BillRefusal catch (e) {
        why = e.words;
      }
      expect(why, 'The bill is not on the relay yet. Ask for it to be shared again.');
    });
  });

  group('an answer is taken only into its own bill', () {
    test("bill B's answer pasted into bill A is refused and A is unchanged", () async {
      final a = await device(null);
      final b = await device(null);
      final idA = await annsBill(a);
      final idB = await a.createBill(name: 'Lunch', myName: 'Ann', currency: 'USD', people: const []);
      final shareB = await a.shareBill(idB);
      await a.shareBill(idA);
      await b.joinScanned(shareB.whole!, myName: 'Dan', payTo: orchardUa4);
      final answerB = (await b.answerFor(idB))!;
      final before = names(a, idA);
      String? why;
      try {
        await a.takeAnswer(idA, answerB);
      } on BillRefusal catch (e) {
        why = e.words;
      }
      expect(why, 'That answer is for another bill.');
      expect(names(a, idA), before);
      // the same answer on its own bill is taken
      await a.takeAnswer(idB, answerB);
      expect(names(a, idB), contains('Dan'));
      expect(a.view(idB)!.folded.identities.bound.containsKey(b.me), isTrue);
    });
  });
}
