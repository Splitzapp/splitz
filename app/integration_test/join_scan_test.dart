// On a simulator or emulator: the join screen's Scan button opens the
// camera scanner (flutter_zxing) and closing it leaves the code field as
// it was, so the code can still be pasted. A device with no camera shows
// the scanner's own camera state; reading a real code needs a camera and
// is covered by test/join_scan_test.dart with the scan injected. The
// scanner and the field are held for a moment after `SHOT <name>` when
// built with --dart-define=SPLITZ_SHOTS=true.
//
//   flutter test integration_test/join_scan_test.dart -d <device>
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_zxing/scanner.dart' as zxing;
import 'package:integration_test/integration_test.dart';
import 'package:splitz_app/src/bills/bill_book.dart';
import 'package:splitz_app/ui/sharing.dart';
import 'package:splitz_host/splitz_host.dart';

import 'pair_settle_test.dart' show enterShown, holdShots;

Future<void> hold(WidgetTester t, String name) async {
  // ignore: avoid_print
  print('SHOT $name');
  if (!holdShots) return;
  for (var i = 0; i < 40; i++) {
    await t.pump(const Duration(milliseconds: 200));
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('Scan opens the camera scanner; closing it keeps the field', (t) async {
    final book = BillBook(storage: InMemoryBillStorage(), secrets: InMemorySecretStore());
    await book.load();
    await t.pumpWidget(MaterialApp(home: JoinBillScreen(book: book)));
    await t.pumpAndSettle();
    await enterShown(t, find.byKey(const Key('joinCode')), 'typed before');
    expect(t.widget<TextField>(find.byKey(const Key('joinCode'))).controller!.text, 'typed before');
    await t.tap(find.byKey(const Key('scanJoinCode')));
    for (var i = 0; i < 20 && find.byType(zxing.BarcodeScanner).evaluate().isEmpty; i++) {
      await t.pump(const Duration(milliseconds: 200));
    }
    expect(find.byType(zxing.BarcodeScanner), findsOneWidget);
    await hold(t, 'scanner');
    Navigator.of(t.element(find.byType(zxing.BarcodeScanner))).pop();
    for (var i = 0; i < 20 && find.byType(zxing.BarcodeScanner).evaluate().isNotEmpty; i++) {
      await t.pump(const Duration(milliseconds: 200));
    }
    expect(find.byType(zxing.BarcodeScanner), findsNothing);
    expect(t.widget<TextField>(find.byKey(const Key('joinCode'))).controller!.text, 'typed before');
    expect(find.byKey(const Key('pasteJoinCode')), findsOneWidget);
    await hold(t, 'join');
  });
}
