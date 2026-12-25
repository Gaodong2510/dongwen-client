import 'dart:math' as math;

import 'package:flutter/material.dart';

class _StarSeed {
  const _StarSeed({
    required this.x,
    required this.y,
    required this.z,
    required this.radius,
    required this.phase,
    required this.tint,
  });

  final double x; // -1.0 .. 1.0
  final double y; // -1.0 .. 1.0
  final double z; // 0.08 .. 1.0
  final double radius;
  final double phase;
  final Color tint;
}

/// 极低功耗纯黑深空针尖星尘背景（高阶模式下叠加缓慢呼吸极光星云与微弱流星流光）：
/// - 静止态下配合 RepaintBoundary 仅光栅化一次，零后台 Ticker 耗电；
/// - [clusterIntensity] (0..1) 用于还原由深空星海向多列海报墙收拢过程中底部的梦幻星团微粒感；
/// - [nebulaIntensity] (0..1) 启用 OLED 级极暗影院星云极光底幕。
class StarfieldBackdrop extends StatelessWidget {
  const StarfieldBackdrop({
    super.key,
    this.drift = 0.0,
    this.twinklePhase = 0.0,
    this.opacity = 0.52,
    this.clusterIntensity = 0.0,
    this.panOffset = Offset.zero,
    this.starCount = 108,
    this.nebulaIntensity = 0.0,
    this.nebulaPhase = 0.0,
    this.nebulaPrimary = const Color(0xFF1D4ED8),
    this.nebulaSecondary = const Color(0xFF4338CA),
    this.showShootingStars = false,
  });

  final double drift;
  final double twinklePhase;
  final double opacity;

  /// 过渡阶段底部星团微粒强度（0.0 = 关闭，峰值 1.0）
  final double clusterIntensity;
  final Offset panOffset;
  final int starCount;

  /// 高阶模式动态深空极光星云强度（0.0 = 纯黑省电，1.0 = 完整极光呼吸）
  final double nebulaIntensity;
  final double nebulaPhase;
  final Color nebulaPrimary;
  final Color nebulaSecondary;
  final bool showShootingStars;

  static final List<_StarSeed> _seeds = _generateSeeds(128);
  static final List<_StarSeed> _clusterSeeds = _generateClusterSeeds(96);

  static List<_StarSeed> _generateSeeds(int count) {
    final rng = math.Random(20261225);
    const palette = <Color>[
      Color(0xFFEFF6FF),
      Color(0xFFDBEAFE),
      Color(0xFFE0E7FF),
      Color(0xFFF8FAFC),
    ];
    return List<_StarSeed>.generate(count, (i) {
      return _StarSeed(
        x: (rng.nextDouble() - 0.5) * 2.1,
        y: (rng.nextDouble() - 0.5) * 2.1,
        z: 0.10 + rng.nextDouble() * 0.90,
        // 针尖级星点（0.45..1.15px），避免大白点显得廉价
        radius: 0.45 + rng.nextDouble() * 0.72,
        phase: rng.nextDouble() * math.pi * 2.0,
        tint: palette[i % palette.length],
      );
    });
  }

  static List<_StarSeed> _generateClusterSeeds(int count) {
    final rng = math.Random(20261226);
    const palette = <Color>[
      Color(0xFFE0E7FF),
      Color(0xFFC7D2FE),
      Color(0xFFDDD6FE),
      Color(0xFFF8FAFC),
    ];
    return List<_StarSeed>.generate(count, (i) {
      // 集中在屏幕中下部呈星云扇面散开，还原原视频 1.5s-3.0s 的星尘涌出层次
      final angle = rng.nextDouble() * math.pi * 2.0;
      final r = math.pow(rng.nextDouble(), 0.72).toDouble();
      return _StarSeed(
        x: math.cos(angle) * r * 0.88,
        y: 0.22 + math.sin(angle) * r * 0.56,
        z: 0.15 + rng.nextDouble() * 0.85,
        radius: 0.55 + rng.nextDouble() * 1.15,
        phase: rng.nextDouble() * math.pi * 2.0,
        tint: palette[i % palette.length],
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    if (opacity <= 0.01 &&
        clusterIntensity <= 0.01 &&
        nebulaIntensity <= 0.01) {
      return const SizedBox.shrink();
    }

    final hasStars = opacity > 0.01 || clusterIntensity > 0.01;
    final hasNebula = nebulaIntensity > 0.015;
    final Widget? starLayer = hasStars
        ? RepaintBoundary(
            child: CustomPaint(
              painter: _StarfieldPainter(
                seeds: _seeds,
                clusterSeeds: _clusterSeeds,
                count: starCount.clamp(16, _seeds.length),
                drift: drift,
                twinklePhase: twinklePhase,
                opacity: opacity,
                clusterIntensity: clusterIntensity.clamp(0.0, 1.0),
                panOffset: panOffset,
                nebulaPhase: nebulaPhase,
                showShootingStars: showShootingStars,
              ),
              size: Size.infinite,
            ),
          )
        : null;

    if (!hasNebula) {
      return starLayer != null
          ? IgnorePointer(child: starLayer)
          : const SizedBox.shrink();
    }

    // 极光星云静态光栅化一次（RepaintBoundary 缓存 GPU 纹理），每帧仅通过合成器平移与呼吸透明度驱动，
    // 彻底消除每帧 800 万像素的全屏 RadialGradient 着色器重绘开销
    final breath = 0.84 + 0.16 * math.sin(nebulaPhase * 2.0);
    final nebAlpha = (nebulaIntensity * breath).clamp(0.0, 1.0);
    final nebDx = math.cos(nebulaPhase) * 22.0 + panOffset.dx * 28.0;
    final nebDy = math.sin(nebulaPhase) * 16.0 + panOffset.dy * 20.0;

    return IgnorePointer(
      child: Stack(
        fit: StackFit.expand,
        children: [
          Opacity(
            opacity: nebAlpha,
            child: Transform.translate(
              offset: Offset(nebDx, nebDy),
              child: RepaintBoundary(
                child: CustomPaint(
                  painter: _StaticNebulaPainter(
                    primary: nebulaPrimary,
                    secondary: nebulaSecondary,
                  ),
                  size: Size.infinite,
                ),
              ),
            ),
          ),
          if (starLayer != null) starLayer,
        ],
      ),
    );
  }
}

/// 仅在切换片库主题色时绘制一次的静态极光星云纹理层（0 每帧着色器开销）
class _StaticNebulaPainter extends CustomPainter {
  const _StaticNebulaPainter({
    required this.primary,
    required this.secondary,
  });

  final Color primary;
  final Color secondary;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final maxSide = math.max(size.width, size.height);

    final c1 = Offset(size.width * 0.78, size.height * 0.24);
    final r1 = maxSide * 0.58;
    final p1 = Paint()
      ..shader = RadialGradient(
        colors: [
          primary.withValues(alpha: 0.22),
          primary.withValues(alpha: 0.07),
          Colors.transparent,
        ],
        stops: const [0.0, 0.48, 1.0],
      ).createShader(Rect.fromCircle(center: c1, radius: r1));
    canvas.drawCircle(c1, r1, p1);

    final c2 = Offset(size.width * 0.20, size.height * 0.76);
    final r2 = maxSide * 0.54;
    final p2 = Paint()
      ..shader = RadialGradient(
        colors: [
          secondary.withValues(alpha: 0.19),
          secondary.withValues(alpha: 0.06),
          Colors.transparent,
        ],
        stops: const [0.0, 0.50, 1.0],
      ).createShader(Rect.fromCircle(center: c2, radius: r2));
    canvas.drawCircle(c2, r2, p2);
  }

  @override
  bool shouldRepaint(covariant _StaticNebulaPainter oldDelegate) {
    return oldDelegate.primary != primary || oldDelegate.secondary != secondary;
  }
}

class _StarfieldPainter extends CustomPainter {
  const _StarfieldPainter({
    required this.seeds,
    required this.clusterSeeds,
    required this.count,
    required this.drift,
    required this.twinklePhase,
    required this.opacity,
    required this.clusterIntensity,
    required this.panOffset,
    required this.nebulaPhase,
    required this.showShootingStars,
  });

  final List<_StarSeed> seeds;
  final List<_StarSeed> clusterSeeds;
  final int count;
  final double drift;
  final double twinklePhase;
  final double opacity;
  final double clusterIntensity;
  final Offset panOffset;
  final double nebulaPhase;
  final bool showShootingStars;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final cx = size.width * 0.5;
    final cy = size.height * 0.46;

    final paint = Paint()..style = PaintingStyle.fill;

    for (var i = 0; i < count; i++) {
      final s = seeds[i];
      var z = (s.z - drift) % 1.0;
      if (z < 0) z += 1.0;
      final effectiveZ = 0.12 + z * 0.88;
      final persp = 1.0 / (0.34 + effectiveZ * 1.15);

      final px = cx + (s.x + panOffset.dx * 0.28) * size.width * 0.48 * persp;
      final py = cy + (s.y + panOffset.dy * 0.28) * size.height * 0.48 * persp;
      if (px < -2 || px > size.width + 2 || py < -2 || py > size.height + 2) {
        continue;
      }

      final twinkle = 0.55 + 0.45 * math.sin(twinklePhase + s.phase);
      final depthFade = (1.0 - effectiveZ * 0.82).clamp(0.12, 1.0);
      final alpha = (depthFade * twinkle * opacity).clamp(0.0, 1.0);
      if (alpha < 0.02) continue;

      paint.color = s.tint.withValues(alpha: alpha);
      final r = s.radius * (0.65 + depthFade * 0.48);
      canvas.drawCircle(Offset(px, py), r, paint);
    }

    // 偶发微弱流星微尘（克制短尾，2π 周期内仅闪现两次）
    if (showShootingStars && opacity > 0.15) {
      final norm = (nebulaPhase / (math.pi * 2.0)) % 1.0;
      _paintShootingStar(
        canvas,
        size,
        progress: (norm - 0.14) / 0.09,
        start: Offset(size.width * 0.82, size.height * 0.14),
        delta: Offset(-size.width * 0.36, size.height * 0.16),
        alphaScale: opacity,
      );
      _paintShootingStar(
        canvas,
        size,
        progress: (norm - 0.66) / 0.08,
        start: Offset(size.width * 0.26, size.height * 0.09),
        delta: Offset(size.width * 0.32, size.height * 0.18),
        alphaScale: opacity * 0.85,
      );
    }

    if (clusterIntensity > 0.02) {
      for (var i = 0; i < clusterSeeds.length; i++) {
        final s = clusterSeeds[i];
        final px = cx + s.x * size.width * 0.52;
        final py =
            size.height * (0.52 + (s.y - drift * 0.45) * 0.44);
        if (px < -4 || px > size.width + 4 || py < -4 || py > size.height + 4) {
          continue;
        }
        final twinkle = 0.5 + 0.5 * math.sin(twinklePhase * 1.3 + s.phase);
        final alpha =
            (clusterIntensity * twinkle * (1.0 - s.z * 0.55) * 0.72)
                .clamp(0.0, 1.0);
        if (alpha < 0.02) continue;
        paint.color = s.tint.withValues(alpha: alpha);
        canvas.drawCircle(Offset(px, py), s.radius, paint);
      }
    }
  }

  void _paintShootingStar(
    Canvas canvas,
    Size size, {
    required double progress,
    required Offset start,
    required Offset delta,
    required double alphaScale,
  }) {
    if (progress <= 0.0 || progress >= 1.0) return;
    final head = start + delta * progress;
    final tail = start + delta * math.max(0.0, progress - 0.24);
    final env = math.sin(progress * math.pi).clamp(0.0, 1.0);
    final a = (env * 0.42 * alphaScale).clamp(0.0, 0.5);
    if (a < 0.02) return;
    final p = Paint()
      ..strokeWidth = 1.0
      ..strokeCap = StrokeCap.round
      ..shader = LinearGradient(
        colors: [
          Colors.transparent,
          const Color(0xFFE0F2FE).withValues(alpha: a),
        ],
      ).createShader(Rect.fromPoints(tail, head));
    canvas.drawLine(tail, head, p);
  }

  @override
  bool shouldRepaint(covariant _StarfieldPainter oldDelegate) {
    return oldDelegate.drift != drift ||
        oldDelegate.twinklePhase != twinklePhase ||
        oldDelegate.opacity != opacity ||
        oldDelegate.clusterIntensity != clusterIntensity ||
        oldDelegate.panOffset != panOffset ||
        oldDelegate.count != count ||
        oldDelegate.nebulaPhase != nebulaPhase ||
        oldDelegate.showShootingStars != showShootingStars;
  }
}

/// 单个片库海报卡的 3D 汇聚参数（0° 严格垂直无歪斜，纯函数方便单元测试）
class PosterConvergencePose {
  const PosterConvergencePose({
    required this.dx,
    required this.dy,
    required this.scale,
    required this.opacity,
    required this.settled,
  });

  final double dx;
  final double dy;
  final double scale;
  final double opacity;
  final bool settled;

  static const PosterConvergencePose identity = PosterConvergencePose(
    dx: 0,
    dy: 0,
    scale: 1,
    opacity: 1,
    settled: true,
  );
}

/// 计算常规片库 3 列海报从景深处垂直错峰汇聚到网格的姿态（0° 旋转，干净利落）。
PosterConvergencePose computePosterConvergencePose({
  required int index,
  required int columns,
  required double progress,
  int seed = 0,
  int maxAnimatedCount = 24,
}) {
  if (index >= maxAnimatedCount || progress >= 0.999) {
    return PosterConvergencePose.identity;
  }

  final safeCols = columns.clamp(1, 12);
  final col = index % safeCols;
  final row = index ~/ safeCols;

  final centerCol = (safeCols - 1) * 0.5;
  final colDist = (col - centerCol).abs();
  final delay = (row * 0.045 + colDist * 0.024 + ((index + seed) % 3) * 0.010)
      .clamp(0.0, 0.32);
  const span = 0.68;
  final localT = ((progress - delay) / span).clamp(0.0, 1.0);
  if (localT >= 0.999) return PosterConvergencePose.identity;

  final eased = Curves.easeOutQuint.transform(localT);
  final inv = 1.0 - eased;

  final hash = index * 17 + seed * 31;
  final fromForeground = (hash % 6 == 0);

  final startDx = (col - centerCol) * 18.0;
  final startDy = fromForeground ? -16.0 : (36.0 + row * 10.0);
  final startScale = fromForeground ? 1.08 : (0.76 + (hash % 3) * 0.04);
  final opacity = Curves.easeOutCubic.transform(localT).clamp(0.0, 1.0);

  return PosterConvergencePose(
    dx: startDx * inv,
    dy: startDy * inv,
    scale: startScale + (1.0 - startScale) * eased,
    opacity: opacity,
    settled: false,
  );
}

/// 包装常规片库 3 列海报卡：0° 严格垂直汇聚 + 视口上下边缘轻景深缩放。
class LibraryAnimatedPosterTile extends StatelessWidget {
  const LibraryAnimatedPosterTile({
    super.key,
    required this.index,
    required this.columns,
    required this.convergence,
    required this.convergenceSeed,
    required this.scrollController,
    required this.mainAxisExtent,
    required this.mainAxisSpacing,
    required this.topPadding,
    required this.viewportHeight,
    required this.child,
  });

  final int index;
  final int columns;
  final Animation<double> convergence;
  final int convergenceSeed;
  final ScrollController scrollController;
  final double mainAxisExtent;
  final double mainAxisSpacing;
  final double topPadding;
  final double viewportHeight;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final listenable = Listenable.merge([convergence, scrollController]);
    return AnimatedBuilder(
      animation: listenable,
      child: child,
      builder: (_, builtChild) {
        final pose = computePosterConvergencePose(
          index: index,
          columns: columns,
          progress: convergence.value,
          seed: convergenceSeed,
        );

        double edgeScale = 1.0;
        double edgeOpacity = 1.0;

        if (pose.settled &&
            viewportHeight > 120 &&
            scrollController.hasClients) {
          final offset = scrollController.offset;
          final row = index ~/ columns.clamp(1, 12);
          final stride = mainAxisExtent + mainAxisSpacing;
          final itemTop = topPadding + row * stride - offset;
          final itemBottom = itemTop + mainAxisExtent;
          final itemCenter = itemTop + mainAxisExtent * 0.5;

          const topZone = 38.0;
          const bottomZone = 64.0;

          if (itemCenter < topZone) {
            final k =
                (itemBottom / (mainAxisExtent + topZone)).clamp(0.0, 1.0);
            edgeScale = 0.93 + 0.07 * k;
            edgeOpacity = 0.45 + 0.55 * k;
          } else if (itemCenter > viewportHeight - bottomZone) {
            final visible = (viewportHeight - itemTop)
                .clamp(0.0, mainAxisExtent + bottomZone);
            final k =
                (visible / (mainAxisExtent + bottomZone)).clamp(0.0, 1.0);
            edgeScale = 0.93 + 0.07 * k;
            edgeOpacity = 0.46 + 0.54 * k;
          }
        }

        final isIdentity =
            pose.settled && edgeScale >= 0.999 && edgeOpacity >= 0.999;
        if (isIdentity) {
          return builtChild!;
        }

        final finalScale = pose.scale * edgeScale;
        final finalOpacity = (pose.opacity * edgeOpacity).clamp(0.0, 1.0);

        return Opacity(
          opacity: finalOpacity,
          child: Transform.translate(
            offset: Offset(pose.dx, pose.dy),
            child: Transform.scale(
              scale: finalScale,
              alignment: Alignment.center,
              child: builtChild,
            ),
          ),
        );
      },
    );
  }
}
