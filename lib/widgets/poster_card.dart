import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import '../models/media_models.dart';
import '../theme/dongwen_theme.dart';
import 'cinema_motion.dart';

/// 商业级无框电影海报卡（Infuse 8 / Apple TV+ 极简质感）：
/// - 纯净 2:3 海报画面 + 下方仅保留一行清爽片名（已去除冗余年月与评分，彻底对齐零拥挤）
/// - 弹簧按压反馈 + 悬停微浮起播放浮钮 + 完整深浅双模式适配
class PosterCard extends StatefulWidget {
  const PosterCard({
    super.key,
    required this.item,
    required this.onTap,
    this.imageHeaders = const {},
    this.width = 152,
  });

  final MediaItem item;
  final VoidCallback onTap;
  final Map<String, String> imageHeaders;
  final double width;

  /// 按设备真实像素密度计算高清解码宽度，避免高分屏（3x–3.5x DPR）上小海报先降采样再拉大发糊
  static int computeMemCacheWidth(
    double logicalWidth,
    double devicePixelRatio,
  ) {
    final dpr = devicePixelRatio.clamp(1.0, 4.0);
    return (logicalWidth * dpr * 1.15).round().clamp(360, 720);
  }

  @override
  State<PosterCard> createState() => _PosterCardState();
}

class _PosterCardState extends State<PosterCard> {
  bool _hovered = false;
  bool _focused = false;

  bool get _active => _hovered || _focused;

  @override
  Widget build(BuildContext context) {
    final dw = context.dw;
    final posterHeight = widget.width * 1.5;
    final item = widget.item;

    return RepaintBoundary(
      child: FocusableActionDetector(
        onShowHoverHighlight: (v) {
          if (_hovered != v) setState(() => _hovered = v);
        },
        onShowFocusHighlight: (v) {
          if (_focused != v) setState(() => _focused = v);
        },
        child: CinemaPressScale(
          onTap: widget.onTap,
          pressedScale: 0.955,
          child: MouseRegion(
            cursor: SystemMouseCursors.click,
            child: SizedBox(
              width: widget.width,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  AnimatedScale(
                    scale: _active ? 1.04 : 1.0,
                    duration: const Duration(milliseconds: 180),
                    curve: Curves.easeOutCubic,
                    child: Container(
                      width: widget.width,
                      height: posterHeight,
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(10),
                        boxShadow: _active
                            ? [
                                BoxShadow(
                                  color: Colors.black.withValues(
                                    alpha: dw.isDark ? 0.65 : 0.22,
                                  ),
                                  blurRadius: 18,
                                  offset: const Offset(0, 8),
                                ),
                              ]
                            : null,
                        border: Border.all(
                          color: _active
                              ? (dw.isDark
                                  ? Colors.white.withValues(alpha: 0.48)
                                  : dw.accent.withValues(alpha: 0.6))
                              : dw.hairline,
                          width: _active ? 1.0 : 0.6,
                        ),
                      ),
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(9.4),
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          _buildImage(item.posterUrl, dw),

                          // 悬停轻柔暗场 + 播放浮钮
                          AnimatedOpacity(
                            duration: const Duration(milliseconds: 180),
                            opacity: _active ? 1 : 0,
                            child: Container(
                              color: Colors.black.withValues(alpha: 0.24),
                              alignment: Alignment.center,
                              child: Container(
                                padding: const EdgeInsets.all(11),
                                decoration: BoxDecoration(
                                  color: Colors.black.withValues(alpha: 0.56),
                                  shape: BoxShape.circle,
                                  border: Border.all(color: Colors.white38),
                                ),
                                child: const Icon(
                                  CupertinoIcons.play_fill,
                                  color: Colors.white,
                                  size: 20,
                                ),
                              ),
                            ),
                          ),

                          // 左上角：仅对 REMUX 原盘显示克制香槟金铭牌
                          if (item.isRemux)
                            Positioned(
                              top: 5,
                              left: 5,
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 5,
                                  vertical: 2,
                                ),
                                decoration: BoxDecoration(
                                  gradient: DongwenColors.remuxGradient,
                                  borderRadius: BorderRadius.circular(4.5),
                                  boxShadow: [
                                    BoxShadow(
                                      color: Colors.black
                                          .withValues(alpha: 0.45),
                                      blurRadius: 8,
                                    ),
                                  ],
                                ),
                                child: const Text(
                                  'REMUX',
                                  style: TextStyle(
                                    fontSize: 8.2,
                                    fontWeight: FontWeight.w900,
                                    color: Color(0xFF1A1205),
                                    letterSpacing: 0.45,
                                  ),
                                ),
                              ),
                            ),

                          // 已观看进度细条
                          if (item.progress > 0.02 && !item.played)
                            Positioned(
                              left: 0,
                              right: 0,
                              bottom: 0,
                              child: LinearProgressIndicator(
                                value: item.progress,
                                minHeight: 2.8,
                                backgroundColor: Colors.white24,
                                valueColor: const AlwaysStoppedAnimation(
                                  Colors.white,
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 7),
                Text(
                  item.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12.6,
                    fontWeight: _active ? FontWeight.w700 : FontWeight.w600,
                    letterSpacing: -0.15,
                    color: dw.textPrimary,
                    height: 1.22,
                  ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildImage(String? url, DongwenPalette dw) {
    if (url == null || url.isEmpty) return _fallback(dw);
    final dpr = MediaQuery.devicePixelRatioOf(context);
    return CachedNetworkImage(
      imageUrl: url,
      httpHeaders: widget.imageHeaders,
      memCacheWidth: PosterCard.computeMemCacheWidth(widget.width, dpr),
      fit: BoxFit.cover,
      filterQuality: FilterQuality.medium,
      fadeInDuration: const Duration(milliseconds: 180),
      placeholder: (_, __) => ColoredBox(color: dw.shimmerBase),
      errorWidget: (_, __, ___) => _fallback(dw),
    );
  }

  Widget _fallback(DongwenPalette dw) {
    return Container(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: dw.isDark
              ? const [Color(0xFF222224), Color(0xFF141416)]
              : const [Color(0xFFEAEAF0), Color(0xFFDCDCE3)],
        ),
      ),
      alignment: Alignment.center,
      padding: const EdgeInsets.all(14),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            CupertinoIcons.film,
            size: 24,
            color: dw.textFaint,
          ),
          const SizedBox(height: 8),
          Text(
            widget.item.name,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 11.5,
              color: dw.textMuted,
            ),
          ),
        ],
      ),
    );
  }
}
