import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';

import '../models/media_models.dart';
import '../theme/dongwen_theme.dart';
import 'cinema_motion.dart';
import 'editorial_wordmark.dart';

/// Apple TV+ / Infuse 极简 16:9 精选频道片库卡：
/// 干净电影剧照 + 克制艺术字标题（去除了多余装饰小图标，视觉更纯粹耐看）
class CategoryTile extends StatefulWidget {
  const CategoryTile({
    super.key,
    required this.library,
    required this.onTap,
    this.artUrl,
    this.imageHeaders = const {},
    this.width = 236,
  });

  final MediaLibrary library;
  final VoidCallback onTap;
  final String? artUrl;
  final Map<String, String> imageHeaders;
  final double width;

  @override
  State<CategoryTile> createState() => _CategoryTileState();
}

class _CategoryTileState extends State<CategoryTile> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final dw = context.dw;
    final lib = widget.library;
    final remux = lib.isRemuxLibrary;
    final diy = lib.isDiyLibrary;
    final prestige = remux || diy;
    final h = widget.width * 9 / 16;
    final artStyle = CategoryArtStyle.forName(lib.name, isRemux: remux);
    final cleanArt = widget.artUrl;

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: CinemaPressScale(
        onTap: widget.onTap,
        pressedScale: 0.96,
        child: AnimatedScale(
          scale: _hovered ? 1.03 : 1.0,
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeOutCubic,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 200),
            width: widget.width,
            height: h,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(14),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(
                    alpha: dw.isDark
                        ? (_hovered ? 0.72 : 0.42)
                        : (_hovered ? 0.24 : 0.14),
                  ),
                  blurRadius: _hovered ? 24 : 13,
                  offset: Offset(0, _hovered ? 10 : 5),
                ),
              ],
              border: Border.all(
                color: _hovered
                    ? (prestige
                        ? DongwenColors.remuxGold.withValues(alpha: 0.72)
                        : Colors.white.withValues(alpha: 0.42))
                    : (prestige
                        ? DongwenColors.remuxGold.withValues(alpha: 0.36)
                        : Colors.white.withValues(alpha: 0.12)),
                width: _hovered ? 1.0 : 0.65,
              ),
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(13.2),
              child: Stack(
                fit: StackFit.expand,
                children: [
                  DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                        colors: [
                          artStyle.glowColor.withValues(alpha: 0.28),
                          const Color(0xFF141B2E),
                          const Color(0xFF0B101F),
                        ],
                        stops: const [0.0, 0.55, 1.0],
                      ),
                    ),
                  ),
                  if (cleanArt != null && cleanArt.isNotEmpty)
                    AnimatedScale(
                      scale: _hovered ? 1.07 : 1.0,
                      duration: const Duration(milliseconds: 380),
                      curve: Curves.easeOutCubic,
                      child: CachedNetworkImage(
                        imageUrl: cleanArt,
                        httpHeaders: widget.imageHeaders,
                        memCacheWidth: (widget.width *
                                MediaQuery.devicePixelRatioOf(context)
                                    .clamp(1.0, 4.0) *
                                1.15)
                            .round()
                            .clamp(380, 840),
                        fit: BoxFit.cover,
                        filterQuality: FilterQuality.medium,
                        alignment: const Alignment(0, -0.2),
                        errorWidget: (_, __, ___) => const SizedBox.shrink(),
                      ),
                    ),
                  const DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topRight,
                        end: Alignment.bottomLeft,
                        colors: [
                          Color(0x18000000),
                          Color(0x9A08090D),
                          Color(0xEB000000),
                        ],
                        stops: [0.0, 0.52, 1.0],
                      ),
                    ),
                  ),
                  Positioned(
                    left: 14,
                    right: 14,
                    bottom: 12,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        EditorialLibraryWordmark(
                          name: lib.name,
                          isRemux: remux,
                          active: true,
                          fontSize: 16.5,
                          forceDark: true,
                        ),
                        const SizedBox(height: 2),
                        Text(
                          artStyle.subtitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 11.5,
                            color: Colors.white.withValues(alpha: 0.62),
                          ),
                        ),
                      ],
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
}
