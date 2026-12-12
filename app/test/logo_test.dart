import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:splitz_app/ui/logo.dart';
import 'package:splitz_app/ui/logo_outline.dart';

void main() {
  for (final b in Brightness.values) {
    testWidgets('logo $b: outline-sized, ink only', (t) async {
      final key = GlobalKey();
      await t.pumpWidget(
        MaterialApp(
          theme: ThemeData(brightness: b),
          home: Center(
            child: RepaintBoundary(key: key, child: const SplitzLogo(size: 60)),
          ),
        ),
      );
      final s = t.getSize(find.byType(SplitzLogo));
      expect(s.height, closeTo(60, 0.01));
      expect(s.width, closeTo(logoOutlineWidth * 60 / logoOutlineHeight, 0.01));
      final img = await t.runAsync(() async {
        final r =
            key.currentContext!.findRenderObject() as RenderRepaintBoundary;
        final i = await r.toImage();
        return (await i.toByteData(format: ui.ImageByteFormat.rawRgba))!;
      });
      final colors = <int>{};
      for (var k = 0; k < img!.lengthInBytes; k += 4) {
        if (img.getUint8(k + 3) == 255) colors.add(img.getUint32(k));
      }
      // the old shadow colour 0x3A3A3A never appears fully opaque
      expect(colors.contains(0x3A3A3AFF), isFalse);
      expect(colors, isNotEmpty);
      // the letters in the theme's ink
      final ink = b == Brightness.dark
          ? SplitzLogo.darkInk
          : SplitzLogo.lightInk;
      expect(
        colors.contains((ink.toARGB32() << 8 | 0xFF) & 0xFFFFFFFF),
        isTrue,
      );
      // the z in the gradient: gold pixels, between its two ends, only in
      // the z's columns
      bool gold(int c) {
        final r = c >> 24 & 0xFF, g = c >> 16 & 0xFF, bl = c >> 8 & 0xFF;
        return r >= 0xE8 && g >= 0x89 && g <= 0xC9 && bl >= 0x2C && bl <= 0x48;
      }

      final w = img.lengthInBytes ~/ 4 ~/ s.height.round();
      final zLeft = logoOutlineZ
          .expand((p) => [for (var k = 0; k < p.length; k += 2) p[k]])
          .reduce((a, v) => a < v ? a : v);
      var goldInZ = 0, goldElsewhere = 0;
      for (var k = 0; k < img.lengthInBytes; k += 4) {
        final c = img.getUint32(k);
        if (c & 0xFF != 255 || !gold(c)) continue;
        final x = (k ~/ 4) % w;
        if (x >= zLeft * 60 / logoOutlineHeight - 1) {
          goldInZ++;
        } else {
          goldElsewhere++;
        }
      }
      expect(goldInZ, greaterThan(20));
      expect(goldElsewhere, 0);
    });
  }
}
