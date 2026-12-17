// showOnScreen (integration_test/pair_settle_test.dart) reaches a target the
// list has not built, above its viewport as well as below it.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../integration_test/pair_settle_test.dart' show showOnScreen;

Widget list(ScrollController c) => MaterialApp(
      home: Scaffold(
        body: ListView(controller: c, children: [
          const TextField(key: Key('top')),
          for (var i = 0; i < 80; i++) SizedBox(height: 60, child: Text('row $i')),
          const TextField(key: Key('bottom')),
        ]),
      ),
    );

void main() {
  testWidgets('a target above the viewport, not built', (t) async {
    final c = ScrollController();
    await t.pumpWidget(list(c));
    c.jumpTo(c.position.maxScrollExtent);
    await t.pumpAndSettle();
    expect(find.byKey(const Key('top')), findsNothing);
    await showOnScreen(t, find.byKey(const Key('top')));
    expect(find.byKey(const Key('top')).hitTestable(), findsOneWidget);
  });
  testWidgets('a target below the viewport, not built', (t) async {
    final c = ScrollController();
    await t.pumpWidget(list(c));
    expect(find.byKey(const Key('bottom')), findsNothing);
    await showOnScreen(t, find.byKey(const Key('bottom')));
    expect(find.byKey(const Key('bottom')).hitTestable(), findsOneWidget);
  });
}
