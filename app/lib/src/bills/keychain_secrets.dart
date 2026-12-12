/// splitz_host's [SecretStore] over the platform keychain.
library;

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:splitz_host/splitz_host.dart';

/// Keychain (iOS, this device only: never in a backup or iCloud Keychain) /
/// Keystore-wrapped storage (Android). Holds the identity seed and the key
/// bills are encrypted under at rest.
class KeychainSecrets implements SecretStore {
  KeychainSecrets([FlutterSecureStorage? storage])
    : _s =
          storage ??
          const FlutterSecureStorage(
            iOptions: IOSOptions(
              accessibility: KeychainAccessibility.first_unlock_this_device,
            ),
            // The plugin's default deletes every item and answers the read
            // with a placeholder on any failure (11.2.0
            // FlutterSecureStoragePlugin.java, shouldDeleteOnFailure); a
            // failed read is reported instead, and the key stays.
            aOptions: AndroidOptions(resetOnError: false),
          );
  final FlutterSecureStorage _s;

  @override
  Future<String?> read(String key) => _s.read(key: key);
  @override
  Future<void> write(String key, String value) =>
      _s.write(key: key, value: value);
  @override
  Future<void> delete(String key) => _s.delete(key: key);

  /// Deletes every item the app holds under the plugin's default service:
  /// this store's and `SecureSessionStore`'s.
  Future<void> deleteAll() => _s.deleteAll();
}
