// Light and dark: every text colour has at least 4.5:1 contrast (WCAG 2.x AA) on
// the backgrounds it is drawn on, as lib/ui/theme.dart states.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:splitz_app/ui/theme.dart';

double contrast(Color a, Color b) {
  final la = a.computeLuminance(), lb = b.computeLuminance();
  final hi = la > lb ? la : lb, lo = la > lb ? lb : la;
  return (hi + 0.05) / (lo + 0.05);
}

void main() {
  for (final (mode, t, lowest, lowestName) in [
    ('light', splitzLight(), 4.56, 'destructive on its fill'),
    ('dark', splitzDark(), 4.57, 'destructive on ground'),
  ]) {
    final s = t.colorScheme;
    final window = s.surface;
    final ground = s.surfaceContainer;
    final input = t.inputDecorationTheme;
    final outlined = t.outlinedButtonTheme.style!;
    Color? fill(WidgetStateProperty<Color?>? p) => p?.resolve(const {});

    final pairs = <String, (Color, Color)>{
      for (final (name, bg) in [('window', window), ('ground', ground)]) ...{
        'text on $name': (s.onSurface, bg),
        'secondary text on $name': (s.onSurfaceVariant, bg),
        'muted text on $name': (input.hintStyle!.color!, bg),
        'field label on $name': (input.labelStyle!.color!, bg),
        'destructive on $name': (s.error, bg),
      },
      'destructive on its fill': (s.error, s.errorContainer),
      'text on destructive fill': (s.onErrorContainer, s.errorContainer),
      'primary label on primary': (s.onPrimary, s.primary),
      'secondary label on secondary': (
        fill(outlined.foregroundColor)!,
        fill(outlined.backgroundColor)!,
      ),
    };

    for (final MapEntry(key: name, value: (fg, bg)) in pairs.entries) {
      test('$mode: $name >= 4.5:1', () {
        expect(contrast(fg, bg), greaterThanOrEqualTo(4.5),
            reason: '${contrast(fg, bg).toStringAsFixed(2)}:1');
      });
    }

    test('$mode: the lowest pair is $lowestName, $lowest:1', () {
      final values = {
        for (final MapEntry(key: n, value: (fg, bg)) in pairs.entries)
          n: contrast(fg, bg),
      };
      final low = values.entries.reduce((a, b) => a.value <= b.value ? a : b);
      expect(low.key, lowestName);
      expect(low.value, closeTo(lowest, 0.01));
    });
  }
}
