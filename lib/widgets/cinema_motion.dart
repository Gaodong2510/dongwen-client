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

/// 优雅错峰浮现动效（详情页各区块 / 片库卡片入场）
class StaggeredEntrance extends StatefulWidget {
  const StaggeredEntrance({
    super.key,
    required this.child,
    this.delay = Duration.zero,
    this.duration = const Duration(milliseconds: 420),
    this.offsetY = 16,
  });

  final Widget child;
  final Duration delay;
  final Duration duration;
  final double offsetY;

  @override
  State<StaggeredEntrance> createState() => _StaggeredEntranceState();
}

class _StaggeredEntranceState extends State<StaggeredEntrance>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl;
  late final Animation<double> _opacity;
  late final Animation<double> _dy;

  @override
  void initState() {
    super.initState();
    _ctrl = AnimationController(vsync: this, duration: widget.duration);
    final curved = CurvedAnimation(parent: _ctrl, curve: Curves.easeOutCubic);
    _opacity = curved;
    _dy = Tween<double>(begin: widget.offsetY, end: 0).animate(curved);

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
          child: child,
        ),
      ),
    );
  }
}

/// 影院级极缓 Ken Burns 呼吸微推镜头（让主视觉舞台拥有呼吸感）
class KenBurnsFrame extends StatefulWidget {
  const KenBurnsFrame({
    super.key,
    required this.child,
    this.maxScale = 1.055,
    this.duration = const Duration(seconds: 14),
  });

  final Widget child;
  final double maxScale;
  final Duration duration;

  @override
  State<KenBurnsFrame> createState() => _KenBurnsFrameState();
}

class _KenBurnsFrameState extends State<KenBurnsFrame>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl;
  late final Animation<double> _scale;

  @override
  void initState() {
    super.initState();
    _ctrl = AnimationController(vsync: this, duration: widget.duration)
      ..repeat(reverse: true);
    _scale = Tween<double>(begin: 1.0, end: widget.maxScale).animate(
      CurvedAnimation(parent: _ctrl, curve: Curves.easeInOutSine),
    );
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
        animation: _scale,
        child: widget.child,
        builder: (_, child) => Transform.scale(
          scale: _scale.value,
          alignment: Alignment.center,
          child: child,
        ),
      ),
    );
  }
}
