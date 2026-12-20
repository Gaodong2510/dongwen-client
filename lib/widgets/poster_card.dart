import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import '../models/media_models.dart';
import '../theme/dongwen_theme.dart';

/// 商业级无框电影海报卡（Infuse / Apple TV+ 质感）：
/// 2:3 黄金比例 + 金属扫光骨架屏 + 悬停微浮起与液态播放浮钮 + 极克制微标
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

  @override
  State<PosterCard> createState() => _PosterCardState();
}

class _PosterCardState extends State<PosterCard> {
  bool _hovered = false;
  bool _focused = false;

  bool get _active => _hovered || _focused;

  @override
  Widget build(BuildContext context) {
    final posterHeight = widget.width * 1.5;
    final item = widget.item;

    final subtitleParts = <String>[
      if (item.year != null) '${item.year}',
      if (item.communityRating != null && item.communityRating! > 0)
        '★ ${item.communityRating!.toStringAsFixed(1)}',
      if (item.videoTag.isNotEmpty) item.videoTag.split(' ').first,
    ];

    return FocusableActionDetector(
      onShowHoverHighlight: (v) => setState(() => _hovered = v),
      onShowFocusHighlight: (v) => setState(() => _focused = v),
      child: GestureDetector(
        onTap: widget.onTap,
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          child: SizedBox(
            width: widget.width,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                AnimatedScale(
                  scale: _active ? 1.045 : 1.0,
                  duration: const Duration(milliseconds: 200),
                  curve: Curves.easeOutCubic,
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 200),
                    width: widget.width,
                    height: posterHeight,
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(11),
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black
                              .withValues(alpha: _active ? 0.78 : 0.42),
                          blurRadius: _active ? 28 : 14,
                          offset: Offset(0, _active ? 14 : 6),
                        ),
                      ],
                      border: Border.all(
                        color: _active
                            ? Colors.white.withValues(alpha: 0.48)
                            : Colors.white.withValues(alpha: 0.08),
                        width: _active ? 1.0 : 0.6,
                      ),
                    ),
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(10.2),
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          _buildImage(item.posterUrl),

                          // 悬停轻柔暗场 + 液态播放浮钮
                          AnimatedOpacity(
                            duration: const Duration(milliseconds: 180),
                            opacity: _active ? 1 : 0,
                            child: Container(
                              color: Colors.black.withValues(alpha: 0.24),
                              alignment: Alignment.center,
                              child: GlassSurface(
                                borderRadius: BorderRadius.circular(999),
                                blur: 14,
                                tint: Colors.black.withValues(alpha: 0.45),
                                borderColor: Colors.white38,
                                padding: const EdgeInsets.all(11),
                                child: const Icon(
                                  CupertinoIcons.play_fill,
                                  color: Colors.white,
                                  size: 20,
                                ),
                              ),
                            ),
                          ),

                          // 左上角：仅对 REMUX 原盘显示克制暗金铭牌
                          if (item.isRemux)
                            Positioned(
                              top: 8,
                              left: 8,
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 6.5,
                                  vertical: 2.5,
                                ),
                                decoration: BoxDecoration(
                                  gradient: DongwenColors.remuxGradient,
                                  borderRadius: BorderRadius.circular(5),
                                  boxShadow: [
                                    BoxShadow(
                                      color:
                                          Colors.black.withValues(alpha: 0.45),
                                      blurRadius: 8,
                                    ),
                                  ],
                                ),
                                child: const Text(
                                  'REMUX',
                                  style: TextStyle(
                                    fontSize: 9,
                                    fontWeight: FontWeight.w900,
                                    color: Color(0xFF1A1205),
                                    letterSpacing: 0.5,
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
                const SizedBox(height: 10),
                Text(
                  item.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: _active ? FontWeight.w700 : FontWeight.w600,
                    letterSpacing: -0.15,
                  ),
                ),
                if (subtitleParts.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 3),
                    child: Text(
                      subtitleParts.join(' · '),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 11.5,
                        color: DongwenColors.textMutedDark,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildImage(String? url) {
    if (url == null || url.isEmpty) return _fallback();
    return CachedNetworkImage(
      imageUrl: url,
      httpHeaders: widget.imageHeaders,
      fit: BoxFit.cover,
      fadeInDuration: const Duration(milliseconds: 240),
      placeholder: (_, __) => const CinemaShimmer(),
      errorWidget: (_, __, ___) => _fallback(),
    );
  }

  Widget _fallback() {
    return Container(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFF222224), Color(0xFF141416)],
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
            color: DongwenColors.textFaintDark.withValues(alpha: 0.9),
          ),
          const SizedBox(height: 8),
          Text(
            widget.item.name,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.center,
            style: const TextStyle(
              fontSize: 11.5,
              color: DongwenColors.textMutedDark,
            ),
          ),
        ],
      ),
    );
  }
}
