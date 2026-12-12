// On a simulator or emulator: the platform keychain (iOS) or Keystore-backed
// storage (Android) is cleared by clearKeychainLeftBehind on an empty support
// directory, covering KeychainSecrets' items and SecureSessionStore's, and is
// left alone when the directory holds an entry.
//
//   flutter test integration_test/left_behind_test.dart -d <device>
import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:splitz_app/src/bills/keychain_secrets.dart';
import 'package:splitz_app/src/bills/left_behind.dart';

// SecureSessionStore's storage and key (controller.dart), read raw so the
// item's presence is seen without decoding a session.
const sessionStorage = FlutterSecureStorage(
  iOptions: IOSOptions(accessibility: KeychainAccessibility.first_unlock_this_device),
  aOptions: AndroidOptions(resetOnError: false),
);
const sessionKey = 'zeconnect.session.v1';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  Future<void> leaveItems(KeychainSecrets k) async {
    await k.write('splitz-app', 'seed from the last install');
    await sessionStorage.write(key: sessionKey, value: 'session from the last install');
  }

  testWidgets('an empty support directory: every item is deleted', (t) async {
    final k = KeychainSecrets();
    await leaveItems(k);
    final support = await Directory.systemTemp.createTemp('left_behind');
    expect(await clearKeychainLeftBehind(support, k.deleteAll), isTrue);
    expect(await k.read('splitz-app'), isNull);
    expect(await sessionStorage.read(key: sessionKey), isNull);
    expect(File('${support.path}/$installedMarker').existsSync(), isTrue);
    await support.delete(recursive: true);
  });

  testWidgets('a support directory with bills: every item stays', (t) async {
    final k = KeychainSecrets();
    await leaveItems(k);
    final support = await Directory.systemTemp.createTemp('left_behind');
    File('${support.path}/bills/abc')
      ..createSync(recursive: true)
      ..writeAsStringSync('sealed');
    expect(await clearKeychainLeftBehind(support, k.deleteAll), isFalse);
    expect(await k.read('splitz-app'), 'seed from the last install');
    expect(await sessionStorage.read(key: sessionKey), 'session from the last install');
    await k.deleteAll();
    await support.delete(recursive: true);
  });
}
