/// The Splitz wordmark: a brush-lettered "Splitz" whose z carries a short
/// bar above and below, after the Zcash Z. Drawn from the outline in
/// `logo_outline.dart`: the letters in the theme's ink, the z in the brand
/// gradient in either theme.
library;

import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import 'logo_outline.dart';

class SplitzLogo extends StatelessWidget {
  const SplitzLogo({super.key, this.size = 40});

  /// Height of the lettering's ink, logical pixels.
  final double size;

  /// Ink colour on light backgrounds.
  static const lightInk = Color(0xFF2E3232);

  /// Ink colour on dark backgrounds.
  static const darkInk = Color(0xFFFFFFFF);

  /// The z's gradient, top of its ink to bottom.
  static const zTop = Color(0xFFF7C948);
  static const zBottom = Color(0xFFE8892C);

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final scale = size / logoOutlineHeight;
    return Semantics(
      label: 'Splitz',
      excludeSemantics: true,
      child: CustomPaint(
        size: Size(logoOutlineWidth * scale, logoOutlineHeight * scale),
        painter: _WordmarkPainter(scale: scale, ink: dark ? darkInk : lightInk),
      ),
    );
  }
}

class _WordmarkPainter extends CustomPainter {
  _WordmarkPainter({required this.scale, required this.ink});

  final double scale;
  final Color ink;

  /// [polys] as one path in outline units.
  static ui.Path _path(List<List<double>> polys) {
    final path = ui.Path()..fillType = ui.PathFillType.nonZero;
    for (final poly in polys) {
      path.moveTo(poly[0], poly[1]);
      for (var k = 2; k < poly.length; k += 2) {
        path.lineTo(poly[k], poly[k + 1]);
      }
      path.close();
    }
    return path;
  }

  static final ui.Path _letters = _path(logoOutline);
  static final ui.Path _z = _path(logoOutlineZ);

  /// The z's fill: [SplitzLogo.zTop] at the top of its ink, [SplitzLogo.zBottom]
  /// at the bottom.
  static final Paint _zPaint = () {
    final box = _z.getBounds();
    return Paint()
      ..shader = ui.Gradient.linear(box.topCenter, box.bottomCenter, const [
        SplitzLogo.zTop,
        SplitzLogo.zBottom,
      ]);
  }();

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.scale(scale);
    canvas.drawPath(_letters, Paint()..color = ink);
    canvas.drawPath(_z, _zPaint);
    canvas.restore();
  }

  @override
  bool shouldRepaint(_WordmarkPainter old) =>
      old.scale != scale || old.ink != ink;
}
