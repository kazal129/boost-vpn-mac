import 'dart:math';
import 'dart:ui';
import 'package:flutter/material.dart';

/// Стеклянная панель: размытие, блик и тонкая светлая кромка.
class Glass extends StatelessWidget {
  const Glass({super.key, required this.child, this.on = false});
  final Widget child;
  final bool on;
  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    double a(double d, double l) => dark ? d : l;
    return ClipRRect(
        borderRadius: BorderRadius.circular(24),
        child: BackdropFilter(
            filter: ImageFilter.blur(sigmaX: 24, sigmaY: 24),
            child: DecoratedBox(
                decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(24),
                    gradient: LinearGradient(
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                        colors: [
                          Colors.white.withOpacity(a(0.13, 0.75)),
                          Colors.white.withOpacity(a(0.04, 0.40)),
                        ]),
                    border: Border.all(
                        width: on ? 2 : 1,
                        color: on
                            ? const Color(0xFF7EA3F0)
                            : Colors.white.withOpacity(a(0.18, 0.9)))),
                child: Material(type: MaterialType.transparency, child: child))));
  }
}

/// Медленно плывущие цветные пятна под стеклом.
class Aurora extends StatefulWidget {
  const Aurora({super.key});
  @override
  State<Aurora> createState() => _AuroraState();
}

class _AuroraState extends State<Aurora> with SingleTickerProviderStateMixin {
  late final t = AnimationController(vsync: this, duration: const Duration(seconds: 24))
    ..repeat();
  @override
  void dispose() {
    t.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    return RepaintBoundary(
        child: CustomPaint(size: Size.infinite, painter: _Blobs(t, dark)));
  }
}

class _Blobs extends CustomPainter {
  _Blobs(this.t, this.dark) : super(repaint: t);
  final Animation<double> t;
  final bool dark;
  @override
  void paint(Canvas canvas, Size s) {
    canvas.drawColor(Color(dark ? 0xFF0B0E18 : 0xFFEEF1FA), BlendMode.src);
    const colors = [Color(0xFF3D6BFF), Color(0xFF9B4DFF), Color(0xFF1FC8C8)];
    for (var i = 0; i < 3; i++) {
      final p = t.value * 2 * pi + i * 2.1;
      final c = Offset(s.width * (0.5 + 0.4 * cos(p)), s.height * (0.5 + 0.38 * sin(p + i)));
      final r = s.shortestSide * 0.65;
      canvas.drawCircle(
          c,
          r,
          Paint()
            ..shader = RadialGradient(colors: [
              colors[i].withOpacity(dark ? 0.45 : 0.35),
              colors[i].withOpacity(0),
            ]).createShader(Rect.fromCircle(center: c, radius: r)));
    }
  }

  @override
  bool shouldRepaint(_Blobs old) => old.dark != dark;
}
