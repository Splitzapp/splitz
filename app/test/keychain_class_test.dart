// Session and bill secrets are written to the iOS keychain as this-device-only
// items, never in a backup or iCloud Keychain.
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage_platform_interface/flutter_secure_storage_platform_interface.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:splitz_app/src/bills/keychain_secrets.dart';
import 'package:splitz_app/src/connect/controller.dart';

/// Records the options of every write; holds values in memory.
class CapturingStorage extends FlutterSecureStoragePlatform
    with MockPlatformInterfaceMixin {
  final writes = <Map<String, String>>[];
  final reads = <Map<String, String>>[];
  final data = <String, String>{};
  @override
  Future<void> write(
      {required String key, required String value, required Map<String, String> options}) async {
    writes.add(options);
    data[key] = value;
  }

  @override
  Future<String?> read({required String key, required Map<String, String> options}) async {
    reads.add(options);
    return data[key];
  }
  @override
  Future<bool> containsKey({required String key, required Map<String, String> options}) async =>
      data.containsKey(key);
  @override
  Future<void> delete({required String key, required Map<String, String> options}) async =>
      data.remove(key);
  @override
  Future<Map<String, String>> readAll({required Map<String, String> options}) async =>
      Map.of(data);
  @override
  Future<void> deleteAll({required Map<String, String> options}) async => data.clear();
}

Future<T> onAndroid<T>(Future<T> Function() f) async {
  debugDefaultTargetPlatformOverride = TargetPlatform.android;
  try {
    return await f();
  } finally {
    debugDefaultTargetPlatformOverride = null;
  }
}

Future<T> onIOS<T>(Future<T> Function() f) async {
  debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
  try {
    return await f();
  } finally {
    debugDefaultTargetPlatformOverride = null;
  }
}

void main() {
  late CapturingStorage cap;
  setUp(() => FlutterSecureStoragePlatform.instance = cap = CapturingStorage());

  test('the session record is written this-device-only', () async {
    await onIOS(() => SecureSessionStore().save(StoredSession(Uint8List(4))));
    expect(cap.writes.single['accessibility'], 'first_unlock_this_device');
  });

  test('every later save of the session keeps the class', () async {
    final store = SecureSessionStore();
    await onIOS(() async {
      await store.save(StoredSession(Uint8List(4)));
      await store.save(StoredSession(Uint8List.fromList([1, 2, 3, 4])));
    });
    expect(cap.writes.map((w) => w['accessibility']), everyElement('first_unlock_this_device'));
  });

  test('the bill key store is written this-device-only', () async {
    await onIOS(() => KeychainSecrets().write('k', 'v'));
    expect(cap.writes.single['accessibility'], 'first_unlock_this_device');
  });

  test('a saved session reads back intact', () async {
    final store = SecureSessionStore();
    final bytes = Uint8List.fromList(List.generate(64, (i) => i));
    final id = newSessionId();
    await onIOS(() => store.save(StoredSession(bytes, sessionId: id)));
    final back = await onIOS(store.load);
    expect(back!.session, bytes);
    expect(back.sessionId, id);
  });

  test('Android: the bill key store never wipes its items on a failed read', () async {
    await onAndroid(() async {
      await KeychainSecrets().write('k', 'v');
      expect(await KeychainSecrets().read('k'), 'v');
    });
    expect(cap.writes.single['resetOnError'], 'false');
    expect(cap.reads.single['resetOnError'], 'false');
  });

  test('Android: the session store never wipes its items on a failed read', () async {
    final store = SecureSessionStore();
    await onAndroid(() async {
      await store.save(StoredSession(Uint8List(4)));
      await store.load();
    });
    expect(cap.writes.single['resetOnError'], 'false');
    expect(cap.reads, everyElement(containsPair('resetOnError', 'false')));
  });
}
