import 'dart:async';
import 'dart:math' as math;
import 'dart:ui';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models/media_models.dart';
import 'cinema_motion.dart';
import 'library_starfield_wall.dart';

/// 星海 → 错落多列无字海报墙的几何布局参数（手机 5 列，宽屏自适应 6–9 列）。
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
  }) {
    final w = math.max(240.0, viewport.width);
    final h = math.max(320.0, viewport.height);
    final isWide = w >= 800;
    // 手机竖屏严格 5 列微缩无字海报墙（与 PlutoFish 参考视频一致）；平板/桌面按宽度扩展到 6..9 列
    final cols = isWide
        ? ((w - 32) / 118).floor().clamp(6, 9)
        : (w >= 560 ? 6 : 5);
    final hPad = isWide ? 14.0 : 7.0;
    final crossSpacing = isWide ? 9.0 : 7.0;
    final mainSpacing = isWide ? 10.0 : 8.0;
    final cardW =
        ((w - hPad * 2 - crossSpacing * (cols - 1)) / cols).clamp(44.0, 150.0);
    final cardH = cardW * 1.48;
    // 上滑约 0.72 屏距离完成「3D 深空星海 -> 5 列错落海报墙」的连续跟手聚合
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

/// 单张海报在「星海 ↔ 5 列错落海报墙」连续滚动轴上的当前帧姿态（0° 严格垂直）。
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
  // 右上偏中主视觉卡（对标参考视频首帧《得闲谨制》位置与比例：仅约 1.34 倍单列宽 ≈ 92px）
  (nx: 0.74, ny: 0.37, scale: 1.34, alpha: 0.98, z: 0.12),
  // 左侧中段独立卡
  (nx: 0.19, ny: 0.52, scale: 0.86, alpha: 0.94, z: 0.22),
  // 右下独立卡
  (nx: 0.77, ny: 0.69, scale: 0.92, alpha: 0.95, z: 0.18),
  // 中下偏左卡
  (nx: 0.40, ny: 0.84, scale: 0.78, alpha: 0.92, z: 0.26),
  // 左边缘半出血卡（营造全画幅无界空间感）
  (nx: 0.01, ny: 0.36, scale: 0.70, alpha: 0.80, z: 0.30),
  // 右边缘半出血卡
  (nx: 0.98, ny: 0.52, scale: 0.74, alpha: 0.82, z: 0.28),
];

/// 12 个中景星座分区锚点，散落在前景之间的深空留白处（微缩精致尺寸 0.38x..0.56x）。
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

/// 计算第 [index] 张卡片在给定滚动位移 [scrollPixels] 下的精确姿态：
/// - `scrollPixels == 0`：深空分层星海（前景 6 张严格分区零重叠 + 中景微缩卡 + 远景深空微粒卡）
/// - `0 < scrollPixels < morphScrollDistance`：随手指上滑先由深空涌出放大，再按错峰曲线丝滑飞入 5 列错落海报墙
/// - `scrollPixels >= morphScrollDistance`：100% 锁定为严丝合缝的 5 列错落无字海报墙，并随滚动无限浏览全库
StarfieldWallCardPose computeStarfieldWallCardPose({
  required int index,
  required double scrollPixels,
  required StarfieldWallMetrics metrics,
  double ambientPhase = 0.0,
}) {
  final cols = metrics.columns;
  final col = index % cols;
  final row = index ~/ cols;

  final clampedScroll = math.max(0.0, scrollPixels);
  final morphP =
      (clampedScroll / metrics.morphScrollDistance).clamp(0.0, 1.0);
  final wallScroll = math.max(0.0, clampedScroll - metrics.morphScrollDistance);

  final targetX = metrics.wallCenterX(col);
  final targetY = metrics.wallCenterY(col, row, wallScroll);

  // 已完全聚合成 5 列海报墙（或超出首屏星海参与区的后续分页行）：直接返回海报墙精确格位
  const maxStarfieldCards = 45;
  if (morphP >= 0.999) {
    return StarfieldWallCardPose(
      index: index,
      centerX: targetX,
      centerY: targetY,
      scale: 1.0,
      opacity: 1.0,
      dimAmount: 0.0,
      zOrder: 0.2,
      interactive: true,
    );
  }

  if (index >= maxStarfieldCards) {
    // 第 45 张之后的卡片在接近海报墙成型时从底部柔和补位进入网格
    final lateT = ((morphP - 0.65) / 0.35).clamp(0.0, 1.0);
    final eased = Curves.easeOutCubic.transform(lateT);
    return StarfieldWallCardPose(
      index: index,
      centerX: targetX,
      centerY: targetY + (1.0 - eased) * 64.0,
      scale: 0.86 + 0.14 * eased,
      opacity: eased,
      dimAmount: 0.0,
      zOrder: 0.5,
      interactive: eased > 0.6,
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

  if (index < _kForegroundAnchors.length) {
    final a = _kForegroundAnchors[index];
    spaceX = a.nx * w;
    spaceY = a.ny * h;
    spaceScale = a.scale;
    spaceAlpha = a.alpha;
    spaceZ = a.z;
    tierDelay = 0.06 + index * 0.022;
  } else if (index < _kForegroundAnchors.length + _kMidgroundAnchors.length) {
    final a = _kMidgroundAnchors[index - _kForegroundAnchors.length];
    spaceX = a.nx * w;
    spaceY = a.ny * h;
    spaceScale = a.scale;
    spaceAlpha = a.alpha;
    spaceZ = a.z;
    tierDelay = 0.10 + (index % 6) * 0.026;
  } else {
    // 深空星团层（对标参考视频 1.2s-3.2s 从中下部深空涌出的微缩海报群）
    final k = index - (_kForegroundAnchors.length + _kMidgroundAnchors.length);
    final totalDeep =
        maxStarfieldCards -
        (_kForegroundAnchors.length + _kMidgroundAnchors.length);
    // 横向铺满全屏 (-0.04..1.04)，纵向落于中下部深空 (0.54..1.08)
    final bandX = ((k * 0.61803398875) % 1.0);
    final bandY = (k / math.max(1, totalDeep));
    spaceX = (-0.04 + bandX * 1.08) * w;
    spaceY = (0.54 + bandY * 0.54) * h;
    spaceScale = 0.18 + (k % 5) * 0.045; // 12px..28px 微缩发光块
    spaceAlpha = 0.16 + (1.0 - bandY) * 0.24;
    spaceZ = 0.66 + bandY * 0.30;
    tierDelay = 0.14 + (row * 0.028).clamp(0.0, 0.24);
  }

  // 静止在顶部时极轻微失重呼吸浮动（仅几像素，聚合成墙过程中自动归零）
  final floatFade = (1.0 - morphP * 2.2).clamp(0.0, 1.0);
  if (floatFade > 0 && ambientPhase != 0.0) {
    spaceY += math.sin(ambientPhase + index * 1.1) * 3.5 * floatFade;
    spaceX += math.cos(ambientPhase * 0.8 + index * 1.7) * 2.0 * floatFade;
  }

  // 阶段 1 (morphP 0.0 -> 0.45)：深空推进涌出感（深层微缩海报先向上浮起并提亮放大）
  final surgeWave = math.sin(morphP * math.pi).clamp(0.0, 1.0);
  final surgedY = spaceY - surgeWave * (34.0 + spaceZ * 56.0);
  final surgedScale = spaceScale * (1.0 + surgeWave * spaceZ * 0.65);
  final surgedAlpha =
      (spaceAlpha + surgeWave * spaceZ * 0.42).clamp(0.0, 1.0);

  // 阶段 2：按错峰窗口丝滑磁吸收拢到 5 列错落海报墙的精确格位
  final startT = tierDelay.clamp(0.0, 0.38);
  final span = (1.0 - startT).clamp(0.45, 1.0);
  final localT = ((morphP - startT) / span).clamp(0.0, 1.0);
  final lockT = Curves.easeInOutCubic.transform(localT);

  final cx = surgedX(spaceX, targetX, surgeWave, spaceZ) +
      (targetX - surgedX(spaceX, targetX, surgeWave, spaceZ)) * lockT;
  final cy = surgedY + (targetY - surgedY) * lockT;
  final scale = surgedScale + (1.0 - surgedScale) * lockT;
  final opacity =
      (surgedAlpha + (1.0 - surgedAlpha) * Curves.easeOut.transform(localT))
          .clamp(0.0, 1.0);

  // 远景深空压暗随聚合渐消，成型后 100% 通透原色
  final rawDim = ((spaceZ - 0.30) * 0.65).clamp(0.0, 0.48);
  final dimAmount = rawDim * (1.0 - lockT);
  final zOrder = spaceZ * (1.0 - lockT) + 0.2 * lockT;

  return StarfieldWallCardPose(
    index: index,
    centerX: cx,
    centerY: cy,
    scale: scale,
    opacity: opacity,
    dimAmount: dimAmount,
    zOrder: zOrder,
    interactive: opacity >= 0.38 && scale >= 0.34,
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
/// - 首屏 6 张前景海报严格分区零重叠，中远景微缩星团错落留白
/// - 原生 120Hz `BouncingScrollPhysics` 滚动驱动：上滑由 3D 星海实时收拢拼成 5 列错落无字海报墙，
///   继续上滑无缝无限浏览全库，下滑随时散回深空星海
/// - 极简无干扰界面：仅右上角保留一枚轻透「网格」退出胶囊，无多余遮挡按钮，空闲 0 FPS 零耗电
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

  @override
  State<StarfieldPosterGalaxy> createState() => _StarfieldPosterGalaxyState();
}

class _StarfieldPosterGalaxyState extends State<StarfieldPosterGalaxy>
    with SingleTickerProviderStateMixin {
  final ScrollController _scrollCtrl = ScrollController();
  late final AnimationController _introCtrl;
  Timer? _hintFadeTimer;
  bool _showWhisperHint = true;

  MediaItem? _previewItem;
  final Map<String, Widget> _posterTileCache = <String, Widget>{};

  /// 记录当前帧按由远到近排好序的可点击海报包围盒，用于视口点击精准命中
  List<_HitCandidate> _hitCandidates = const [];

  @override
  void initState() {
    super.initState();
    // 仅在刚切入星海视图时播放一段 950ms 的柔和深空浮现，结束后彻底停帧（0 FPS 空闲省电）
    _introCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 950),
    );
    if (widget.isActive) {
      _introCtrl.forward();
    } else {
      _introCtrl.value = 1.0;
    }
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
    if (oldWidget.items.isNotEmpty &&
        widget.items.isNotEmpty &&
        oldWidget.items.first.id != widget.items.first.id) {
      _posterTileCache.clear();
      _previewItem = null;
      if (_scrollCtrl.hasClients) {
        _scrollCtrl.jumpTo(0);
      }
    }
  }

  @override
  void dispose() {
    _hintFadeTimer?.cancel();
    _scrollCtrl.removeListener(_onScroll);
    _scrollCtrl.dispose();
    _introCtrl.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (!_scrollCtrl.hasClients) return;
    final pos = _scrollCtrl.position;
    if (_showWhisperHint && pos.pixels > 20) {
      setState(() => _showWhisperHint = false);
    }
    if (pos.pixels >= pos.maxScrollExtent - 520) {
      widget.onRequestMore?.call();
    }
  }

  void _handleViewportTap(Offset localPosition) {
    if (_previewItem != null) return;
    // 从最近景往最远景逆序命中
    for (var i = _hitCandidates.length - 1; i >= 0; i--) {
      final candidate = _hitCandidates[i];
      if (candidate.bounds.contains(localPosition)) {
        HapticFeedback.selectionClick();
        setState(() => _previewItem = candidate.item);
        return;
      }
    }
  }

  void _closePreview() {
    if (_previewItem == null) return;
    setState(() => _previewItem = null);
  }

  Widget _cachedPosterSurface(MediaItem item, int decodeWidth) {
    return _posterTileCache.putIfAbsent(item.id, () {
      return RepaintBoundary(
        child: _CleanWallPosterSurface(
          item: item,
          imageHeaders: widget.imageHeaders,
          memCacheWidth: decodeWidth,
        ),
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    final mediaPadding = MediaQuery.paddingOf(context);
    final isWide = MediaQuery.sizeOf(context).width >= 800;

    return ColoredBox(
      key: const ValueKey('starfield_poster_galaxy'),
      color: Colors.black,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final metrics = StarfieldWallMetrics.forViewport(
            Size(constraints.maxWidth, constraints.maxHeight),
            topSafe: mediaPadding.top,
            bottomSafe: mediaPadding.bottom,
          );
          final decodeW = (metrics.cardWidth * 2.4).round().clamp(180, 340);
          final totalExtent = metrics.totalScrollExtent(widget.items.length);
          final listenable = Listenable.merge([_scrollCtrl, _introCtrl]);

          return Stack(
            fit: StackFit.expand,
            children: [
              // 1. 滚动驱动的星尘背景 + 3D 星海 -> 5 列错落海报墙渲染层
              AnimatedBuilder(
                animation: listenable,
                builder: (_, __) {
                  final scroll =
                      _scrollCtrl.hasClients ? _scrollCtrl.offset : 0.0;
                  final morphP = (scroll / metrics.morphScrollDistance)
                      .clamp(0.0, 1.0);
                  final introT =
                      Curves.easeOutQuart.transform(_introCtrl.value);

                  // 星尘随聚合成墙自然淡出为纯粹黑底，过渡中段（morphP ~ 0.35）浮现底部梦幻星团微粒
                  final starOpacity =
                      (0.68 * (1.0 - Curves.easeIn.transform(morphP)) * introT)
                          .clamp(0.0, 1.0);
                  final clusterGlow =
                      (math.sin(morphP * math.pi) * 0.92).clamp(0.0, 1.0);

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
                    final maxIdx = math.min(
                      count,
                      math.max(45, (maxWallRow + 1) * metrics.columns),
                    );

                    for (var i = 0; i < maxIdx; i++) {
                      if (morphP >= 0.999) {
                        final r = i ~/ metrics.columns;
                        if (r < minWallRow || r > maxWallRow) continue;
                      } else if (i >= 45) {
                        final r = i ~/ metrics.columns;
                        if (r > maxWallRow) continue;
                      }

                      final pose = computeStarfieldWallCardPose(
                        index: i,
                        scrollPixels: scroll,
                        metrics: metrics,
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
                  }

                  // 画家算法：由远到近绘制
                  visiblePoses.sort((a, b) => b.zOrder.compareTo(a.zOrder));

                  final nextHits = <_HitCandidate>[];
                  for (final pose in visiblePoses) {
                    if (pose.interactive) {
                      nextHits.add(
                        _HitCandidate(
                          item: widget.items[pose.index],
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
                        drift: scroll * 0.00055,
                        twinklePhase: scroll * 0.012,
                        opacity: starOpacity,
                        clusterIntensity: clusterGlow,
                        starCount: 112,
                      ),
                      if (widget.items.isEmpty)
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
                            item: widget.items[pose.index],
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

              // 4. 右上角唯一极简退出胶囊（彻底告别臃肿顶栏）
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
                    opacity:
                        (_showWhisperHint && _previewItem == null && widget.items.isNotEmpty)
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

              // 6. 点击任意海报弹出的磨砂快览浮层
              if (_previewItem != null)
                _buildQuickPreviewOverlay(
                  _previewItem!,
                  isWide: isWide,
                  bottomSafe: mediaPadding.bottom,
                ),
            ],
          );
        },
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
    final selected = _previewItem?.id == item.id;
    final cardW = metrics.cardWidth;
    final cardH = metrics.cardHeight;
    final effectiveScale = pose.scale * (0.92 + 0.08 * introT);
    final effectiveOpacity =
        ((selected ? 1.0 : pose.opacity) * introT).clamp(0.0, 1.0);
    const radius = 6.5;

    return Positioned(
      key: ValueKey('galaxy_slot_${pose.index}_${item.id}'),
      left: pose.centerX - cardW * 0.5,
      top: pose.centerY - cardH * 0.5,
      width: cardW,
      height: cardH,
      child: IgnorePointer(
        child: Transform.scale(
          scale: effectiveScale,
          alignment: Alignment.center,
          child: Opacity(
            opacity: effectiveOpacity,
            child: DecoratedBox(
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(radius),
                border: selected
                    ? Border.all(
                        color: Colors.white.withValues(alpha: 0.82),
                        width: 1.2,
                      )
                    : Border.all(
                        color: Colors.white.withValues(alpha: 0.08),
                        width: 0.5,
                      ),
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(radius),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    _cachedPosterSurface(item, decodeW),
                    if (!selected && pose.dimAmount > 0.02)
                      ColoredBox(
                        color: Colors.black.withValues(alpha: pose.dimAmount),
                      ),
                  ],
                ),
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
                    memCacheWidth: 220,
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

/// 纯净无角标海报画面（微缩海报墙上去除多余贴标杂讯，呈现原视频同款纯粹电影封面质感）
class _CleanWallPosterSurface extends StatelessWidget {
  const _CleanWallPosterSurface({
    required this.item,
    required this.imageHeaders,
    required this.memCacheWidth,
  });

  final MediaItem item;
  final Map<String, String> imageHeaders;
  final int memCacheWidth;

  @override
  Widget build(BuildContext context) {
    final url = item.posterUrl;
    if (url == null || url.isEmpty) return _placeholder();
    return CachedNetworkImage(
      imageUrl: url,
      httpHeaders: imageHeaders,
      memCacheWidth: memCacheWidth,
      fit: BoxFit.cover,
      fadeInDuration: const Duration(milliseconds: 200),
      placeholder: (_, __) => _placeholder(),
      errorWidget: (_, __, ___) => _placeholder(),
    );
  }

  Widget _placeholder() {
    return LayoutBuilder(
      builder: (_, constraints) {
        final compact =
            constraints.maxWidth < 58 || constraints.maxHeight < 84;
        return Container(
          decoration: const BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [Color(0xFF181D2C), Color(0xFF0B0E17)],
            ),
          ),
          alignment: Alignment.center,
          padding: EdgeInsets.all(compact ? 4 : 7),
          child: compact
              ? Icon(
                  CupertinoIcons.film,
                  size: (constraints.maxWidth * 0.32).clamp(10.0, 18.0),
                  color: Colors.white.withValues(alpha: 0.26),
                )
              : Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      CupertinoIcons.film,
                      size: 16,
                      color: Colors.white.withValues(alpha: 0.26),
                    ),
                    const SizedBox(height: 5),
                    Text(
                      item.name,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 9.5,
                        fontWeight: FontWeight.w600,
                        color: Colors.white.withValues(alpha: 0.68),
                      ),
                    ),
                  ],
                ),
        );
      },
    );
  }
}
