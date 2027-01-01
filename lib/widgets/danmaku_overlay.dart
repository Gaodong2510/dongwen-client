import 'dart:math';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import '../services/danmaku_service.dart';

class _ActiveBullet {
  _ActiveBullet({
    required this.comment,
    required this.lane,
    required this.x,
    required this.width,
    required this.speedPxPerSec,
    required this.remainingSec,
    required this.painter,
  });

  final DanmakuComment comment;
  final int lane;
  double x;
  final double width;
  final double speedPxPerSec;
  double remainingSec;
  final TextPainter painter;
}

/// 120Hz 高帧率 Canvas 弹幕渲染层：
/// - 独立 Ticker 驱动，支持滚动 / 顶部 / 底部弹幕防重叠轨道分配
/// - 进度条跳转自动同步清空并重新定位索引，暂停即停、倍速联动
/// - 智能防挡脸：支持端侧 AI 人像 Alpha 遮罩（[faceMask] + `BlendMode.dstOut` 穿透人像背后）
///   以及桌面/兜底中心人像安全区智能避让轨道排布（[avoidCenterBand]）
class DanmakuOverlay extends StatefulWidget {
  const DanmakuOverlay({
    super.key,
    required this.comments,
    required this.positionSec,
    required this.playing,
    required this.enabled,
    this.playbackRate = 1.0,
    this.opacity = 0.84,
    this.fontSize = 18.0,
    this.displayArea = 0.5,
    this.speedMultiplier = 1.0,
    this.faceMask,
    this.faceMaskMatchesViewport = false,
    this.videoWidth = 0,
    this.videoHeight = 0,
    this.videoFit = BoxFit.contain,
    this.avoidCenterBand = false,
  });

  final List<DanmakuComment> comments;
  final double positionSec;
  final bool playing;
  final bool enabled;
  final double playbackRate;
  final double opacity;
  final double fontSize;
  final double displayArea;
  final double speedMultiplier;

  /// AI 实时生成的人像前景遮罩（人像处 alpha=255、背景处 alpha=0），非空时通过 dstOut 让弹幕从人像背后穿过
  final ui.Image? faceMask;

  /// 为 true 表示遮罩本身已是完整视口截图（如 MPV RepaintBoundary）；为 false 表示遮罩仅覆盖视频画幅（需按 fit 对齐）
  final bool faceMaskMatchesViewport;
  final int videoWidth;
  final int videoHeight;
  final BoxFit videoFit;

  /// 桌面端或 AI 遮罩不可用时的中心人像区轨道避让开关
  final bool avoidCenterBand;

  /// 计算智能避让模式下的滚动弹幕轨道选择顺序：
  /// 优先顶部安全带（< 28% 屏高），其次底部非脸部带（> 70% 屏高），仅当安全轨道全满时才回落至中间带（且尽量远离 48% 人脸中轴）。
  static List<int> buildLaneOrder({
    required int laneCount,
    required double canvasHeight,
    required double laneHeight,
    required bool avoidCenterBand,
  }) {
    if (laneCount <= 0) return const [];
    final all = List<int>.generate(laneCount, (i) => i);
    if (!avoidCenterBand || canvasHeight <= 0 || laneCount <= 2) {
      return all;
    }
    const topPad = 14.0;
    final topSafe = <int>[];
    final bottomSafe = <int>[];
    final middle = <int>[];
    for (final lane in all) {
      final centerY = topPad + (lane + 0.5) * laneHeight;
      final frac = centerY / canvasHeight;
      if (frac <= 0.28) {
        topSafe.add(lane);
      } else if (frac >= 0.70) {
        bottomSafe.add(lane);
      } else {
        middle.add(lane);
      }
    }
    middle.sort((a, b) {
      final fa = ((topPad + (a + 0.5) * laneHeight) / canvasHeight - 0.48).abs();
      final fb = ((topPad + (b + 0.5) * laneHeight) / canvasHeight - 0.48).abs();
      return fb.compareTo(fa);
    });
    return [...topSafe, ...bottomSafe, ...middle];
  }

  /// 计算视频画面在弹幕画布内的精确投影矩形，确保 AI 人像遮罩与 BoxFit.contain 黑边 / BoxFit.cover 裁切像素级对齐
  static Rect computeMaskTargetRect({
    required Size canvasSize,
    required int videoWidth,
    required int videoHeight,
    required BoxFit videoFit,
    required bool maskMatchesViewport,
  }) {
    if (maskMatchesViewport ||
        videoWidth <= 0 ||
        videoHeight <= 0 ||
        canvasSize.width <= 0 ||
        canvasSize.height <= 0) {
      return Offset.zero & canvasSize;
    }
    final vw = videoWidth.toDouble();
    final vh = videoHeight.toDouble();
    final sx = canvasSize.width / vw;
    final sy = canvasSize.height / vh;
    final scale = videoFit == BoxFit.cover ? max(sx, sy) : min(sx, sy);
    final w = vw * scale;
    final h = vh * scale;
    return Rect.fromCenter(
      center: Offset(canvasSize.width / 2, canvasSize.height / 2),
      width: w,
      height: h,
    );
  }

  @override
  State<DanmakuOverlay> createState() => _DanmakuOverlayState();
}

class _DanmakuOverlayState extends State<DanmakuOverlay>
    with SingleTickerProviderStateMixin {
  late final Ticker _ticker;
  final ValueNotifier<int> _paintTick = ValueNotifier<int>(0);
  Duration _lastTick = Duration.zero;
  double _clockSec = 0;
  int _cursor = 0;
  Size _canvasSize = Size.zero;

  final List<_ActiveBullet> _scrollBullets = [];
  final List<_ActiveBullet> _topBullets = [];
  final List<_ActiveBullet> _bottomBullets = [];

  bool get _shouldTick =>
      widget.enabled && widget.playing && widget.comments.isNotEmpty;

  void _syncTicker() {
    if (_shouldTick) {
      if (!_ticker.isActive) {
        _lastTick = Duration.zero;
        _ticker.start();
      }
    } else if (_ticker.isActive) {
      _ticker.stop();
      _lastTick = Duration.zero;
    }
  }

  @override
  void initState() {
    super.initState();
    _clockSec = widget.positionSec;
    _cursor = _lowerBound(widget.comments, _clockSec);
    _ticker = createTicker(_onTick);
    _syncTicker();
  }

  @override
  void didUpdateWidget(DanmakuOverlay old) {
    super.didUpdateWidget(old);
    if (!widget.enabled) {
      _clearBullets();
      _syncTicker();
      return;
    }
    if (old.comments != widget.comments) {
      _clearBullets();
      _clockSec = widget.positionSec;
      _cursor = _lowerBound(widget.comments, _clockSec);
      _syncTicker();
      return;
    }
    // 发生大跨度进度条拖动（> 2.2s）时清空当前屏幕弹幕并重置索引
    if ((widget.positionSec - _clockSec).abs() > 2.2) {
      _clearBullets();
      _clockSec = widget.positionSec;
      _cursor = _lowerBound(widget.comments, _clockSec);
    } else if (widget.playing && (widget.positionSec - _clockSec).abs() > 0.35) {
      // 平滑纠偏，避免抖动
      _clockSec = widget.positionSec;
    }
    if (old.fontSize != widget.fontSize) {
      _clearBullets();
    }
    _syncTicker();
  }

  @override
  void dispose() {
    _ticker.dispose();
    _paintTick.dispose();
    _clearBullets();
    super.dispose();
  }

  void _clearBullets() {
    for (final b in _scrollBullets) {
      b.painter.dispose();
    }
    for (final b in _topBullets) {
      b.painter.dispose();
    }
    for (final b in _bottomBullets) {
      b.painter.dispose();
    }
    _scrollBullets.clear();
    _topBullets.clear();
    _bottomBullets.clear();
  }

  int _lowerBound(List<DanmakuComment> list, double sec) {
    int lo = 0;
    int hi = list.length;
    while (lo < hi) {
      final mid = (lo + hi) >> 1;
      if (list[mid].timeSec < sec) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    return lo;
  }

  void _onTick(Duration elapsed) {
    if (_lastTick == Duration.zero) {
      _lastTick = elapsed;
      return;
    }
    final rawDt = (elapsed - _lastTick).inMicroseconds / 1000000.0;
    _lastTick = elapsed;
    if (!widget.enabled || !widget.playing || _canvasSize.width <= 0) return;
    final dt = rawDt.clamp(0.0, 0.1);
    final mediaDt = dt * widget.playbackRate.clamp(0.5, 3.0);
    _clockSec += mediaDt;

    // 推进现有弹幕
    for (int i = _scrollBullets.length - 1; i >= 0; i--) {
      final b = _scrollBullets[i];
      b.x -= b.speedPxPerSec * dt;
      if (b.x + b.width < -24) {
        b.painter.dispose();
        _scrollBullets.removeAt(i);
      }
    }
    for (int i = _topBullets.length - 1; i >= 0; i--) {
      _topBullets[i].remainingSec -= mediaDt;
      if (_topBullets[i].remainingSec <= 0) {
        _topBullets[i].painter.dispose();
        _topBullets.removeAt(i);
      }
    }
    for (int i = _bottomBullets.length - 1; i >= 0; i--) {
      _bottomBullets[i].remainingSec -= mediaDt;
      if (_bottomBullets[i].remainingSec <= 0) {
        _bottomBullets[i].painter.dispose();
        _bottomBullets.removeAt(i);
      }
    }

    // 发射当前时间窗内的弹幕（每帧最多发射 6 条，防止极端瞬间掉帧）
    final list = widget.comments;
    int emitted = 0;
    while (_cursor < list.length &&
        list[_cursor].timeSec <= _clockSec &&
        emitted < 6) {
      final c = list[_cursor++];
      if (_clockSec - c.timeSec <= 1.5) {
        _spawnBullet(c);
        emitted++;
      }
    }

    if (_scrollBullets.isNotEmpty ||
        _topBullets.isNotEmpty ||
        _bottomBullets.isNotEmpty ||
        emitted > 0) {
      // 仅通知 CustomPainter 重绘，彻底消除 120Hz setState 重建整个弹幕 Widget 树
      _paintTick.value++;
    }
  }

  void _spawnBullet(DanmakuComment c) {
    final laneHeight = widget.fontSize * 1.42;
    final maxH = (_canvasSize.height * widget.displayArea.clamp(0.2, 1.0)) - 16;
    final laneCount = max(1, (maxH / laneHeight).floor());

    final painter = TextPainter(
      text: TextSpan(
        text: c.text,
        style: TextStyle(
          fontSize: widget.fontSize,
          fontWeight: FontWeight.w600,
          color: c.color,
          shadows: const [
            Shadow(color: Colors.black, blurRadius: 3, offset: Offset(1, 1)),
            Shadow(color: Colors.black87, blurRadius: 2, offset: Offset(-1, -1)),
          ],
        ),
      ),
      textDirection: TextDirection.ltr,
      maxLines: 1,
    )..layout();

    final textW = painter.width;
    final screenW = _canvasSize.width;

    if (c.mode == 5) {
      // 顶部固定
      final used = _topBullets.map((b) => b.lane).toSet();
      int lane = -1;
      for (int i = 0; i < min(laneCount, 6); i++) {
        if (!used.contains(i)) {
          lane = i;
          break;
        }
      }
      if (lane < 0) {
        painter.dispose();
        return;
      }
      _topBullets.add(
        _ActiveBullet(
          comment: c,
          lane: lane,
          x: (screenW - textW) / 2,
          width: textW,
          speedPxPerSec: 0,
          remainingSec: 4.0,
          painter: painter,
        ),
      );
      return;
    }

    if (c.mode == 4) {
      // 底部固定
      final used = _bottomBullets.map((b) => b.lane).toSet();
      int lane = -1;
      for (int i = 0; i < min(laneCount, 4); i++) {
        if (!used.contains(i)) {
          lane = i;
          break;
        }
      }
      if (lane < 0) {
        painter.dispose();
        return;
      }
      _bottomBullets.add(
        _ActiveBullet(
          comment: c,
          lane: lane,
          x: (screenW - textW) / 2,
          width: textW,
          speedPxPerSec: 0,
          remainingSec: 4.0,
          painter: painter,
        ),
      );
      return;
    }

    // 滚动弹幕：按轨道防碰撞排布
    final durationSec = (8.0 / widget.speedMultiplier.clamp(0.5, 2.0));
    final speed = (screenW + textW) / durationSec;

    int chosenLane = -1;
    final laneOrder = DanmakuOverlay.buildLaneOrder(
      laneCount: laneCount,
      canvasHeight: _canvasSize.height,
      laneHeight: laneHeight,
      avoidCenterBand: widget.avoidCenterBand && widget.faceMask == null,
    );
    for (final lane in laneOrder) {
      bool ok = true;
      for (final b in _scrollBullets) {
        if (b.lane != lane) continue;
        // 轨道尾部尚未完全进入屏幕，或后车速度更快会在屏幕内追尾
        if (b.x + b.width + 28 > screenW) {
          ok = false;
          break;
        }
        if (speed > b.speedPxPerSec) {
          final timeToExit = (b.x + b.width) / b.speedPxPerSec;
          final gap = screenW - (b.x + b.width);
          if ((speed - b.speedPxPerSec) * timeToExit > gap - 20) {
            ok = false;
            break;
          }
        }
      }
      if (ok) {
        chosenLane = lane;
        break;
      }
    }

    if (chosenLane < 0) {
      painter.dispose();
      return;
    }

    _scrollBullets.add(
      _ActiveBullet(
        comment: c,
        lane: chosenLane,
        x: screenW + 12,
        width: textW,
        speedPxPerSec: speed,
        remainingSec: durationSec,
        painter: painter,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.enabled || widget.comments.isEmpty) {
      return const SizedBox.shrink();
    }
    return IgnorePointer(
      child: LayoutBuilder(
        builder: (context, constraints) {
          _canvasSize = Size(constraints.maxWidth, constraints.maxHeight);
          final mask = widget.faceMask;
          final maskRect = (mask != null && mask.width > 0 && mask.height > 0)
              ? DanmakuOverlay.computeMaskTargetRect(
                  canvasSize: _canvasSize,
                  videoWidth: widget.videoWidth,
                  videoHeight: widget.videoHeight,
                  videoFit: widget.videoFit,
                  maskMatchesViewport: widget.faceMaskMatchesViewport,
                )
              : null;
          return Opacity(
            opacity: widget.opacity.clamp(0.0, 1.0),
            child: CustomPaint(
              key: const ValueKey('danmaku_canvas'),
              size: _canvasSize,
              painter: _DanmakuPainter(
                repaint: _paintTick,
                scrollBullets: _scrollBullets,
                topBullets: _topBullets,
                bottomBullets: _bottomBullets,
                laneHeight: widget.fontSize * 1.42,
                faceMask: mask,
                faceMaskTargetRect: maskRect,
              ),
            ),
          );
        },
      ),
    );
  }
}

/// 在给定 Canvas 上绘制弹幕，并在 [faceMask] 非空时通过 `Canvas.saveLayer + drawImageRect(BlendMode.dstOut)`
/// 挖空人像遮罩区域（绕过 Flutter Impeller Vulkan 下 ShaderMask + ImageShader(TileMode.decal) 兼容性坑）。
@visibleForTesting
void paintMaskedDanmakuCanvas({
  required Canvas canvas,
  required Size size,
  required VoidCallback paintBullets,
  ui.Image? faceMask,
  Rect? faceMaskTargetRect,
}) {
  if (faceMask != null &&
      faceMask.width > 0 &&
      faceMask.height > 0 &&
      faceMaskTargetRect != null &&
      !faceMaskTargetRect.isEmpty) {
    canvas.saveLayer(Offset.zero & size, Paint());
    paintBullets();
    canvas.drawImageRect(
      faceMask,
      Rect.fromLTWH(
        0,
        0,
        faceMask.width.toDouble(),
        faceMask.height.toDouble(),
      ),
      faceMaskTargetRect,
      Paint()
        ..blendMode = BlendMode.dstOut
        ..filterQuality = FilterQuality.medium
        ..isAntiAlias = true,
    );
    canvas.restore();
  } else {
    paintBullets();
  }
}

class _DanmakuPainter extends CustomPainter {
  const _DanmakuPainter({
    required super.repaint,
    required this.scrollBullets,
    required this.topBullets,
    required this.bottomBullets,
    required this.laneHeight,
    this.faceMask,
    this.faceMaskTargetRect,
  });

  final List<_ActiveBullet> scrollBullets;
  final List<_ActiveBullet> topBullets;
  final List<_ActiveBullet> bottomBullets;
  final double laneHeight;
  final ui.Image? faceMask;
  final Rect? faceMaskTargetRect;

  @override
  void paint(Canvas canvas, Size size) {
    paintMaskedDanmakuCanvas(
      canvas: canvas,
      size: size,
      faceMask: faceMask,
      faceMaskTargetRect: faceMaskTargetRect,
      paintBullets: () {
        const topPad = 14.0;
        for (final b in scrollBullets) {
          b.painter.paint(canvas, Offset(b.x, topPad + b.lane * laneHeight));
        }
        for (final b in topBullets) {
          b.painter.paint(canvas, Offset(b.x, topPad + b.lane * laneHeight));
        }
        for (final b in bottomBullets) {
          final y = size.height - 84 - (b.lane + 1) * laneHeight;
          if (y > topPad) {
            b.painter.paint(canvas, Offset(b.x, y));
          }
        }
      },
    );
  }

  @override
  bool shouldRepaint(covariant _DanmakuPainter oldDelegate) => true;
}
