import 'package:flutter/cupertino.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import '../theme/dongwen_theme.dart';

/// Apple TV+ / Infuse 8 风格横向货架：
/// - 标题紧贴行内 › 箭头（不再用网页式右对齐「查看全部」）
/// - 原生 iOS BouncingScrollPhysics 弹性阻尼
/// - 桌面鼠标悬停自动浮现左右极简玻璃箭头
class CinemaRail extends StatefulWidget {
  const CinemaRail({
    super.key,
    required this.title,
    required this.height,
    required this.itemCount,
    required this.itemBuilder,
    this.subtitle,
    this.horizontalPadding = 36,
    this.spacing = 16,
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
    final step = (_ctrl.position.viewportDimension * 0.78).clamp(300.0, 920.0);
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
    final isWide = MediaQuery.sizeOf(context).width >= 800;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(
            widget.horizontalPadding,
            2,
            widget.horizontalPadding,
            12,
          ),
          child: MouseRegion(
            cursor: widget.onSeeAll != null
                ? SystemMouseCursors.click
                : SystemMouseCursors.basic,
            child: GestureDetector(
              onTap: widget.onSeeAll,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    widget.title,
                    style: TextStyle(
                      fontSize: isWide ? 20 : 18.5,
                      fontWeight: FontWeight.w700,
                      letterSpacing: -0.35,
                    ),
                  ),
                  if (widget.onSeeAll != null) ...[
                    const SizedBox(width: 4),
                    const Icon(
                      CupertinoIcons.chevron_right,
                      size: 16,
                      color: DongwenColors.textMutedDark,
                    ),
                  ],
                  if (widget.subtitle != null &&
                      widget.subtitle!.isNotEmpty) ...[
                    const SizedBox(width: 10),
                    Text(
                      widget.subtitle!,
                      style: const TextStyle(
                        fontSize: 12,
                        color: DongwenColors.textMutedDark,
                      ),
                    ),
                  ],
                ],
              ),
            ),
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
                    physics: const BouncingScrollPhysics(),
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
                    left: 8,
                    top: 0,
                    bottom: 42,
                    child: Center(
                      child: AnimatedOpacity(
                        duration: const Duration(milliseconds: 160),
                        opacity: _hovering ? 1 : 0,
                        child: IgnorePointer(
                          ignoring: !_hovering,
                          child: _arrowButton(
                            CupertinoIcons.chevron_left,
                            () => _scrollPage(-1),
                          ),
                        ),
                      ),
                    ),
                  ),
                if (isWide && _canRight)
                  Positioned(
                    right: 8,
                    top: 0,
                    bottom: 42,
                    child: Center(
                      child: AnimatedOpacity(
                        duration: const Duration(milliseconds: 160),
                        opacity: _hovering ? 1 : 0,
                        child: IgnorePointer(
                          ignoring: !_hovering,
                          child: _arrowButton(
                            CupertinoIcons.chevron_right,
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
    return GestureDetector(
      onTap: onTap,
      child: Container(
        width: 36,
        height: 36,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: const Color(0xCC1C1C1E),
          shape: BoxShape.circle,
          border: Border.all(color: DongwenColors.hairlineStrong, width: 0.6),
        ),
        child: Icon(icon, size: 17, color: Colors.white),
      ),
    );
  }
}
