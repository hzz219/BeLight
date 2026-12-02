import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'theme.dart';

class Overscroll3DTilt extends StatefulWidget {
  final Axis axis;
  final Widget child;
  const Overscroll3DTilt({super.key, required this.axis, required this.child});
  @override
  State<Overscroll3DTilt> createState() => _Overscroll3DTiltState();
}

class _Overscroll3DTiltState extends State<Overscroll3DTilt> {
  final offset = ValueNotifier<double>(0);
  @override
  void dispose() {
    offset.dispose();
    super.dispose();
  }

  bool track(ScrollNotification n) {
    final m = n.metrics;
    if (n.depth != 0 || m.axis != widget.axis) return false;
    double excess =
        m.pixels - m.pixels.clamp(m.minScrollExtent, m.maxScrollExtent);
    if (n is OverscrollNotification && n.dragDetails != null) {
      excess = offset.value + n.overscroll;
    }
    if (n is ScrollEndNotification) excess = 0;
    offset.value = excess;
    return false;
  }

  @override
  Widget build(BuildContext context) {
    if (MediaQuery.disableAnimationsOf(context)) return widget.child;
    return NotificationListener<ScrollNotification>(
      onNotification: track,
      child: ValueListenableBuilder<double>(
        valueListenable: offset,
        child: widget.child,
        builder: (_, value, child) {
          final angle = math.atan(value / 72) * (.122 * 2 / math.pi);
          final matrix = Matrix4.identity()..setEntry(3, 2, 0.0012);
          if (widget.axis == Axis.vertical) {
            matrix.rotateX(angle);
          } else {
            matrix.rotateY(-angle);
          }
          return Transform(
            alignment: Alignment.center,
            transform: matrix,
            child: child,
          );
        },
      ),
    );
  }
}

// Painters listen to this clock directly. The widget tree stays idle between data changes.
class _Loop extends StatefulWidget {
  final Duration period;
  final Widget Function(Animation<double>) builder;
  const _Loop(this.period, this.builder);
  @override
  State<_Loop> createState() => _LoopState();
}

class _LoopState extends State<_Loop> with SingleTickerProviderStateMixin {
  late final clock = AnimationController(vsync: this, duration: widget.period);
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context) || !TickerMode.of(context)) {
      clock.stop();
    } else if (!clock.isAnimating) {
      clock.repeat();
    }
  }

  @override
  void dispose() {
    clock.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(clock);
}

class AmbientBackground extends StatelessWidget {
  final Widget child;
  const AmbientBackground({super.key, required this.child});
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context), c = theme.colorScheme;
    return Stack(
      children: [
        Positioned.fill(
          child: RepaintBoundary(
            child: _Loop(
              const Duration(seconds: 10),
              (clock) => CustomPaint(
                painter: _Ambient(
                  clock,
                  theme.scaffoldBackgroundColor,
                  c.secondary,
                  c.tertiary,
                ),
              ),
            ),
          ),
        ),
        child,
      ],
    );
  }
}

class _Ambient extends CustomPainter {
  final Animation<double> clock;
  final Color base, primary, accent;
  _Ambient(this.clock, this.base, this.primary, this.accent)
    : super(repaint: clock);
  @override
  void paint(Canvas c, Size s) {
    final p = Paint(),
        theta = clock.value * math.pi * 2,
        rect = Offset.zero & s;
    c.save();
    c.clipRect(rect);
    c.drawColor(base, BlendMode.src);
    p
      ..color = primary.withValues(alpha: .033)
      ..strokeWidth = 32;
    for (double x = -s.height; x < s.width; x += 119) {
      c.drawLine(Offset(x, s.height), Offset(x + s.height, 0), p);
    }
    for (var i = 0; i < 2; i++) {
      final a = theta + i * math.pi;
      final center = Offset(
        s.width * (.46 + .13 * math.sin(a)),
        s.height * ((i == 0 ? 0.02 : .73) + .035 * math.cos(a)),
      );
      final r = s.width * (.75 + .05 * math.cos(a));
      final color = (i == 0 ? accent : primary).withValues(
        alpha: i == 0 ? 0.115 : .034,
      );
      p.shader = RadialGradient(
        colors: [color, color.withValues(alpha: 0)],
      ).createShader(Rect.fromCircle(center: center, radius: r));
      c.drawCircle(center, r, p);
    }
    c.restore();
  }

  @override
  bool shouldRepaint(_Ambient old) =>
      old.base != base ||
      old.primary != primary ||
      old.accent != accent ||
      old.clock != clock;
}

class RollingCalories extends StatelessWidget {
  final int value;
  final TextStyle style;
  final String prefix;
  final bool fire;
  const RollingCalories(
    this.value, {
    super.key,
    required this.style,
    this.prefix = '',
    this.fire = false,
  });
  @override
  Widget build(BuildContext context) {
    final digits = TweenAnimationBuilder<double>(
      tween: Tween<double>(end: value.toDouble()),
      duration: MediaQuery.disableAnimationsOf(context)
          ? Duration.zero
          : const Duration(milliseconds: 380),
      curve: Curves.easeOutCubic,
      builder: (_, n, __) => Text(
        '$prefix${n.round()}',
        style: style.copyWith(
          fontFeatures: const [FontFeature.tabularFigures()],
        ),
      ),
    );
    if (!fire) return digits;
    return RepaintBoundary(
      child: _Loop(
        const Duration(seconds: 3),
        (clock) => AnimatedBuilder(
          animation: clock,
          child: digits,
          builder: (_, child) {
            final slide = math.sin(clock.value * 2 * math.pi) * .38;
            return ShaderMask(
              blendMode: BlendMode.srcIn,
              shaderCallback: (r) => LinearGradient(
                begin: Alignment(-.3, 1 + slide),
                end: Alignment(.3, -1 + slide),
                colors: const [
                  Color(0xffd62d0c),
                  Color(0xffff5e3a),
                  Color(0xffffb800),
                ],
              ).createShader(r),
              child: child,
            );
          },
        ),
      ),
    );
  }
}

class AnimatedCalorieBar extends StatelessWidget {
  final double fraction;
  final Style mode;
  final bool warning;
  const AnimatedCalorieBar({
    super.key,
    required this.fraction,
    required this.mode,
    required this.warning,
  });
  @override
  Widget build(BuildContext context) {
    final c = Theme.of(context).colorScheme;
    return Semantics(
      label: '今日热量进度',
      value: '${(fraction * 100).round()}%',
      child: RepaintBoundary(
        child: SizedBox(
          height: 18,
          width: double.infinity,
          child: _Loop(
            const Duration(seconds: 3),
            (clock) => CustomPaint(
              painter: _CaloriePaint(
                clock,
                fraction.clamp(0, 1),
                mode,
                warning,
                c.secondary,
                c.tertiary,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _CaloriePaint extends CustomPainter {
  final Animation<double> clock;
  final double fraction;
  final Style mode;
  final bool warning;
  final Color primary, accent;
  _CaloriePaint(
    this.clock,
    this.fraction,
    this.mode,
    this.warning,
    this.primary,
    this.accent,
  ) : super(repaint: clock);
  @override
  void paint(Canvas c, Size size) {
    final p = Paint(), y = size.height - 5;
    final rect = Rect.fromLTWH(0, y - 4, size.width, 8);
    RRect rounded(Rect r) =>
        RRect.fromRectAndRadius(r, const Radius.circular(9));
    c.drawRRect(rounded(rect), p..color = const Color(0xffeaeef2));
    final end = size.width * fraction;
    if (end <= 0) return;
    const gold = Color(0xffffb800);
    final fire = mode == Style.fire, calm = mode == Style.calm;
    final colors = warning
        ? [const Color(0xffa64200), const Color(0xffe67b2b)]
        : fire
        ? [const Color(0xffe84118), const Color(0xffff5e3a), gold]
        : [calm ? const Color(0xff8fb9a3) : accent, primary];
    final fill = Rect.fromLTWH(0, rect.top, end, 8);
    c.drawRRect(
      rounded(fill),
      p
        ..color = Colors.white
        ..shader = LinearGradient(colors: colors).createShader(fill),
    );
    final t = clock.value,
        tip = Offset(end.clamp(2.0, math.max(2.0, size.width - 2)), y);
    if (mode == Style.light) {
      c.save();
      c.clipRRect(rounded(fill));
      final band = Rect.fromCenter(
        center: Offset((end + 48) * t - 24, y),
        width: 48,
        height: 8,
      );
      c.drawRect(
        band,
        p
          ..shader = const LinearGradient(
            colors: [Colors.transparent, Color(0x99ffffff), Colors.transparent],
          ).createShader(band),
      );
      c.restore();
    }
    final radius = (fire ? 8.0 : 5.0) + math.sin(t * math.pi * 2) * 1.2;
    final core = fire ? gold : colors.last;
    p.shader = RadialGradient(
      colors: [core, core.withValues(alpha: 0)],
    ).createShader(Rect.fromCircle(center: tip, radius: radius));
    c.drawCircle(tip, radius, p);
    p.shader = null;
    c.drawCircle(
      tip,
      fire ? 3.4 : 2,
      p
        ..color = fire
            ? const Color(0xfffff5cc)
            : Colors.white.withValues(alpha: .75),
    );
    if (fire) {
      for (var i = 0; i < 14; i++) {
        final life = (t + i * .618034) % 1;
        final dx = (math.sin(i * 2.4) * 6 + math.sin(life * 5 + i) * 2) * life;
        final dy = 2 + life * (7 + (i % 5));
        c.drawCircle(
          Offset((tip.dx + dx).clamp(0, size.width), tip.dy - dy),
          .5 + (1 - life) * .8,
          p
            ..color = (i.isEven ? gold : primary).withValues(
              alpha: (1 - life) * .85,
            ),
        );
      }
    }
  }

  @override
  bool shouldRepaint(_CaloriePaint old) =>
      fraction != old.fraction ||
      mode != old.mode ||
      warning != old.warning ||
      primary != old.primary ||
      accent != old.accent ||
      clock != old.clock;
}
