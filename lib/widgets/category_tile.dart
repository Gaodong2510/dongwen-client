import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import '../models/media_models.dart';
import '../theme/dongwen_theme.dart';

/// Apple TV+ / Infuse 风格 16:9 精选频道片库卡：
/// 优先使用该片库真实电影无字剧照（artUrl）作为画布，彻底杜绝服务端拼图重影双文字！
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

  /// 该片库代表影片的干净剧照（无烘焙文字），未加载前使用高级质感暗色基底
  final String? artUrl;
  final Map<String, String> imageHeaders;
  final double width;

  @override
  State<CategoryTile> createState() => _CategoryTileState();
}

class _CategoryTileState extends State<CategoryTile> {
  bool _hovered = false;

  (List<Color>, IconData, String) _styleFor(MediaLibrary lib) {
    if (lib.isRemuxLibrary) {
      return (
        const [Color(0xFF332712), Color(0xFF141008)],
        CupertinoIcons.sparkles,
        'UHD 蓝光原盘',
      );
    }
    final name = lib.name;
    if (name.contains('华语')) {
      return (
        const [Color(0xFF28191D), Color(0xFF120C0E)],
        CupertinoIcons.film,
        '精选华语佳作',
      );
    }
    if (name.contains('外语') || name.contains('电影')) {
      return (
        const [Color(0xFF1A222E), Color(0xFF101318)],
        CupertinoIcons.film,
        '院线电影片库',
      );
    }
    if (name.contains('动画') || name.contains('动漫')) {
      return (
        const [Color(0xFF231B32), Color(0xFF110E18)],
        CupertinoIcons.sparkles,
        '动画与番剧',
      );
    }
    if (name.contains('国产') ||
        name.contains('日韩') ||
        name.contains('欧美') ||
        name.contains('剧')) {
      return (
        const [Color(0xFF16262E), Color(0xFF0D1418)],
        CupertinoIcons.tv,
        '精选连续剧集',
      );
    }
    if (name.contains('综艺')) {
      return (
        const [Color(0xFF2B1C2A), Color(0xFF140E14)],
        CupertinoIcons.mic,
        '热门综艺节目',
      );
    }
    if (name.contains('纪录')) {
      return (
        const [Color(0xFF162822), Color(0xFF0D1412)],
        CupertinoIcons.globe,
        '人文与自然纪实',
      );
    }
    if (name.contains('儿童')) {
      return (
        const [Color(0xFF1D2630), Color(0xFF10141A)],
        CupertinoIcons.smiley,
        '合家欢少儿精选',
      );
    }
    return (
      const [Color(0xFF222226), Color(0xFF121214)],
      CupertinoIcons.square_grid_2x2,
      '媒体库频道',
    );
  }

  @override
  Widget build(BuildContext context) {
    final lib = widget.library;
    final remux = lib.isRemuxLibrary;
    final h = widget.width * 9 / 16;
    final (colors, icon, subtitle) = _styleFor(lib);
    final cleanArt = widget.artUrl;

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        onTap: widget.onTap,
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
                  color: Colors.black.withValues(alpha: _hovered ? 0.72 : 0.42),
                  blurRadius: _hovered ? 24 : 14,
                  offset: Offset(0, _hovered ? 10 : 6),
                ),
              ],
              border: Border.all(
                color: _hovered
                    ? (remux
                        ? DongwenColors.remuxGold.withValues(alpha: 0.85)
                        : Colors.white.withValues(alpha: 0.48))
                    : (remux
                        ? DongwenColors.remuxGold.withValues(alpha: 0.35)
                        : DongwenColors.hairlineStrong),
                width: _hovered ? 1.1 : 0.75,
              ),
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(13.2),
              child: Stack(
                fit: StackFit.expand,
                children: [
                  // 基底暗色渐层
                  DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                        colors: colors,
                      ),
                    ),
                  ),
                  // 干净的代表影片剧照（零烘焙重影文字）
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
                  // 精致频道调色遮罩（左下压暗护字，右上露剧照细节）
                  DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topRight,
                        end: Alignment.bottomLeft,
                        colors: [
                          colors.first.withValues(alpha: 0.16),
                          colors.last.withValues(alpha: 0.68),
                          const Color(0xEB000000),
                        ],
                        stops: const [0.0, 0.52, 1.0],
                      ),
                    ),
                  ),
                  // 右上角极简频道徽记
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
                            icon,
                            size: 16,
                            color: Colors.white.withValues(alpha: 0.55),
                          ),
                  ),
                  // 左下角清爽单层文字排版
                  Positioned(
                    left: 14,
                    right: 14,
                    bottom: 12,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          lib.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w700,
                            letterSpacing: -0.2,
                            color: remux
                                ? const Color(0xFFF6DFA6)
                                : Colors.white,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          subtitle,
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
