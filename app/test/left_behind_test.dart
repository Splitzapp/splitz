// clearKeychainLeftBehind: keychain items an earlier install left are
// deleted on a fresh install's first start, and never on an install that
// holds files.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:splitz_app/src/bills/left_behind.dart';
import 'package:splitz_host/splitz_host.dart';

void main() {
  late Directory root;
  late InMemorySecretStore keychain;
  late int wipes;

  Future<void> deleteAll() async {
    wipes++;
    keychain = InMemorySecretStore();
  }

  setUp(() async {
    root = await Directory.systemTemp.createTemp('left_behind');
    keychain = InMemorySecretStore();
    await keychain.write('splitz-app', 'seed from the last install');
    wipes = 0;
  });
  tearDown(() => root.delete(recursive: true));

  test('an empty support directory is a fresh install: the keychain is cleared, the marker written', () async {
    final support = Directory('${root.path}/support')..createSync();
    expect(await clearKeychainLeftBehind(support, deleteAll), isTrue);
    expect(wipes, 1);
    expect(await keychain.read('splitz-app'), isNull);
    expect(File('${support.path}/$installedMarker').existsSync(), isTrue);
  });

  test('an absent support directory is a fresh install too', () async {
    final support = Directory('${root.path}/not-yet');
    expect(await clearKeychainLeftBehind(support, deleteAll), isTrue);
    expect(wipes, 1);
    expect(File('${support.path}/$installedMarker').existsSync(), isTrue);
  });

  test('the next start keeps what this install wrote', () async {
    final support = Directory('${root.path}/support')..createSync();
    await clearKeychainLeftBehind(support, deleteAll);
    await keychain.write('splitz-app', 'this install');
    expect(await clearKeychainLeftBehind(support, deleteAll), isFalse);
    expect(wipes, 1);
    expect(await keychain.read('splitz-app'), 'this install');
  });

  test('an install from before the marker, holding bills, keeps its keys', () async {
    final support = Directory('${root.path}/support')..createSync();
    File('${support.path}/bills/abc')
      ..createSync(recursive: true)
      ..writeAsStringSync('sealed');
    expect(await clearKeychainLeftBehind(support, deleteAll), isFalse);
    expect(wipes, 0);
    expect(await keychain.read('splitz-app'), 'seed from the last install');
    expect(File('${support.path}/$installedMarker').existsSync(), isTrue);
  });

  test('any entry counts: an empty bills directory or the Tor directory alone keeps the keys', () async {
    for (final entry in ['bills', 'tor']) {
      final support = Directory('${root.path}/$entry-only');
      Directory('${support.path}/$entry').createSync(recursive: true);
      expect(await clearKeychainLeftBehind(support, deleteAll), isFalse, reason: entry);
    }
    expect(wipes, 0);
  });

  test('a failing delete leaves no marker, so the next start tries again', () async {
    final support = Directory('${root.path}/support')..createSync();
    await expectLater(clearKeychainLeftBehind(support, () async => throw StateError('keychain locked')),
        throwsStateError);
    expect(File('${support.path}/$installedMarker').existsSync(), isFalse);
    expect(await clearKeychainLeftBehind(support, deleteAll), isTrue);
    expect(wipes, 1);
  });
}
