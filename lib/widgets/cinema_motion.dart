import 'package:flutter/material.dart';

/// 影院级丝滑转场路由（缩放景深 + 轻盈上浮 + 指数缓出，适配 120Hz 高刷屏）
class CinemaPageRoute<T> extends PageRouteBuilder<T> {
  CinemaPageRoute({
    required WidgetBuilder builder,
    super.settings,
  }) : super(
          transitionDuration: const Duration(milliseconds: 380),
          reverseTransitionDuration: const Duration(milliseconds: 300),
          pageBuilder: (context, animation, secondaryAnimation) =>
              builder(context),
          transitionsBuilder: (context, animation, secondaryAnimation, child) {
            final curved = CurvedAnimation(
              parent: animation,
              curve: Curves.easeOutExpo,
              reverseCurve: Curves.easeInCubic,
            );
            final fade = CurvedAnimation(
              parent: animation,
              curve: const Interval(0.0, 0.72, curve: Curves.easeOut),
              reverseCurve: Curves.easeIn,
            );
            return FadeTransition(
              opacity: fade,
              child: SlideTransition(
                position: Tween<Offset>(
                  begin: const Offset(0, 0.04),
                  end: Offset.zero,
                ).animate(curved),
                child: ScaleTransition(
                  scale: Tween<double>(begin: 0.965, end: 1.0).animate(curved),
                  child: child,
                ),
              ),
            );
          },
        );
}

/// 播放器专用路由：轻量淡入淡出。
/// 注意：绝对不能设置 barrierColor（必须保持 null），否则 Windows / Linux 下 media_kit_hdr
/// 透出在透明 Scaffold 底层的原生 HDR 视频渲染面会被黑色 ModalBarrier 彻底遮挡导致有声无画！
class PlayerPageRoute<T> extends PageRouteBuilder<T> {
  PlayerPageRoute({
    required WidgetBuilder builder,
    super.settings,
  }) : super(
          opaque: true,
          transitionDuration: const Duration(milliseconds: 130),
          reverseTransitionDuration: const Duration(milliseconds: 150),
          pageBuilder: (context, animation, secondaryAnimation) =>
              builder(context),
          transitionsBuilder: (context, animation, secondaryAnimation, child) {
            final fade = CurvedAnimation(
              parent: animation,
              curve: Curves.easeOutCubic,
              reverseCurve: Curves.easeOutCubic,
            );
            return FadeTransition(opacity: fade, child: child);
          },
        );
}

/// 物理弹性按压反馈（Apple iOS / tvOS 触控微压 + 回弹手感）
class CinemaPressScale extends StatefulWidget {
  const CinemaPressScale({
    super.key,
    required this.child,
    this.onTap,
    this.onLongPress,
    this.pressedScale = 0.955,
    this.duration = const Duration(milliseconds: 140),
  });

  final Widget child;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final double pressedScale;
  final Duration duration;

  @override
  State<CinemaPressScale> createState() => _CinemaPressScaleState();
}

class _CinemaPressScaleState extends State<CinemaPressScale> {
  bool _pressed = false;

  void _setPressed(bool v) {
    if (_pressed == v) return;
    setState(() => _pressed = v);
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapDown: widget.onTap != null ? (_) => _setPressed(true) : null,
      onTapUp: widget.onTap != null ? (_) => _setPressed(false) : null,
      onTapCancel: widget.onTap != null ? () => _setPressed(false) : null,
      onTap: widget.onTap,
      onLongPress: widget.onLongPress,
      child: AnimatedScale(
        scale: _pressed ? widget.pressedScale : 1.0,
        duration: widget.duration,
        curve: _pressed ? Curves.easeOutCubic : Curves.easeOutBack,
        child: widget.child,
      ),
    );
  }
}

/// 优雅错峰浮现动效（首屏区块 / 详情页 / 片库卡片 120Hz 弹性上浮）
class StaggeredEntrance extends StatefulWidget {
  const StaggeredEntrance({
    super.key,
    required this.child,
    this.delay = Duration.zero,
    this.duration = const Duration(milliseconds: 480),
    this.offsetY = 22,
    this.beginScale = 0.985,
  });

  final Widget child;
  final Duration delay;
  final Duration duration;
  final double offsetY;
  final double beginScale;

  @override
  State<StaggeredEntrance> createState() => _StaggeredEntranceState();
}

class _StaggeredEntranceState extends State<StaggeredEntrance>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl;
  late final Animation<double> _opacity;
  late final Animation<double> _dy;
  late final Animation<double> _scale;

  @override
  void initState() {
    super.initState();
    _ctrl = AnimationController(vsync: this, duration: widget.duration);
    final curved = CurvedAnimation(parent: _ctrl, curve: Curves.easeOutExpo);
    _opacity = CurvedAnimation(
      parent: _ctrl,
      curve: const Interval(0.0, 0.72, curve: Curves.easeOut),
    );
    _dy = Tween<double>(begin: widget.offsetY, end: 0).animate(curved);
    _scale = Tween<double>(begin: widget.beginScale, end: 1.0).animate(curved);

    if (widget.delay == Duration.zero) {
      _ctrl.forward();
    } else {
      Future<void>.delayed(widget.delay, () {
        if (mounted) _ctrl.forward();
      });
    }
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _ctrl,
      child: widget.child,
      builder: (_, child) => Opacity(
        opacity: _opacity.value,
        child: Transform.translate(
          offset: Offset(0, _dy.value),
          child: Transform.scale(
            scale: _scale.value,
            child: child,
          ),
        ),
      ),
    );
  }
}

/// 影院级极缓 Ken Burns 呼吸微推 + 柔缓横移镜头（让主视觉舞台拥有真正电影呼吸感）
class KenBurnsFrame extends StatefulWidget {
  const KenBurnsFrame({
    super.key,
    required this.child,
    this.maxScale = 1.075,
    this.panOffset = const Offset(14, -8),
    this.duration = const Duration(seconds: 15),
  });

  final Widget child;
  final double maxScale;
  final Offset panOffset;
  final Duration duration;

  @override
  State<KenBurnsFrame> createState() => _KenBurnsFrameState();
}

class _KenBurnsFrameState extends State<KenBurnsFrame>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl;
  late final Animation<double> _t;

  @override
  void initState() {
    super.initState();
    _ctrl = AnimationController(vsync: this, duration: widget.duration)
      ..repeat(reverse: true);
    _t = CurvedAnimation(parent: _ctrl, curve: Curves.easeInOutSine);
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ClipRect(
      child: AnimatedBuilder(
        animation: _t,
        child: widget.child,
        builder: (_, child) {
          final v = _t.value;
          final scale = 1.02 + (widget.maxScale - 1.02) * v;
          final dx = (v - 0.5) * 2 * widget.panOffset.dx;
          final dy = (v - 0.5) * 2 * widget.panOffset.dy;
          return Transform.translate(
            offset: Offset(dx, dy),
            child: Transform.scale(
              scale: scale,
              alignment: Alignment.center,
              child: child,
            ),
          );
        },
      ),
    );
  }
}

/// 旗舰级流光扫掠按钮装饰（为首屏主播放 CTA 注入克制而高级的玻璃高光扫过动效）
class CinemaSheenEffect extends StatefulWidget {
  const CinemaSheenEffect({
    super.key,
    required this.child,
    this.borderRadius = const BorderRadius.all(Radius.circular(12)),
    this.period = const Duration(milliseconds: 4200),
  });

  final Widget child;
  final BorderRadius borderRadius;
  final Duration period;

  @override
  State<CinemaSheenEffect> createState() => _CinemaSheenEffectState();
}

class _CinemaSheenEffectState extends State<CinemaSheenEffect>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl;

  @override
  void initState() {
    super.initState();
    _ctrl = AnimationController(vsync: this, duration: widget.period)..repeat();
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: widget.borderRadius,
      child: Stack(
        fit: StackFit.passthrough,
        children: [
          widget.child,
          Positioned.fill(
            child: IgnorePointer(
              child: AnimatedBuilder(
                animation: _ctrl,
                builder: (_, __) {
                  // 仅在前 24% 时间扫过一道柔和斜向光泽，其余时间静谧保持高级克制感
                  final t = _ctrl.value;
                  if (t > 0.24) return const SizedBox.shrink();
                  final p = Curves.easeInOutCubic.transform(t / 0.24);
                  final x = -1.4 + p * 2.8;
                  return DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment(x - 0.45, -1.0),
                        end: Alignment(x + 0.45, 1.0),
                        colors: [
                          Colors.white.withValues(alpha: 0.0),
                          Colors.white.withValues(alpha: 0.42),
                          Colors.white.withValues(alpha: 0.0),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
        ],
      ),
    );
  }
}
