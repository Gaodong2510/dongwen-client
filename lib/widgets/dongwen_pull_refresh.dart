import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../theme/dongwen_theme.dart';

enum _PullPhase {
  idle,
  dragging,
  dropping,
  bursting,
}

class _SparkParticle {
  const _SparkParticle({
    required this.vx,
    required this.vy,
    required this.radius,
    required this.alpha,
  });

  final double vx;
  final double vy;
  final double radius;
  final double alpha;
}

/// 冬温 Antigravity 风格自定义下拉刷新：
/// - 下拉时顶部栏不动，列表整体下移露出深色空隙
/// - 空隙居中淡入播放器 Logo（DongwenLogoMark），一颗发白光的圆球从顶部后方落下悬停在 Logo 中心
/// - 松手触发刷新后：Logo 迅速淡出，发光白球带竖直运动模糊高速下坠，撞击上移的列表顶部后炸散为一簇白色发光光点随即消散
/// - 无持续转圈阶段；若刷新回调在光点消散后仍未完成，顶部以极简细光条提示直至完成，绝不卡死
class DongwenPullRefresh extends StatefulWidget {
  const DongwenPullRefresh({
    super.key,
    required this.onRefresh,
    required this.child,
    this.triggerDistance = 84.0,
    this.backgroundColor,
    this.topPadding = 0.0,
  });

  final Future<void> Function() onRefresh;
  final Widget child;
  final double triggerDistance;
  final Color? backgroundColor;
  final double topPadding;

  @override
  State<DongwenPullRefresh> createState() => _DongwenPullRefreshState();
}

class _DongwenPullRefreshState extends State<DongwenPullRefresh>
    with TickerProviderStateMixin {
  late final AnimationController _dropCtrl;
  late final AnimationController _burstCtrl;
  late final AnimationController _pulseCtrl;
  late final AnimationController _clampedReturnCtrl;
  late final AnimationController _pendingCtrl;

  _PullPhase _phase = _PullPhase.idle;
  double _bouncingGap = 0.0;
  double _clampedGap = 0.0;
  double _clampedReturnFrom = 0.0;
  bool _pointerDown = false;
  bool _armed = false;
  bool _refreshInFlight = false;

  // 记录松手瞬间白球起点与撞击点，让撞击刚好落在回弹中的列表顶部
  double _dropStartY = 44.0;
  double _dropStartGap = 88.0;
  double _impactY = 12.0;

  static final List<_SparkParticle> _particles = _buildParticles();

  static List<_SparkParticle> _buildParticles() {
    final rng = math.Random(20261223);
    return List<_SparkParticle>.generate(20, (i) {
      // 主扇面呈向上与两侧喷溅，少量贴边微散
      final spread = -math.pi * (0.08 + 0.84 * (i / 19.0)) +
          (rng.nextDouble() - 0.5) * 0.22;
      final speed = 38.0 + rng.nextDouble() * 82.0;
      return _SparkParticle(
        vx: math.cos(spread) * speed,
        vy: math.sin(spread) * speed,
        radius: 1.4 + rng.nextDouble() * 2.1,
        alpha: 0.72 + rng.nextDouble() * 0.28,
      );
    });
  }

  double get _currentGap => math.max(_bouncingGap, _clampedGap);

  @override
  void initState() {
    super.initState();
    _dropCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 210),
    )..addStatusListener((status) {
        if (status == AnimationStatus.completed &&
            _phase == _PullPhase.dropping &&
            mounted) {
          _startBurst();
        }
      });

    _burstCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 380),
    )..addStatusListener((status) {
        if (status == AnimationStatus.completed &&
            _phase == _PullPhase.bursting &&
            mounted) {
          setState(() {
            _phase = _PullPhase.idle;
            _armed = false;
          });
        }
      });

    _pulseCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 900),
    );

    _clampedReturnCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 240),
    )..addListener(() {
        if (!mounted) return;
        final t = Curves.easeOutCubic.transform(_clampedReturnCtrl.value);
        setState(() {
          _clampedGap = _clampedReturnFrom * (1.0 - t);
        });
      });

    _pendingCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1100),
    );
  }

  @override
  void dispose() {
    _dropCtrl.dispose();
    _burstCtrl.dispose();
    _pulseCtrl.dispose();
    _clampedReturnCtrl.dispose();
    _pendingCtrl.dispose();
    super.dispose();
  }

  void _updateArmedState(double gap) {
    final nowArmed = gap >= widget.triggerDistance;
    if (nowArmed && !_armed) {
      _armed = true;
      HapticFeedback.mediumImpact();
      if (!_pulseCtrl.isAnimating) {
        _pulseCtrl.repeat(reverse: true);
      }
    } else if (!nowArmed && _armed) {
      _armed = false;
      _pulseCtrl.stop();
      _pulseCtrl.value = 0.0;
    }
  }

  void _animateClampedBack() {
    if (_clampedGap <= 0.5) {
      _clampedGap = 0.0;
      return;
    }
    _clampedReturnFrom = _clampedGap;
    _clampedReturnCtrl.forward(from: 0.0);
  }

  void _triggerRefresh() {
    final gap = _currentGap;
    _pulseCtrl.stop();
    _pulseCtrl.value = 0.0;
    _dropStartGap = gap.clamp(widget.triggerDistance, 140.0);
    _dropStartY = widget.topPadding + _dropStartGap * 0.52;
    _impactY = widget.topPadding + math.min(18.0, _dropStartGap * 0.16);

    setState(() {
      _phase = _PullPhase.dropping;
      _armed = false;
    });
    _animateClampedBack();
    _dropCtrl.forward(from: 0.0);

    if (!_refreshInFlight) {
      _refreshInFlight = true;
      if (!_pendingCtrl.isAnimating) {
        _pendingCtrl.repeat();
      }
      unawaited(
        Future<void>.sync(widget.onRefresh).whenComplete(() {
          if (!mounted) return;
          setState(() => _refreshInFlight = false);
          _pendingCtrl.stop();
          _pendingCtrl.value = 0.0;
        }),
      );
    }
  }

  void _startBurst() {
    // 撞击瞬间取当前列表顶部实际位置（若已回弹接近 0 则在顶边附近炸散）
    final liveTop = widget.topPadding + _currentGap;
    _impactY = liveTop.clamp(widget.topPadding + 4.0, widget.topPadding + 36.0);
    setState(() => _phase = _PullPhase.bursting);
    _burstCtrl.forward(from: 0.0);
  }

  void _onRelease() {
    if (!_pointerDown) return;
    _pointerDown = false;
    if (_phase == _PullPhase.dragging) {
      if (_armed || _currentGap >= widget.triggerDistance) {
        _triggerRefresh();
      } else {
        _animateClampedBack();
        if (_bouncingGap <= 0.5) {
          setState(() {
            _phase = _PullPhase.idle;
            _armed = false;
          });
        }
      }
    }
  }

  bool _handleScrollNotification(ScrollNotification notification) {
    if (notification.depth != 0) return false;
    if (notification.metrics.axis != Axis.vertical) return false;

    if (notification is ScrollUpdateNotification) {
      final px = notification.metrics.pixels;
      if (px < 0) {
        final gap = (-px).clamp(0.0, 140.0);
        if (_phase == _PullPhase.idle || _phase == _PullPhase.dragging) {
          if (_pointerDown || notification.dragDetails != null) {
            setState(() {
              _bouncingGap = gap;
              _phase = _PullPhase.dragging;
            });
            _updateArmedState(_currentGap);
          } else {
            // 释放后的弹性回弹阶段
            if ((gap - _bouncingGap).abs() > 0.5) {
              setState(() => _bouncingGap = gap);
            }
          }
        } else {
          if ((gap - _bouncingGap).abs() > 0.5) {
            setState(() => _bouncingGap = gap);
          }
        }
      } else if (_bouncingGap > 0) {
        setState(() {
          _bouncingGap = 0.0;
          if (_phase == _PullPhase.dragging && _clampedGap <= 0.5) {
            _phase = _PullPhase.idle;
            _armed = false;
            _pulseCtrl.stop();
          }
        });
      }
    } else if (notification is OverscrollNotification) {
      // 兼容 ClampingScrollPhysics：向下超拉产生负 overscroll
      if (notification.overscroll < 0 &&
          (_phase == _PullPhase.idle || _phase == _PullPhase.dragging) &&
          (_pointerDown || notification.dragDetails != null)) {
        _clampedReturnCtrl.stop();
        final next =
            (_clampedGap - notification.overscroll * 0.55).clamp(0.0, 132.0);
        setState(() {
          _clampedGap = next;
          _phase = _PullPhase.dragging;
        });
        _updateArmedState(_currentGap);
      }
    } else if (notification is ScrollEndNotification) {
      if (_phase == _PullPhase.dragging) {
        if (_armed || _currentGap >= widget.triggerDistance) {
          _triggerRefresh();
        } else {
          _animateClampedBack();
          setState(() {
            _bouncingGap = 0.0;
            _phase = _PullPhase.idle;
            _armed = false;
            _pulseCtrl.stop();
          });
        }
      } else if (_bouncingGap > 0) {
        setState(() => _bouncingGap = 0.0);
      }
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final dw = context.dw;
    final bgColor = widget.backgroundColor ?? dw.canvas;
    final gap = _currentGap;
    final showOverlay = _phase != _PullPhase.idle || gap > 1.0;
    final showPendingBar = _refreshInFlight && _phase == _PullPhase.idle;

    // 固定 Stack 子节点槽位与 Transform 包装，绝不在下拉瞬间增删前驱节点导致 ScrollView 重建复位！
    final content = Transform.translate(
      offset: Offset(0, _clampedGap),
      child: widget.child,
    );

    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (_) => _pointerDown = true,
      onPointerUp: (_) => _onRelease(),
      onPointerCancel: (_) => _onRelease(),
      child: NotificationListener<ScrollNotification>(
        onNotification: _handleScrollNotification,
        child: Stack(
          clipBehavior: Clip.hardEdge,
          children: [
            // 深色空隙背景始终占位（列表下移时自然露出）
            Positioned.fill(child: ColoredBox(color: bgColor)),

            content,

            // Logo + 发光白球 + 下坠运动模糊 + 撞击光点炸裂层
            if (showOverlay)
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                height: math.max(gap + widget.topPadding + 56, 180.0),
                child: IgnorePointer(
                  child: AnimatedBuilder(
                    animation: Listenable.merge([
                      _dropCtrl,
                      _burstCtrl,
                      _pulseCtrl,
                    ]),
                    builder: (_, __) => _buildAnimationLayer(gap),
                  ),
                ),
              ),

            // 若光点消散后网络刷新尚未结束，顶部极简细光条提示，绝不转圈也不卡死
            if (showPendingBar)
              Positioned(
                top: widget.topPadding,
                left: 0,
                right: 0,
                height: 2.5,
                child: IgnorePointer(
                  child: AnimatedBuilder(
                    key: const ValueKey('dongwen_pull_refresh_pending'),
                    animation: _pendingCtrl,
                    builder: (_, __) => CustomPaint(
                      painter: _PendingShimmerPainter(
                        progress: _pendingCtrl.value,
                        accent: dw.accent,
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildAnimationLayer(double gap) {
    final progress = (gap / widget.triggerDistance).clamp(0.0, 1.35);
    final dragCenterY = widget.topPadding + gap * 0.52;

    // 1. 播放器 Logo 淡入/淡出
    double logoOpacity = 0.0;
    double logoScale = 0.85;
    double logoCenterY = dragCenterY;

    if (_phase == _PullPhase.dragging && gap > 6.0) {
      final t = ((gap - 6.0) / (widget.triggerDistance * 0.72)).clamp(0.0, 1.0);
      logoOpacity = Curves.easeOut.transform(t);
      logoScale = 0.82 + 0.18 * Curves.easeOutCubic.transform(t);
    } else if (_phase == _PullPhase.dropping) {
      // 松手后 Logo 在前 45% 时间内迅速淡出收起
      final fade = (1.0 - (_dropCtrl.value / 0.45)).clamp(0.0, 1.0);
      logoOpacity = Curves.easeIn.transform(fade);
      logoScale = 0.86 + 0.14 * fade;
      logoCenterY = _dropStartY;
    }

    return Stack(
      clipBehavior: Clip.none,
      children: [
        if (logoOpacity > 0.01)
          Positioned(
            top: logoCenterY - 21.0,
            left: 0,
            right: 0,
            child: Center(
              child: Opacity(
                key: const ValueKey('dongwen_pull_refresh_logo'),
                opacity: logoOpacity,
                child: Transform.scale(
                  scale: logoScale,
                  child: const DongwenLogoMark(size: 42),
                ),
              ),
            ),
          ),
        Positioned.fill(
          child: CustomPaint(
            key: const ValueKey('dongwen_pull_refresh_canvas'),
            painter: _PullOrbAndBurstPainter(
              phase: _phase,
              progress: progress,
              topPadding: widget.topPadding,
              dragCenterY: dragCenterY,
              armed: _armed,
              pulse: _pulseCtrl.value,
              dropT: _dropCtrl.value,
              dropStartY: _dropStartY,
              impactY: _impactY,
              burstT: _burstCtrl.value,
              particles: _particles,
            ),
          ),
        ),
      ],
    );
  }
}

class _PullOrbAndBurstPainter extends CustomPainter {
  const _PullOrbAndBurstPainter({
    required this.phase,
    required this.progress,
    required this.topPadding,
    required this.dragCenterY,
    required this.armed,
    required this.pulse,
    required this.dropT,
    required this.dropStartY,
    required this.impactY,
    required this.burstT,
    required this.particles,
  });

  final _PullPhase phase;
  final double progress;
  final double topPadding;
  final double dragCenterY;
  final bool armed;
  final double pulse;
  final double dropT;
  final double dropStartY;
  final double impactY;
  final double burstT;
  final List<_SparkParticle> particles;

  void _paintGlowingOrb(
    Canvas canvas,
    Offset center, {
    required double radius,
    required double glowRadius,
    required double opacity,
  }) {
    if (opacity <= 0.01) return;
    final haloRect = Rect.fromCircle(center: center, radius: glowRadius);
    final haloPaint = Paint()
      ..shader = RadialGradient(
        colors: [
          Colors.white.withValues(alpha: 0.72 * opacity),
          Colors.white.withValues(alpha: 0.24 * opacity),
          Colors.white.withValues(alpha: 0.0),
        ],
        stops: const [0.0, 0.45, 1.0],
      ).createShader(haloRect);
    canvas.drawCircle(center, glowRadius, haloPaint);

    final corePaint = Paint()
      ..color = Colors.white.withValues(alpha: opacity)
      ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 1.2);
    canvas.drawCircle(center, radius, corePaint);

    canvas.drawCircle(
      center,
      radius * 0.68,
      Paint()..color = Colors.white.withValues(alpha: opacity),
    );
  }

  @override
  void paint(Canvas canvas, Size size) {
    final cx = size.width * 0.5;

    if (phase == _PullPhase.dragging) {
      if (progress <= 0.14) return;
      // 发光白球从顶部后方落下，停在 Logo 正中央悬停
      final orbT = ((progress - 0.14) / 0.86).clamp(0.0, 1.0);
      final eased = Curves.easeOutBack.transform(orbT).clamp(0.0, 1.06);
      final startY = topPadding - 14.0;
      final orbY = startY + (dragCenterY - startY) * eased;
      final orbOpacity = (orbT * 1.4).clamp(0.0, 1.0);
      final pulseBoost = armed ? (1.0 + 0.22 * pulse) : 1.0;

      _paintGlowingOrb(
        canvas,
        Offset(cx, orbY),
        radius: 4.8 * pulseBoost,
        glowRadius: (armed ? 19.0 : 14.0) * pulseBoost,
        opacity: orbOpacity,
      );
      return;
    }

    if (phase == _PullPhase.dropping) {
      // 松手后白球加速竖直下坠，拖出运动模糊尾迹
      final eased = Curves.easeInCubic.transform(dropT);
      // 撞击位置随 dropT 轻微向下收敛，保证视觉上干脆利落砸向列表顶部
      final endY = math.max(impactY, dropStartY + 18.0);
      final curY = dropStartY + (endY - dropStartY) * eased;
      final velocityFactor = (dropT * 1.35).clamp(0.0, 1.0);
      final streakLen = 14.0 + 36.0 * velocityFactor;

      // 竖直运动模糊拖尾
      final tailRect = Rect.fromLTWH(
        cx - 4.2,
        curY - streakLen,
        8.4,
        streakLen + 4.0,
      );
      final tailPaint = Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            Colors.white.withValues(alpha: 0.0),
            Colors.white.withValues(alpha: 0.28),
            Colors.white.withValues(alpha: 0.82),
          ],
          stops: const [0.0, 0.55, 1.0],
        ).createShader(tailRect)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 2.2);
      canvas.drawRRect(
        RRect.fromRectAndRadius(tailRect, const Radius.circular(4.2)),
        tailPaint,
      );

      _paintGlowingOrb(
        canvas,
        Offset(cx, curY),
        radius: 4.6,
        glowRadius: 16.0,
        opacity: 1.0,
      );
      return;
    }

    if (phase == _PullPhase.bursting) {
      // 撞击瞬间中心柔光闪一下随即炸散成一簇白色发光小点
      final t = burstT.clamp(0.0, 1.0);
      if (t < 0.28) {
        final flash = (1.0 - t / 0.28).clamp(0.0, 1.0);
        final flashR = 10.0 + 20.0 * (1.0 - flash);
        final flashRect =
            Rect.fromCircle(center: Offset(cx, impactY), radius: flashR);
        canvas.drawCircle(
          Offset(cx, impactY),
          flashR,
          Paint()
            ..shader = RadialGradient(
              colors: [
                Colors.white.withValues(alpha: 0.65 * flash),
                Colors.white.withValues(alpha: 0.0),
              ],
            ).createShader(flashRect),
        );
      }

      final fade = Curves.easeOut.transform(1.0 - t);
      final decel = Curves.easeOutCubic.transform(t);
      final gravity = 72.0 * t * t;

      for (final p in particles) {
        final px = cx + p.vx * decel * 0.62;
        final py = impactY + p.vy * decel * 0.52 + gravity;
        final op = (p.alpha * fade).clamp(0.0, 1.0);
        if (op <= 0.01) continue;
        final r = p.radius * (0.45 + 0.55 * fade);
        canvas.drawCircle(
          Offset(px, py),
          r * 2.6,
          Paint()..color = Colors.white.withValues(alpha: op * 0.24),
        );
        canvas.drawCircle(
          Offset(px, py),
          r,
          Paint()..color = Colors.white.withValues(alpha: op),
        );
      }
    }
  }

  @override
  bool shouldRepaint(covariant _PullOrbAndBurstPainter oldDelegate) {
    return phase != oldDelegate.phase ||
        progress != oldDelegate.progress ||
        dragCenterY != oldDelegate.dragCenterY ||
        armed != oldDelegate.armed ||
        pulse != oldDelegate.pulse ||
        dropT != oldDelegate.dropT ||
        burstT != oldDelegate.burstT ||
        impactY != oldDelegate.impactY;
  }
}

class _PendingShimmerPainter extends CustomPainter {
  const _PendingShimmerPainter({
    required this.progress,
    required this.accent,
  });

  final double progress;
  final Color accent;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final segW = w * 0.34;
    final left = -segW + (w + segW * 2) * progress;
    final rect = Rect.fromLTWH(left, 0, segW, size.height);
    final paint = Paint()
      ..shader = LinearGradient(
        colors: [
          Colors.white.withValues(alpha: 0.0),
          Colors.white.withValues(alpha: 0.85),
          accent.withValues(alpha: 0.7),
          Colors.white.withValues(alpha: 0.0),
        ],
        stops: const [0.0, 0.42, 0.62, 1.0],
      ).createShader(rect);
    canvas.drawRect(rect, paint);
  }

  @override
  bool shouldRepaint(covariant _PendingShimmerPainter oldDelegate) {
    return progress != oldDelegate.progress || accent != oldDelegate.accent;
  }
}
