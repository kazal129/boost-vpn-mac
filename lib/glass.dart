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

/// Круглая кнопка: синяя в покое, мягко-зелёная при подключении.
class PowerButton extends StatefulWidget {
  const PowerButton({super.key, required this.on, required this.busy, this.tap});
  final bool on, busy;
  final VoidCallback? tap;
  @override
  State<PowerButton> createState() => _PowerButtonState();
}

class _PowerButtonState extends State<PowerButton> with TickerProviderStateMixin {
  late final wave = AnimationController(vsync: this, duration: const Duration(seconds: 2))
    ..repeat();
  // разовая вспышка в момент включения
  late final burst = AnimationController(vsync: this, duration: const Duration(milliseconds: 1100));

  @override
  void didUpdateWidget(PowerButton old) {
    super.didUpdateWidget(old);
    if (widget.on && !old.on) burst.forward(from: 0);
  }

  @override
  void dispose() {
    wave.dispose();
    burst.dispose();
    super.dispose();
  }

  Widget ring(double size, Color color, double width) => Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
          shape: BoxShape.circle, border: Border.all(width: width, color: color)));

  @override
  Widget build(BuildContext context) {
    const green = Color(0xFF4ADE91);
    final tint = widget.on ? green : const Color(0xFF7FA8FF);
    return Center(
        child: SizedBox.square(
            dimension: 252,
            child: AnimatedBuilder(
                animation: Listenable.merge([wave, burst]),
                builder: (_, __) {
                  final b = Curves.easeOutCubic.transform(burst.value);
                  final bounce = burst.isAnimating
                      ? 0.86 + 0.14 * Curves.elasticOut.transform(burst.value)
                      : 1.0;
                  return Stack(alignment: Alignment.center, children: [
                    if (widget.busy)
                      for (final shift in const [0.0, 0.5])
                        ring(164 + 72 * ((wave.value + shift) % 1),
                            tint.withOpacity(0.6 * (1 - (wave.value + shift) % 1)), 2),
                    if (burst.isAnimating) ...[
                      ring(164 + 86 * b, green.withOpacity(1 - b), 6 * (1 - b) + 1),
                      ring(164 + 52 * b, green.withOpacity(0.6 * (1 - b)), 3),
                    ],
                    Transform.scale(
                        scale: bounce,
                        child: MouseRegion(
                            cursor: SystemMouseCursors.click,
                            child: GestureDetector(
                                onTap: widget.tap,
                                child: AnimatedContainer(
                                    duration: const Duration(milliseconds: 700),
                                    width: 164,
                                    height: 164,
                                    decoration: BoxDecoration(
                                        shape: BoxShape.circle,
                                        gradient: LinearGradient(
                                            begin: Alignment.topLeft,
                                            end: Alignment.bottomRight,
                                            colors: widget.on
                                                ? [green.withOpacity(0.45), const Color(0xFF12A66A).withOpacity(0.30)]
                                                : const [Color(0xFF7FA8FF), Color(0xFF6B4DF0)]),
                                        border: Border.all(color: tint.withOpacity(0.7), width: 1.5),
                                        boxShadow: [
                                          BoxShadow(
                                              color: tint.withOpacity(widget.on ? 0.30 : 0.45),
                                              blurRadius: 44,
                                              spreadRadius: 2,
                                              blurStyle: BlurStyle.outer)
                                        ]),
                                    child: Icon(Icons.power_settings_new_rounded,
                                        size: 72,
                                        color: widget.on ? green : Colors.white))))),
                  ]);
                })));
  }
}
