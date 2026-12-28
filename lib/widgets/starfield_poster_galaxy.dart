import 'dart:async';
import 'dart:math' as math;
import 'dart:ui';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:sensors_plus/sensors_plus.dart';

import '../models/media_models.dart';
import 'cinema_motion.dart';
import 'library_starfield_wall.dart';

/// 星海 → 错落多列无字海报墙的几何布局参数：
/// - 大片库（>=25 部）：手机严格 5 列微缩无字海报墙，宽屏自适应 6–9 列
/// - 少片分类（如追新 13–24 部 / 儿童 8 部）：自适应 4 列 / 3 列大海报错落排布，避免头重脚轻
class StarfieldWallMetrics {
  const StarfieldWallMetrics({
    required this.viewport,
    required this.columns,
    required this.hPad,
    required this.crossSpacing,
    required this.mainSpacing,
    required this.cardWidth,
    required this.cardHeight,
    required this.topInset,
    required this.bottomPadding,
    required this.morphScrollDistance,
  });

  factory StarfieldWallMetrics.forViewport(
    Size viewport, {
    double topSafe = 0,
    double bottomSafe = 0,
    int itemCount = 0,
  }) {
    final w = math.max(240.0, viewport.width);
    final h = math.max(320.0, viewport.height);
    final isWide = w >= 800;
    final isSmallLib = itemCount > 0 && itemCount <= 12;
    final isMediumLib = itemCount > 12 && itemCount <= 24;

    final int cols;
    final double hPad;
    final double crossSpacing;
    final double mainSpacing;

    if (isWide) {
      if (isSmallLib) {
        cols = ((w - 48) / 182).floor().clamp(3, 5);
        hPad = 24.0;
        crossSpacing = 14.0;
        mainSpacing = 14.0;
      } else if (isMediumLib) {
        cols = ((w - 36) / 146).floor().clamp(4, 6);
        hPad = 18.0;
        crossSpacing = 11.0;
        mainSpacing = 12.0;
      } else {
        cols = ((w - 32) / 118).floor().clamp(6, 9);
        hPad = 14.0;
        crossSpacing = 9.0;
        mainSpacing = 10.0;
      }
    } else if (w >= 560) {
      cols = isSmallLib ? 3 : (isMediumLib ? 4 : 6);
      hPad = isSmallLib ? 14.0 : 9.0;
      crossSpacing = isSmallLib ? 11.0 : 8.0;
      mainSpacing = isSmallLib ? 12.0 : 9.0;
    } else {
      // 手机竖屏：少片自适应 3/4 列大气错落排布，常规/大片库严格 5 列微缩胶片墙
      cols = isSmallLib ? 3 : (isMediumLib ? 4 : 5);
      hPad = isSmallLib ? 12.0 : (isMediumLib ? 9.0 : 7.0);
      crossSpacing = isSmallLib ? 10.0 : (isMediumLib ? 8.0 : 7.0);
      mainSpacing = isSmallLib ? 12.0 : (isMediumLib ? 9.0 : 8.0);
    }

    final cardW =
        ((w - hPad * 2 - crossSpacing * (cols - 1)) / cols).clamp(44.0, 210.0);
    final cardH = cardW * 1.48;
    // 上滑约 0.72 屏距离完成「3D 深空星海 -> 错落海报墙」的连续跟手聚合
    final morphDist = (h * 0.72).clamp(420.0, 680.0);

    return StarfieldWallMetrics(
      viewport: Size(w, h),
      columns: cols,
      hPad: hPad,
      crossSpacing: crossSpacing,
      mainSpacing: mainSpacing,
      cardWidth: cardW,
      cardHeight: cardH,
      topInset: topSafe + 10.0,
      bottomPadding: bottomSafe + (isWide ? 48.0 : 104.0),
      morphScrollDistance: morphDist,
    );
  }

  final Size viewport;
  final int columns;
  final double hPad;
  final double crossSpacing;
  final double mainSpacing;
  final double cardWidth;
  final double cardHeight;
  final double topInset;
  final double bottomPadding;
  final double morphScrollDistance;

  double get rowStride => cardHeight + mainSpacing;

  /// 是否为宽屏（桌面 / 横屏平板），用于启用更丰满的宽幅星海海报密度
  bool get isWideViewport => viewport.width >= 760.0;

  /// 参与图一深空星海变形的海报数量（桌面大屏 54 张饱满铺陈，手机竖屏 30 张稳跑 120Hz）
  int get maxStarfieldCards => isWideViewport ? 54 : 30;

  /// 每一列的纵向错位系数（形成原视频中胶片瀑布般的错落砖墙秩序感，而非死板对齐表格）
  static const List<double> _colStaggerFactors = <double>[
    0.24,
    0.60,
    0.04,
    0.44,
    0.16,
    0.54,
    0.10,
    0.38,
    0.28,
  ];

  double columnStaggerOffset(int col) =>
      _colStaggerFactors[col % _colStaggerFactors.length] * rowStride;

  double wallCenterX(int col) =>
      hPad + col * (cardWidth + crossSpacing) + cardWidth * 0.5;

  double wallCenterY(int col, int row, double wallScroll) =>
      topInset +
      columnStaggerOffset(col) +
      row * rowStride -
      wallScroll +
      cardHeight * 0.5;

  double totalScrollExtent(int itemCount) {
    final rows = itemCount <= 0 ? 1 : ((itemCount + columns - 1) ~/ columns);
    final maxStagger = 0.60 * rowStride;
    final wallHeight = topInset + rows * rowStride + maxStagger + bottomPadding;
    return morphScrollDistance + math.max(viewport.height + 32.0, wallHeight);
  }
}

/// 单张海报在「星海 ↔ 错落海报墙」连续滚动轴上的当前帧姿态。
class StarfieldWallCardPose {
  const StarfieldWallCardPose({
    required this.index,
    required this.centerX,
    required this.centerY,
    required this.scale,
    required this.opacity,
    required this.dimAmount,
    required this.zOrder,
    required this.interactive,
    this.blurSigma = 0.0,
    this.tiltX = 0.0,
    this.tiltY = 0.0,
    this.isEcho = false,
    this.itemIndex,
  });

  final int index;
  final double centerX;
  final double centerY;
  final double scale;
  final double opacity;

  /// 远景深空压暗系数（0.0 = 原亮锐利；海报墙成型后恒为 0.0）
  final double dimAmount;

  /// 绘制深度排序键（越大越远，先画；越小越近，后画）
  final double zOrder;
  final bool interactive;

  /// 高阶光学景深焦外虚化半径（0.0 = 锐利对焦，远景峰值 ~2.6px，聚合成墙时实时收焦归零）
  final double blurSigma;

  /// 陀螺仪 / 悬停驱动的微幅 3D 透视倾角（弧度）
  final double tiltX;
  final double tiltY;

  /// 少片分类在图一深空态用于补齐远景纵深的氛围虚影（成墙前自动淡出，不参与点击）
  final bool isEcho;

  /// 实际对应的 items 下标（常规卡等于 index，深空氛围虚影为循环取模后的下标）
  final int? itemIndex;

  int get resolvedItemIndex => itemIndex ?? index;

  Rect boundsFor(StarfieldWallMetrics m) {
    final w = m.cardWidth * scale;
    final h = m.cardHeight * scale;
    return Rect.fromCenter(center: Offset(centerX, centerY), width: w, height: h);
  }
}

/// 6 个精心分隔的前景焦点锚点（归一化坐标 nx, ny, scale, z），
/// 严格分布在屏幕不同象限与左右出血边缘，彻底杜绝大海报在屏幕中间叠成一团。
const List<({double nx, double ny, double scale, double alpha, double z})>
    _kForegroundAnchors = [
  // 右上偏中主视觉卡（alpha 1.0 免除前景大卡 Opacity saveLayer 离屏缓冲开销）
  (nx: 0.74, ny: 0.37, scale: 1.34, alpha: 1.0, z: 0.12),
  // 左侧中段独立卡
  (nx: 0.19, ny: 0.52, scale: 0.86, alpha: 1.0, z: 0.22),
  // 右下独立卡
  (nx: 0.77, ny: 0.69, scale: 0.92, alpha: 1.0, z: 0.18),
  // 中下偏左卡
  (nx: 0.40, ny: 0.84, scale: 0.78, alpha: 1.0, z: 0.26),
  // 左边缘半出血卡（营造全画幅无界空间感）
  (nx: 0.01, ny: 0.36, scale: 0.70, alpha: 0.86, z: 0.30),
  // 右边缘半出血卡
  (nx: 0.98, ny: 0.52, scale: 0.74, alpha: 0.88, z: 0.28),
];

/// 12 个中景星座分区锚点（手机竖屏），散落在前景之间的深空留白处（微缩精致尺寸 0.38x..0.56x）。
const List<({double nx, double ny, double scale, double alpha, double z})>
    _kMidgroundAnchors = [
  (nx: 0.28, ny: 0.19, scale: 0.48, alpha: 0.66, z: 0.46),
  (nx: 0.53, ny: 0.23, scale: 0.38, alpha: 0.52, z: 0.56),
  (nx: 0.91, ny: 0.20, scale: 0.46, alpha: 0.60, z: 0.48),
  (nx: 0.45, ny: 0.44, scale: 0.42, alpha: 0.56, z: 0.52),
  (nx: 0.15, ny: 0.73, scale: 0.54, alpha: 0.74, z: 0.40),
  (nx: 0.58, ny: 0.60, scale: 0.46, alpha: 0.64, z: 0.48),
  (nx: 0.92, ny: 0.84, scale: 0.52, alpha: 0.70, z: 0.42),
  (nx: 0.08, ny: 0.15, scale: 0.36, alpha: 0.48, z: 0.58),
  (nx: 0.62, ny: 0.89, scale: 0.48, alpha: 0.66, z: 0.45),
  (nx: 0.24, ny: 0.93, scale: 0.44, alpha: 0.58, z: 0.50),
  (nx: 0.34, ny: 0.66, scale: 0.38, alpha: 0.50, z: 0.55),
  (nx: 0.84, ny: 0.10, scale: 0.34, alpha: 0.44, z: 0.60),
];

/// 桌面宽屏（16:9 / 超宽屏）10 个错落零重叠前景焦点锚点：铺满宽幅视口且与左侧边栏保持安全留白
const List<({double nx, double ny, double scale, double alpha, double z})>
    _kWideForegroundAnchors = [
  (nx: 0.76, ny: 0.34, scale: 1.24, alpha: 1.0, z: 0.12),
  (nx: 0.24, ny: 0.32, scale: 1.04, alpha: 1.0, z: 0.16),
  (nx: 0.50, ny: 0.46, scale: 1.12, alpha: 1.0, z: 0.14),
  (nx: 0.11, ny: 0.64, scale: 0.90, alpha: 1.0, z: 0.22),
  (nx: 0.36, ny: 0.76, scale: 0.96, alpha: 1.0, z: 0.19),
  (nx: 0.65, ny: 0.73, scale: 0.98, alpha: 1.0, z: 0.18),
  (nx: 0.90, ny: 0.58, scale: 0.92, alpha: 1.0, z: 0.21),
  (nx: 0.86, ny: 0.86, scale: 0.82, alpha: 0.96, z: 0.26),
  (nx: 0.09, ny: 0.23, scale: 0.78, alpha: 0.92, z: 0.28),
  (nx: 0.91, ny: 0.22, scale: 0.80, alpha: 0.92, z: 0.27),
];

/// 桌面宽屏 20 个中景星座分布锚点，填满大屏深空层次感
const List<({double nx, double ny, double scale, double alpha, double z})>
    _kWideMidgroundAnchors = [
  (nx: 0.17, ny: 0.15, scale: 0.54, alpha: 0.72, z: 0.44),
  (nx: 0.36, ny: 0.17, scale: 0.58, alpha: 0.76, z: 0.40),
  (nx: 0.54, ny: 0.16, scale: 0.52, alpha: 0.68, z: 0.46),
  (nx: 0.67, ny: 0.14, scale: 0.46, alpha: 0.62, z: 0.50),
  (nx: 0.83, ny: 0.13, scale: 0.48, alpha: 0.64, z: 0.48),
  (nx: 0.06, ny: 0.44, scale: 0.52, alpha: 0.66, z: 0.46),
  (nx: 0.19, ny: 0.53, scale: 0.48, alpha: 0.64, z: 0.50),
  (nx: 0.35, ny: 0.48, scale: 0.54, alpha: 0.70, z: 0.44),
  (nx: 0.63, ny: 0.43, scale: 0.50, alpha: 0.66, z: 0.48),
  (nx: 0.84, ny: 0.42, scale: 0.46, alpha: 0.60, z: 0.52),
  (nx: 0.96, ny: 0.40, scale: 0.44, alpha: 0.56, z: 0.54),
  (nx: 0.23, ny: 0.80, scale: 0.56, alpha: 0.74, z: 0.42),
  (nx: 0.48, ny: 0.84, scale: 0.52, alpha: 0.70, z: 0.45),
  (nx: 0.58, ny: 0.60, scale: 0.46, alpha: 0.60, z: 0.52),
  (nx: 0.76, ny: 0.62, scale: 0.52, alpha: 0.68, z: 0.46),
  (nx: 0.96, ny: 0.74, scale: 0.48, alpha: 0.62, z: 0.50),
  (nx: 0.08, ny: 0.87, scale: 0.50, alpha: 0.66, z: 0.48),
  (nx: 0.43, ny: 0.29, scale: 0.44, alpha: 0.56, z: 0.54),
  (nx: 0.67, ny: 0.91, scale: 0.50, alpha: 0.66, z: 0.47),
  (nx: 0.28, ny: 0.94, scale: 0.46, alpha: 0.60, z: 0.52),
];

/// 每列在海报墙滚动时的胶片列差速度权重（中间列略快、外侧列略滞后，停下时磁吸回正）
const List<double> _kColVelocityWeights = <double>[
  -0.52,
  0.34,
  0.76,
  -0.28,
  0.48,
  -0.44,
  0.62,
  -0.36,
  0.40,
];

/// 计算第 [index] 张卡片在给定滚动位移 [scrollPixels] 下的精确姿态：
/// - `scrollPixels == 0`：深空分层星海（前景 6 张严格分区零重叠 + 中景微缩卡 + 远景深空微粒卡）
/// - `0 < scrollPixels < morphScrollDistance`：随手指上滑先由深空涌出、光学拉焦变清晰，再按错峰曲线丝滑飞入多列错落海报墙
/// - `scrollPixels >= morphScrollDistance`：100% 锁定为严丝合缝的错落无字海报墙（高阶模式叠加胶片列差惯性视差）
StarfieldWallCardPose computeStarfieldWallCardPose({
  required int index,
  required double scrollPixels,
  required StarfieldWallMetrics metrics,
  double ambientPhase = 0.0,
  double ambientAmplitude = 0.0,
  Offset tiltOffset = Offset.zero,
  double columnVelocityOffset = 0.0,
  bool enhancedEffects = true,
  bool isEcho = false,
  int? itemIndex,
}) {
  final cols = metrics.columns;
  final col = index % cols;
  final row = index ~/ cols;

  final clampedScroll = math.max(0.0, scrollPixels);
  final morphP =
      (clampedScroll / metrics.morphScrollDistance).clamp(0.0, 1.0);
  final wallScroll = math.max(0.0, clampedScroll - metrics.morphScrollDistance);

  // 高阶模式海报墙列差弹性偏移（停下后归零，零破坏静止对齐）
  final colVelShift = enhancedEffects
      ? _kColVelocityWeights[col % _kColVelocityWeights.length] *
          columnVelocityOffset
      : 0.0;

  final targetX = metrics.wallCenterX(col);
  final targetY = metrics.wallCenterY(col, row, wallScroll) + colVelShift;

  // 少片分类的深空氛围虚影在聚合成墙前完全消融，绝不出现在海报墙中
  if (isEcho && morphP >= 0.72) {
    return StarfieldWallCardPose(
      index: index,
      centerX: targetX,
      centerY: targetY,
      scale: 0.2,
      opacity: 0.0,
      dimAmount: 0.5,
      zOrder: 0.95,
      interactive: false,
      isEcho: true,
      itemIndex: itemIndex,
    );
  }

  // 已完全聚合成错落海报墙：返回海报墙格位（高阶陀螺仪倾斜时附带细腻微视差与 3D 倾角）
  final maxStarfieldCards = metrics.maxStarfieldCards;
  if (morphP >= 0.999) {
    final hasWallTilt = enhancedEffects &&
        (tiltOffset.dx.abs() > 0.002 || tiltOffset.dy.abs() > 0.002);
    final colDepth =
        _kColVelocityWeights[col % _kColVelocityWeights.length] * 4.2;
    return StarfieldWallCardPose(
      index: index,
      centerX: targetX + (hasWallTilt ? tiltOffset.dx * 3.2 : 0.0),
      centerY: targetY + (hasWallTilt ? tiltOffset.dy * colDepth : 0.0),
      scale: 1.0,
      opacity: 1.0,
      dimAmount: 0.0,
      zOrder: 0.2,
      interactive: true,
      blurSigma: 0.0,
      tiltX: hasWallTilt ? tiltOffset.dx * 0.075 : 0.0,
      tiltY: hasWallTilt ? tiltOffset.dy * 0.062 : 0.0,
      isEcho: false,
      itemIndex: itemIndex,
    );
  }

  if (index >= maxStarfieldCards) {
    // 第 30 张之后的卡片在接近海报墙成型时从底部柔和补位进入网格
    final lateT = ((morphP - 0.62) / 0.38).clamp(0.0, 1.0);
    final eased = Curves.easeOutCubic.transform(lateT);
    return StarfieldWallCardPose(
      index: index,
      centerX: targetX,
      centerY: targetY + (1.0 - eased) * 56.0,
      scale: 0.88 + 0.12 * eased,
      opacity: eased,
      dimAmount: 0.0,
      zOrder: 0.5,
      interactive: eased > 0.6,
      itemIndex: itemIndex,
    );
  }

  // --- 计算该卡片在 scroll == 0 时的 3D 星海起始状态 ---
  double spaceX;
  double spaceY;
  double spaceScale;
  double spaceAlpha;
  double spaceZ;
  double tierDelay;

  final w = metrics.viewport.width;
  final h = metrics.viewport.height;
  final isWide = metrics.isWideViewport;
  final fgAnchors = isWide ? _kWideForegroundAnchors : _kForegroundAnchors;
  final mgAnchors = isWide ? _kWideMidgroundAnchors : _kMidgroundAnchors;
  // 少片分类（3/4 列）单列卡本身更宽，适当折算前景倍率防止 3 列时大卡撑得太满
  final fgSizeNormalize = isWide ? 1.0 : (5.0 / cols).clamp(0.68, 1.0);

  if (index < fgAnchors.length) {
    final a = fgAnchors[index];
    spaceX = a.nx * w;
    spaceY = a.ny * h;
    spaceScale = a.scale * fgSizeNormalize;
    spaceAlpha = a.alpha;
    spaceZ = a.z;
    tierDelay = 0.06 + (index % 6) * 0.022;
  } else if (index < fgAnchors.length + mgAnchors.length) {
    final a = mgAnchors[index - fgAnchors.length];
    spaceX = a.nx * w;
    spaceY = a.ny * h;
    spaceScale = a.scale * (0.85 + 0.15 * fgSizeNormalize);
    spaceAlpha = a.alpha;
    spaceZ = a.z;
    tierDelay = 0.10 + (index % 6) * 0.026;
  } else {
    // 深空星团层：宽屏横向铺满整个深空画幅，竖屏落于中下部深空
    final k = index - (fgAnchors.length + mgAnchors.length);
    final totalDeep =
        math.max(1, maxStarfieldCards - (fgAnchors.length + mgAnchors.length));
    final bandX = ((k * 0.61803398875) % 1.0);
    final bandY = (k / totalDeep);
    spaceX = (isWide ? (0.04 + bandX * 0.92) : (-0.04 + bandX * 1.08)) * w;
    spaceY = (isWide ? (0.08 + bandY * 0.86) : (0.54 + bandY * 0.54)) * h;
    spaceScale = (isWide ? (0.24 + (k % 5) * 0.045) : (0.18 + (k % 5) * 0.045)) *
        (0.82 + 0.18 * fgSizeNormalize);
    spaceAlpha = isWide
        ? (0.24 + (1.0 - (bandY - 0.5).abs() * 1.4).clamp(0.0, 1.0) * 0.24)
        : (0.16 + (1.0 - bandY) * 0.24);
    spaceZ = 0.66 + bandY * 0.30;
    tierDelay = 0.14 + (row * 0.028).clamp(0.0, 0.24);
  }

  // 图一深空星海态分层失重漂浮呼吸（所有频率均为整数倍，2π 无缝闭环零跳帧；聚合成墙过程中平滑归零）
  final morphFloatGate = (1.0 - morphP * 1.8).clamp(0.0, 1.0);
  final floatFade = morphFloatGate * ambientAmplitude.clamp(0.0, 1.0);
  if (floatFade > 0.001) {
    final phaseA = index * 1.37 + 0.42;
    final phaseB = index * 2.13 + 1.15;
    final phaseC = index * 0.89 + 2.31;
    if (index < fgAnchors.length) {
      // 前景焦点大卡：克制轻柔的原地失重浮动 + 呼吸微缩，便于瞄准点击且严格保持零重叠
      spaceY += math.sin(ambientPhase * 2.0 + phaseA) * 7.5 * floatFade;
      spaceX += math.cos(ambientPhase + phaseB) * 4.5 * floatFade;
      spaceScale *= 1.0 + math.sin(ambientPhase * 2.0 + phaseC) * 0.022 * floatFade;
    } else if (index < fgAnchors.length + mgAnchors.length) {
      // 中景微缩卡：更舒展的深空流淌漂移 + 星光呼吸，衬托前景立体景深
      spaceY += (math.sin(ambientPhase * 2.0 + phaseA) * 14.0 +
              math.cos(ambientPhase + phaseB) * 5.0) *
          floatFade;
      spaceX += math.cos(ambientPhase + phaseB) * 10.5 * floatFade;
      spaceScale *= 1.0 + math.sin(ambientPhase * 2.0 + phaseC) * 0.045 * floatFade;
      spaceAlpha =
          (spaceAlpha + math.sin(ambientPhase * 2.0 + phaseA) * 0.08 * floatFade)
              .clamp(0.18, 0.92);
    } else {
      // 远景深空星团微缩卡：缓慢星尘浮升 + 明暗微烁
      spaceY += (math.sin(ambientPhase + phaseA) * 19.0 +
              math.cos(ambientPhase * 2.0 + phaseB) * 7.0) *
          floatFade;
      spaceX += math.cos(ambientPhase + phaseB) * 13.5 * floatFade;
      spaceScale *= 1.0 + math.sin(ambientPhase * 2.0 + phaseC) * 0.075 * floatFade;
      spaceAlpha =
          (spaceAlpha + math.sin(ambientPhase * 3.0 + phaseA) * 0.10 * floatFade)
              .clamp(0.08, 0.65);
    }
  }

  // 陀螺仪 + 加速度计裸眼 3D 景深视差：以中景焦平面 (z ≈ 0.50) 为支点，前景与深空大幅反向分层滑移
  double cardTiltX = 0.0;
  double cardTiltY = 0.0;
  if (enhancedEffects &&
      (tiltOffset.dx.abs() > 0.001 || tiltOffset.dy.abs() > 0.001)) {
    final depthLever = (0.50 - spaceZ); // 前景 +0.38，远景 -0.42
    spaceX += tiltOffset.dx * depthLever * 115.0 * morphFloatGate;
    spaceY += tiltOffset.dy * depthLever * 88.0 * morphFloatGate;
    final rotStrength =
        (1.0 - spaceZ * 0.42) * (0.38 + 0.62 * morphFloatGate);
    cardTiltX = tiltOffset.dx * 0.22 * rotStrength;
    cardTiltY = tiltOffset.dy * 0.18 * rotStrength;
  }

  // 阶段 1 (morphP 0.0 -> 0.45)：深空推进涌出感（深层微缩海报先向上浮起并提亮放大）
  final surgeWave = math.sin(morphP * math.pi).clamp(0.0, 1.0);
  final surgedY = spaceY - surgeWave * (34.0 + spaceZ * 56.0);
  final surgedScale = spaceScale * (1.0 + surgeWave * spaceZ * 0.65);
  final surgedAlpha =
      (spaceAlpha + surgeWave * spaceZ * 0.42).clamp(0.0, 1.0);

  // 阶段 2：按错峰窗口丝滑磁吸收拢到错落海报墙的精确格位
  final startT = tierDelay.clamp(0.0, 0.38);
  final span = (1.0 - startT).clamp(0.45, 1.0);
  final localT = ((morphP - startT) / span).clamp(0.0, 1.0);
  final lockT = Curves.easeInOutCubic.transform(localT);

  final cx = surgedX(spaceX, targetX, surgeWave, spaceZ) +
      (targetX - surgedX(spaceX, targetX, surgeWave, spaceZ)) * lockT;
  final cy = surgedY + (targetY - surgedY) * lockT;
  final scale = surgedScale + (1.0 - surgedScale) * lockT;
  var opacity =
      (surgedAlpha + (1.0 - surgedAlpha) * Curves.easeOut.transform(localT))
          .clamp(0.0, 1.0);

  // 远景深空压暗随聚合渐消，成型后 100% 通透原色
  final rawDim = ((spaceZ - 0.30) * 0.65).clamp(0.0, 0.48);
  var dimAmount = rawDim * (1.0 - lockT);
  final zOrder = spaceZ * (1.0 - lockT) + 0.2 * lockT;

  // 高阶电影摄影机光学拉焦（Rack Focus）：中远景焦外柔和散景，随推进成墙实时变锐利
  final rawBlur = enhancedEffects
      ? ((spaceZ - 0.36) * 4.2).clamp(0.0, 2.6)
      : 0.0;
  var blurSigma = rawBlur * (1.0 - lockT);

  if (isEcho) {
    final echoFade = (1.0 - morphP * 1.45).clamp(0.0, 1.0);
    opacity = (opacity * 0.48 * echoFade).clamp(0.0, 0.52);
    dimAmount = math.max(dimAmount, 0.36);
    if (enhancedEffects) {
      blurSigma = math.max(blurSigma, 1.6 * echoFade);
    }
  }

  return StarfieldWallCardPose(
    index: index,
    centerX: cx,
    centerY: cy,
    scale: scale,
    opacity: opacity,
    dimAmount: dimAmount,
    zOrder: zOrder,
    interactive: !isEcho && opacity >= 0.38 && scale >= 0.34,
    blurSigma: blurSigma,
    tiltX: cardTiltX,
    tiltY: cardTiltY,
    isEcho: isEcho,
    itemIndex: itemIndex,
  );
}

double surgedX(double spaceX, double targetX, double surgeWave, double spaceZ) {
  // 深层海报在涌出阶段微微向各自网格列靠拢，轨迹更顺滑自然
  return spaceX + (targetX - spaceX) * (surgeWave * 0.18 * spaceZ);
}

class _HitCandidate {
  const _HitCandidate({required this.item, required this.bounds});

  final MediaItem item;
  final Rect bounds;
}

/// 冬温「星海 → 5 列错落无字海报墙」沉浸视图（对标 PlutoFish 参考视频）：
/// - 纯黑 `#000000` OLED 深空 + 针尖星尘 + 0° 严格垂直微缩海报
/// - 首屏 6 张前景海报严格分区零重叠，停留图一深空态时呈现分层失重缓慢漂浮呼吸，中远景与星尘轻柔流动
/// - 原生 120Hz `BouncingScrollPhysics` 滚动驱动：上滑由 3D 星海实时收拢拼成 5 列错落无字海报墙，
///   继续上滑无缝无限浏览全库，下滑随时散回深空星海
/// - 成墙、切走 Tab、打开快览卡或选库面板时自动停帧（0 FPS 零额外耗电）
/// - 顶部左右对称极简胶囊：左上「当前片库 ▾」一键弹深空毛玻璃选库面板（含收藏/排序），右上「网格」切回标准视图
class StarfieldPosterGalaxy extends StatefulWidget {
  const StarfieldPosterGalaxy({
    super.key,
    required this.items,
    required this.imageHeaders,
    required this.title,
    required this.totalCount,
    required this.isActive,
    required this.onExitGalaxy,
    required this.onOpenDetail,
    this.onQuickPlay,
    this.onRequestMore,
    this.libraries = const [],
    this.selectedLibraryId,
    this.onlyFavorites = false,
    this.sortBy = 'DateLastContentAdded',
    this.loading = false,
    this.enhancedEffects = true,
    this.gyroParallaxEnabled = true,
    this.entryToken = 0,
    this.onSelectLibrary,
    this.onSelectFavorites,
    this.onChangeSort,
  });

  final List<MediaItem> items;
  final Map<String, String> imageHeaders;
  final String title;
  final int totalCount;
  final bool isActive;
  final VoidCallback onExitGalaxy;
  final ValueChanged<MediaItem> onOpenDetail;
  final ValueChanged<MediaItem>? onQuickPlay;
  final VoidCallback? onRequestMore;

  /// 可选媒体库列表与当前筛选状态（用于左上角对称极简胶囊 + 深空毛玻璃选库面板）
  final List<MediaLibrary> libraries;
  final String? selectedLibraryId;
  final bool onlyFavorites;
  final String sortBy;
  final bool loading;

  /// 星海高阶影院视效开关（光学景深拉焦、动态星云、列差惯性、陀螺仪 3D 视差；关闭则省电轻量 0 FPS）
  final bool enhancedEffects;

  /// 手机陀螺仪裸眼 3D 视差开关
  final bool gyroParallaxEnabled;

  /// 首页点分类进入或显式重置入场时递增，触发回顶深空并重播星海浮现动效
  final int entryToken;

  final ValueChanged<String?>? onSelectLibrary;
  final VoidCallback? onSelectFavorites;
  final ValueChanged<String>? onChangeSort;

  @override
  State<StarfieldPosterGalaxy> createState() => _StarfieldPosterGalaxyState();
}

class _StarfieldPosterGalaxyState extends State<StarfieldPosterGalaxy>
    with TickerProviderStateMixin {
  final ScrollController _scrollCtrl = ScrollController();
  late final AnimationController _introCtrl;
  late final AnimationController _ambientCtrl;
  late final ValueNotifier<int> _physicsTick;
  Ticker? _springTicker;
  Duration _lastSpringElapsed = Duration.zero;

  Timer? _hintFadeTimer;
  bool _showWhisperHint = true;
  bool _pickerOpen = false;
  double _lastMorphDistance = 540.0;

  // 加速度计（持续重力倾角）+ 陀螺仪（手腕瞬时响应）双传感器融合 + 二阶临界阻尼弹簧平滑器（120Hz 零拍频抖动）
  StreamSubscription<AccelerometerEvent>? _accelSub;
  StreamSubscription<GyroscopeEvent>? _gyroSub;
  DateTime? _lastAccelHwTs;
  DateTime? _lastGyroHwTs;
  double _lastAmbientTickVal = 0.0;
  Offset? _accelBase;
  Offset _gravTilt = Offset.zero;
  Offset _gyroKick = Offset.zero;
  Offset _targetTilt = Offset.zero;
  Offset _smoothTilt = Offset.zero;
  Offset _tiltVelocity = Offset.zero;

  // 海报墙胶片列差弹性状态（停下后指数衰减归零并自动停帧）
  double _lastScrollOffset = 0.0;
  double _columnVelOffset = 0.0;

  MediaItem? _previewItem;

  /// 清晰圆角预烘焙 GPU 纹理缓存（RepaintBoundary 包裹在 ClipRRect 与细描边最外层，每帧 0 裁剪开销）
  final Map<String, Widget> _posterTileCache = <String, Widget>{};

  /// 焦外散景预烘焙 GPU 纹理缓存（ImageFiltered.blur 仅首次光栅化 1 次，运动中 0 模糊着色器开销）
  final Map<String, Widget> _softPosterTileCache = <String, Widget>{};

  /// 记录当前帧按由远到近排好序的可点击海报包围盒，用于视口点击精准命中
  List<_HitCandidate> _hitCandidates = const [];

  bool get _canSwitchLibrary =>
      widget.onSelectLibrary != null || widget.onSelectFavorites != null;

  bool get _activeIsRemux {
    if (widget.onlyFavorites || widget.selectedLibraryId == null) return false;
    for (final lib in widget.libraries) {
      if (lib.id == widget.selectedLibraryId) return lib.isRemuxLibrary;
    }
    return false;
  }

  double get _currentMorphP {
    if (!_scrollCtrl.hasClients || _lastMorphDistance <= 0) return 0.0;
    return (_scrollCtrl.offset / _lastMorphDistance).clamp(0.0, 1.0);
  }

  bool get _shouldAnimateAmbient =>
      widget.enhancedEffects &&
      widget.isActive &&
      widget.items.isNotEmpty &&
      _previewItem == null &&
      !_pickerOpen &&
      _currentMorphP < 0.82;

  bool get _shouldListenGyro =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.iOS) &&
      widget.enhancedEffects &&
      widget.gyroParallaxEnabled &&
      widget.isActive &&
      widget.items.isNotEmpty &&
      _previewItem == null &&
      !_pickerOpen;

  void _syncAmbientTicker() {
    if (!mounted) return;
    if (_shouldAnimateAmbient) {
      if (!_ambientCtrl.isAnimating) {
        _lastAmbientTickVal = _ambientCtrl.value;
        _ambientCtrl.repeat();
      }
      // _ambientCtrl 已在逐帧 vsync 驱动物理弹簧，停掉 _springTicker 杜绝双 Ticker 抢帧
      if (_springTicker?.isActive ?? false) {
        _springTicker!.stop();
      }
    } else {
      if (_ambientCtrl.isAnimating) {
        _ambientCtrl.stop();
      }
      // 若在海报墙仍有残余列差速度或倾角未收敛，由单一 _springTicker 收尾后立即停帧
      if (_hasPendingPhysics) {
        _ensureSpringRunning();
      }
    }
    _syncGyroSubscription();
  }

  bool get _hasPendingPhysics =>
      _columnVelOffset.abs() > 0.08 ||
      _gyroKick.distance > 0.003 ||
      (_smoothTilt - _targetTilt).distance > 0.0015 ||
      _tiltVelocity.distance > 0.01;

  void _syncGyroSubscription() {
    if (!mounted) return;
    if (_shouldListenGyro) {
      // ~72Hz 硬件采样配合二阶临界阻尼弹簧插值，完美喂满 120Hz 屏幕且不拥塞平台通道
      const sensorPeriod = Duration(milliseconds: 14);
      if (_accelSub == null) {
        _lastAccelHwTs = null;
        _accelBase = null;
        try {
          _accelSub = accelerometerEventStream(
            samplingPeriod: sensorPeriod,
          ).listen(
            _onAccelEvent,
            onError: (_) {
              _accelSub?.cancel();
              _accelSub = null;
            },
            cancelOnError: false,
          );
        } catch (_) {
          _accelSub = null;
        }
      }
      if (_gyroSub == null) {
        _lastGyroHwTs = null;
        try {
          _gyroSub = gyroscopeEventStream(
            samplingPeriod: sensorPeriod,
          ).listen(
            _onGyroEvent,
            onError: (_) {
              _gyroSub?.cancel();
              _gyroSub = null;
            },
            cancelOnError: false,
          );
        } catch (_) {
          _gyroSub = null;
        }
      }
    } else {
      _accelSub?.cancel();
      _accelSub = null;
      _gyroSub?.cancel();
      _gyroSub = null;
      _lastAccelHwTs = null;
      _lastGyroHwTs = null;
      _accelBase = null;
      _gravTilt = Offset.zero;
      _gyroKick = Offset.zero;
      _tiltVelocity = Offset.zero;
      if (_targetTilt != Offset.zero || _smoothTilt != Offset.zero) {
        _targetTilt = Offset.zero;
        _smoothTilt = Offset.zero;
      }
    }
  }

  void _updateCombinedSensorTilt() {
    final next = Offset(
      (_gravTilt.dx + _gyroKick.dx).clamp(-1.0, 1.0),
      (_gravTilt.dy + _gyroKick.dy).clamp(-1.0, 1.0),
    );
    // 死区滤波：手机平放静止时过滤微弱底噪，避免无效唤醒高刷帧
    if ((next - _targetTilt).distance > 0.003 ||
        (_smoothTilt - next).distance > 0.005) {
      _targetTilt = next;
      _ensureSpringRunning();
    }
  }

  void _onAccelEvent(AccelerometerEvent e) {
    if (!mounted || !_shouldListenGyro) return;
    if (!e.x.isFinite || !e.y.isFinite) return;
    // 使用硬件传感器微秒时间戳而非 Dart 墙钟时间，彻底免疫 UI 队列突发包导致的时间步长抖动
    final hwTs = e.timestamp;
    final dt = _lastAccelHwTs == null
        ? 0.014
        : (hwTs.difference(_lastAccelHwTs!).inMicroseconds / 1e6)
            .clamp(0.004, 0.08);
    _lastAccelHwTs = hwTs;

    final raw = Offset(e.x, e.y);
    if (_accelBase == null) {
      _accelBase = raw;
      return;
    }
    final baseAlpha = (1.0 - math.exp(-dt * 0.22)).clamp(0.001, 0.05);
    _accelBase = Offset.lerp(_accelBase!, raw, baseAlpha);

    final dx = (-(raw.dx - _accelBase!.dx) / 2.15).clamp(-1.0, 1.0);
    final dy = ((raw.dy - _accelBase!.dy) / 2.35).clamp(-1.0, 1.0);
    _gravTilt = Offset(dx, dy);
    _updateCombinedSensorTilt();
  }

  void _onGyroEvent(GyroscopeEvent e) {
    if (!mounted || !_shouldListenGyro) return;
    if (!e.x.isFinite || !e.y.isFinite) return;
    final hwTs = e.timestamp;
    final dt = _lastGyroHwTs == null
        ? 0.014
        : (hwTs.difference(_lastGyroHwTs!).inMicroseconds / 1e6)
            .clamp(0.004, 0.06);
    _lastGyroHwTs = hwTs;
    _gyroKick = Offset(
      (_gyroKick.dx + e.y * dt * 2.25).clamp(-0.75, 0.75),
      (_gyroKick.dy + e.x * dt * 2.25).clamp(-0.75, 0.75),
    );
    _updateCombinedSensorTilt();
  }

  void _ensureSpringRunning() {
    if (!mounted || !widget.enhancedEffects) return;
    // 若 _ambientCtrl 已在逐帧 vsync 运行，则直接借用其帧回调推进弹簧，绝不启动第二个 Ticker
    if (_ambientCtrl.isAnimating) return;
    final ticker = _springTicker;
    if (ticker != null && !ticker.isActive) {
      _lastSpringElapsed = Duration.zero;
      ticker.start();
    }
  }

  /// 在单一 vsync 帧内推进二阶临界阻尼弹簧与列差回弹（C¹ 连续速度曲线，消除 50/72Hz 传感器进 120Hz 屏的阶梯顿挫）
  bool _stepPhysics(double dt) {
    var dirty = false;

    // 1. 海报墙列差弹性指数衰减回正
    if (_columnVelOffset.abs() > 0.08) {
      _columnVelOffset *= math.exp(-dt * 9.5);
      if (_columnVelOffset.abs() <= 0.08) _columnVelOffset = 0.0;
      dirty = true;
    } else if (_columnVelOffset != 0.0) {
      _columnVelOffset = 0.0;
      dirty = true;
    }

    // 2. 二阶临界阻尼弹簧（omega = 18.0）平滑驱动 3D 倾角，速度连续无折角
    if (widget.enhancedEffects && widget.gyroParallaxEnabled) {
      if (_gyroKick != Offset.zero) {
        final kickDecay = math.exp(-dt * 3.2);
        _gyroKick = Offset(_gyroKick.dx * kickDecay, _gyroKick.dy * kickDecay);
        if (_gyroKick.distance < 0.0025) _gyroKick = Offset.zero;
        if (_accelSub != null || _gyroSub != null) {
          _targetTilt = Offset(
            (_gravTilt.dx + _gyroKick.dx).clamp(-1.0, 1.0),
            (_gravTilt.dy + _gyroKick.dy).clamp(-1.0, 1.0),
          );
        }
      }

      const omega = 18.0;
      final errX = _targetTilt.dx - _smoothTilt.dx;
      final errY = _targetTilt.dy - _smoothTilt.dy;
      if (errX.abs() > 0.0008 ||
          errY.abs() > 0.0008 ||
          _tiltVelocity.distance > 0.006) {
        // 解析解精确步进临界阻尼弹簧：x(t+dt) = target + (x0 + (v0 + w*x0)*dt) * e^(-w*dt)，绝对稳定不发散
        final expTerm = math.exp(-omega * dt);
        final x0 = -errX;
        final y0 = -errY;
        final cX = _tiltVelocity.dx + omega * x0;
        final cY = _tiltVelocity.dy + omega * y0;
        final nx = _targetTilt.dx + (x0 + cX * dt) * expTerm;
        final ny = _targetTilt.dy + (y0 + cY * dt) * expTerm;
        final nvx = (cX - omega * (x0 + cX * dt)) * expTerm;
        final nvy = (cY - omega * (y0 + cY * dt)) * expTerm;
        _smoothTilt = Offset(nx.clamp(-1.0, 1.0), ny.clamp(-1.0, 1.0));
        _tiltVelocity = Offset(nvx, nvy);
        dirty = true;
      } else if (_smoothTilt != _targetTilt || _tiltVelocity != Offset.zero) {
        _smoothTilt = _targetTilt;
        _tiltVelocity = Offset.zero;
        dirty = true;
      }
    } else if (_smoothTilt != Offset.zero || _tiltVelocity != Offset.zero) {
      _smoothTilt = Offset.zero;
      _targetTilt = Offset.zero;
      _gravTilt = Offset.zero;
      _gyroKick = Offset.zero;
      _tiltVelocity = Offset.zero;
      dirty = true;
    }

    return dirty;
  }

  void _onAmbientTick() {
    if (!mounted) return;
    var deltaVal = _ambientCtrl.value - _lastAmbientTickVal;
    _lastAmbientTickVal = _ambientCtrl.value;
    if (deltaVal < 0) deltaVal += 1.0;
    final dt = (deltaVal * 36.0).clamp(0.004, 0.05);
    _stepPhysics(dt);
  }

  void _onSpringTick(Duration elapsed) {
    if (!mounted || _ambientCtrl.isAnimating) {
      _springTicker?.stop();
      return;
    }
    final dt = _lastSpringElapsed == Duration.zero
        ? (1.0 / 120.0)
        : ((elapsed - _lastSpringElapsed).inMicroseconds / 1e6)
            .clamp(0.004, 0.05);
    _lastSpringElapsed = elapsed;

    if (_stepPhysics(dt)) {
      _physicsTick.value++;
    } else {
      _springTicker?.stop();
    }
  }

  @override
  void initState() {
    super.initState();
    _physicsTick = ValueNotifier<int>(0);
    _springTicker = createTicker(_onSpringTick);
    // 刚切入星海视图、首页跳转或切换分类时播放 900ms 柔和深空浮现
    _introCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 900),
    );
    // 图一深空失重漂浮呼吸周期（36s 整数倍闭环，并作为单一主 vsync 时钟同步驱动二阶陀螺仪弹簧）
    _ambientCtrl = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 36),
    )..addListener(_onAmbientTick);
    if (widget.isActive) {
      _introCtrl.forward();
    } else {
      _introCtrl.value = 1.0;
    }
    _syncAmbientTicker();
    _scrollCtrl.addListener(_onScroll);
    _hintFadeTimer = Timer(const Duration(milliseconds: 2400), () {
      if (mounted && _showWhisperHint) {
        setState(() => _showWhisperHint = false);
      }
    });
  }

  @override
  void didUpdateWidget(covariant StarfieldPosterGalaxy oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.isActive && _introCtrl.isAnimating) {
      _introCtrl.stop();
    }
    if (!widget.isActive || !widget.enhancedEffects) {
      _springTicker?.stop();
      _columnVelOffset = 0.0;
      _targetTilt = Offset.zero;
      _smoothTilt = Offset.zero;
      _tiltVelocity = Offset.zero;
    }

    final entryTriggered = widget.entryToken != oldWidget.entryToken;
    final becameActive = !oldWidget.isActive && widget.isActive;
    final filterChanged = oldWidget.selectedLibraryId != widget.selectedLibraryId ||
        oldWidget.onlyFavorites != widget.onlyFavorites ||
        oldWidget.sortBy != widget.sortBy;
    final headChanged = oldWidget.items.isNotEmpty &&
        widget.items.isNotEmpty &&
        oldWidget.items.first.id != widget.items.first.id;
    final becamePopulated = oldWidget.items.isEmpty && widget.items.isNotEmpty;

    if (entryTriggered) {
      // 从首页点击媒体库或重置入口进入：必回深空星海首屏并播放完整入场浮现
      _pickerOpen = false;
      _previewItem = null;
      if (filterChanged || headChanged) {
        _posterTileCache.clear();
        _softPosterTileCache.clear();
      }
      if (_scrollCtrl.hasClients) {
        _scrollCtrl.jumpTo(0.0);
        _lastScrollOffset = 0.0;
      }
      if (widget.isActive) {
        _introCtrl.forward(from: 0.0);
      }
    } else if (filterChanged || headChanged) {
      _posterTileCache.clear();
      _softPosterTileCache.clear();
      _previewItem = null;
      if (_scrollCtrl.hasClients) {
        // 留在片库内点左上角切分类时：原本在海报墙就保持在海报墙顶部，在星海就保持星海顶部
        final wasInWall = _currentMorphP >= 0.82;
        final targetOffset = wasInWall ? _lastMorphDistance : 0.0;
        final clamped = targetOffset.clamp(
          0.0,
          _scrollCtrl.position.maxScrollExtent,
        );
        _scrollCtrl.jumpTo(clamped);
        _lastScrollOffset = clamped;
      }
      if (widget.isActive && widget.items.isNotEmpty) {
        _introCtrl.forward(from: 0.0);
      }
    } else if (becamePopulated && widget.isActive) {
      _introCtrl.forward(from: 0.0);
    } else if (becameActive && _currentMorphP < 0.25 && widget.items.isNotEmpty) {
      // 从其他 Tab 切回片库且处于星海首屏：柔和重播星海浮现动效
      _introCtrl.forward(from: 0.0);
    }
    _syncAmbientTicker();
  }

  @override
  void dispose() {
    _accelSub?.cancel();
    _gyroSub?.cancel();
    _hintFadeTimer?.cancel();
    _springTicker?.dispose();
    _physicsTick.dispose();
    _scrollCtrl.removeListener(_onScroll);
    _scrollCtrl.dispose();
    _introCtrl.dispose();
    _ambientCtrl.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (!_scrollCtrl.hasClients) return;
    final pos = _scrollCtrl.position;
    final delta = pos.pixels - _lastScrollOffset;
    _lastScrollOffset = pos.pixels;
    if (widget.enhancedEffects && delta.abs() > 0.3 && delta.abs() < 260.0) {
      // 将真实滚动速度注入胶片列差弹性，停手后迅速衰减归零
      _columnVelOffset =
          (_columnVelOffset * 0.62 + delta * 0.36).clamp(-22.0, 22.0);
      _ensureSpringRunning();
    }
    if (_showWhisperHint && pos.pixels > 20) {
      setState(() => _showWhisperHint = false);
    }
    if (pos.pixels >= pos.maxScrollExtent - 520) {
      widget.onRequestMore?.call();
    }
    _syncAmbientTicker();
  }

  void _handleViewportTap(Offset localPosition) {
    if (_previewItem != null || _pickerOpen) return;
    // 从最近景往最远景逆序命中
    for (var i = _hitCandidates.length - 1; i >= 0; i--) {
      final candidate = _hitCandidates[i];
      if (candidate.bounds.contains(localPosition)) {
        HapticFeedback.selectionClick();
        setState(() => _previewItem = candidate.item);
        _syncAmbientTicker();
        return;
      }
    }
  }

  void _closePreview() {
    if (_previewItem == null) return;
    setState(() => _previewItem = null);
    _syncAmbientTicker();
  }

  void _togglePicker() {
    HapticFeedback.selectionClick();
    setState(() {
      _pickerOpen = !_pickerOpen;
      if (_pickerOpen) _previewItem = null;
    });
    _syncAmbientTicker();
  }

  void _closePicker() {
    if (!_pickerOpen) return;
    setState(() => _pickerOpen = false);
    _syncAmbientTicker();
  }

  /// 清晰圆角预烘焙 GPU 纹理层（RepaintBoundary 在最外层：圆角裁剪与细描边只光栅化一次，动画帧 0 裁剪开销）
  Widget _cachedPosterSurface(MediaItem item, int decodeWidth) {
    return _posterTileCache.putIfAbsent(item.id, () {
      const radius = 6.5;
      return RepaintBoundary(
        child: DecoratedBox(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(radius),
            border: Border.all(
              color: Colors.white.withValues(alpha: 0.09),
              width: 0.5,
            ),
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(radius),
            child: _CleanWallPosterSurface(
              item: item,
              imageHeaders: widget.imageHeaders,
              memCacheWidth: decodeWidth,
            ),
          ),
        ),
      );
    });
  }

  /// 焦外散景预烘焙 GPU 纹理层（ImageFiltered.blur 仅在加载时渲染 1 次并缓存为 GPU 纹理，120Hz 运动中 0 模糊开销！）
  Widget _cachedSoftPosterSurface(MediaItem item, int decodeWidth) {
    return _softPosterTileCache.putIfAbsent(item.id, () {
      const radius = 6.5;
      final softDecodeW = (decodeWidth * 0.55).round().clamp(96, 200);
      Widget inner = _CleanWallPosterSurface(
        item: item,
        imageHeaders: widget.imageHeaders,
        memCacheWidth: softDecodeW,
      );
      if (!kIsWeb && defaultTargetPlatform != TargetPlatform.linux) {
        inner = ImageFiltered(
          imageFilter: ImageFilter.blur(
            sigmaX: 1.75,
            sigmaY: 1.75,
            tileMode: TileMode.decal,
          ),
          child: inner,
        );
      }
      return RepaintBoundary(
        child: ClipRRect(
          borderRadius: BorderRadius.circular(radius),
          child: Stack(
            fit: StackFit.expand,
            children: [
              inner,
              ColoredBox(color: Colors.black.withValues(alpha: 0.24)),
            ],
          ),
        ),
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    final mediaPadding = MediaQuery.paddingOf(context);
    final isWide = MediaQuery.sizeOf(context).width >= 800;

    return ClipRect(
      key: const ValueKey('starfield_poster_galaxy_clip'),
      child: ColoredBox(
        key: const ValueKey('starfield_poster_galaxy'),
        color: Colors.black,
        child: LayoutBuilder(
        builder: (context, constraints) {
          final metrics = StarfieldWallMetrics.forViewport(
            Size(constraints.maxWidth, constraints.maxHeight),
            topSafe: mediaPadding.top,
            bottomSafe: mediaPadding.bottom,
            itemCount: widget.items.length,
          );
          _lastMorphDistance = metrics.morphScrollDistance;
          final dpr = MediaQuery.devicePixelRatioOf(context).clamp(1.0, 4.0);
          final decodeW =
              (metrics.cardWidth * dpr * 1.45).round().clamp(320, 600);
          final totalExtent = metrics.totalScrollExtent(widget.items.length);
          final listenable = Listenable.merge([
            _scrollCtrl,
            _introCtrl,
            _ambientCtrl,
            _physicsTick,
          ]);

          final isFav = widget.onlyFavorites;
          final isRemux = _activeIsRemux;
          final nebulaPrimary = isFav
              ? const Color(0xFFBE185D)
              : isRemux
                  ? const Color(0xFFD97706)
                  : const Color(0xFF1D4ED8);
          final nebulaSecondary = isFav
              ? const Color(0xFF6D28D9)
              : isRemux
                  ? const Color(0xFF92400E)
                  : const Color(0xFF4338CA);

          return MouseRegion(
            onHover: (e) {
              if (!widget.enhancedEffects ||
                  !widget.gyroParallaxEnabled ||
                  _currentMorphP >= 0.82) {
                return;
              }
              final nx =
                  ((e.localPosition.dx / math.max(1.0, constraints.maxWidth)) -
                          0.5) *
                      2.0;
              final ny =
                  ((e.localPosition.dy / math.max(1.0, constraints.maxHeight)) -
                          0.5) *
                      2.0;
              _targetTilt = Offset(nx.clamp(-1.0, 1.0), ny.clamp(-1.0, 1.0));
              _ensureSpringRunning();
            },
            onExit: (_) {
              if (_gyroSub == null && _targetTilt != Offset.zero) {
                _targetTilt = Offset.zero;
                _ensureSpringRunning();
              }
            },
            child: Stack(
            fit: StackFit.expand,
            children: [
              // 1. 滚动驱动的极光星云星尘背景 + 3D 星海 -> 自适应多列错落海报墙渲染层
              AnimatedBuilder(
                animation: listenable,
                builder: (_, __) {
                  final scroll =
                      _scrollCtrl.hasClients ? _scrollCtrl.offset : 0.0;
                  final morphP = (scroll / metrics.morphScrollDistance)
                      .clamp(0.0, 1.0);
                  final introT =
                      Curves.easeOutQuart.transform(_introCtrl.value);
                  final ambientPhase = _ambientCtrl.value * math.pi * 2.0;
                  final ambientAmp = widget.enhancedEffects ? introT : 0.0;
                  final tilt = widget.enhancedEffects && widget.gyroParallaxEnabled
                      ? _smoothTilt
                      : Offset.zero;

                  // 星尘随聚合成墙自然淡出为纯粹黑底，过渡中段（morphP ~ 0.35）浮现底部梦幻星团微粒
                  final starOpacity =
                      (0.72 * (1.0 - Curves.easeIn.transform(morphP)) * introT)
                          .clamp(0.0, 1.0);
                  final clusterGlow =
                      (math.sin(morphP * math.pi) * 0.92).clamp(0.0, 1.0);
                  // 高阶模式动态极光星云：图一饱满柔和，聚合成墙后淡为极淡影院微辉
                  final nebulaStrength = widget.enhancedEffects
                      ? ((0.96 - morphP * 0.78) * introT).clamp(0.0, 1.0)
                      : 0.0;

                  final visiblePoses = <StarfieldWallCardPose>[];
                  final count = widget.items.length;
                  if (count > 0) {
                    // 精确裁剪可见索引范围：前 45 张参与星海变形；后续行按墙体滚动高度 O(1) 窗口裁剪
                    final wallScroll =
                        math.max(0.0, scroll - metrics.morphScrollDistance);
                    final minWallRow = math.max(
                      0,
                      ((wallScroll - metrics.rowStride * 2) ~/
                          metrics.rowStride),
                    );
                    final maxWallRow = ((wallScroll +
                                metrics.viewport.height +
                                metrics.rowStride * 2) ~/
                            metrics.rowStride) +
                        1;
                    final starLimit = metrics.maxStarfieldCards;
                    final maxIdx = math.min(
                      count,
                      math.max(starLimit, (maxWallRow + 1) * metrics.columns),
                    );

                    for (var i = 0; i < maxIdx; i++) {
                      if (morphP >= 0.999) {
                        final r = i ~/ metrics.columns;
                        if (r < minWallRow || r > maxWallRow) continue;
                      } else if (i >= starLimit) {
                        final r = i ~/ metrics.columns;
                        if (r > maxWallRow) continue;
                      }

                      final pose = computeStarfieldWallCardPose(
                        index: i,
                        scrollPixels: scroll,
                        metrics: metrics,
                        ambientPhase: ambientPhase,
                        ambientAmplitude: ambientAmp,
                        tiltOffset: tilt,
                        columnVelocityOffset: _columnVelOffset,
                        enhancedEffects: widget.enhancedEffects,
                      );
                      if (pose.opacity <= 0.02) continue;
                      final halfH = metrics.cardHeight * pose.scale * 0.55;
                      final halfW = metrics.cardWidth * pose.scale * 0.55;
                      if (pose.centerY + halfH < -24 ||
                          pose.centerY - halfH > metrics.viewport.height + 24 ||
                          pose.centerX + halfW < -24 ||
                          pose.centerX - halfW > metrics.viewport.width + 24) {
                        continue;
                      }
                      visiblePoses.add(pose);
                    }

                    // 少片分类（如追新 13–23 部 / 儿童 8 部）：图一深空态用极暗虚化剪影补足远景纵深，成墙前自动消融
                    final echoCutoff = metrics.isWideViewport ? 36 : 20;
                    if (count < echoCutoff && morphP < 0.72) {
                      final echoTarget = math.min(
                        metrics.maxStarfieldCards,
                        count + (metrics.isWideViewport ? 18 : 10),
                      );
                      for (var slot = count; slot < echoTarget; slot++) {
                        final echoPose = computeStarfieldWallCardPose(
                          index: slot,
                          scrollPixels: scroll,
                          metrics: metrics,
                          ambientPhase: ambientPhase,
                          ambientAmplitude: ambientAmp,
                          tiltOffset: tilt,
                          enhancedEffects: widget.enhancedEffects,
                          isEcho: true,
                          itemIndex: slot % count,
                        );
                        if (echoPose.opacity <= 0.02) continue;
                        visiblePoses.add(echoPose);
                      }
                    }
                  }

                  // 画家算法：由远到近绘制
                  visiblePoses.sort((a, b) => b.zOrder.compareTo(a.zOrder));

                  final nextHits = <_HitCandidate>[];
                  for (final pose in visiblePoses) {
                    if (pose.interactive && !pose.isEcho) {
                      nextHits.add(
                        _HitCandidate(
                          item: widget.items[pose.resolvedItemIndex],
                          bounds: pose.boundsFor(metrics),
                        ),
                      );
                    }
                  }
                  _hitCandidates = nextHits;

                  return Stack(
                    fit: StackFit.expand,
                    children: [
                      StarfieldBackdrop(
                        drift: scroll * 0.00055 +
                            (widget.enhancedEffects ? _ambientCtrl.value : 0.0),
                        twinklePhase: scroll * 0.012 +
                            (widget.enhancedEffects
                                ? _ambientCtrl.value * math.pi * 6.0
                                : 0.0),
                        opacity: starOpacity,
                        clusterIntensity: clusterGlow,
                        panOffset: -tilt * 1.15,
                        starCount: widget.enhancedEffects ? 124 : 96,
                        nebulaIntensity: nebulaStrength,
                        nebulaPhase: ambientPhase,
                        nebulaPrimary: nebulaPrimary,
                        nebulaSecondary: nebulaSecondary,
                        showShootingStars: widget.enhancedEffects,
                      ),
                      if (widget.loading && widget.items.isEmpty)
                        const Center(
                          child: CupertinoActivityIndicator(
                            color: Colors.white70,
                            radius: 13,
                          ),
                        )
                      else if (widget.items.isEmpty)
                        Center(
                          child: Text(
                            '当前分类暂无影片',
                            style: TextStyle(
                              fontSize: 14,
                              color: Colors.white.withValues(alpha: 0.52),
                            ),
                          ),
                        )
                      else
                        for (final pose in visiblePoses)
                          _buildCardWidget(
                            pose: pose,
                            item: widget.items[pose.resolvedItemIndex],
                            metrics: metrics,
                            decodeW: decodeW,
                            introT: introT,
                          ),
                    ],
                  );
                },
              ),

              // 2. 原生 120Hz 物理惯性滚动 + 视口点击透明触控层
              GestureDetector(
                behavior: HitTestBehavior.translucent,
                onTapUp: (d) => _handleViewportTap(d.localPosition),
                child: SingleChildScrollView(
                  key: const ValueKey('starfield_wall_scroller'),
                  controller: _scrollCtrl,
                  physics: const BouncingScrollPhysics(
                    parent: AlwaysScrollableScrollPhysics(),
                  ),
                  child: SizedBox(
                    width: metrics.viewport.width,
                    height: totalExtent,
                  ),
                ),
              ),

              // 3. 顶部与底部纯黑影院暗角柔化遮罩（还原参考视频上下边缘深邃渐隐）
              Positioned(
                left: 0,
                right: 0,
                top: 0,
                height: mediaPadding.top + 56,
                child: const IgnorePointer(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [
                          Color(0xE0000000),
                          Color(0x66000000),
                          Colors.transparent,
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                height: (isWide ? 68.0 : 104.0) + mediaPadding.bottom,
                child: const IgnorePointer(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.bottomCenter,
                        end: Alignment.topCenter,
                        colors: [
                          Color(0xF0000000),
                          Color(0x88000000),
                          Colors.transparent,
                        ],
                      ),
                    ),
                  ),
                ),
              ),

              // 4. 顶部左右对称极简胶囊：左上「当前片库 ▾」+ 右上「网格」（零臃肿顶栏，不挡海报）
              if (_canSwitchLibrary)
                Positioned(
                  top: mediaPadding.top + 10,
                  left: isWide ? 24 : 12,
                  child: _buildLibraryCapsule(
                    maxWidth: (constraints.maxWidth - (isWide ? 180 : 126))
                        .clamp(112.0, 220.0),
                  ),
                ),
              Positioned(
                top: mediaPadding.top + 10,
                right: isWide ? 24 : 12,
                child: CinemaPressScale(
                  pressedScale: 0.94,
                  onTap: widget.onExitGalaxy,
                  child: Container(
                    key: const ValueKey('galaxy_exit_btn'),
                    height: 30,
                    padding: const EdgeInsets.symmetric(horizontal: 11),
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.52),
                      borderRadius: BorderRadius.circular(99),
                      border: Border.all(
                        color: Colors.white.withValues(alpha: 0.16),
                        width: 0.6,
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          CupertinoIcons.square_grid_2x2,
                          size: 13,
                          color: Colors.white.withValues(alpha: 0.88),
                        ),
                        const SizedBox(width: 5),
                        Text(
                          '网格',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: Colors.white.withValues(alpha: 0.90),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),

              // 5. 首次进入 2.4 秒后或一滑动即自动消失的无框轻语提示（绝不常驻挡海报）
              Positioned(
                left: 16,
                right: 16,
                bottom: (isWide ? 22.0 : 72.0) + mediaPadding.bottom,
                child: IgnorePointer(
                  child: AnimatedOpacity(
                    duration: const Duration(milliseconds: 380),
                    opacity: (_showWhisperHint &&
                            _previewItem == null &&
                            !_pickerOpen &&
                            widget.items.isNotEmpty)
                        ? 1.0
                        : 0.0,
                    child: Text(
                      '上滑聚合成海报墙',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w500,
                        letterSpacing: 1.1,
                        color: Colors.white.withValues(alpha: 0.54),
                      ),
                    ),
                  ),
                ),
              ),

              // 6. 点击左上角分类胶囊弹出的深空毛玻璃选库 & 排序面板
              if (_pickerOpen)
                _buildLibraryPickerOverlay(
                  isWide: isWide,
                  bottomSafe: mediaPadding.bottom,
                ),

              // 7. 点击任意海报弹出的磨砂快览浮层
              if (_previewItem != null)
                _buildQuickPreviewOverlay(
                  _previewItem!,
                  isWide: isWide,
                  bottomSafe: mediaPadding.bottom,
                ),
            ],
          ),
          );
        },
      ),
      ),
    );
  }

  Widget _buildCardWidget({
    required StarfieldWallCardPose pose,
    required MediaItem item,
    required StarfieldWallMetrics metrics,
    required int decodeW,
    required double introT,
  }) {
    final selected = !pose.isEcho && _previewItem?.id == item.id;
    final cardW = metrics.cardWidth;
    final cardH = metrics.cardHeight;
    final effectiveScale = pose.scale * (0.92 + 0.08 * introT);
    // 将深空压暗直接折算进单层硬件透明度（纯黑深空底色上视觉等价，彻底省掉每卡 Stack + ColoredBox + saveLayer！）
    final dimFactor = selected ? 1.0 : (1.0 - pose.dimAmount * 0.68);
    final effectiveOpacity =
        ((selected ? 1.0 : pose.opacity) * dimFactor * introT).clamp(0.0, 1.0);

    // 光学景深拉焦：中远景使用一次性预烘焙好的散景 GPU 纹理，推进到近景/成墙后无缝切至锐利预烘焙纹理（每帧 0 模糊计算）
    final useSoftTile =
        widget.enhancedEffects && !selected && pose.blurSigma > 0.68;
    Widget surface = useSoftTile
        ? _cachedSoftPosterSurface(item, decodeW)
        : _cachedPosterSurface(item, decodeW);

    // 仅前景焦点大卡或被点击高亮卡才叠加玻璃流光/高亮框，避免微缩卡每帧创建渐变着色器
    final heroLimit = metrics.isWideViewport
        ? _kWideForegroundAnchors.length
        : _kForegroundAnchors.length;
    final tiltMag = pose.tiltX.abs() + pose.tiltY.abs();
    final showHeroSheen = widget.enhancedEffects &&
        !pose.isEcho &&
        pose.index < heroLimit &&
        tiltMag > 0.018;
    if (selected || showHeroSheen) {
      const radius = 6.5;
      surface = Stack(
        fit: StackFit.expand,
        children: [
          surface,
          if (showHeroSheen)
            DecoratedBox(
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(radius),
                gradient: LinearGradient(
                  begin: Alignment(
                    (-1.1 - pose.tiltX * 3.6).clamp(-1.8, 0.2),
                    (-1.1 - pose.tiltY * 3.6).clamp(-1.8, 0.2),
                  ),
                  end: Alignment(
                    (1.1 - pose.tiltX * 3.6).clamp(-0.2, 1.8),
                    (1.1 - pose.tiltY * 3.6).clamp(-0.2, 1.8),
                  ),
                  colors: [
                    Colors.transparent,
                    Colors.white.withValues(
                      alpha: (tiltMag * 0.48).clamp(0.0, 0.15),
                    ),
                    Colors.transparent,
                  ],
                  stops: const [0.20, 0.50, 0.80],
                ),
              ),
            ),
          if (selected)
            DecoratedBox(
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(radius),
                border: Border.all(
                  color: Colors.white.withValues(alpha: 0.85),
                  width: 1.2,
                ),
              ),
            ),
        ],
      );
    }

    // 不透明度 >= 0.99 时完全跳过 Opacity 节点（前景焦点大卡与成型海报墙 100% 零 saveLayer！）
    if (effectiveOpacity < 0.99) {
      surface = Opacity(opacity: effectiveOpacity, child: surface);
    }

    // 固定 Positioned(left: 0, top: 0) 锁定布局约束，位移/缩放/3D 倾角全部合并进单次 Matrix4 合成器变换（每帧 0 布局重排！）
    final hasTilt = pose.tiltX.abs() > 0.002 || pose.tiltY.abs() > 0.002;
    final m = Matrix4.identity()
      ..translateByDouble(pose.centerX, pose.centerY, 0.0, 1.0);
    if (hasTilt) {
      m
        ..setEntry(3, 2, 0.0011)
        ..rotateY(pose.tiltX)
        ..rotateX(-pose.tiltY);
    }
    m
      ..scaleByDouble(effectiveScale, effectiveScale, 1.0, 1.0)
      ..translateByDouble(-cardW * 0.5, -cardH * 0.5, 0.0, 1.0);

    return Positioned(
      key: ValueKey(
        pose.isEcho
            ? 'galaxy_pos_echo_${pose.index}_${item.id}'
            : 'galaxy_pos_${pose.index}_${item.id}',
      ),
      left: 0,
      top: 0,
      width: cardW,
      height: cardH,
      child: IgnorePointer(
        child: Transform(
          transform: m,
          alignment: Alignment.topLeft,
          child: SizedBox.expand(
            key: ValueKey(
              pose.isEcho
                  ? 'galaxy_echo_${pose.index}_${item.id}'
                  : 'galaxy_slot_${pose.index}_${item.id}',
            ),
            child: surface,
          ),
        ),
      ),
    );
  }

  Widget _buildLibraryCapsule({required double maxWidth}) {
    final isFav = widget.onlyFavorites;
    final isRemux = _activeIsRemux;
    final accentColor = isFav
        ? const Color(0xFFFB7185)
        : isRemux
            ? const Color(0xFFF5C97B)
            : Colors.white.withValues(alpha: 0.86);

    return CinemaPressScale(
      pressedScale: 0.94,
      onTap: _togglePicker,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: maxWidth),
        child: Container(
          key: const ValueKey('galaxy_library_btn'),
          height: 30,
          padding: const EdgeInsets.symmetric(horizontal: 11),
          decoration: BoxDecoration(
            color: _pickerOpen
                ? Colors.white.withValues(alpha: 0.16)
                : Colors.black.withValues(alpha: 0.52),
            borderRadius: BorderRadius.circular(99),
            border: Border.all(
              color: _pickerOpen
                  ? Colors.white.withValues(alpha: 0.34)
                  : isRemux
                      ? const Color(0xFFF5C97B).withValues(alpha: 0.38)
                      : Colors.white.withValues(alpha: 0.16),
              width: 0.6,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (widget.loading)
                const SizedBox(
                  width: 12,
                  height: 12,
                  child: CupertinoActivityIndicator(
                    radius: 6,
                    color: Colors.white70,
                  ),
                )
              else
                Icon(
                  isFav
                      ? CupertinoIcons.heart_fill
                      : isRemux
                          ? CupertinoIcons.sparkles
                          : CupertinoIcons.film,
                  size: 12.5,
                  color: accentColor,
                ),
              const SizedBox(width: 5),
              Flexible(
                child: Text(
                  widget.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: isRemux
                        ? const Color(0xFFFDE68A)
                        : Colors.white.withValues(alpha: 0.92),
                  ),
                ),
              ),
              const SizedBox(width: 4),
              AnimatedRotation(
                turns: _pickerOpen ? 0.5 : 0.0,
                duration: const Duration(milliseconds: 220),
                curve: Curves.easeOutCubic,
                child: Icon(
                  CupertinoIcons.chevron_down,
                  size: 11,
                  color: Colors.white.withValues(alpha: 0.70),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildLibraryPickerOverlay({
    required bool isWide,
    required double bottomSafe,
  }) {
    final useBlur = !kIsWeb && defaultTargetPlatform != TargetPlatform.linux;
    const sortOptions = <({String value, String label})>[
      (value: 'DateLastContentAdded', label: '最新更新'),
      (value: 'PremiereDate', label: '上映时间'),
      (value: 'DateCreated', label: '最新入库'),
      (value: 'CommunityRating', label: '最高评分'),
      (value: 'SortName', label: '名称排序'),
    ];

    Widget buildChip({
      required Key key,
      required String label,
      required bool selected,
      required VoidCallback onTap,
      IconData? icon,
      Color? accent,
    }) {
      final activeTint = accent ?? Colors.white;
      return CinemaPressScale(
        pressedScale: 0.96,
        onTap: () {
          HapticFeedback.selectionClick();
          onTap();
        },
        child: AnimatedContainer(
          key: key,
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOutCubic,
          padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 8),
          decoration: BoxDecoration(
            color: selected
                ? activeTint.withValues(alpha: accent != null ? 0.18 : 0.16)
                : Colors.white.withValues(alpha: 0.055),
            borderRadius: BorderRadius.circular(11),
            border: Border.all(
              color: selected
                  ? activeTint.withValues(alpha: 0.52)
                  : Colors.white.withValues(alpha: 0.10),
              width: selected ? 0.9 : 0.6,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (icon != null) ...[
                Icon(
                  icon,
                  size: 13,
                  color: selected
                      ? activeTint
                      : (accent ?? Colors.white).withValues(alpha: 0.68),
                ),
                const SizedBox(width: 5),
              ],
              Text(
                label,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                  color: selected
                      ? (accent ?? Colors.white)
                      : Colors.white.withValues(alpha: 0.80),
                ),
              ),
              if (selected) ...[
                const SizedBox(width: 5),
                Icon(
                  CupertinoIcons.checkmark_alt,
                  size: 12.5,
                  color: activeTint,
                ),
              ],
            ],
          ),
        ),
      );
    }

    final sheetContent = Container(
      key: const ValueKey('galaxy_library_picker_sheet'),
      constraints: const BoxConstraints(maxWidth: 460),
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
      decoration: BoxDecoration(
        color: const Color(0xE60C101C),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(
          color: Colors.white.withValues(alpha: 0.16),
          width: 0.8,
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.76),
            blurRadius: 32,
            offset: const Offset(0, 14),
          ),
        ],
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Text(
                '切换片库',
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                  color: Colors.white,
                ),
              ),
              if (widget.totalCount > 0) ...[
                const SizedBox(width: 8),
                Text(
                  '${widget.totalCount} 部',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w500,
                    color: Colors.white.withValues(alpha: 0.48),
                  ),
                ),
              ],
              const Spacer(),
              GestureDetector(
                onTap: _closePicker,
                behavior: HitTestBehavior.opaque,
                child: Padding(
                  padding: const EdgeInsets.only(left: 10, bottom: 2),
                  child: Icon(
                    CupertinoIcons.xmark_circle_fill,
                    size: 20,
                    color: Colors.white.withValues(alpha: 0.46),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 240),
            child: SingleChildScrollView(
              physics: const BouncingScrollPhysics(),
              child: Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  if (widget.onSelectLibrary != null)
                    buildChip(
                      key: const ValueKey('galaxy_lib_option_all'),
                      label: '全部片库',
                      icon: CupertinoIcons.square_stack_3d_up,
                      selected: !widget.onlyFavorites &&
                          widget.selectedLibraryId == null,
                      onTap: () {
                        _closePicker();
                        widget.onSelectLibrary!(null);
                      },
                    ),
                  if (widget.onSelectFavorites != null)
                    buildChip(
                      key: const ValueKey('galaxy_lib_option_favorites'),
                      label: '我的收藏',
                      icon: CupertinoIcons.heart_fill,
                      accent: const Color(0xFFFB7185),
                      selected: widget.onlyFavorites,
                      onTap: () {
                        _closePicker();
                        widget.onSelectFavorites!();
                      },
                    ),
                  if (widget.onSelectLibrary != null)
                    for (final lib in widget.libraries)
                      buildChip(
                        key: ValueKey('galaxy_lib_option_${lib.id}'),
                        label: lib.name,
                        icon: lib.isRemuxLibrary
                            ? CupertinoIcons.sparkles
                            : null,
                        accent: lib.isRemuxLibrary
                            ? const Color(0xFFF5C97B)
                            : null,
                        selected: !widget.onlyFavorites &&
                            widget.selectedLibraryId == lib.id,
                        onTap: () {
                          _closePicker();
                          widget.onSelectLibrary!(lib.id);
                        },
                      ),
                ],
              ),
            ),
          ),
          if (widget.onChangeSort != null) ...[
            const SizedBox(height: 14),
            Divider(
              height: 1,
              thickness: 0.6,
              color: Colors.white.withValues(alpha: 0.10),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Text(
                  '排序',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: Colors.white.withValues(alpha: 0.52),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    physics: const BouncingScrollPhysics(),
                    child: Row(
                      children: [
                        for (final opt in sortOptions) ...[
                          CinemaPressScale(
                            pressedScale: 0.95,
                            onTap: () {
                              if (widget.sortBy == opt.value) {
                                _closePicker();
                                return;
                              }
                              HapticFeedback.selectionClick();
                              _closePicker();
                              widget.onChangeSort!(opt.value);
                            },
                            child: Container(
                              key: ValueKey('galaxy_sort_${opt.value}'),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 5,
                              ),
                              decoration: BoxDecoration(
                                color: widget.sortBy == opt.value
                                    ? Colors.white.withValues(alpha: 0.16)
                                    : Colors.transparent,
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: Text(
                                opt.label,
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: widget.sortBy == opt.value
                                      ? FontWeight.w700
                                      : FontWeight.w500,
                                  color: widget.sortBy == opt.value
                                      ? Colors.white
                                      : Colors.white.withValues(alpha: 0.58),
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 4),
                        ],
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );

    return Positioned.fill(
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: _closePicker,
        child: ColoredBox(
          color: Colors.black.withValues(alpha: 0.50),
          child: Align(
            alignment: Alignment.bottomCenter,
            child: Padding(
              padding: EdgeInsets.fromLTRB(
                14,
                14,
                14,
                (isWide ? 28.0 : 78.0) + bottomSafe,
              ),
              child: GestureDetector(
                onTap: () {},
                child: useBlur
                    ? ClipRRect(
                        borderRadius: BorderRadius.circular(20),
                        child: BackdropFilter(
                          filter: ImageFilter.blur(sigmaX: 24, sigmaY: 24),
                          child: sheetContent,
                        ),
                      )
                    : sheetContent,
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildQuickPreviewOverlay(
    MediaItem item, {
    required bool isWide,
    required double bottomSafe,
  }) {
    final useBlur = !kIsWeb && defaultTargetPlatform != TargetPlatform.linux;
    final metaParts = <String>[
      if (item.year != null) '${item.year}',
      item.type.label,
      if (item.isRemux) 'REMUX',
      if (item.communityRating != null && item.communityRating! > 0)
        '★ ${item.communityRating!.toStringAsFixed(1)}',
      if (item.runtimeText.isNotEmpty) item.runtimeText,
    ];

    final cardContent = Container(
      key: const ValueKey('galaxy_quick_preview_card'),
      constraints: const BoxConstraints(maxWidth: 440),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: const Color(0xE00C101C),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color: Colors.white.withValues(alpha: 0.16),
          width: 0.8,
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.72),
            blurRadius: 30,
            offset: const Offset(0, 14),
          ),
        ],
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                width: 66,
                height: 99,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(7),
                  child: _CleanWallPosterSurface(
                    item: item,
                    imageHeaders: widget.imageHeaders,
                    memCacheWidth: 320,
                  ),
                ),
              ),
              const SizedBox(width: 13),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          child: Text(
                            item.name,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.w700,
                              color: Colors.white,
                              height: 1.25,
                            ),
                          ),
                        ),
                        GestureDetector(
                          onTap: _closePreview,
                          behavior: HitTestBehavior.opaque,
                          child: Padding(
                            padding: const EdgeInsets.only(left: 8, bottom: 4),
                            child: Icon(
                              CupertinoIcons.xmark_circle_fill,
                              size: 20,
                              color: Colors.white.withValues(alpha: 0.48),
                            ),
                          ),
                        ),
                      ],
                    ),
                    if (metaParts.isNotEmpty) ...[
                      const SizedBox(height: 5),
                      Text(
                        metaParts.join(' · '),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12,
                          color: Colors.white.withValues(alpha: 0.66),
                        ),
                      ),
                    ],
                    if (item.overview.trim().isNotEmpty) ...[
                      const SizedBox(height: 6),
                      Text(
                        item.overview.trim(),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12,
                          height: 1.4,
                          color: Colors.white.withValues(alpha: 0.72),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              if (item.type.isPlayable && widget.onQuickPlay != null) ...[
                Expanded(
                  child: CinemaPressScale(
                    pressedScale: 0.97,
                    onTap: () {
                      final target = item;
                      _closePreview();
                      widget.onQuickPlay!(target);
                    },
                    child: Container(
                      height: 38,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: Colors.white,
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: const Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Icon(
                            CupertinoIcons.play_fill,
                            size: 14,
                            color: Colors.black,
                          ),
                          SizedBox(width: 6),
                          Text(
                            '立即播放',
                            style: TextStyle(
                              fontSize: 13.5,
                              fontWeight: FontWeight.w700,
                              color: Colors.black,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 10),
              ],
              Expanded(
                child: CinemaPressScale(
                  pressedScale: 0.97,
                  onTap: () {
                    final target = item;
                    _closePreview();
                    widget.onOpenDetail(target);
                  },
                  child: Container(
                    height: 38,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: item.type.isPlayable && widget.onQuickPlay != null
                          ? Colors.white.withValues(alpha: 0.14)
                          : Colors.white,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: Colors.white.withValues(alpha: 0.18),
                        width: 0.7,
                      ),
                    ),
                    child: Text(
                      item.type == MediaItemType.boxSet ? '打开合集' : '查看详情',
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w700,
                        color:
                            item.type.isPlayable && widget.onQuickPlay != null
                                ? Colors.white
                                : Colors.black,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );

    return Positioned.fill(
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: _closePreview,
        child: ColoredBox(
          color: Colors.black.withValues(alpha: 0.52),
          child: Align(
            alignment: Alignment.bottomCenter,
            child: Padding(
              padding: EdgeInsets.fromLTRB(
                16,
                16,
                16,
                (isWide ? 28.0 : 78.0) + bottomSafe,
              ),
              child: GestureDetector(
                onTap: () {},
                child: useBlur
                    ? ClipRRect(
                        borderRadius: BorderRadius.circular(18),
                        child: BackdropFilter(
                          filter: ImageFilter.blur(sigmaX: 22, sigmaY: 22),
                          child: cardContent,
                        ),
                      )
                    : cardContent,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 纯净无角标海报画面（支持 Primary → Thumb → Backdrop 三级封面自动兜底，尽量挽救未刮削竖版海报的儿童/冷门条目）
class _CleanWallPosterSurface extends StatelessWidget {
  const _CleanWallPosterSurface({
    required this.item,
    required this.imageHeaders,
    required this.memCacheWidth,
  });

  final MediaItem item;
  final Map<String, String> imageHeaders;
  final int memCacheWidth;

  List<String> _candidateUrls() {
    final seen = <String>{};
    final out = <String>[];
    for (final raw in [item.posterUrl, item.thumbUrl, item.backdropUrl]) {
      final u = raw?.trim();
      if (u != null && u.isNotEmpty && seen.add(u)) {
        out.add(u);
      }
    }
    return out;
  }

  @override
  Widget build(BuildContext context) {
    final urls = _candidateUrls();
    if (urls.isEmpty) return _placeholder();
    return _buildCascadingImage(urls, 0);
  }

  Widget _buildCascadingImage(List<String> urls, int idx) {
    return CachedNetworkImage(
      imageUrl: urls[idx],
      httpHeaders: imageHeaders,
      memCacheWidth: memCacheWidth,
      fit: BoxFit.cover,
      filterQuality: FilterQuality.medium,
      fadeInDuration: const Duration(milliseconds: 200),
      placeholder: (_, __) => _placeholder(),
      errorWidget: (_, __, ___) {
        if (idx + 1 < urls.length) {
          return _buildCascadingImage(urls, idx + 1);
        }
        return _placeholder();
      },
    );
  }

  Widget _placeholder() {
    return LayoutBuilder(
      builder: (_, constraints) {
        final compact =
            constraints.maxWidth < 58 || constraints.maxHeight < 84;
        final hash = item.id.hashCode.abs();
        const palettes = <List<Color>>[
          [Color(0xFF1E293B), Color(0xFF0B1120)],
          [Color(0xFF27213C), Color(0xFF0E0B1A)],
          [Color(0xFF1A2D34), Color(0xFF0A1419)],
          [Color(0xFF2B221D), Color(0xFF120E0C)],
        ];
        final grad = palettes[hash % palettes.length];
        return Container(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: grad,
            ),
          ),
          alignment: Alignment.center,
          padding: EdgeInsets.all(compact ? 4 : 8),
          child: compact
              ? Icon(
                  CupertinoIcons.film,
                  size: (constraints.maxWidth * 0.32).clamp(10.0, 18.0),
                  color: Colors.white.withValues(alpha: 0.28),
                )
              : Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 24,
                      height: 24,
                      decoration: BoxDecoration(
                        color: Colors.white.withValues(alpha: 0.07),
                        borderRadius: BorderRadius.circular(7),
                      ),
                      alignment: Alignment.center,
                      child: Icon(
                        CupertinoIcons.film,
                        size: 13,
                        color: Colors.white.withValues(alpha: 0.42),
                      ),
                    ),
                    const SizedBox(height: 7),
                    Text(
                      item.name,
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.w600,
                        height: 1.25,
                        color: Colors.white.withValues(alpha: 0.78),
                      ),
                    ),
                    if (item.year != null) ...[
                      const SizedBox(height: 3),
                      Text(
                        '${item.year}',
                        style: TextStyle(
                          fontSize: 8.5,
                          fontWeight: FontWeight.w500,
                          color: Colors.white.withValues(alpha: 0.38),
                        ),
                      ),
                    ],
                  ],
                ),
        );
      },
    );
  }
}
