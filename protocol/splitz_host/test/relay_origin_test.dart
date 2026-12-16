/// Any relay at `SPLITZ_RELAY_ORIGIN`, held to what `tools/relay/server.py`
/// answers and to §15.5.
///
/// Skipped when the variable is unset. `tools/relay/cloudflare/test.sh` runs
/// it against the Python relay and against the Worker, so the hosted relay is
/// held to the same answers as the one every other lane uses.
@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';

import 'package:splitz_core/splitz_core.dart' show channelFor;
import 'package:splitz_host/splitz_host.dart';
import 'package:test/test.dart';

import 'http_relay_test.dart' show ioClient;

void main() {
  final origin = Platform.environment['SPLITZ_RELAY_ORIGIN'];
  final skip = origin == null ? 'set SPLITZ_RELAY_ORIGIN to a relay' : null;
  // Unique per run: a hosted relay keeps what earlier runs pushed.
  final run = DateTime.now().microsecondsSinceEpoch.toString();

  HttpSplitsRelay relay() {
    final io = ioClient();
    return HttpSplitsRelay(
      origin: Uri.parse(origin!),
      post: io.post,
      get: io.get,
    );
  }

  Future<(int, Map<String, dynamic>)> raw(
    String method,
    String path, [
    String? body,
  ]) async {
    final client = HttpClient();
    try {
      final request = await client.openUrl(method, Uri.parse('$origin$path'));
      if (body != null) {
        request.headers.contentType = ContentType.json;
        request.write(body);
      }
      final response = await request.close();
      final text = await response.transform(utf8.decoder).join();
      return (response.statusCode, jsonDecode(text) as Map<String, dynamic>);
    } finally {
      client.close(force: true);
    }
  }

  /// [tag] padded with `_` to [length] characters, at least the shortest
  /// blob a relay takes (§15.5).
  String blob(String tag, [int length = HttpSplitsRelay.minBlobChars]) =>
      tag.padRight(length, '_');
  final a = blob('a'), b = blob('b');

  test('keeps §15.5', () async {
    expect(await checkSplitsRelay(relay(), runId: run), isEmpty);
  }, skip: skip);

  test('answers a push and a fetch as server.py does', () async {
    final channel = channelForRun(run, 'answers');
    // Two blobs are two units: one bit over the base. The channel differs
    // every run, so the first stamp at the base holds that bit by chance in
    // half of them, and is sent only when it does not.
    final short = await relayWorkStamp(channel, [a, b], relayWorkBase);
    if (!relayWorkHolds(channel, [a, b], short, relayWorkBase + 1)) {
      expect(
        (await raw(
          'POST',
          '/c/$channel',
          jsonEncode({
            'blobs': [a, b],
            'work': short,
          }),
        )).$1,
        428,
      );
    }
    final work = await relayWorkStamp(channel, [a, b], relayWorkBase + 1);
    final (pushed, ok) = await raw(
      'POST',
      '/c/$channel',
      jsonEncode({
        'blobs': [a, b],
        'work': work,
      }),
    );
    expect(pushed, 200);
    expect(ok, {'ok': true});
    final (fetched, held) = await raw('GET', '/c/$channel');
    expect(fetched, 200);
    expect(held, {
      'blobs': [a, b],
    });
  }, skip: skip);

  test('answers a page from where it is asked to start', () async {
    final channel = channelForRun(run, 'from');
    final work = await relayWorkStamp(channel, [a, b], relayWorkBase + 1);
    await raw(
      'POST',
      '/c/$channel',
      jsonEncode({
        'blobs': [a, b],
        'work': work,
      }),
    );
    expect((await raw('GET', '/c/$channel?from=1')).$2, {
      'blobs': [b],
    });
    expect((await raw('GET', '/c/$channel?from=9')).$2, {'blobs': <String>[]});
    for (final from in ['x', '-1', '', '1&from=2', '1' * 21]) {
      final (status, refused) = await raw('GET', '/c/$channel?from=$from');
      expect(status, 400, reason: 'from=$from');
      expect(refused, {'error': 'not a page'}, reason: 'from=$from');
    }
  }, skip: skip);

  // Set by tools/relay/cloudflare/test.sh, which starts both local relays
  // with 128-byte pages; a relay of unknown page size skips it.
  final pageBytes = Platform.environment['SPLITZ_RELAY_PAGE_BYTES'];
  test(
    'breaks a channel into 128-byte pages and a fetch reads them all',
    () async {
      final channel = channelForRun(run, 'pages');
      final blobs = [
        blob('a'),
        blob('b', 67),
        blob('c', 56),
        blob('d', 67),
        blob('e'),
      ];
      final chars = blobs.fold<int>(0, (n, b) => n + b.length);
      final work = await relayWorkStamp(
        channel,
        blobs,
        relayWorkBits(chars, blobs.length),
      );
      await raw(
        'POST',
        '/c/$channel',
        jsonEncode({'blobs': blobs, 'work': work}),
      );
      // Each blob costs its characters plus 3: 58, 70, 59, 70 and 58. The
      // first and third pages are exactly 128; the second is one blob, as a
      // second would make it 129.
      expect((await raw('GET', '/c/$channel?from=0')).$2, {
        'blobs': blobs.sublist(0, 2),
        'next': 2,
      });
      expect((await raw('GET', '/c/$channel?from=2')).$2, {
        'blobs': [blobs[2]],
        'next': 3,
      });
      expect((await raw('GET', '/c/$channel?from=3')).$2, {
        'blobs': blobs.sublist(3),
      });
      expect((await raw('GET', '/c/$channel?from=4')).$2, {
        'blobs': [blobs[4]],
      });
      // Without `from`, every blob in one answer.
      expect((await raw('GET', '/c/$channel')).$2, {'blobs': blobs});
      expect(await relay().fetch(channel), blobs);
    },
    skip: skip ?? (pageBytes == '128' ? null : 'needs 128-byte pages'),
  );

  test('keeps arrival order and drops repeats across many pushes', () async {
    final channel = channelForRun(run, 'rounds');
    String numbered(int i) => blob('b${i.toString().padLeft(11, '0')}');
    // Each round repeats two blobs from earlier rounds, the first round's
    // among them, and adds four; test.sh's Worker keeps 150-character
    // segments, so the 55-character blobs span several.
    final held = <String>[];
    for (var round = 0; round < 4; round++) {
      final fresh = [for (var i = 0; i < 4; i++) numbered(4 * round + i)];
      final push = [
        if (round > 0) ...[held.first, held.last],
        ...fresh,
        if (round > 0) held[held.length ~/ 2],
      ];
      final chars = push.fold<int>(0, (n, b) => n + b.length);
      final work = await relayWorkStamp(
        channel,
        push,
        relayWorkBits(chars, push.length),
      );
      final (status, ok) = await raw(
        'POST',
        '/c/$channel',
        jsonEncode({'blobs': push, 'work': work}),
      );
      expect(status, 200, reason: 'round $round');
      expect(ok, {'ok': true}, reason: 'round $round');
      held.addAll(fresh);
    }
    expect((await raw('GET', '/c/$channel')).$2, {'blobs': held});
    expect(await relay().fetch(channel), held);
    for (var from = 0; from <= held.length + 1; from++) {
      final page = (await raw('GET', '/c/$channel?from=$from')).$2 as Map;
      final blobs = (page['blobs'] as List).cast<String>();
      expect(
        blobs,
        from < held.length ? isNotEmpty : isEmpty,
        reason: 'from=$from',
      );
      expect(
        blobs,
        held.sublist(
          from.clamp(0, held.length),
          (from + blobs.length).clamp(0, held.length),
        ),
        reason: 'from=$from',
      );
      final next = page['next'];
      if (from + blobs.length < held.length) {
        expect(next, from + blobs.length, reason: 'from=$from');
      } else {
        expect(page.containsKey('next'), isFalse, reason: 'from=$from');
      }
    }
  }, skip: skip);

  test('refuses what server.py refuses, with the same status', () async {
    final channel = channelForRun(run, 'refusals');
    expect((await raw('GET', '/c/not-a-digest')).$1, 404);
    expect((await raw('POST', '/c/$channel', '{"blobs": 7}')).$1, 400);
    expect((await raw('POST', '/c/$channel', 'not json')).$1, 400);
    // §15.5: a push with no work, or a stamp that is not a nonce.
    final (status, asked) = await raw(
      'POST',
      '/c/$channel',
      jsonEncode({
        'blobs': [a],
      }),
    );
    expect(status, 428);
    expect(asked, {'error': 'a push carries work', 'work': 16});
    expect(
      (await raw(
        'POST',
        '/c/$channel',
        jsonEncode({
          'blobs': [a],
          'work': '1a',
        }),
      )).$1,
      400,
    );
    // A blob shorter than the shortest frame, alone or beside one that is
    // not, is not a push, whatever its work.
    final short = 'x' * (HttpSplitsRelay.minBlobChars - 1);
    for (final blobs in [
      [short],
      [a, short],
    ]) {
      final work = await relayWorkStamp(channel, blobs, relayWorkBase + 1);
      final (status, refused) = await raw(
        'POST',
        '/c/$channel',
        jsonEncode({'blobs': blobs, 'work': work}),
      );
      expect(status, 400, reason: '$blobs');
      expect(refused, {'error': 'not a push'}, reason: '$blobs');
    }
    final over = 'x' * (64 * 1024 + 1);
    expect(
      (await raw(
        'POST',
        '/c/$channel',
        jsonEncode({
          'blobs': [over],
        }),
      )).$1,
      413,
    );
    // A refused push stores nothing.
    expect((await raw('GET', '/c/$channel')).$2, {'blobs': <String>[]});
  }, skip: skip);
}

/// A channel no bill has, for [run] and [name].
String channelForRun(String run, String name) =>
    channelFor('splitz-relay-origin-$run-$name');
