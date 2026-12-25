// The testnet build: which defines make one, what it checks addresses
// against, and the mark on every screen.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:splitz_app/main.dart';
import 'package:splitz_app/src/build_network.dart';
import 'package:splitz_app/src/ffi/zeconnect_ffi.dart' show Network;

void main() {
  test('only test makes a testnet build; a misspelt network stops the app', () {
    expect(isTestnetBuild(''), isFalse);
    expect(isTestnetBuild('main'), isFalse);
    expect(isTestnetBuild('test'), isTrue);
    for (final bad in ['testnet', 'Test', ' test', 'mainnet', 'regtest']) {
      expect(() => isTestnetBuild(bad), throwsStateError, reason: bad);
    }
    expect(testnetBuild, isFalse, reason: 'no define in tests');
  });

  test('addresses are checked on mainnet in an ordinary release build only', () {
    expect(payNetwork(debug: false, testnet: false), Network.main);
    expect(payNetwork(debug: false, testnet: true), Network.test);
    expect(payNetwork(debug: true, testnet: false), Network.test);
    expect(payNetwork(debug: true, testnet: true), Network.test);
  });

  testWidgets('the mark is over a dialog as well as the screen', (t) async {
    await t.pumpWidget(MaterialApp(
      debugShowCheckedModeBanner: false,
      builder: testnetMark,
      home: Builder(
        builder: (c) => TextButton(
          onPressed: () => showDialog<void>(
              context: c, builder: (_) => const AlertDialog(content: Text('dialog'))),
          child: const Text('open'),
        ),
      ),
    ));
    await t.tap(find.text('open'));
    await t.pumpAndSettle();
    final mark = find.byWidgetPredicate((w) => w is Banner && w.message == 'TESTNET');
    expect(mark, findsOneWidget);
    expect(find.descendant(of: mark, matching: find.text('dialog')), findsOneWidget);
  });
}
