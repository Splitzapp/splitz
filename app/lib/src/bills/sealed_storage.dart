/// Bill storage encrypted at rest under a key that never leaves the device.
library;

import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:splitz_host/splitz_host.dart';

/// Wraps [BillStorage] so every stored value is XChaCha20-Poly1305
/// ciphertext. The 32-byte key lives in [SecretStore] (Keychain / Keystore,
/// this-device-only), so a copy of the files opens nowhere else. Storage key
/// names are not sealed: [FileBillStorage] writes them as file names, and
/// they carry bill ids, transaction ids and swap references; the directory
/// is kept out of device backups (`billsDir` in main.dart).
///
/// Each value is sealed with a fresh random 24-byte nonce and the storage key
/// name as associated data: a value moved under another name does not open.
/// A value that does not open raises [BillStorageUnreadable], which
/// [BillStore] and [PendingSends] treat as present-and-unreadable, never as
/// absent.
///
/// A key is created only while nothing is stored. When the keychain holds no
/// key and sealed values are stored, every read, write and listing that
/// finds values raises [BillStorageKeyLost]: a new key would leave those
/// values unopenable for good and seal new ones beside them. Only
/// [eraseUnopenable], on the person's word, starts over.
class SealedBillStorage implements BillStorage {
  SealedBillStorage(this._inner, this._secrets, {Random? random})
    : _random = random ?? Random.secure();

  final BillStorage _inner;
  final SecretStore _secrets;
  final Random _random;
  final Cipher _cipher = Xchacha20.poly1305Aead();

  /// The name the key is kept under in [SecretStore].
  static const keyName = 'splitz_app.bill_storage_key.v1';

  /// The prefix every sealed value carries: the layout version.
  static const _tag = 'v1:';

  Future<SecretKey>? _key;

  /// The key, created on first use. A failed read is not cached, so a
  /// keychain that was locked is asked again next time.
  Future<SecretKey> _loadKey() async {
    final cached = _key;
    if (cached != null) return cached;
    final fetching = _fetchKey();
    _key = fetching;
    try {
      return await fetching;
    } on Object {
      _key = null;
      rethrow;
    }
  }

  Future<SecretKey> _fetchKey() async {
    var encoded = await _secrets.read(keyName);
    if (encoded == null) {
      if ((await _inner.keys('')).isNotEmpty) throw const BillStorageKeyLost();
      final bytes = List<int>.generate(32, (_) => _random.nextInt(256));
      encoded = base64Encode(bytes);
      await _secrets.write(keyName, encoded);
    }
    final bytes = base64Decode(encoded);
    if (bytes.length != 32) {
      throw StateError('bill storage key is ${bytes.length} bytes, not 32');
    }
    return SecretKey(bytes);
  }

  @override
  Future<String?> read(String key) async {
    final stored = await _inner.read(key);
    if (stored == null) return null;
    if (!stored.startsWith(_tag)) {
      throw BillStorageUnreadable(key, 'not a sealed value');
    }
    try {
      final box = SecretBox.fromConcatenation(
        base64Decode(stored.substring(_tag.length)),
        nonceLength: _cipher.nonceLength,
        macLength: _cipher.macAlgorithm.macLength,
      );
      final clear = await _cipher.decrypt(
        box,
        secretKey: await _loadKey(),
        aad: utf8.encode(key),
      );
      return utf8.decode(clear);
    } on SecretBoxAuthenticationError catch (e) {
      throw BillStorageUnreadable(key, e);
    } on FormatException catch (e) {
      throw BillStorageUnreadable(key, e);
    } on ArgumentError catch (e) {
      // A body shorter than nonce + MAC.
      throw BillStorageUnreadable(key, e);
    }
  }

  @override
  Future<void> write(String key, String value) async {
    final nonce = Uint8List.fromList(
      List<int>.generate(_cipher.nonceLength, (_) => _random.nextInt(256)),
    );
    final box = await _cipher.encrypt(
      utf8.encode(value),
      secretKey: await _loadKey(),
      nonce: nonce,
      aad: utf8.encode(key),
    );
    await _inner.write(key, '$_tag${base64Encode(box.concatenation())}');
  }

  @override
  Future<void> delete(String key) => _inner.delete(key);

  /// The stored names under [prefix]. When any are stored, the key is
  /// fetched first, so a lost key is reported before a caller acts on a
  /// listing it cannot open.
  @override
  Future<List<String>> keys(String prefix) async {
    final names = await _inner.keys(prefix);
    if (names.isNotEmpty) await _loadKey();
    return names;
  }

  /// Deletes every stored value, which no key in the keychain opens, so the
  /// next use starts empty under a new key, and returns the names deleted.
  /// Refused with a [StateError] while the keychain holds a key: those values
  /// may still open.
  Future<List<String>> eraseUnopenable() async {
    if (await _secrets.read(keyName) != null) {
      throw StateError('the bill storage key is present');
    }
    final names = await _inner.keys('');
    for (final k in names) {
      await _inner.delete(k);
    }
    _key = null;
    return names;
  }

  @override
  Future<int> sweepUnfinishedWrites() => _inner.sweepUnfinishedWrites();
}

/// The keychain holds no bill storage key while sealed values are stored.
class BillStorageKeyLost implements Exception {
  const BillStorageKeyLost();

  @override
  String toString() =>
      'the key that opens the bills on this device is missing from the '
      'keychain';
}
