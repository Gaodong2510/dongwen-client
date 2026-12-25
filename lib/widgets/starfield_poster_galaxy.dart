import 'dart:math' as math;
import 'dart:ui';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';

import '../models/media_models.dart';
import '../theme/dongwen_theme.dart';
import 'cinema_motion.dart';
import 'library_starfield_wall.dart';

/// 星海漫游单个海报在 3D 空间中的归一化轨道槽位。
class GalaxyOrbitSlot {
  const GalaxyOrbitSlot({
    required this.index,
    required this.laneX,
    required this.laneY,
    required this.baseDepth,
    required this.tiltZ,
  });

  final int index;

  /// 避开屏幕正中心视线通道的环形/双螺旋归一化坐标（约 -1.0 .. 1.0）
  final double laneX;
  final double laneY;

  /// 初始归一化深度（0.0 = 最近镜头，1.0 = 最远深空）
  final double baseDepth;

  /// 极轻微自然倾角（弧度）
  final double tiltZ;
}

/// 单个海报在当前帧的 2D 屏幕投影结果。
class GalaxyProjectedCard {
  const GalaxyProjectedCard({
    required this.slotIndex,
    required this.depth,
    required this.centerX,
    required this.centerY,
    required this.scale,
    required this.width,
    required this.height,
    required this.opacity,
    required this.farDimAmount,
    required this.tiltZ,
    required this.interactive,
  });

  final int slotIndex;
  final double depth;
  final double centerX;
  final double centerY;
  final double scale;
  final double width;
  final double height;
  final double opacity;

  /// 远景暗化系数（0.0 = 中景全亮，0.58 = 远景压暗融入深空）
  final double farDimAmount;
  final double tiltZ;
  final bool interactive;
}

/// 生成「中心大留白 + 黄金角双螺旋」轨道分布，确保海报从远处错落浮现、
/// 沿视野两侧优雅掠过，而不会在屏幕正中扎堆遮挡视线。
List<GalaxyOrbitSlot> buildGalaxyOrbitSlots(int count) {
  if (count <= 0) return const [];
  const goldenAngle = 2.399963229728653;
  return List<GalaxyOrbitSlot>.generate(count, (i) {
    final t = i / count;
    final theta = i * goldenAngle + 0.42;
    // 内圈半径 >= 0.36，刻意空出正中心视线通道；外圈延展至 0.92，形成电影展厅般的环绕景深
    final ring = i.isEven ? 0.38 : 0.62;
    final jitter = ((i * 37) % 100) / 100.0;
    final radius = (ring + jitter * 0.28).clamp(0.36, 0.94);

    final laneX = math.cos(theta) * radius;
    final laneY = math.sin(theta) * radius * 0.86;
    final tiltZ = math.cos(theta) * 0.032;

    return GalaxyOrbitSlot(
      index: i,
      laneX: laneX,
      laneY: laneY,
      baseDepth: t,
      tiltZ: tiltZ,
    );
  });
}

/// 计算单张海报在给定 [zOffset]、[panOffset] 与视口尺寸下的透视投影与三段景深衰减。
GalaxyProjectedCard projectGalaxySlot({
  required GalaxyOrbitSlot slot,
  required double zOffset,
  required Offset panOffset,
  required Size viewport,
  required double basePosterWidth,
}) {
  // 深度在 [0.0, 1.0) 循环：1.0 为远端地平线，0.0 为掠过镜头眼前
  var depth = (slot.baseDepth - zOffset) % 1.0;
  if (depth < 0) depth += 1.0;

  // 透视投影系数：远景缩小至约 0.32x，中景 ~0.85–1.05x，贴近镜头自然放大至 ~1.55x 后柔化淡出
  final perspective = 0.46 / (0.24 + depth * 1.18);

  final spreadX = viewport.width * 0.46;
  final spreadY = viewport.height * 0.44;
  final cx =
      viewport.width * 0.5 + (slot.laneX + panOffset.dx) * spreadX * perspective;
  final cy = viewport.height * 0.5 +
      (slot.laneY + panOffset.dy) * spreadY * perspective;

  final scale = (perspective * 0.96).clamp(0.28, 1.62);
  final w = basePosterWidth * scale;
  final h = w * 1.5;

  // 三段景深空气感：
  // 1) 远景 (0.72..1.0)：从 0 柔和浮现至 0.42，带明显压暗雾化
  // 2) 中景甜区 (0.16..0.72)：100% 清晰锐利，完整可读可点
  // 3) 近景掠过镜头 (0.0..0.16)：柔焦淡出，避免扑脸突兀切掉
  double opacity;
  double farDimAmount;
  if (depth > 0.72) {
    final k = ((1.0 - depth) / 0.28).clamp(0.0, 1.0);
    final eased = Curves.easeOutCubic.transform(k);
    opacity = eased * 0.48;
    farDimAmount = 0.58 * (1.0 - eased * 0.45);
  } else if (depth < 0.16) {
    final k = (depth / 0.16).clamp(0.0, 1.0);
    opacity = Curves.easeInOut.transform(k);
    farDimAmount = 0.0;
  } else {
    final midT = ((0.72 - depth) / 0.56).clamp(0.0, 1.0);
    opacity = 0.48 + 0.52 * Curves.easeOutCubic.transform(midT);
    farDimAmount = (1.0 - midT) * 0.32;
  }

  return GalaxyProjectedCard(
    slotIndex: slot.index,
    depth: depth,
    centerX: cx,
    centerY: cy,
    scale: scale,
    width: w,
    height: h,
    opacity: opacity.clamp(0.0, 1.0),
    farDimAmount: farDimAmount.clamp(0.0, 0.65),
    tiltZ: slot.tiltZ * (0.4 + 0.6 * (1.0 - depth)),
    interactive: opacity >= 0.30 && depth >= 0.08 && depth <= 0.86,
  );
}

/// 冬温「星海漫游」3D 电影海报空间：
/// - 中心大留白 + 黄金角双螺旋轨道 + 远暗近柔三段景深空气感
/// - 呼吸感极缓巡航 + 跟手阻尼拖拽/滚轮前后穿梭
/// - 严格功耗保护：切走 Tab、退到后台、打开快览卡或手动暂停时立即静默停帧（零后台耗电）
/// - 点击任意海报弹出磨砂快览卡，可直达详情页或一键开播，不打断漫游体验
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
    this.maxVisibleSlots = 24,
  });

  final List<MediaItem> items;
  final Map<String, String> imageHeaders;
  final String title;
  final int totalCount;

  /// 是否处于当前可见 Tab（切到其他 Tab 时立即静音 Ticker 省电）
  final bool isActive;
  final VoidCallback onExitGalaxy;
  final ValueChanged<MediaItem> onOpenDetail;
  final ValueChanged<MediaItem>? onQuickPlay;
  final VoidCallback? onRequestMore;
  final int maxVisibleSlots;

  @override
  State<StarfieldPosterGalaxy> createState() => _StarfieldPosterGalaxyState();
}

class _StarfieldPosterGalaxyState extends State<StarfieldPosterGalaxy>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  static const double _baseCruiseSpeed = 0.052; // 约 19 秒一轮，舒缓呼吸感

  late final Ticker _ticker;
  Duration _lastElapsed = Duration.zero;
  bool _appResumed = true;
  bool _userPaused = false;
  bool _dragging = false;

  double _zOffset = 0.0;
  double _zVelocity = _baseCruiseSpeed;
  Offset _panOffset = Offset.zero;
  double _twinklePhase = 0.0;

  /// 当片库多于 24 部时，支持「换一批」轮换展示不同批次影片
  int _batchOffset = 0;

  /// 点击海报后弹出的磨砂快览卡目标
  MediaItem? _previewItem;

  late List<GalaxyOrbitSlot> _slots;
  final Map<String, Widget> _posterTileCache = <String, Widget>{};

  bool get _shouldTick =>
      widget.isActive &&
      _appResumed &&
      !_userPaused &&
      _previewItem == null &&
      widget.items.isNotEmpty;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _rebuildSlots();
    _ticker = createTicker(_onTick);
    _syncTickerState();
  }

  @override
  void didUpdateWidget(covariant StarfieldPosterGalaxy oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.items.length != widget.items.length ||
        oldWidget.maxVisibleSlots != widget.maxVisibleSlots ||
        (widget.items.isNotEmpty &&
            oldWidget.items.isNotEmpty &&
            oldWidget.items.first.id != widget.items.first.id)) {
      _batchOffset = 0;
      _previewItem = null;
      _posterTileCache.clear();
      _rebuildSlots();
    }
    if (oldWidget.isActive != widget.isActive) {
      _syncTickerState();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final resumed = state == AppLifecycleState.resumed;
    if (_appResumed != resumed) {
      _appResumed = resumed;
      _syncTickerState();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _ticker.dispose();
    super.dispose();
  }

  void _rebuildSlots() {
    final activeCount = math.min(widget.items.length, widget.maxVisibleSlots);
    _slots = buildGalaxyOrbitSlots(activeCount);
  }

  void _syncTickerState() {
    if (_shouldTick) {
      if (!_ticker.isActive) {
        _lastElapsed = Duration.zero;
        _ticker.start();
      }
    } else {
      if (_ticker.isActive) {
        _ticker.stop();
        _lastElapsed = Duration.zero;
      }
    }
  }

  void _onTick(Duration elapsed) {
    if (!mounted) return;
    if (_lastElapsed == Duration.zero) {
      _lastElapsed = elapsed;
      return;
    }
    final dt = ((elapsed - _lastElapsed).inMicroseconds / 1e6).clamp(0.0, 0.05);
    _lastElapsed = elapsed;
    if (dt <= 0) return;

    setState(() {
      if (!_dragging) {
        // 阻尼回归轻柔呼吸巡航速度
        _zVelocity += (_baseCruiseSpeed - _zVelocity) * math.min(1.0, dt * 3.4);
        _zOffset += _zVelocity * dt;
        // 水平/垂直微视差缓慢回中
        final relax = math.pow(0.28, dt).toDouble();
        _panOffset = Offset(_panOffset.dx * relax, _panOffset.dy * relax);
      }
      _twinklePhase += dt * 1.4;
    });
  }

  void _handlePanStart(DragStartDetails details) {
    if (_previewItem != null) return;
    _dragging = true;
    if (!_ticker.isActive && widget.isActive && _appResumed) {
      _lastElapsed = Duration.zero;
      _ticker.start();
    }
  }

  void _handlePanUpdate(DragUpdateDetails details) {
    if (_previewItem != null) return;
    setState(() {
      // 上滑向前穿梭、下滑向后回溯，手感与视频跟手拖拽一致
      final dz = -details.delta.dy * 0.0022;
      _zOffset += dz;
      _zVelocity = (dz / 0.016).clamp(-0.75, 0.75);
      _panOffset = Offset(
        (_panOffset.dx + details.delta.dx * 0.0018).clamp(-0.34, 0.34),
        (_panOffset.dy + details.delta.dy * 0.0009).clamp(-0.22, 0.22),
      );
    });
  }

  void _handlePanEnd(DragEndDetails details) {
    _dragging = false;
    final vy = details.velocity.pixelsPerSecond.dy;
    setState(() {
      _zVelocity = (-vy * 0.00028).clamp(-0.85, 0.85);
    });
    _syncTickerState();
  }

  void _handlePointerSignal(PointerSignalEvent event) {
    if (_previewItem != null || event is! PointerScrollEvent) return;
    setState(() {
      final delta = event.scrollDelta.dy * 0.00055;
      _zOffset += delta;
      _zVelocity = (delta * 12).clamp(-0.65, 0.65);
    });
  }

  void _openPreview(MediaItem item) {
    HapticFeedback.selectionClick();
    setState(() => _previewItem = item);
    _syncTickerState();
  }

  void _closePreview() {
    if (_previewItem == null) return;
    setState(() => _previewItem = null);
    _syncTickerState();
  }

  void _togglePause() {
    HapticFeedback.selectionClick();
    setState(() => _userPaused = !_userPaused);
    _syncTickerState();
  }

  void _nextBatch() {
    if (widget.items.isEmpty) return;
    HapticFeedback.lightImpact();
    if (widget.items.length <= widget.maxVisibleSlots) {
      // 触发后台预取更多影片，同时轻推一截景深换视角
      widget.onRequestMore?.call();
      setState(() {
        _zOffset += 0.28;
        _previewItem = null;
      });
      _syncTickerState();
      return;
    }
    setState(() {
      _batchOffset = (_batchOffset + widget.maxVisibleSlots) % widget.items.length;
      _posterTileCache.clear();
      _previewItem = null;
      _zOffset += 0.14;
    });
    if (_batchOffset + widget.maxVisibleSlots * 2 >= widget.items.length) {
      widget.onRequestMore?.call();
    }
    _syncTickerState();
  }

  MediaItem _itemForSlot(int slotIndex) {
    final len = widget.items.length;
    return widget.items[(_batchOffset + slotIndex) % len];
  }

  Widget _cachedPosterContent(MediaItem item, double decodeWidth) {
    return _posterTileCache.putIfAbsent(item.id, () {
      return RepaintBoundary(
        child: _GalaxyPosterSurface(
          item: item,
          imageHeaders: widget.imageHeaders,
          memCacheWidth: decodeWidth.round().clamp(220, 360),
        ),
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    final mediaPadding = MediaQuery.paddingOf(context);
    final isWide = MediaQuery.sizeOf(context).width >= 800;

    return Listener(
      key: const ValueKey('starfield_poster_galaxy'),
      onPointerSignal: _handlePointerSignal,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onPanStart: _handlePanStart,
        onPanUpdate: _handlePanUpdate,
        onPanEnd: _handlePanEnd,
        child: ColoredBox(
          color: const Color(0xFF03050B),
          child: LayoutBuilder(
            builder: (context, constraints) {
              final size = Size(constraints.maxWidth, constraints.maxHeight);
              final basePosterW =
                  (size.width * (isWide ? 0.14 : 0.30)).clamp(94.0, 172.0);

              final projections = <GalaxyProjectedCard>[];
              for (final slot in _slots) {
                projections.add(
                  projectGalaxySlot(
                    slot: slot,
                    zOffset: _zOffset,
                    panOffset: _panOffset,
                    viewport: size,
                    basePosterWidth: basePosterW,
                  ),
                );
              }
              // 画家算法：由远到近排序，近景正确遮挡远景
              projections.sort((a, b) => b.depth.compareTo(a.depth));

              return Stack(
                fit: StackFit.expand,
                children: [
                  // 1. 极淡深空星云氛围光晕（OLED 绝大部分保持近纯黑）
                  const DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: RadialGradient(
                        center: Alignment(0.0, -0.06),
                        radius: 0.92,
                        colors: [
                          Color(0x221E3A8A),
                          Color(0x104C1D95),
                          Colors.transparent,
                        ],
                        stops: [0.0, 0.45, 1.0],
                      ),
                    ),
                  ),

                  // 2. 联动推进的深空星尘
                  StarfieldBackdrop(
                    drift: _zOffset * 0.72,
                    twinklePhase: _twinklePhase,
                    opacity: 0.78,
                    panOffset: _panOffset,
                    starCount: 72,
                  ),

                  // 3. 3D 电影海报星海层
                  if (widget.items.isEmpty)
                    Center(
                      child: Text(
                        '当前分类暂无影片',
                        style: TextStyle(
                          fontSize: 14,
                          color: Colors.white.withValues(alpha: 0.56),
                        ),
                      ),
                    )
                  else
                    for (final proj in projections)
                      if (proj.opacity > 0.025 &&
                          proj.centerX + proj.width * 0.6 > 0 &&
                          proj.centerX - proj.width * 0.6 < size.width &&
                          proj.centerY + proj.height * 0.6 > 0 &&
                          proj.centerY - proj.height * 0.6 < size.height)
                        _buildProjectedPoster(
                          proj,
                          basePosterW: basePosterW,
                          decodeW: basePosterW * 2.1,
                        ),

                  // 4. 上下深空柔焦暗角遮罩，保证顶部控制栏与底部手势提示清透不打架
                  Positioned(
                    left: 0,
                    right: 0,
                    top: 0,
                    height: mediaPadding.top + 86,
                    child: const IgnorePointer(
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.topCenter,
                            end: Alignment.bottomCenter,
                            colors: [
                              Color(0xE603050B),
                              Color(0x8803050B),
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
                    height: (isWide ? 84.0 : 124.0) + mediaPadding.bottom,
                    child: const IgnorePointer(
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.bottomCenter,
                            end: Alignment.topCenter,
                            colors: [
                              Color(0xEB03050B),
                              Color(0x8003050B),
                              Colors.transparent,
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),

                  // 5. 顶部克制悬浮栏（当前分类 + 暂停/换一批 + 返回网格）
                  Positioned(
                    left: isWide ? 28 : 14,
                    right: isWide ? 28 : 14,
                    top: mediaPadding.top + 10,
                    child: _buildTopOverlayBar(),
                  ),

                  // 6. 底部极简操作提示（无快览卡时显示）
                  if (_previewItem == null && widget.items.isNotEmpty)
                    Positioned(
                      left: 16,
                      right: 16,
                      bottom: (isWide ? 22.0 : 76.0) + mediaPadding.bottom,
                      child: IgnorePointer(
                        child: Center(
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 5,
                            ),
                            decoration: BoxDecoration(
                              color: const Color(0x990D1220),
                              borderRadius: BorderRadius.circular(99),
                              border: Border.all(
                                color: Colors.white.withValues(alpha: 0.12),
                                width: 0.6,
                              ),
                            ),
                            child: Text(
                              _userPaused
                                  ? '已暂停巡航 · 滑动探索或点海报查看详情'
                                  : '上下滑动穿梭星海 · 点任意海报预览',
                              style: TextStyle(
                                fontSize: 11.5,
                                color: Colors.white.withValues(alpha: 0.72),
                                letterSpacing: 0.2,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),

                  // 7. 点击海报后的磨砂快览浮层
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
        ),
      ),
    );
  }

  Widget _buildProjectedPoster(
    GalaxyProjectedCard proj, {
    required double basePosterW,
    required double decodeW,
  }) {
    final item = _itemForSlot(proj.slotIndex);
    final selected = _previewItem?.id == item.id;
    final basePosterH = basePosterW * 1.5;
    const radius = 10.0;
    final posterChild = _cachedPosterContent(item, decodeW);
    final matrix = Matrix4.identity()
      ..rotateZ(proj.tiltZ)
      ..scaleByDouble(proj.scale, proj.scale, 1.0, 1.0);

    return Positioned(
      key: ValueKey('galaxy_slot_${proj.slotIndex}_${item.id}'),
      left: proj.centerX - basePosterW * 0.5,
      top: proj.centerY - basePosterH * 0.5,
      width: basePosterW,
      height: basePosterH,
      child: IgnorePointer(
        ignoring: !proj.interactive,
        child: Transform(
          alignment: Alignment.center,
          transform: matrix,
          child: GestureDetector(
            onTap: () => _openPreview(item),
            child: Opacity(
              opacity: selected ? 1.0 : proj.opacity,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(radius),
                  boxShadow: proj.depth < 0.55
                      ? [
                          BoxShadow(
                            color: Colors.black.withValues(
                              alpha: (0.55 * proj.opacity).clamp(0.0, 0.55),
                            ),
                            blurRadius: 18,
                            offset: const Offset(0, 8),
                          ),
                        ]
                      : null,
                  border: Border.all(
                    color: selected
                        ? Colors.white.withValues(alpha: 0.78)
                        : Colors.white.withValues(
                            alpha:
                                (0.20 * (1.0 - proj.depth)).clamp(0.04, 0.22),
                          ),
                    width: selected ? 1.4 : 0.7,
                  ),
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(radius),
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      posterChild,
                      // 远景景深暗化层，制造电影空间空气透视
                      if (!selected && proj.farDimAmount > 0.02)
                        ColoredBox(
                          color: const Color(0xFF03050B)
                              .withValues(alpha: proj.farDimAmount),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildTopOverlayBar() {
    return Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(
                    CupertinoIcons.sparkles,
                    size: 14,
                    color: Color(0xFF93C5FD),
                  ),
                  const SizedBox(width: 6),
                  Flexible(
                    child: Text(
                      '${widget.title} · 星海漫游',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                        color: Colors.white,
                        letterSpacing: -0.2,
                      ),
                    ),
                  ),
                ],
              ),
              if (widget.totalCount > 0)
                Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: Text(
                    '共 ${widget.totalCount} 部影片',
                    style: TextStyle(
                      fontSize: 11.5,
                      color: Colors.white.withValues(alpha: 0.52),
                    ),
                  ),
                ),
            ],
          ),
        ),
        _glassIconButton(
          key: const ValueKey('galaxy_pause_btn'),
          icon: _userPaused
              ? CupertinoIcons.play_fill
              : CupertinoIcons.pause_fill,
          tooltip: _userPaused ? '继续巡航' : '暂停巡航',
          onTap: _togglePause,
        ),
        const SizedBox(width: 8),
        _glassIconButton(
          key: const ValueKey('galaxy_shuffle_btn'),
          icon: CupertinoIcons.arrow_2_circlepath,
          tooltip: '换一批海报',
          onTap: _nextBatch,
        ),
        const SizedBox(width: 8),
        CinemaPressScale(
          pressedScale: 0.95,
          onTap: widget.onExitGalaxy,
          child: Container(
            key: const ValueKey('galaxy_exit_btn'),
            height: 34,
            padding: const EdgeInsets.symmetric(horizontal: 12),
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: 0.14),
              borderRadius: BorderRadius.circular(99),
              border: Border.all(
                color: Colors.white.withValues(alpha: 0.22),
                width: 0.7,
              ),
            ),
            child: const Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  CupertinoIcons.square_grid_2x2_fill,
                  size: 13.5,
                  color: Colors.white,
                ),
                SizedBox(width: 6),
                Text(
                  '网格',
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: Colors.white,
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _glassIconButton({
    Key? key,
    required IconData icon,
    required String tooltip,
    required VoidCallback onTap,
  }) {
    return Tooltip(
      message: tooltip,
      child: CinemaPressScale(
        pressedScale: 0.92,
        onTap: onTap,
        child: Container(
          key: key,
          width: 34,
          height: 34,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: Colors.white.withValues(alpha: 0.10),
            shape: BoxShape.circle,
            border: Border.all(
              color: Colors.white.withValues(alpha: 0.18),
              width: 0.7,
            ),
          ),
          child: Icon(icon, size: 14.5, color: Colors.white),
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
      if (item.communityRating != null && item.communityRating! > 0)
        '★ ${item.communityRating!.toStringAsFixed(1)}',
      if (item.runtimeText.isNotEmpty) item.runtimeText,
    ];

    final cardContent = Container(
      key: const ValueKey('galaxy_quick_preview_card'),
      constraints: const BoxConstraints(maxWidth: 440),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: const Color(0xDB111829),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color: Colors.white.withValues(alpha: 0.18),
          width: 0.8,
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.65),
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
                width: 68,
                height: 102,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(8),
                  child: _GalaxyPosterSurface(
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
          color: Colors.black.withValues(alpha: 0.42),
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

/// 星海视图内部使用的轻量化 2:3 海报表面（带 memCacheWidth 限制，降低 GPU 纹理内存占用）
class _GalaxyPosterSurface extends StatelessWidget {
  const _GalaxyPosterSurface({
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
    return Stack(
      fit: StackFit.expand,
      children: [
        if (url != null && url.isNotEmpty)
          CachedNetworkImage(
            imageUrl: url,
            httpHeaders: imageHeaders,
            memCacheWidth: memCacheWidth,
            fit: BoxFit.cover,
            fadeInDuration: const Duration(milliseconds: 220),
            placeholder: (_, __) => _placeholder(),
            errorWidget: (_, __, ___) => _placeholder(),
          )
        else
          _placeholder(),
        if (item.isRemux)
          Positioned(
            top: 5,
            left: 5,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1.5),
              decoration: BoxDecoration(
                gradient: DongwenColors.remuxGradient,
                borderRadius: BorderRadius.circular(4),
              ),
              child: const Text(
                'REMUX',
                style: TextStyle(
                  fontSize: 7.5,
                  fontWeight: FontWeight.w900,
                  color: Color(0xFF1A1205),
                  letterSpacing: 0.4,
                ),
              ),
            ),
          ),
      ],
    );
  }

  Widget _placeholder() {
    return LayoutBuilder(
      builder: (_, constraints) {
        final compact =
            constraints.maxWidth < 66 || constraints.maxHeight < 92;
        return Container(
          decoration: const BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [Color(0xFF1B2338), Color(0xFF0E1322)],
            ),
          ),
          alignment: Alignment.center,
          padding: EdgeInsets.all(compact ? 4 : 10),
          child: compact
              ? Icon(
                  CupertinoIcons.film,
                  size: (constraints.maxWidth * 0.34).clamp(12.0, 20.0),
                  color: Colors.white.withValues(alpha: 0.30),
                )
              : Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      CupertinoIcons.film,
                      size: 20,
                      color: Colors.white.withValues(alpha: 0.28),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      item.name,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 10.5,
                        fontWeight: FontWeight.w600,
                        color: Colors.white.withValues(alpha: 0.72),
                      ),
                    ),
                  ],
                ),
        );
      },
    );
  }
}
