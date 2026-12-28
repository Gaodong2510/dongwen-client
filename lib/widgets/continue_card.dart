import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import '../models/media_models.dart';
import '../theme/dongwen_theme.dart';
import 'cinema_motion.dart';

/// Apple TV+ Up Next 风格「继续观看」卡（完整深浅双模式 + 弹簧按压动效）
class ContinueCard extends StatefulWidget {
  const ContinueCard({
    super.key,
    required this.item,
    required this.onPlay,
    required this.onDetail,
    this.imageHeaders = const {},
    this.width = 288,
  });

  final MediaItem item;
  final VoidCallback onPlay;
  final VoidCallback onDetail;
  final Map<String, String> imageHeaders;
  final double width;

  @override
  State<ContinueCard> createState() => _ContinueCardState();
}

class _ContinueCardState extends State<ContinueCard> {
  bool _hovered = false;

  String _remainingText() {
    final total = widget.item.runtime;
    final pos = widget.item.playbackPosition;
    if (total <= Duration.zero) return '';
    final left = total - pos;
    if (left.inMinutes <= 0) return '即将看完';
    return '还剩 ${left.inMinutes} 分钟';
  }

  @override
  Widget build(BuildContext context) {
    final dw = context.dw;
    final item = widget.item;
    final h = widget.width * 9 / 16;
    final rem = _remainingText();

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: CinemaPressScale(
        onTap: widget.onPlay,
        onLongPress: widget.onDetail,
        pressedScale: 0.96,
        child: SizedBox(
          width: widget.width,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              AnimatedScale(
                scale: _hovered ? 1.032 : 1.0,
                duration: const Duration(milliseconds: 200),
                curve: Curves.easeOutCubic,
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 200),
                  width: widget.width,
                  height: h,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(12),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withValues(
                          alpha: dw.isDark
                              ? (_hovered ? 0.75 : 0.45)
                              : (_hovered ? 0.22 : 0.12),
                        ),
                        blurRadius: _hovered ? 24 : 13,
                        offset: Offset(0, _hovered ? 10 : 5),
                      ),
                    ],
                    border: Border.all(
                      color: _hovered
                          ? (dw.isDark
                              ? Colors.white.withValues(alpha: 0.5)
                              : dw.accent.withValues(alpha: 0.55))
                          : dw.hairline,
                      width: _hovered ? 1.0 : 0.6,
                    ),
                  ),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(11.2),
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        _buildImg(
                          item.thumbUrl ?? item.backdropUrl ?? item.posterUrl,
                          dw,
                        ),
                        const Positioned(
                          left: 0,
                          right: 0,
                          bottom: 0,
                          height: 36,
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              gradient: LinearGradient(
                                begin: Alignment.topCenter,
                                end: Alignment.bottomCenter,
                                colors: [
                                  Colors.transparent,
                                  Color(0x99000000),
                                ],
                              ),
                            ),
                          ),
                        ),
                        AnimatedOpacity(
                          duration: const Duration(milliseconds: 160),
                          opacity: _hovered ? 1.0 : 0.0,
                          child: Container(
                            color: Colors.black.withValues(alpha: 0.24),
                            alignment: Alignment.center,
                            child: Container(
                              padding: const EdgeInsets.all(11),
                              decoration: BoxDecoration(
                                color: Colors.black.withValues(alpha: 0.55),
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
                        if (_hovered)
                          Positioned(
                            top: 8,
                            right: 8,
                            child: GestureDetector(
                              onTap: widget.onDetail,
                              child: Container(
                                padding: const EdgeInsets.all(6),
                                decoration: BoxDecoration(
                                  color: Colors.black.withValues(alpha: 0.62),
                                  shape: BoxShape.circle,
                                  border: Border.all(color: Colors.white24),
                                ),
                                child: const Icon(
                                  CupertinoIcons.ellipsis,
                                  size: 15,
                                  color: Colors.white,
                                ),
                              ),
                            ),
                          ),
                        Positioned(
                          left: 10,
                          right: 10,
                          bottom: 8,
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(99),
                            child: LinearProgressIndicator(
                              value: item.progress.clamp(0.03, 1.0),
                              minHeight: 3,
                              backgroundColor: Colors.white30,
                              valueColor: const AlwaysStoppedAnimation(
                                Colors.white,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 9),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      item.displayTitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: _hovered ? FontWeight.w700 : FontWeight.w600,
                        letterSpacing: -0.15,
                        color: dw.textPrimary,
                      ),
                    ),
                  ),
                  if (rem.isNotEmpty) ...[
                    const SizedBox(width: 8),
                    Text(
                      rem,
                      style: TextStyle(
                        fontSize: 11.5,
                        color: dw.textMuted,
                      ),
                    ),
                  ],
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildImg(String? url, DongwenPalette dw) {
    if (url == null || url.isEmpty) {
      return Container(color: dw.surface);
    }
    final dpr = MediaQuery.devicePixelRatioOf(context).clamp(1.0, 4.0);
    return CachedNetworkImage(
      imageUrl: url,
      httpHeaders: widget.imageHeaders,
      memCacheWidth: (widget.width * dpr * 1.15).round().clamp(420, 960),
      fit: BoxFit.cover,
      filterQuality: FilterQuality.medium,
      placeholder: (_, __) => const CinemaShimmer(),
      errorWidget: (_, __, ___) => Container(color: dw.surface),
    );
  }
}
