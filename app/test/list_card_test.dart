import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:splitz_app/ui/chrome.dart';
import 'package:splitz_app/ui/theme.dart';

/// Pumps [body] under [theme] and lets MaterialApp's theme animation end.
Future<void> _pump(WidgetTester t, ThemeData theme, Widget body) async {
  await t.pumpWidget(MaterialApp(theme: theme, home: Scaffold(body: body)));
  await t.pumpAndSettle();
}

/// The fills drawn under [finder]: every Material colour that is not
/// transparent.
List<Color> _fills(WidgetTester t, Finder finder) => [
  for (final m in t.widgetList<Material>(
    find.descendant(of: finder, matching: find.byType(Material)),
  ))
    if (m.type != MaterialType.transparency &&
        m.color != null &&
        m.color != Colors.transparent)
      m.color!,
];

BoxDecoration _card(WidgetTester t) => t
    .widget<DecoratedBox>(
      find.descendant(
        of: find.byType(ListCard),
        matching: find.byType(DecoratedBox),
      ).first,
    )
    .decoration as BoxDecoration;

void main() {
  final rows = [
    for (final n in ['Ann', 'Bob', 'Cy'])
      RowCard(key: Key('row-$n'), child: Text(n)),
  ];

  testWidgets('a list is one card in the ground colour; its rows draw none', (
    t,
  ) async {
    final theme = splitzLight();
    await _pump(t, theme, ListCard(title: 'People', children: rows));
    final card = _card(t);
    expect(card.color, theme.colorScheme.surfaceContainerLowest);
    expect(card.borderRadius, const BorderRadius.all(Radius.circular(24)));
    expect(find.text('People'), findsOneWidget);
    for (final n in ['Ann', 'Bob', 'Cy']) {
      expect(_fills(t, find.byKey(Key('row-$n'))), isEmpty, reason: n);
    }
  });

  testWidgets('a row outside a list keeps its own card', (t) async {
    final theme = splitzLight();
    await _pump(t, theme, const RowCard(key: Key('alone'), child: Text('x')));
    expect(_fills(t, find.byKey(const Key('alone'))), [
      theme.colorScheme.surfaceContainerLowest,
    ]);
  });

  testWidgets('a warning row inside a list keeps its warning fill', (t) async {
    const warn = Color(0xFFF6ECF9);
    await _pump(
      t,
      splitzLight(),
      const ListCard(
        children: [
          RowCard(key: Key('warn'), color: warn, child: Text('x')),
        ],
      ),
    );
    expect(_fills(t, find.byKey(const Key('warn'))), [warn]);
  });

  testWidgets('the shadow is drawn in light mode only', (t) async {
    await _pump(t, splitzLight(), ListCard(children: [rows.first]));
    expect(_card(t).boxShadow, hasLength(4));
    await _pump(t, splitzDark(), ListCard(children: [rows.first]));
    expect(_card(t).boxShadow, isNull);
    expect(_card(t).color, splitzDark().colorScheme.surfaceContainerLowest);
  });
}
