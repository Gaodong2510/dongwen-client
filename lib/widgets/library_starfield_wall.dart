import 'dart:math' as math;

import 'package:flutter/material.dart';

class _StarSeed {
  const _StarSeed({
    required this.x,
    required this.y,
    required this.z,
    required this.radius,
    required this.phase,
    required this.warm,
  });

  final double x; // -1.0 .. 1.0
  final double y; // -1.0 .. 1.0
  final double z; // 0.08 .. 1.0
  final double radius;
  final double phase;
  final bool warm;
}

/// 极低功耗深空星尘背景：
/// - 在常规片库静止态下 `drift` 固定不变，配合 RepaintBoundary 仅绘制一次，零后台 Ticker 耗电；
/// - 在汇聚入场（0.78s）或「星海漫游」模式下随进度轻柔推进，提供深空影院景深氛围。
class StarfieldBackdrop extends StatelessWidget {
  const StarfieldBackdrop({
    super.key,
    this.drift = 0.0,
    this.twinklePhase = 0.0,
    this.opacity = 0.48,
    this.panOffset = Offset.zero,
    this.starCount = 68,
  });

  /// Z 轴向前推进量（任意实数，内部循环取模）
  final double drift;

  /// 星光微闪相位（弧度）
  final double twinklePhase;

  /// 整体星尘透明度
  final double opacity;

  /// 轻微视差偏移（-1..1）
  final Offset panOffset;

  final int starCount;

  static final List<_StarSeed> _seeds = _generateSeeds(96);

  static List<_StarSeed> _generateSeeds(int count) {
    final rng = math.Random(20261225);
    return List<_StarSeed>.generate(count, (i) {
      return _StarSeed(
        x: (rng.nextDouble() - 0.5) * 2.0,
        y: (rng.nextDouble() - 0.5) * 2.0,
        z: 0.12 + rng.nextDouble() * 0.88,
        radius: 0.55 + rng.nextDouble() * 1.25,
        phase: rng.nextDouble() * math.pi * 2.0,
        warm: i % 5 == 0,
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    if (opacity <= 0.01) return const SizedBox.shrink();
    return RepaintBoundary(
      child: IgnorePointer(
        child: CustomPaint(
          painter: _StarfieldPainter(
            seeds: _seeds,
            count: starCount.clamp(16, _seeds.length),
            drift: drift,
            twinklePhase: twinklePhase,
            opacity: opacity,
            panOffset: panOffset,
          ),
          size: Size.infinite,
        ),
      ),
    );
  }
}

class _StarfieldPainter extends CustomPainter {
  const _StarfieldPainter({
    required this.seeds,
    required this.count,
    required this.drift,
    required this.twinklePhase,
    required this.opacity,
    required this.panOffset,
  });

  final List<_StarSeed> seeds;
  final int count;
  final double drift;
  final double twinklePhase;
  final double opacity;
  final Offset panOffset;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final cx = size.width * 0.5;
    final cy = size.height * 0.48;
    final paint = Paint()..style = PaintingStyle.fill;

    for (var i = 0; i < count; i++) {
      final s = seeds[i];
      var z = (s.z - drift) % 1.0;
      if (z < 0) z += 1.0;
      final effectiveZ = 0.12 + z * 0.88;
      final persp = 1.0 / (0.28 + effectiveZ * 1.35);

      final px = cx + (s.x + panOffset.dx * 0.35) * size.width * 0.46 * persp;
      final py = cy + (s.y + panOffset.dy * 0.35) * size.height * 0.46 * persp;
      if (px < -4 || px > size.width + 4 || py < -4 || py > size.height + 4) {
        continue;
      }

      final twinkle = 0.52 + 0.48 * math.sin(twinklePhase + s.phase);
      final depthFade = (1.0 - effectiveZ).clamp(0.08, 1.0);
      final alpha = (depthFade * twinkle * opacity).clamp(0.0, 1.0);
      if (alpha < 0.02) continue;

      paint.color = (s.warm
              ? const Color(0xFFF8E7C8)
              : const Color(0xFFD8E6FF))
          .withValues(alpha: alpha);
      final r = s.radius * (0.55 + depthFade * 0.65);
      canvas.drawCircle(Offset(px, py), r, paint);
    }
  }

  @override
  bool shouldRepaint(covariant _StarfieldPainter oldDelegate) {
    return oldDelegate.drift != drift ||
        oldDelegate.twinklePhase != twinklePhase ||
        oldDelegate.opacity != opacity ||
        oldDelegate.panOffset != panOffset ||
        oldDelegate.count != count;
  }
}

/// 单个片库海报卡的 3D 汇聚参数（纯函数计算，方便单元测试）
class PosterConvergencePose {
  const PosterConvergencePose({
    required this.dx,
    required this.dy,
    required this.scale,
    required this.opacity,
    required this.rotateX,
    required this.rotateY,
    required this.settled,
  });

  final double dx;
  final double dy;
  final double scale;
  final double opacity;
  final double rotateX;
  final double rotateY;
  final bool settled;

  static const PosterConvergencePose identity = PosterConvergencePose(
    dx: 0,
    dy: 0,
    scale: 1,
    opacity: 1,
    rotateX: 0,
    rotateY: 0,
    settled: true,
  );
}

/// 计算片库首屏海报从 3D 星空错峰飞入并磁吸对齐网格的姿态。
///
/// 仅对前 [maxAnimatedCount] 张卡片生效；动画结束后立即返回 [PosterConvergencePose.identity]，
/// 避免在常规浏览时产生任何额外的 Transform / Opacity 图层。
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

  // 行内由中心向两侧微错峰，兼顾 0.78s 紧凑节奏，不拖慢选片
  final centerCol = (safeCols - 1) * 0.5;
  final colDist = (col - centerCol).abs();
  final delay = (row * 0.048 + colDist * 0.028 + ((index + seed) % 3) * 0.012)
      .clamp(0.0, 0.34);
  const span = 0.66;
  final localT = ((progress - delay) / span).clamp(0.0, 1.0);
  if (localT >= 0.999) return PosterConvergencePose.identity;

  final eased = Curves.easeOutQuint.transform(localT);
  final inv = 1.0 - eased;

  // 确定性黄金角散布：让海报从深空远近层次汇聚到各自网格格位
  final hash = index * 17 + seed * 31;
  final angle = hash * 2.3999632;
  final fromForeground = (hash % 5 == 0);
  final radial = 28.0 + (hash % 7) * 14.0;

  final startDx =
      ((col - centerCol) * 26.0) + math.cos(angle) * radial * 0.72;
  final startDy =
      (fromForeground ? -22.0 : 54.0 + row * 12.0) + math.sin(angle) * 22.0;
  final startScale = fromForeground
      ? 1.16 + (hash % 3) * 0.04
      : 0.62 + (hash % 4) * 0.05;
  final startRotateX = fromForeground ? -0.10 : 0.16;
  final startRotateY = ((col - centerCol) / safeCols) * 0.24;

  final opacity = Curves.easeOutCubic.transform(localT).clamp(0.0, 1.0);

  return PosterConvergencePose(
    dx: startDx * inv,
    dy: startDy * inv,
    scale: startScale + (1.0 - startScale) * eased,
    opacity: opacity,
    rotateX: startRotateX * inv,
    rotateY: startRotateY * inv,
    settled: false,
  );
}

/// 包装单个片库海报卡：
/// 1) 首次载入 / 切分类 / 刷新时，由单一共享 [convergence] 控制器驱动 3D 星空汇聚入场；
/// 2) 常规滚动时，仅对靠近视口顶部或底部的行施加轻量景深缩放与淡出（O(1) 数学计算，零 layout 查询）。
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

        // 仅在滚动且位于上下边缘时计算轻量景深，视口中部卡片零额外变换
        double edgeScale = 1.0;
        double edgeOpacity = 1.0;
        double edgeTiltX = 0.0;

        if (pose.settled &&
            viewportHeight > 120 &&
            scrollController.hasClients) {
          final offset = scrollController.offset;
          final row = index ~/ columns.clamp(1, 12);
          final stride = mainAxisExtent + mainAxisSpacing;
          final itemTop = topPadding + row * stride - offset;
          final itemBottom = itemTop + mainAxisExtent;
          final itemCenter = itemTop + mainAxisExtent * 0.5;

          const topZone = 42.0;
          const bottomZone = 68.0;

          if (itemCenter < topZone) {
            final k = ((itemBottom) / (mainAxisExtent + topZone))
                .clamp(0.0, 1.0);
            edgeScale = 0.92 + 0.08 * k;
            edgeOpacity = 0.42 + 0.58 * k;
            edgeTiltX = -0.06 * (1.0 - k);
          } else if (itemCenter > viewportHeight - bottomZone) {
            final visible = (viewportHeight - itemTop)
                .clamp(0.0, mainAxisExtent + bottomZone);
            final k =
                (visible / (mainAxisExtent + bottomZone)).clamp(0.0, 1.0);
            edgeScale = 0.92 + 0.08 * k;
            edgeOpacity = 0.44 + 0.56 * k;
            edgeTiltX = 0.06 * (1.0 - k);
          }
        }

        final isCompletelyIdentity = pose.settled &&
            edgeScale >= 0.999 &&
            edgeOpacity >= 0.999 &&
            edgeTiltX.abs() < 0.001;
        if (isCompletelyIdentity) {
          return builtChild!;
        }

        final finalScale = pose.scale * edgeScale;
        final finalOpacity = (pose.opacity * edgeOpacity).clamp(0.0, 1.0);
        final rotX = pose.rotateX + edgeTiltX;
        final rotY = pose.rotateY;

        final matrix = Matrix4.identity()
          ..setEntry(3, 2, 0.0011)
          ..translateByDouble(pose.dx, pose.dy, 0.0, 1.0)
          ..rotateX(rotX)
          ..rotateY(rotY)
          ..scaleByDouble(finalScale, finalScale, 1.0, 1.0);

        return Opacity(
          opacity: finalOpacity,
          child: Transform(
            alignment: Alignment.center,
            transform: matrix,
            child: builtChild,
          ),
        );
      },
    );
  }
}
