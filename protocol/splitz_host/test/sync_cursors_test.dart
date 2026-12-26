// SyncCursors: a pull after the first reads the channel from the last blob
// it read (§15.5), and the channel read whole whenever that cannot be relied
// on: the channel was dropped, the key changed, or nothing of the bill is held.
import 'dart:convert';
import 'dart:math';

import 'package:splitz_core/host.dart' as splitz;
import 'package:splitz_host/splitz_host.dart';
import 'package:test/test.dart';

import 'support/fake_wallet.dart';

/// An in-memory relay that records how each fetch was asked for.
class Watching implements SplitsRelay {
  final inner = InMemorySplitsRelay();
  final asked = <int?>[]; // null: the whole channel; n: from the nth
  final read = <int>[]; // blobs answered per fetch
  final pushed = <List<String>>[];

  @override
  Future<void> push(String channel, List<String> blobs) {
    pushed.add(blobs);
    return inner.push(channel, blobs);
  }

  @override
  Future<List<String>> fetch(String channel) async {
    final got = await inner.fetch(channel);
    asked.add(null);
    read.add(got.length);
    return got;
  }

  @override
  Future<List<String>> fetchFrom(String channel, int from) async {
    final got = await inner.fetchFrom(channel, from);
    asked.add(from);
    read.add(got.length);
    return got;
  }

  @override
  Stream<List<String>> fetchPages(String channel, int from) =>
      Stream.fromFuture(from == 0 ? fetch(channel) : fetchFrom(channel, from));
}

class Device {
  Device(this.wallet, SplitsRelay relay, {int seed = 1, SyncCursors? cursors})
    : store = BillStore(InMemoryBillStorage()),
      keys = SplitsKeys(store: InMemorySecretStore(), random: Random(seed)) {
    sync = SplitsSync(store: store, keys: keys, relay: relay, cursors: cursors);
    host = WalletBillHost(wallet);
  }

  final FakeWallet wallet;
  final BillStore store;
  final SplitsKeys keys;
  late final SplitsSync sync;
  late final WalletBillHost host;
}

void main() {
  late Watching relay;
  late Device ana;
  late String billId;
  late String key;
  late String channel;

  Future<void> anaWrites(String name) async {
    ana.wallet.tick();
    await ana.store.merge(billId, [
      splitz.joinBill(host: ana.host, name: name, payTo: 'u1$name'),
    ]);
    await ana.sync.sync(billId);
  }

  setUp(() async {
    relay = Watching();
    ana = Device(FakeWallet(), relay, seed: 1);
    key = ana.keys.generateKey();
    final create = splitz.createBill(
      host: ana.host,
      name: 'Dinner',
      currency: 'EUR',
      creatorKey: 'A' * 43,
      billKey: key,
    );
    billId = create['id'] as String;
    channel = SplitsChannel.forBill(billId);
    await ana.keys.storeBillKey(billId, key);
    ana.wallet.tick();
    await ana.store.merge(billId, [
      create,
      splitz.joinBill(host: ana.host, name: 'Ana', payTo: 'u1ana'),
    ]);
    await ana.sync.push(billId);
  });

  Future<Device> ben(SyncCursors? cursors) async {
    final d = Device(
      FakeWallet(id: 'ben', payTo: 'u1ben'),
      relay,
      seed: 2,
      cursors: cursors,
    );
    await d.keys.storeBillKey(billId, key);
    return d;
  }

  test('a second pull reads only what arrived since the first', () async {
    final cursors = SyncCursors();
    final b = await ben(cursors);
    final first = await b.sync.pull(billId);
    expect(first.entries, hasLength(2));
    expect(cursors.countOf(billId), 2);
    await anaWrites('cat');
    relay.asked.clear();
    relay.read.clear();
    final second = await b.sync.pull(billId);
    expect(relay.asked, [1], reason: 'from the last blob read');
    expect(relay.read, [2], reason: 'that blob and the new one');
    expect(second.channel, hasLength(1));
    expect(second.entries, hasLength(3));
    expect(await b.store.read(billId), hasLength(3));
    expect(cursors.countOf(billId), 3);
    final third = await b.sync.pull(billId);
    expect(relay.asked.last, 2);
    expect(relay.read.last, 1, reason: 'nothing new: only the last blob');
    expect(third.channel, isEmpty);
    expect(third.entries, hasLength(3));
  });

  test('without cursors every pull reads the whole channel', () async {
    final b = await ben(null);
    await b.sync.pull(billId);
    await anaWrites('cat');
    relay.asked.clear();
    final second = await b.sync.pull(billId);
    expect(relay.asked, [null]);
    expect(second.channel, hasLength(3));
    expect(second.entries, hasLength(3));
  });

  test('a push sends nothing the cursors saw, and what is new once', () async {
    final cursors = SyncCursors();
    final b = await ben(cursors);
    await b.sync.pull(billId);
    await anaWrites('cat');
    await b.sync.pull(billId);
    relay.pushed.clear();
    await b.sync.push(billId);
    expect(
      relay.pushed,
      isEmpty,
      reason: 'every entry Ben holds came from the channel',
    );
    b.wallet.tick();
    await b.store.merge(billId, [
      splitz.joinBill(host: b.host, name: 'Ben', payTo: 'u1ben'),
    ]);
    await b.sync.push(billId);
    expect(relay.pushed.single, hasLength(1));
  });

  test('a channel dropped and begun again is read whole, and what this device '
      'holds is pushed again', () async {
    final cursors = SyncCursors();
    final b = await ben(cursors);
    await b.sync.pull(billId);
    b.wallet.tick();
    await b.store.merge(billId, [
      splitz.joinBill(host: b.host, name: 'Ben', payTo: 'u1ben'),
    ]);
    await b.sync.sync(billId);
    expect(cursors.countOf(billId), 2, reason: 'Ben pushed after he pulled');
    final bens = (await relay.inner.fetch(channel)).last;
    // dropped, then Ana alone pushes again: one entry where three were
    relay.inner.drop(channel);
    await anaWrites('cat');
    expect(await relay.inner.fetch(channel), isNot(contains(bens)));
    relay.asked.clear();
    final again = await b.sync.sync(billId);
    // Ana pushed her log in its order again, so index 1 holds the blob Ben
    // read last: the tail is taken, and what Ben never read back is pushed
    expect(relay.asked, [1]);
    expect(
      again.entries.map((e) => (e['participant'] as Map?)?['name']),
      containsAll(['Ana', 'cat', 'Ben']),
    );
    expect(
      await relay.inner.fetch(channel),
      contains(bens),
      reason: "Ben's entry is pushed again",
    );
  });

  test('a day after the channel was read whole it is read whole again, and '
      'what the channel lacks is pushed', () async {
    String? nameOf(Map<String, dynamic> e) =>
        (e['participant'] as Map?)?['name'] as String?;
    var now = DateTime.utc(2026, 12, 1);
    final cursors = SyncCursors(clock: () => now);
    final b = await ben(cursors);
    await anaWrites('cat');
    await anaWrites('dan');
    await b.sync.pull(billId);
    expect(cursors.countOf(billId), 4);
    final catBlob = (await relay.inner.fetch(channel))[2];
    // dropped, and begun again by somebody else with Eve's entry where cat's
    // was: index 3 holds the blob Ben read last
    relay.inner.drop(channel);
    final log = await ana.store.read(billId);
    final eve = Device(FakeWallet(id: 'eve', payTo: 'u1eve'), relay, seed: 5);
    final eveJoin = splitz.joinBill(
      host: eve.host,
      name: 'eve',
      payTo: 'u1eve',
    );
    final regrown = [
      ...log.where((e) => nameOf(e) != 'cat' && nameOf(e) != 'dan'),
      eveJoin,
      log.firstWhere((e) => nameOf(e) == 'dan'),
    ];
    await relay.inner.push(channel, [
      for (final e in regrown) await SplitsSealing().seal(e, key),
    ]);
    expect(
      (await relay.inner.fetch(channel))[3],
      (await SplitsSealing().seal(regrown[3], key)),
    );
    now = now.add(const Duration(hours: 23, minutes: 59));
    relay.asked.clear();
    final within = await b.sync.sync(billId);
    expect(relay.asked, [3], reason: 'within the day the tail is taken');
    expect(
      within.entries.map(nameOf),
      isNot(contains('eve')),
      reason: 'the bound this test is about',
    );
    expect(await relay.inner.fetch(channel), isNot(contains(catBlob)));
    now = now.add(const Duration(minutes: 1));
    relay.asked.clear();
    final whole = await b.sync.sync(billId);
    expect(relay.asked, [null]);
    expect(
      whole.entries.map(nameOf),
      containsAll(['Ana', 'cat', 'dan', 'eve']),
    );
    expect(
      await relay.inner.fetch(channel),
      contains(catBlob),
      reason: 'the entry the channel lost is pushed again',
    );
    relay.asked.clear();
    await b.sync.pull(billId);
    expect(
      relay.asked.single,
      isNotNull,
      reason: 'and the next day begins from here',
    );
  });

  test('a channel dropped and now shorter is read whole', () async {
    final cursors = SyncCursors();
    final b = await ben(cursors);
    await anaWrites('cat');
    await b.sync.pull(billId);
    expect(cursors.countOf(billId), 3);
    relay.inner.drop(channel);
    ana.wallet.tick();
    final fresh = Device(FakeWallet(id: 'dan', payTo: 'u1dan'), relay, seed: 4);
    await fresh.keys.storeBillKey(billId, key);
    await relay.inner.push(channel, [
      await SplitsSealing().seal(
        splitz.joinBill(host: fresh.host, name: 'Dan', payTo: 'u1dan'),
        key,
      ),
    ]);
    relay.asked.clear();
    final again = await b.sync.pull(billId);
    expect(relay.asked, [2, null], reason: 'nothing at index 2 any more');
    expect(
      again.entries.map((e) => (e['participant'] as Map?)?['name']),
      contains('Dan'),
    );
    expect(cursors.countOf(billId), 1);
  });

  test(
    'a bill forgotten here and joined again with the same key is read whole',
    () async {
      final cursors = SyncCursors();
      final b = await ben(cursors);
      await b.sync.pull(billId);
      await b.store.forget(billId);
      relay.asked.clear();
      final again = await b.sync.pull(billId);
      expect(relay.asked, [null]);
      expect(again.entries, hasLength(2));
      expect(await b.store.read(billId), hasLength(2));
    },
  );

  test('a changed bill key reads the whole channel, opening what the old one '
      'could not', () async {
    final cursors = SyncCursors();
    final b = await ben(cursors);
    final other = ana.keys.generateKey();
    await relay.inner.push(channel, [
      await SplitsSealing().seal(
        splitz.joinBill(host: ana.host, name: 'Eve', payTo: 'u1eve'),
        other,
      ),
    ]);
    final first = await b.sync.pull(billId);
    expect(first.unopenable, 1);
    await b.keys.forgetBill(billId);
    await b.keys.storeBillKey(billId, other);
    relay.asked.clear();
    final again = await b.sync.pull(billId);
    expect(relay.asked, [null]);
    expect(
      again.entries.map((e) => (e['participant'] as Map?)?['name']),
      contains('Eve'),
    );
    expect(again.unopenable, 2, reason: "Ana's two, under the key now held");
  });

  test(
    'what a whole read reports, a pull from the last blob reports too',
    () async {
      final cursors = SyncCursors();
      final b = await ben(cursors);
      final c = await ben(null);
      await relay.inner.push(channel, ['not-a-frame']);
      for (var i = 0; i < 3; i++) {
        // an entry §10.1 refuses at ingress, one per round, ids falling
        final bad = {
          'v': 1,
          'id': ['zz', 'mm', 'aa'][i],
          'kind': 'joinBill',
        };
        await relay.inner.push(channel, [await SplitsSealing().seal(bad, key)]);
        final withCursor = await b.sync.pull(billId);
        final whole = await c.sync.pull(billId);
        expect(withCursor.unopenable, whole.unopenable);
        expect(withCursor.tooNew, whole.tooNew);
        expect(withCursor.entries, whole.entries);
        expect(
          withCursor.refused.map((r) => '${r.id}/${r.code}'),
          whole.refused.map((r) => '${r.id}/${r.code}'),
        );
      }
      expect(relay.asked.where((a) => a != null), isNotEmpty);
      expect((await b.sync.pull(billId)).refused.map((r) => r.id), [
        'aa',
        'mm',
        'zz',
      ]);
    },
  );

  test('two pulls at once leave the cursor where the channel is', () async {
    final cursors = SyncCursors();
    final b = await ben(cursors);
    await b.sync.pull(billId);
    await anaWrites('cat');
    await Future.wait([b.sync.pull(billId), b.sync.pull(billId)]);
    expect(cursors.countOf(billId), (await relay.inner.fetch(channel)).length);
    await anaWrites('dan');
    final next = await b.sync.pull(billId);
    expect(next.channel, hasLength(1));
    expect(
      next.entries.map((e) => (e['participant'] as Map?)?['name']),
      containsAll(['cat', 'dan']),
    );
  });

  for (final honours in [true, false]) {
    test(
      'over HTTP, a relay that ${honours ? 'pages from an index' : 'ignores the index'} '
      'is asked once per pull, and the bill is whole',
      () async {
        final (http, asked) = httpOver(
          relay.inner,
          honoursFrom: honours,
          pageBytes: 200,
        );
        final cursors = SyncCursors();
        final b = Device(
          FakeWallet(id: 'ben', payTo: 'u1ben'),
          http,
          seed: 2,
          cursors: cursors,
        );
        await b.keys.storeBillKey(billId, key);
        await b.sync.pull(billId);
        for (final name in ['cat', 'dan']) {
          await anaWrites(name);
          asked.clear();
          final r = await b.sync.pull(billId);
          expect(
            asked.first.queryParameters['from'],
            '${cursors.countOf(billId)! - 2}',
          );
          if (!honours) {
            expect(asked, hasLength(1), reason: 'the whole channel, read once');
          }
          expect(r.channel, hasLength(1));
          expect(
            r.entries.map((e) => (e['participant'] as Map?)?['name']),
            contains(name),
          );
        }
        expect(
          cursors.countOf(billId),
          (await relay.inner.fetch(channel)).length,
        );
        // and a channel dropped and begun again is read whole from it
        relay.inner.drop(channel);
        await anaWrites('eve');
        final again = await b.sync.pull(billId);
        expect(
          again.entries.map((e) => (e['participant'] as Map?)?['name']),
          contains('eve'),
        );
        expect(
          cursors.countOf(billId),
          (await relay.inner.fetch(channel)).length,
        );
      },
    );
  }

  test(
    'a relay that only answers whole channels gives the same bill',
    () async {
      final whole = _WholeOnly();
      final a = Device(FakeWallet(), whole, seed: 1);
      await a.keys.storeBillKey(billId, key);
      await a.store.merge(billId, await ana.store.read(billId));
      await a.sync.push(billId);
      final cursors = SyncCursors();
      final b = Device(
        FakeWallet(id: 'ben', payTo: 'u1ben'),
        whole,
        seed: 2,
        cursors: cursors,
      );
      await b.keys.storeBillKey(billId, key);
      expect((await b.sync.pull(billId)).entries, hasLength(2));
      a.wallet.tick();
      await a.store.merge(billId, [
        splitz.joinBill(host: a.host, name: 'cat', payTo: 'u1cat'),
      ]);
      await a.sync.push(billId);
      final second = await b.sync.pull(billId);
      expect(second.channel, hasLength(1));
      expect(second.entries, hasLength(3));
    },
  );
}

/// An HTTP relay over [inner]'s channels, answering `?from=` as §15.5 says
/// (pages of [pageBytes]) or, with [honoursFrom] false, the whole channel.
(HttpSplitsRelay, List<Uri>) httpOver(
  InMemorySplitsRelay inner, {
  required bool honoursFrom,
  int pageBytes = 1 << 20,
}) {
  final asked = <Uri>[];
  final relay = HttpSplitsRelay(
    origin: Uri.parse('https://relay.example'),
    post: (url, body) async => '{"ok":true}',
    get: (url) async {
      asked.add(url);
      final blobs = await inner.fetch(url.pathSegments.last);
      if (!honoursFrom) return jsonEncode({'blobs': blobs});
      final from = int.parse(url.queryParameters['from']!);
      final taken = <String>[];
      var size = 0;
      var end = from;
      while (end < blobs.length) {
        final cost = blobs[end].length + 3;
        if (taken.isNotEmpty && size + cost > pageBytes) break;
        taken.add(blobs[end]);
        size += cost;
        end++;
      }
      return jsonEncode({'blobs': taken, if (end < blobs.length) 'next': end});
    },
  );
  return (relay, asked);
}

class _WholeOnly implements SplitsRelay {
  final inner = InMemorySplitsRelay();
  @override
  Future<void> push(String channel, List<String> blobs) =>
      inner.push(channel, blobs);
  @override
  Future<List<String>> fetch(String channel) => inner.fetch(channel);

  /// The whole channel, the first [from] dropped: a relay with no index.
  @override
  Future<List<String>> fetchFrom(String channel, int from) async =>
      (await inner.fetch(channel)).skip(from).toList();

  @override
  Stream<List<String>> fetchPages(String channel, int from) =>
      Stream.fromFuture(from == 0 ? fetch(channel) : fetchFrom(channel, from));
}
