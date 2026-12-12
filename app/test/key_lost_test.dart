// A keychain that no longer holds the bill storage key, while sealed bills
// are stored, is refused rather than answered with a new key; the person may
// erase those bills, and they open again if the key comes back.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:splitz_app/src/bills/bill_book.dart';
import 'package:splitz_app/src/bills/sealed_storage.dart';
import 'package:splitz_app/ui/bills.dart';
import 'package:splitz_host/splitz_host.dart';

import 'bill_book_test.dart' show annOwesTwo;
import 'bill_ui_test.dart' show unpaired;
import 'fixtures.dart';

/// Sealed bills with one bill stored, the keychain they were written under,
/// and the raw store underneath.
Future<(InMemoryBillStorage, InMemorySecretStore, String)> stored() async {
  final inner = InMemoryBillStorage();
  final secrets = InMemorySecretStore();
  final (_, id) = await annOwesTwo(SealedBillStorage(inner, secrets), secrets);
  return (inner, secrets, id);
}

Future<Map<String, String?>> snapshot(InMemoryBillStorage s) async => {
  for (final k in await s.keys('')) k: await s.read(k),
};

void main() {
  test('no new key is made over stored bills', () async {
    final (inner, secrets, _) = await stored();
    final key = await secrets.read(SealedBillStorage.keyName);
    expect(key, isNotNull);
    await secrets.delete(SealedBillStorage.keyName);
    final before = await snapshot(inner);

    final book = BillBook(
      storage: SealedBillStorage(inner, secrets),
      secrets: secrets,
    );
    await expectLater(book.load(), throwsA(isA<BillStorageKeyLost>()));
    expect(book.keyLost, isTrue);
    expect(book.loaded, isFalse);
    expect(await secrets.read(SealedBillStorage.keyName), isNull);
    expect(await snapshot(inner), before);
  });

  test('every read, write and listing that finds values refuses', () async {
    final (inner, secrets, id) = await stored();
    await secrets.delete(SealedBillStorage.keyName);
    final sealed = SealedBillStorage(inner, secrets);
    final some = (await inner.keys('')).first;
    await expectLater(sealed.read(some), throwsA(isA<BillStorageKeyLost>()));
    await expectLater(
      sealed.write('bill/new', '[]'),
      throwsA(isA<BillStorageKeyLost>()),
    );
    await expectLater(sealed.keys(''), throwsA(isA<BillStorageKeyLost>()));
    // A listing that finds nothing needs no key; an absent value is absent.
    expect(await sealed.keys('nothing-here/'), isEmpty);
    expect(await secrets.read(SealedBillStorage.keyName), isNull);
    expect(id, isNotEmpty);
  });

  test('an empty store makes its key, and reopens under it', () async {
    final inner = InMemoryBillStorage();
    final secrets = InMemorySecretStore();
    final sealed = SealedBillStorage(inner, secrets);
    await sealed.write('k', 'v');
    final key = await secrets.read(SealedBillStorage.keyName);
    expect(key, isNotNull);
    expect(await SealedBillStorage(inner, secrets).read('k'), 'v');
    expect(await secrets.read(SealedBillStorage.keyName), key);
  });

  test('the bills open again when the key comes back', () async {
    final (inner, secrets, id) = await stored();
    final key = (await secrets.read(SealedBillStorage.keyName))!;
    await secrets.delete(SealedBillStorage.keyName);
    final lost = BillBook(
      storage: SealedBillStorage(inner, secrets),
      secrets: secrets,
    );
    await expectLater(lost.load(), throwsA(isA<BillStorageKeyLost>()));
    await secrets.write(SealedBillStorage.keyName, key);
    await lost.load();
    expect(lost.keyLost, isFalse);
    expect(lost.bills.map((b) => b.id), [id]);
  });

  test('erasing is refused while the key is present', () async {
    final (inner, secrets, _) = await stored();
    final book = BillBook(
      storage: SealedBillStorage(inner, secrets),
      secrets: secrets,
    );
    await book.load();
    await expectLater(book.eraseUnopenable(), throwsA(isA<BillRefusal>()));
    await expectLater(
      SealedBillStorage(inner, secrets).eraseUnopenable(),
      throwsA(isA<StateError>()),
    );
    expect(await inner.keys(''), isNotEmpty);
  });

  test('erasing on the person\'s word starts empty under a new key', () async {
    final (inner, secrets, _) = await stored();
    await secrets.delete(SealedBillStorage.keyName);
    final book = BillBook(
      storage: SealedBillStorage(inner, secrets),
      secrets: secrets,
    );
    await expectLater(book.load(), throwsA(isA<BillStorageKeyLost>()));
    await book.eraseUnopenable();
    expect(book.keyLost, isFalse);
    expect(book.loaded, isTrue);
    expect(book.bills, isEmpty);
    final id = await book.createBill(
      name: 'Again',
      myName: 'Ann',
      currency: 'USD',
      people: [('Bob', orchardUa2)],
    );
    expect(await secrets.read(SealedBillStorage.keyName), isNotNull);
    expect(book.bills.map((b) => b.id), [id]);
  });

  test('erasing deletes every erased bill\'s key and keeps the identity',
      () async {
    final inner = InMemoryBillStorage();
    final secrets = InMemorySecretStore();
    final (first, a) = await annOwesTwo(SealedBillStorage(inner, secrets), secrets);
    final b = await first.createBill(
      name: 'Lunch', myName: 'Ann', currency: 'USD', people: [('Bob', orchardUa2)]);
    final me = first.me;
    // a bill has a key once it is shared (shareBill: ensureBillKey)
    final keys = SplitsKeys(store: secrets);
    await keys.ensureBillKey(a);
    await keys.ensureBillKey(b);
    expect(await keys.readBillKey(a), isNotNull);
    expect(await keys.readBillKey(b), isNotNull);
    await secrets.delete(SealedBillStorage.keyName);
    final book = BillBook(storage: SealedBillStorage(inner, secrets), secrets: secrets);
    await expectLater(book.load(), throwsA(isA<BillStorageKeyLost>()));
    await book.eraseUnopenable();
    expect(await keys.readBillKey(a), isNull, reason: 'first bill key left');
    expect(await keys.readBillKey(b), isNull, reason: 'second bill key left');
    expect(book.me, me, reason: 'the identity is not a bill\'s and stays');
  });

  test('a stored name is a bill\'s only under the bill prefix', () {
    expect(BillStore.billIdOfName('splitz_bill_abc'), 'abc');
    expect(BillStore.billIdOfName('zeconnect_swap/abc'), isNull);
    expect(BillStore.billIdOfName('splitz_bil_abc'), isNull);
    expect(BillStore.billIdOfName(''), isNull);
  });

  testWidgets('the bills list offers the erase, and asks first', (t) async {
    final (inner, secrets, _) = (await t.runAsync(stored))!;
    await t.runAsync(() => secrets.delete(SealedBillStorage.keyName));
    final book = BillBook(
      storage: SealedBillStorage(inner, secrets),
      secrets: secrets,
    );
    await t.runAsync(() => book.load().catchError((Object _) {}));
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(body: BillsPanel(book: book, controller: unpaired())),
      ),
    );
    expect(find.byKey(const Key('eraseUnopenable')), findsOneWidget);

    await t.tap(find.byKey(const Key('eraseUnopenable')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const Key('eraseCancel')));
    await t.pumpAndSettle();
    expect((await t.runAsync(() => inner.keys('')))!, isNotEmpty);

    await t.tap(find.byKey(const Key('eraseUnopenable')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const Key('eraseConfirm')));
    for (var i = 0; i < 10; i++) {
      await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await t.pump();
    }
    expect(book.keyLost, isFalse);
    expect(find.byKey(const Key('eraseUnopenable')), findsNothing);
  });
}
