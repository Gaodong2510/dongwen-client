import 'package:flutter/cupertino.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import '../theme/dongwen_theme.dart';
import 'editorial_wordmark.dart';

/// Apple TV+ / Infuse 8 风格横向货架（深浅双模式 + 可选彩色艺术字分类标题 + 桌面悬浮箭头）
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
    this.artTitle = false,
    this.isRemux = false,
  });

  final String title;
  final String? subtitle;
  final double height;
  final int itemCount;
  final IndexedWidgetBuilder itemBuilder;
  final double horizontalPadding;
  final double spacing;
  final VoidCallback? onSeeAll;
  final bool artTitle;
  final bool isRemux;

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
    final dw = context.dw;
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
                  if (widget.artTitle)
                    EditorialLibraryWordmark(
                      name: widget.title,
                      isRemux: widget.isRemux,
                      active: true,
                      fontSize: isWide ? 20.5 : 19,
                    )
                  else
                    Text(
                      widget.title,
                      style: TextStyle(
                        fontSize: isWide ? 20 : 18.5,
                        fontWeight: FontWeight.w700,
                        letterSpacing: -0.35,
                        color: dw.textPrimary,
                      ),
                    ),
                  if (widget.onSeeAll != null) ...[
                    const SizedBox(width: 4),
                    Icon(
                      CupertinoIcons.chevron_right,
                      size: 16,
                      color: dw.textMuted,
                    ),
                  ],
                  if (widget.subtitle != null &&
                      widget.subtitle!.isNotEmpty) ...[
                    const SizedBox(width: 10),
                    Text(
                      widget.subtitle!,
                      style: TextStyle(
                        fontSize: 12,
                        color: dw.textMuted,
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
                    bottom: 34,
                    child: Center(
                      child: AnimatedOpacity(
                        duration: const Duration(milliseconds: 160),
                        opacity: _hovering ? 1 : 0,
                        child: IgnorePointer(
                          ignoring: !_hovering,
                          child: _arrowButton(
                            dw,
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
                    bottom: 34,
                    child: Center(
                      child: AnimatedOpacity(
                        duration: const Duration(milliseconds: 160),
                        opacity: _hovering ? 1 : 0,
                        child: IgnorePointer(
                          ignoring: !_hovering,
                          child: _arrowButton(
                            dw,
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

  Widget _arrowButton(DongwenPalette dw, IconData icon, VoidCallback onTap) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        width: 36,
        height: 36,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: dw.isDark ? const Color(0xCC1C1C1E) : const Color(0xE8FFFFFF),
          shape: BoxShape.circle,
          border: Border.all(color: dw.hairline, width: 0.7),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: dw.isDark ? 0.5 : 0.14),
              blurRadius: 12,
            ),
          ],
        ),
        child: Icon(icon, size: 17, color: dw.textPrimary),
      ),
    );
  }
}
