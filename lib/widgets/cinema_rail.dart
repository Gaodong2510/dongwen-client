import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import '../theme/dongwen_theme.dart';

/// 商业级横向影院货架：桌面鼠标悬停自动浮现左右液态玻璃翻页箭头，支持鼠标拖拽与平滑滚动
class CinemaRail extends StatefulWidget {
  const CinemaRail({
    super.key,
    required this.title,
    required this.height,
    required this.itemCount,
    required this.itemBuilder,
    this.subtitle,
    this.horizontalPadding = 40,
    this.spacing = 18,
    this.onSeeAll,
  });

  final String title;
  final String? subtitle;
  final double height;
  final int itemCount;
  final IndexedWidgetBuilder itemBuilder;
  final double horizontalPadding;
  final double spacing;
  final VoidCallback? onSeeAll;

  @override
  State<CinemaRail> createState() => _CinemaRailState();
}

class _CinemaRailState extends State<CinemaRail> {
  final _ctrl = ScrollController();
  bool _hovering = false;
  bool _canLeft = false;
  bool _canRight = true;

  @override
  void initState() {
    super.initState();
    _ctrl.addListener(_syncArrows);
    WidgetsBinding.instance.addPostFrameCallback((_) => _syncArrows());
  }

  @override
  void dispose() {
    _ctrl.removeListener(_syncArrows);
    _ctrl.dispose();
    super.dispose();
  }

  void _syncArrows() {
    if (!_ctrl.hasClients || !mounted) return;
    final pos = _ctrl.position;
    final nextLeft = pos.pixels > 12;
    final nextRight = pos.pixels < pos.maxScrollExtent - 12;
    if (nextLeft != _canLeft || nextRight != _canRight) {
      setState(() {
        _canLeft = nextLeft;
        _canRight = nextRight;
      });
    }
  }

  void _scrollPage(int direction) {
    if (!_ctrl.hasClients) return;
    final step = (_ctrl.position.viewportDimension * 0.78).clamp(320.0, 960.0);
    final target = (_ctrl.offset + direction * step)
        .clamp(0.0, _ctrl.position.maxScrollExtent);
    _ctrl.animateTo(
      target,
      duration: const Duration(milliseconds: 420),
      curve: Curves.easeOutCubic,
    );
  }

  @override
  Widget build(BuildContext context) {
    final isWide = MediaQuery.sizeOf(context).width >= 760;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(
            widget.horizontalPadding,
            4,
            widget.horizontalPadding,
            14,
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              Text(
                widget.title,
                style: TextStyle(
                  fontSize: isWide ? 21 : 18.5,
                  fontWeight: FontWeight.w700,
                  letterSpacing: -0.3,
                ),
              ),
              if (widget.subtitle != null && widget.subtitle!.isNotEmpty) ...[
                const SizedBox(width: 10),
                Text(
                  widget.subtitle!,
                  style: const TextStyle(
                    fontSize: 12.5,
                    color: DongwenColors.textMutedDark,
                  ),
                ),
              ],
              const Spacer(),
              if (widget.onSeeAll != null)
                MouseRegion(
                  cursor: SystemMouseCursors.click,
                  child: GestureDetector(
                    onTap: widget.onSeeAll,
                    child: const Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          '查看全部',
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w500,
                            color: DongwenColors.textSecondaryDark,
                          ),
                        ),
                        SizedBox(width: 2),
                        Icon(
                          Icons.chevron_right_rounded,
                          size: 18,
                          color: DongwenColors.textMutedDark,
                        ),
                      ],
                    ),
                  ),
                ),
            ],
          ),
        ),
        MouseRegion(
          onEnter: (_) => setState(() => _hovering = true),
          onExit: (_) => setState(() => _hovering = false),
          child: SizedBox(
            height: widget.height,
            child: Stack(
              children: [
                ScrollConfiguration(
                  behavior: ScrollConfiguration.of(context).copyWith(
                    dragDevices: {
                      PointerDeviceKind.touch,
                      PointerDeviceKind.mouse,
                      PointerDeviceKind.trackpad,
                    },
                  ),
                  child: ListView.separated(
                    controller: _ctrl,
                    padding: EdgeInsets.symmetric(
                      horizontal: widget.horizontalPadding,
                    ),
                    scrollDirection: Axis.horizontal,
                    itemCount: widget.itemCount,
                    separatorBuilder: (_, __) =>
                        SizedBox(width: widget.spacing),
                    itemBuilder: widget.itemBuilder,
                  ),
                ),
                if (isWide && _canLeft)
                  Positioned(
                    left: 10,
                    top: 0,
                    bottom: 42,
                    child: Center(
                      child: AnimatedOpacity(
                        duration: const Duration(milliseconds: 160),
                        opacity: _hovering ? 1 : 0,
                        child: IgnorePointer(
                          ignoring: !_hovering,
                          child: _arrowButton(
                            Icons.chevron_left_rounded,
                            () => _scrollPage(-1),
                          ),
                        ),
                      ),
                    ),
                  ),
                if (isWide && _canRight)
                  Positioned(
                    right: 10,
                    top: 0,
                    bottom: 42,
                    child: Center(
                      child: AnimatedOpacity(
                        duration: const Duration(milliseconds: 160),
                        opacity: _hovering ? 1 : 0,
                        child: IgnorePointer(
                          ignoring: !_hovering,
                          child: _arrowButton(
                            Icons.chevron_right_rounded,
                            () => _scrollPage(1),
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _arrowButton(IconData icon, VoidCallback onTap) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(999),
        onTap: onTap,
        child: GlassSurface(
          borderRadius: BorderRadius.circular(999),
          blur: 20,
          tint: const Color(0xCC0D1018),
          borderColor: DongwenColors.hairlineStrong,
          padding: const EdgeInsets.all(9),
          child: Icon(icon, size: 22, color: Colors.white),
        ),
      ),
    );
  }
}
