// Tor on the device: splitz_native loads, Arti bootstraps into the app
// support directory, and an https request through TorRoute leaves from a
// Tor exit. Needs the network. Run per device:
//   flutter test integration_test/tor_device_test.dart -d <device> \
//     --dart-define=SPLITZ_KEYS_HASH=<the mailbox's keys_hash>
//
// In a profile build it also requires the release native library
// (PROFILE=release, for the ABI the device loads), as the app does at start.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:splitz_app/main.dart' show requireReleaseLibrary, torDataDir;
import 'package:splitz_app/src/backup_exclusion.dart' show storageChannel;
import 'package:splitz_app/src/connect/native.dart';
import 'package:splitz_app/src/ffi/zeconnect_ffi.dart' show buildInfo;
import 'package:splitz_app/src/ffi/splitz_native.dart' show TorStatus, torStatus;
import 'package:splitz_app/src/retry.dart';
import 'package:splitz_app/src/tor_route.dart';

/// Two bootstrap attempts (`BOOTSTRAP_TIMEOUT`, 180 s each, native/src/tor.rs),
/// the retry delay between them ([TorRoute.readyHolding], 5 s) and one
/// request (`REQUEST_TIMEOUT`, 60 s): 2 * 180 + 5 + 60 = 425 s.
const _twoBootstrapsAndARequest = 2 * 180 + 5 + 60;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadConnectLibrary);

  testWidgets('a build that is not a debug build runs the release library',
      (t) async {
    final info = buildInfo();
    // ignore: avoid_print
    print('build debug=$kDebugMode devRelay=${info.devRelay} '
        'debugAssertions=${info.debugAssertions}');
    requireReleaseLibrary(debug: kDebugMode, info: info);
  });

  testWidgets('the Tor directory is excluded from backup', (t) async {
    await t.runAsync(() async {
      final dir = await torDataDir();
      // ignore: avoid_print
      print('tor data dir $dir');
      expect(dir, endsWith('/tor'));
      // Read back from the platform, which sets nothing: on iOS the
      // directory's isExcludedFromBackup, on Android the app's backup flag.
      Future<bool?> excluded(String path) =>
          storageChannel.invokeMethod<bool>('backupExcluded', {'path': path});
      expect(await excluded(dir), isTrue);
      if (Platform.isIOS) {
        // The query can answer false: a directory nobody excluded.
        final plain = Directory('${File(dir).parent.path}/not-excluded-probe');
        await plain.create();
        try {
          expect(await excluded(plain.path), isFalse);
        } finally {
          await plain.delete();
        }
      }
    });
  });

  testWidgets('a request over TorRoute leaves from a Tor exit', (t) async {
    await t.runAsync(() async {
      final route = TorRoute(dataDir: torDataDir);
      final started = DateTime.now();
      await route.readyHolding();
      final bootstrap = DateTime.now().difference(started);
      expect(torStatus(), TorStatus.ready);
      final r = await route.get(Uri.parse('https://check.torproject.org/api/ip'));
      expect(r.statusCode, 200);
      final j = jsonDecode(r.body) as Map<String, dynamic>;
      // ignore: avoid_print
      print('tor bootstrap ${bootstrap.inMilliseconds} ms; answer ${r.body}');
      expect(j['IsTor'], isTrue);
      // a refused request is not sent
      await expectLater(route.get(Uri.parse('http://check.torproject.org/')), throwsArgumentError);
    });
  }, timeout: const Timeout(Duration(seconds: _twoBootstrapsAndARequest)));

  testWidgets('named circuits are separate: three of them leave from more than one exit', (t) async {
    await t.runAsync(() async {
      final route = TorRoute(dataDir: torDataDir);
      await route.readyHolding();
      final exits = <String>{};
      for (final c in ['/c/one', '/c/two', '/c/three']) {
        // retried as the app retries its requests (an exit can reset a stream)
        final r = await callRetrying(() => route.isolated(c).get(Uri.parse('https://check.torproject.org/api/ip')));
        final j = jsonDecode(r.body) as Map<String, dynamic>;
        expect(j['IsTor'], isTrue, reason: c);
        exits.add(j['IP'] as String);
      }
      // ignore: avoid_print
      print('circuit exits $exits');
      // one exit for all three would need three independent picks of the
      // same exit among the network's many
      expect(exits.length, greaterThan(1));
    });
  }, timeout: const Timeout(Duration(seconds: _twoBootstrapsAndARequest)));
}
