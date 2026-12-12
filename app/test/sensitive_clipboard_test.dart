// A copy goes through the platform's sensitive clipboard when it answers,
// and is a plain copy only on a platform with no handler.
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:splitz_app/src/sensitive_clipboard.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final platformCalls = <MethodCall>[];

  setUp(() {
    platformCalls.clear();
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      platformCalls.add(call);
      return null;
    });
  });
  tearDown(() {
    messenger.setMockMethodCallHandler(clipboardChannel, null);
    messenger.setMockMethodCallHandler(SystemChannels.platform, null);
  });

  test('a copy is handed to the sensitive clipboard with its expiry, and not '
      'also copied plainly', () async {
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(clipboardChannel, (call) async {
      calls.add(call);
      return null;
    });
    await copySensitive('splitz:invite-code');
    expect(calls.single.method, 'copySensitive');
    expect(calls.single.arguments, {'text': 'splitz:invite-code', 'seconds': copyExpirySeconds});
    expect(platformCalls.where((c) => c.method == 'Clipboard.setData'), isEmpty);
  });

  test('with no handler for the channel the copy is plain', () async {
    await copySensitive('u1address');
    final set = platformCalls.where((c) => c.method == 'Clipboard.setData').single;
    expect((set.arguments as Map)['text'], 'u1address');
  });

  test('a handler that fails is not answered with a plain copy', () async {
    messenger.setMockMethodCallHandler(clipboardChannel, (call) async {
      throw PlatformException(code: 'bad_args');
    });
    await expectLater(copySensitive('x'), throwsA(isA<PlatformException>()));
    expect(platformCalls.where((c) => c.method == 'Clipboard.setData'), isEmpty);
  });

  test('the expiry is positive, as the iOS handler requires', () {
    expect(copyExpirySeconds, greaterThan(0));
  });

  test('nothing under lib copies plainly but the fallback', () {
    final plain = <String>[];
    var files = 0;
    for (final f in Directory('lib').listSync(recursive: true).whereType<File>()) {
      if (!f.path.endsWith('.dart')) continue;
      files++;
      if (f.path.endsWith('sensitive_clipboard.dart')) continue;
      if (f.readAsStringSync().contains('Clipboard.setData')) plain.add(f.path);
    }
    expect(files, greaterThan(10), reason: 'the scan reached no source');
    expect(plain, isEmpty);
  });
}
