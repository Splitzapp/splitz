// A pull reads a channel a page at a time (§15.5) and keeps only what opens
// under the bill's key, however much the relay answers. The same cases as the
// Rust package's sync_pages.rs.
import 'dart:convert';
import 'dart:math';

import 'package:splitz_core/host.dart' as splitz;
import 'package:splitz_host/splitz_host.dart';
import 'package:test/test.dart';

import 'support/fake_wallet.dart';

/// A relay over HTTP holding [blobs] in one channel, [pageOf] of them to a
/// page.
class Server {
  final blobs = <String>[];
  int pageOf = 3;

  /// Writes the page from an index instead, when set.
  Map<String, Object> Function(int from)? answer;
  final asked = <int>[];

  late final relay = HttpSplitsRelay(
    origin: Uri.parse('https://relay.example'),
    post: (_, body) async {
      for (final b in (jsonDecode(body) as Map)['blobs'] as List) {
        if (!blobs.contains(b)) blobs.add(b as String);
      }
      return '{"ok":true}';
    },
    get: (url) async {
      final from = int.parse(url.queryParameters['from']!);
      asked.add(from);
      return jsonEncode(answer?.call(from) ?? page(from));
    },
  );

  Map<String, Object> page(int from) {
    final end = min(from + pageOf, blobs.length);
    return {
      'blobs': from < end ? blobs.sublist(from, end) : const <String>[],
      if (end < blobs.length) 'next': end,
    };
  }
}

/// Counts the blobs it opened.
class Opening extends SplitsSealing {
  int opened = 0;

  @override
  Future<Map<String, dynamic>> open(String blob, String billKey) async {
    final entry = await super.open(blob, billKey);
    opened++;
    return entry;
  }
}

void main() {
  late Server server;
  late Opening sealing;
  late FakeWallet wallet;
  late WalletBillHost host;
  late String billId, key;

  Future<(BillStore, SplitsSync)> device({SyncCursors? cursors}) async {
    final store = BillStore(InMemoryBillStorage());
    final keys = SplitsKeys(store: InMemorySecretStore(), random: Random(2));
    await keys.storeBillKey(billId, key);
    return (
      store,
      SplitsSync(
        store: store,
        keys: keys,
        relay: server.relay,
        sealing: sealing,
        cursors: cursors,
      ),
    );
  }

  Future<String> sealedJoin(String name) {
    wallet.tick();
    return SplitsSealing().seal(
      splitz.joinBill(host: host, name: name, payTo: 'u1$name'),
      key,
    );
  }

  setUp(() async {
    server = Server();
    sealing = Opening();
    wallet = FakeWallet();
    host = WalletBillHost(wallet);
    key = SplitsKeys(
      store: InMemorySecretStore(),
      random: Random(1),
    ).generateKey();
    final create = splitz.createBill(
      host: host,
      name: 'Dinner',
      currency: 'EUR',
      creatorKey: 'A' * 43,
      billKey: key,
    );
    billId = create['id'] as String;
    server.blobs.add(await SplitsSealing().seal(create, key));
    for (var i = 0; i < 9; i++) {
      server.blobs.add(await sealedJoin('p$i'));
    }
  });

  test(
    'a channel of several pages is read whole, and its tail after that',
    () async {
      final cursors = SyncCursors();
      final (_, sync) = await device(cursors: cursors);
      final first = await sync.pull(billId);
      expect(server.asked, [0, 3, 6, 9]);
      expect(first.entries, hasLength(10));
      expect(first.channel, server.blobs.toSet());
      for (var i = 0; i < 5; i++) {
        server.blobs.add(await sealedJoin('q$i'));
      }
      server.asked.clear();
      final second = await sync.pull(billId);
      expect(server.asked, [9, 12], reason: 'from the last blob read');
      expect(second.entries, hasLength(15));
      expect(second.channel, hasLength(5));
      expect(cursors.countOf(billId), 15);
    },
  );

  test('blobs that do not open are counted and not kept', () async {
    final genuine = [...server.blobs];
    server.answer = (from) => {
      'blobs': from == 0
          ? genuine
          : [for (var i = 0; i < 50; i++) 'AQ${'Z' * (100 + i)}'],
      if (from < 1000) 'next': from == 0 ? genuine.length : from + 50,
    };
    final (_, sync) = await device(cursors: SyncCursors());
    final pulled = await sync.pull(billId);
    expect(pulled.entries, hasLength(10));
    expect(pulled.channel, genuine.toSet());
    expect(pulled.unopenable, (server.asked.length - 1) * 50);
  });

  test(
    'a blob of the bill answered again on every page is kept once',
    () async {
      final genuine = [...server.blobs];
      server.answer = (from) => {
        'blobs': genuine,
        if (from < 1000) 'next': from + genuine.length,
      };
      final (store, sync) = await device();
      final pulled = await sync.pull(billId);
      expect(server.asked.length, greaterThan(100));
      expect(pulled.channel, genuine.toSet());
      expect(pulled.unopenable, 0);
      expect(sealing.opened, 10);
      expect(await store.read(billId), hasLength(10));
    },
  );

  test(
    'a channel begun again is noticed on its first page, then read whole',
    () async {
      final (_, sync) = await device(cursors: SyncCursors());
      await sync.pull(billId);
      final again = [for (var i = 0; i < 16; i++) await sealedJoin('r$i')];
      server.blobs
        ..clear()
        ..addAll(again);
      server.asked.clear();
      final pulled = await sync.pull(billId);
      expect(server.asked, [9, 0, 3, 6, 9, 12, 15]);
      expect(pulled.channel, again.toSet());
      expect(pulled.entries, hasLength(26));
    },
  );

  test('a relay that ignores the index is read as the whole channel', () async {
    server.answer = (_) => {'blobs': server.blobs};
    final cursors = SyncCursors();
    final (_, sync) = await device(cursors: cursors);
    await sync.pull(billId);
    server.blobs.add(await sealedJoin('late'));
    server.asked.clear();
    final pulled = await sync.pull(billId);
    expect(server.asked, [9]);
    expect(pulled.channel, {server.blobs.last});
    expect(pulled.entries, hasLength(11));
    expect(cursors.countOf(billId), 11);
  });

  test('a page is asked for only once the one before it is taken', () async {
    final channel = SplitsChannel.forBill(billId);
    await for (final page in server.relay.fetchPages(channel, 0)) {
      expect(page, hasLength(3));
      break;
    }
    expect(server.asked, [0]);
    expect(await server.relay.fetchFrom(channel, 4), server.blobs.sublist(4));
  });
}
