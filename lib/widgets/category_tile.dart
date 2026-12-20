import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';

import '../models/media_models.dart';
import '../theme/dongwen_theme.dart';
import 'cinema_motion.dart';

/// Apple TV+ / Infuse 风格 16:9 精选频道片库卡：
/// 干净电影剧照 + 彩色艺术字频道名 + 弹簧按压动效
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
                    ? artStyle.glowColor.withValues(alpha: 0.8)
                    : (remux
                        ? DongwenColors.remuxGold.withValues(alpha: 0.45)
                        : Colors.white.withValues(alpha: 0.14)),
                width: _hovered ? 1.1 : 0.7,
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
                          const Color(0xFF101014),
                        ],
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
                        fit: BoxFit.cover,
                        alignment: const Alignment(0, -0.2),
                        errorWidget: (_, __, ___) => const SizedBox.shrink(),
                      ),
                    ),
                  DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topRight,
                        end: Alignment.bottomLeft,
                        colors: [
                          artStyle.glowColor.withValues(alpha: 0.14),
                          const Color(0xAA0C0D12),
                          const Color(0xEB000000),
                        ],
                        stops: const [0.0, 0.52, 1.0],
                      ),
                    ),
                  ),
                  Positioned(
                    top: 10,
                    right: 11,
                    child: remux
                        ? Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 7,
                              vertical: 2.5,
                            ),
                            decoration: BoxDecoration(
                              gradient: DongwenColors.remuxGradient,
                              borderRadius: BorderRadius.circular(5),
                            ),
                            child: const Text(
                              'REMUX',
                              style: TextStyle(
                                fontSize: 9,
                                fontWeight: FontWeight.w900,
                                color: Color(0xFF1A1205),
                                letterSpacing: 0.6,
                              ),
                            ),
                          )
                        : Icon(
                            artStyle.icon,
                            size: 16,
                            color: artStyle.glowColor.withValues(alpha: 0.85),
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
                        CategoryArtText(
                          lib.name,
                          isRemux: remux,
                          fontSize: 17,
                          fontWeight: FontWeight.w800,
                          forceDark: true,
                        ),
                        const SizedBox(height: 2),
                        Text(
                          artStyle.subtitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 11.5,
                            color: Colors.white.withValues(alpha: 0.65),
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
