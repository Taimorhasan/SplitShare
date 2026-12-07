import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import '../app_colors.dart';

/// The glass world's background: the page colour with three soft glows
/// (pistachio, saffron, pomegranate) that the see-through cards sit on.
///
/// Painted once and cached behind a [RepaintBoundary], so scrolling never
/// repaints it — the glass look costs nothing while you scroll.
/// Every route is wrapped in one (see `AppPages`), so each screen carries
/// its own background and page transitions never show the screen below.
class GlassBackdrop extends StatelessWidget {
  final Widget child;
  const GlassBackdrop({super.key, required this.child});

  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.expand,
      children: [
        RepaintBoundary(
          child: CustomPaint(
            painter: _GlowPainter(
              base: AppColors.background,
              glows: AppColors.glows,
            ),
          ),
        ),
        child,
      ],
    );
  }
}

class _GlowPainter extends CustomPainter {
  final Color base;
  final List<Color> glows;
  _GlowPainter({required this.base, required this.glows});

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, Paint()..color = base);
    final w = size.width, h = size.height;
    // (centre x, centre y, radius) as fractions of the screen.
    const spots = [
      (0.02, 0.10, 0.80),
      (1.05, 0.42, 0.75),
      (0.15, 0.96, 0.75),
    ];
    for (var i = 0; i < spots.length && i < glows.length; i++) {
      final (x, y, r) = spots[i];
      final centre = Offset(w * x, h * y);
      final radius = w * r;
      final c = glows[i];
      canvas.drawCircle(
        centre,
        radius,
        Paint()
          ..shader = ui.Gradient.radial(
            centre,
            radius,
            [c, c.withValues(alpha: 0)],
          ),
      );
    }
  }

  @override
  bool shouldRepaint(_GlowPainter old) =>
      old.base != base || old.glows.toString() != glows.toString();
}
