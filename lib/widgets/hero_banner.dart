import 'dart:async';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';

import '../models/media_models.dart';
import '../theme/dongwen_theme.dart';

/// Apple TV+ × Infuse 商业级全出血影院轮播舞台：
/// - 100% 全幅剧照通透展示（单一柔光暗角 CustomPainter，零遮挡黑块）
/// - 优先显示电影官方透明 ClearLogo，严格左对齐
/// - 右下角 16:9 微缩剧照切卡器 + 纯白药丸播放按钮 + 暗黑磨砂次按钮
class HeroBanner extends StatefulWidget {
  const HeroBanner({
    super.key,
    required this.items,
    required this.onPlay,
    required this.onDetail,
    this.imageHeaders = const {},
  });

  final List<MediaItem> items;
  final void Function(MediaItem item) onPlay;
  final void Function(MediaItem item) onDetail;
  final Map<String, String> imageHeaders;

  @override
  State<HeroBanner> createState() => _HeroBannerState();
}

class _HeroBannerState extends State<HeroBanner> {
  int _idx = 0;
  bool _hovering = false;
  Timer? _timer;

  List<MediaItem> get _slides => widget.items.take(6).toList();

  @override
  void initState() {
    super.initState();
    _startTimer();
  }

  @override
  void didUpdateWidget(covariant HeroBanner oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_idx >= _slides.length) _idx = 0;
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  void _startTimer() {
    _timer?.cancel();
    _timer = Timer.periodic(const Duration(seconds: 7), (_) {
      if (!mounted || _hovering || _slides.length <= 1) return;
      setState(() => _idx = (_idx + 1) % _slides.length);
    });
  }

  void _selectSlide(int next) {
    if (next == _idx || next >= _slides.length) return;
    setState(() => _idx = next);
    _startTimer();
  }

  @override
  Widget build(BuildContext context) {
    if (_slides.isEmpty) return const SizedBox.shrink();
    final item = _slides[_idx.clamp(0, _slides.length - 1)];
    final screenH = MediaQuery.sizeOf(context).height;
    final screenW = MediaQuery.sizeOf(context).width;
    final isWide = screenW >= 760;
    final heroH = (screenH * (isWide ? 0.62 : 0.56)).clamp(430.0, 620.0);
    final bg = Theme.of(context).scaffoldBackgroundColor;
    final imgUrl = item.backdropUrl ?? item.posterUrl;

    return MouseRegion(
      onEnter: (_) => _hovering = true,
      onExit: (_) => _hovering = false,
      child: SizedBox(
        height: heroH,
        width: double.infinity,
        child: Stack(
          fit: StackFit.expand,
          children: [
            // 1. 全出血 100% 满幅剧照（不用 AnimatedSwitcher Opacity SaveLayer，规避 Impeller OpenGLESSDF 裁剪 Bug）
            if (imgUrl != null && imgUrl.isNotEmpty)
              Positioned.fill(
                child: CachedNetworkImage(
                  key: ValueKey('bg_${item.id}'),
                  imageUrl: imgUrl,
                  httpHeaders: widget.imageHeaders,
                  fit: BoxFit.cover,
                  alignment: const Alignment(0, -0.22),
                  placeholder: (_, __) => const CinemaShimmer(),
                  errorWidget: (_, __, ___) =>
                      Container(color: DongwenColors.bgElevatedDark),
                ),
              )
            else
              Positioned.fill(
                child: Container(color: DongwenColors.bgElevatedDark),
              ),

            // 2. 底部局部柔和暗角（仅覆盖下半部分，上半幅与右侧主体 100% 鲜亮）
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              height: heroH * 0.56,
              child: IgnorePointer(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [
                        bg.withValues(alpha: 0.0),
                        bg.withValues(alpha: 0.68),
                        bg,
                      ],
                      stops: const [0.0, 0.62, 1.0],
                    ),
                  ),
                ),
              ),
            ),

            // 2b. 左侧通高文案保护柔暗（极轻柔，无接缝，确保浅色剧照上的白字清晰）
            if (isWide)
              Positioned(
                left: 0,
                top: 0,
                bottom: 0,
                width: screenW * 0.48,
                child: IgnorePointer(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.centerLeft,
                        end: Alignment.centerRight,
                        colors: [
                          bg.withValues(alpha: 0.62),
                          bg.withValues(alpha: 0.22),
                          bg.withValues(alpha: 0.0),
                        ],
                        stops: const [0.0, 0.55, 1.0],
                      ),
                    ),
                  ),
                ),
              ),

            // 3. 左下角电影排印区（不用 AnimatedSwitcher Opacity SaveLayer）
            Positioned(
              left: isWide ? 48 : 20,
              right: isWide ? screenW * 0.44 : 20,
              bottom: isWide ? 36 : 26,
              child: SizedBox(
                key: ValueKey('meta_${item.id}'),
                width: double.infinity,
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      _buildTitleOrLogo(item, isWide),
                      const SizedBox(height: 12),
                      _buildMetaLine(item),
                      if (item.tagline.isNotEmpty ||
                          item.overview.isNotEmpty) ...[
                        const SizedBox(height: 10),
                        ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 540),
                          child: Text(
                            item.tagline.isNotEmpty
                                ? item.tagline
                                : item.overview,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: isWide ? 14 : 13,
                              height: 1.55,
                              color: const Color(0xFFE0E5EF),
                              shadows: const [
                                Shadow(color: Colors.black87, blurRadius: 12),
                              ],
                            ),
                          ),
                        ),
                      ],
                      const SizedBox(height: 20),
                      Wrap(
                        spacing: 12,
                        runSpacing: 10,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Container(
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(999),
                              boxShadow: [
                                BoxShadow(
                                  color: Colors.black.withValues(alpha: 0.45),
                                  blurRadius: 20,
                                  offset: const Offset(0, 8),
                                ),
                              ],
                            ),
                            child: ElevatedButton.icon(
                              onPressed: () => widget.onPlay(item),
                              icon: const Icon(
                                Icons.play_arrow_rounded,
                                size: 22,
                              ),
                              label: Text(
                                item.type == MediaItemType.series
                                    ? '开始追剧'
                                    : '立即播放',
                              ),
                              style: ElevatedButton.styleFrom(
                                backgroundColor: Colors.white,
                                foregroundColor: DongwenColors.bgDark,
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 26,
                                  vertical: 14,
                                ),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(999),
                                ),
                              ),
                            ),
                          ),
                          Material(
                            color: Colors.transparent,
                            child: InkWell(
                              borderRadius: BorderRadius.circular(999),
                              onTap: () => widget.onDetail(item),
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 22,
                                  vertical: 12.5,
                                ),
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(999),
                                  color: const Color(0x8810141E),
                                  border: Border.all(
                                    color: const Color(0x42FFFFFF),
                                    width: 0.9,
                                  ),
                                ),
                                child: const Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(
                                      Icons.info_outline_rounded,
                                      size: 17,
                                      color: Colors.white,
                                    ),
                                    SizedBox(width: 7),
                                    Text(
                                      '影片详情',
                                      style: TextStyle(
                                        fontSize: 14,
                                        fontWeight: FontWeight.w600,
                                        color: Colors.white,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
            ),

            // 4. 右下角 Apple TV+ 16:9 微缩剧照切卡器
            if (_slides.length > 1)
              Positioned(
                right: isWide ? 48 : 20,
                bottom: isWide ? 38 : 16,
                child: isWide ? _buildThumbStrip() : _buildDotStrip(),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildTitleOrLogo(MediaItem item, bool isWide) {
    final fallbackTitle = Text(
      item.name,
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        fontSize: isWide ? 44 : 28,
        fontWeight: FontWeight.w800,
        height: 1.12,
        letterSpacing: -1.0,
        color: Colors.white,
        shadows: const [
          Shadow(color: Colors.black87, blurRadius: 24),
        ],
      ),
    );

    if (item.logoUrl == null || item.logoUrl!.isEmpty) {
      return fallbackTitle;
    }

    return ConstrainedBox(
      constraints: BoxConstraints(
        maxWidth: isWide ? 380 : 240,
        maxHeight: isWide ? 104 : 68,
      ),
      child: CachedNetworkImage(
        imageUrl: item.logoUrl!,
        httpHeaders: widget.imageHeaders,
        fit: BoxFit.contain,
        alignment: Alignment.bottomLeft,
        placeholder: (_, __) => fallbackTitle,
        errorWidget: (_, __, ___) => fallbackTitle,
      ),
    );
  }

  Widget _buildMetaLine(MediaItem item) {
    final parts = <String>[
      if (item.year != null) '${item.year}',
      if (item.genres.isNotEmpty) item.genres.take(2).join(' / '),
      if (item.runtimeText.isNotEmpty) item.runtimeText,
    ];

    return Wrap(
      spacing: 10,
      runSpacing: 6,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        if (item.communityRating != null && item.communityRating! > 0)
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(
                Icons.star_rounded,
                size: 15,
                color: DongwenColors.ratingAmber,
              ),
              const SizedBox(width: 4),
              Text(
                item.communityRating!.toStringAsFixed(1),
                style: const TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w700,
                  color: Colors.white,
                  shadows: [Shadow(color: Colors.black87, blurRadius: 8)],
                ),
              ),
            ],
          ),
        if (parts.isNotEmpty)
          Text(
            parts.join('  ·  '),
            style: const TextStyle(
              fontSize: 13.5,
              fontWeight: FontWeight.w500,
              color: Color(0xFFE6EBF5),
              shadows: [Shadow(color: Colors.black87, blurRadius: 8)],
            ),
          ),
        if (item.isRemux)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 7.5, vertical: 2),
            decoration: BoxDecoration(
              gradient: DongwenColors.remuxGradient,
              borderRadius: BorderRadius.circular(5),
            ),
            child: const Text(
              'REMUX',
              style: TextStyle(
                fontSize: 10,
                fontWeight: FontWeight.w900,
                color: Color(0xFF1A1205),
                letterSpacing: 0.6,
              ),
            ),
          ),
        if (item.videoTag.isNotEmpty)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 6.5, vertical: 2),
            decoration: BoxDecoration(
              color: Colors.black.withValues(alpha: 0.45),
              borderRadius: BorderRadius.circular(5),
              border: Border.all(
                color: Colors.white.withValues(alpha: 0.42),
                width: 0.8,
              ),
            ),
            child: Text(
              item.videoTag,
              style: const TextStyle(
                fontSize: 10,
                fontWeight: FontWeight.w700,
                color: Colors.white,
                letterSpacing: 0.4,
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildThumbStrip() {
    return Container(
      padding: const EdgeInsets.all(6),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.36),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: Colors.white.withValues(alpha: 0.12)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: List.generate(_slides.length, (i) {
          final s = _slides[i];
          final active = i == _idx;
          final thumb = s.backdropUrl ?? s.posterUrl;
          return Padding(
            padding: EdgeInsets.only(left: i == 0 ? 0 : 8),
            child: Tooltip(
              message: s.name,
              child: MouseRegion(
                cursor: SystemMouseCursors.click,
                child: GestureDetector(
                  onTap: () => _selectSlide(i),
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 220),
                    curve: Curves.easeOutCubic,
                    width: active ? 84 : 62,
                    height: active ? 48 : 36,
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(7),
                      border: Border.all(
                        color: active
                            ? Colors.white
                            : Colors.white.withValues(alpha: 0.2),
                        width: active ? 1.6 : 0.7,
                      ),
                    ),
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(5.8),
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          if (thumb != null && thumb.isNotEmpty)
                            CachedNetworkImage(
                              imageUrl: thumb,
                              httpHeaders: widget.imageHeaders,
                              fit: BoxFit.cover,
                              errorWidget: (_, __, ___) =>
                                  Container(color: DongwenColors.bgCardDark),
                            )
                          else
                            Container(color: DongwenColors.bgCardDark),
                          if (!active)
                            Container(
                              color: Colors.black.withValues(alpha: 0.4),
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );
        }),
      ),
    );
  }

  Widget _buildDotStrip() {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: List.generate(_slides.length, (i) {
        final active = i == _idx;
        return GestureDetector(
          onTap: () => _selectSlide(i),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 220),
            margin: const EdgeInsets.only(left: 6),
            width: active ? 22 : 6,
            height: 6,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(99),
              color: active ? Colors.white : Colors.white38,
            ),
          ),
        );
      }),
    );
  }
}
