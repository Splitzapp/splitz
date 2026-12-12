import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:splitz_app/main.dart' show billsDir;
import 'package:splitz_app/src/backup_exclusion.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('app.splitz/storage.test');
  late Directory tmp;
  late List<MethodCall> calls;

  void answer(Object? Function(MethodCall c) f) {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (c) async {
      calls.add(c);
      return f(c);
    });
  }

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('backup_exclusion');
    calls = [];
  });
  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
    tmp.deleteSync(recursive: true);
  });

  test('iOS: creates the directory and asks for the exclusion with its path', () async {
    answer((_) => true);
    final path = '${tmp.path}/tor';
    expect(await excludedFromBackup(path, ios: true, channel: channel), path);
    expect(Directory(path).existsSync(), isTrue);
    expect(calls.single.method, 'excludeFromBackup');
    expect(calls.single.arguments, {'path': path});
  });

  test('iOS: a flag read back as false, null or another value is refused', () async {
    for (final a in <Object?>[false, null, 'true', 1]) {
      answer((_) => a);
      await expectLater(excludedFromBackup('${tmp.path}/tor', ios: true, channel: channel),
          throwsA(isA<http.ClientException>()), reason: '$a');
    }
  });

  test('iOS: a platform error or a missing handler is refused', () async {
    answer((_) => throw PlatformException(code: 'failed', message: 'no'));
    await expectLater(excludedFromBackup('${tmp.path}/tor', ios: true, channel: channel),
        throwsA(isA<http.ClientException>().having((e) => e.message, 'message', contains('failed'))));
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
    await expectLater(excludedFromBackup('${tmp.path}/tor', ios: true, channel: channel),
        throwsA(isA<http.ClientException>()));
  });

  test('a directory that cannot be created is refused as a failed start', () async {
    answer((_) => true);
    File('${tmp.path}/file').writeAsStringSync('x');
    for (final ios in [true, false]) {
      await expectLater(excludedFromBackup('${tmp.path}/file/tor', ios: ios, channel: channel),
          throwsA(isA<http.ClientException>()), reason: 'ios $ios');
    }
    expect(calls, isEmpty);
  });

  test('Android and others: the directory is created and the channel is not called', () async {
    answer((_) => false);
    final path = '${tmp.path}/a/tor';
    expect(await excludedFromBackup(path, ios: false, channel: channel), path);
    expect(Directory(path).existsSync(), isTrue);
    expect(calls, isEmpty);
  });

  test('iOS: the bills directory is asked out of backup with its path', () async {
    answer((_) => true);
    final dir = await billsDir(tmp.path, ios: true, channel: channel);
    expect(dir.path, '${tmp.path}/bills');
    expect(dir.existsSync(), isTrue);
    expect(calls.single.method, 'excludeFromBackup');
    expect(calls.single.arguments, {'path': '${tmp.path}/bills'});
  });

  test('iOS: a refused exclusion still gives the bills directory, so the app '
      'opens', () async {
    answer((_) => false);
    final dir = await billsDir(tmp.path, ios: true, channel: channel);
    expect(dir.path, '${tmp.path}/bills');
    expect(calls, hasLength(1));
  });

  test('Android: the bills directory is not sent to the channel', () async {
    answer((_) => true);
    final dir = await billsDir(tmp.path, ios: false, channel: channel);
    expect(dir.existsSync(), isTrue);
    expect(calls, isEmpty);
  });
}
