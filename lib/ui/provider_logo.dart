import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import '../models/usage_provider.dart';

/// Draws [provider]'s mark, monochrome, filling the square [box]: a
/// spark of eight rays for Claude, a hexagon around a ring for Codex. Simple
/// strokes so it still reads at the 9 pt it gets in the menu bar.
void paintProviderLogo(
    Canvas canvas, UsageProvider provider, Rect box, Color color) {
  final c = box.center;
  final r = box.shortestSide / 2;
  final stroke = Paint()
    ..style = PaintingStyle.stroke
    ..strokeCap = StrokeCap.round
    ..strokeJoin = StrokeJoin.round
    ..color = color;
  switch (provider) {
    case UsageProvider.claude:
      stroke.strokeWidth = r * 0.27;
      final reach = r * 0.87;
      for (var i = 0; i < 8; i++) {
        final a = i * math.pi / 4;
        final d = Offset(math.cos(a), math.sin(a)) * reach;
        canvas.drawLine(c, c + d, stroke);
      }
    case UsageProvider.codex:
      stroke.strokeWidth = r * 0.24;
      final hex = r * 0.84;
      final path = Path();
      for (var i = 0; i < 6; i++) {
        final a = -math.pi / 2 + i * math.pi / 3;
        final p = c + Offset(math.cos(a), math.sin(a)) * hex;
        i == 0 ? path.moveTo(p.dx, p.dy) : path.lineTo(p.dx, p.dy);
      }
      path.close();
      canvas.drawPath(path, stroke);
      canvas.drawCircle(c, r * 0.3, stroke..strokeWidth = r * 0.21);
  }
}

/// [paintProviderLogo] as a widget, for the popover.
class ProviderLogo extends StatelessWidget {
  const ProviderLogo({
    super.key,
    required this.provider,
    required this.color,
    this.size = 12,
  });

  final UsageProvider provider;
  final Color color;
  final double size;

  @override
  Widget build(BuildContext context) => CustomPaint(
        size: Size.square(size),
        painter: _LogoPainter(provider, color),
      );
}

class _LogoPainter extends CustomPainter {
  _LogoPainter(this.provider, this.color);
  final UsageProvider provider;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) =>
      paintProviderLogo(canvas, provider, Offset.zero & size, color);

  @override
  bool shouldRepaint(_LogoPainter old) =>
      old.provider != provider || old.color != color;
}
