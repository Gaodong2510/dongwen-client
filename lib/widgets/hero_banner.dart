import 'dart:async';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import '../models/media_models.dart';
import '../theme/dongwen_theme.dart';

/// Apple TV+ × Infuse 8 双形态主视觉舞台：
/// - 手机端（< 800px）：Apple TV iOS 招牌「全出血竖版大海报 PageView」+ 底部居中 ClearLogo + 单主按钮 + 左右手势切卡
/// - 桌面端（>= 800px）：Infuse macOS / Apple TV 16:9 满幅剧照舞台 + 左下排印 + 极简指示点（无冗余大框遮挡画面）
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
  final PageController _pageCtrl = PageController();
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
    _pageCtrl.dispose();
    super.dispose();
  }

  void _startTimer() {
    _timer?.cancel();
    _timer = Timer.periodic(const Duration(seconds: 7), (_) {
      if (!mounted || _hovering || _slides.length <= 1) return;
      final next = (_idx + 1) % _slides.length;
      if (_pageCtrl.hasClients) {
        _pageCtrl.animateToPage(
          next,
          duration: const Duration(milliseconds: 520),
          curve: Curves.easeOutCubic,
        );
      } else {
        setState(() => _idx = next);
      }
    });
  }

  void _goTo(int next) {
    if (next == _idx || next >= _slides.length) return;
    if (_pageCtrl.hasClients) {
      _pageCtrl.animateToPage(
        next,
        duration: const Duration(milliseconds: 420),
        curve: Curves.easeOutCubic,
      );
    } else {
      setState(() => _idx = next);
    }
    _startTimer();
  }

  @override
  Widget build(BuildContext context) {
    if (_slides.isEmpty) return const SizedBox.shrink();
    final size = MediaQuery.sizeOf(context);
    final isWide = size.width >= 800;

    return isWide ? _buildDesktopStage(size) : _buildMobilePortraitStage(size);
  }

  /// 手机端：Apple TV iOS 招牌全出血无字剧照舞台（支持手势左右丝滑切换，杜绝海报烘焙字与 ClearLogo 重影）
  Widget _buildMobilePortraitStage(Size size) {
    final heroH = (size.height * 0.58).clamp(430.0, 540.0);
    final bg = Theme.of(context).scaffoldBackgroundColor;

    return SizedBox(
      height: heroH,
      width: double.infinity,
      child: Stack(
        fit: StackFit.expand,
        children: [
          PageView.builder(
            controller: _pageCtrl,
            physics: const BouncingScrollPhysics(),
            itemCount: _slides.length,
            onPageChanged: (i) {
              setState(() => _idx = i);
              _startTimer();
            },
            itemBuilder: (_, i) {
              final item = _slides[i];
              // 优先使用无烘焙文字的干净电影剧照（Backdrop），避免海报印刷字与 ClearLogo 重影
              final imgUrl = item.backdropUrl ?? item.posterUrl;
              return GestureDetector(
                onTap: () => widget.onDetail(item),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    if (imgUrl != null && imgUrl.isNotEmpty)
                      CachedNetworkImage(
                        imageUrl: imgUrl,
                        httpHeaders: widget.imageHeaders,
                        fit: BoxFit.cover,
                        alignment: const Alignment(0, -0.25),
                        placeholder: (_, __) => const CinemaShimmer(),
                        errorWidget: (_, __, ___) =>
                            Container(color: DongwenColors.bgElevatedDark),
                      )
                    else
                      Container(color: DongwenColors.bgElevatedDark),
                    // 顶部状态栏极淡保护
                    Positioned(
                      top: 0,
                      left: 0,
                      right: 0,
                      height: 110,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.topCenter,
                            end: Alignment.bottomCenter,
                            colors: [
                              Colors.black.withValues(alpha: 0.55),
                              Colors.transparent,
                            ],
                          ),
                        ),
                      ),
                    ),
                    // 底部电影黑渐隐（从下往上 52%）
                    Positioned(
                      left: 0,
                      right: 0,
                      bottom: 0,
                      height: heroH * 0.54,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.topCenter,
                            end: Alignment.bottomCenter,
                            colors: [
                              bg.withValues(alpha: 0.0),
                              bg.withValues(alpha: 0.72),
                              bg,
                            ],
                            stops: const [0.0, 0.62, 1.0],
                          ),
                        ),
                      ),
                    ),
                    // 居中电影排印（ClearLogo + 点分元数据 + 纯白主按钮）
                    Positioned(
                      left: 24,
                      right: 24,
                      bottom: 34,
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          _buildTitleOrLogo(item, centered: true, isWide: false),
                          const SizedBox(height: 10),
                          _buildMetaLine(item, centered: true),
                          const SizedBox(height: 18),
                          Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              SizedBox(
                                height: 44,
                                child: CupertinoButton(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 28,
                                  ),
                                  borderRadius: BorderRadius.circular(11),
                                  color: Colors.white,
                                  onPressed: () => widget.onPlay(item),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      const Icon(
                                        CupertinoIcons.play_fill,
                                        size: 16,
                                        color: Colors.black,
                                      ),
                                      const SizedBox(width: 7),
                                      Text(
                                        item.type == MediaItemType.series
                                            ? '开始追剧'
                                            : '立即播放',
                                        style: const TextStyle(
                                          color: Colors.black,
                                          fontSize: 15,
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                              const SizedBox(width: 10),
                              SizedBox(
                                height: 44,
                                width: 44,
                                child: CupertinoButton(
                                  padding: EdgeInsets.zero,
                                  borderRadius: BorderRadius.circular(11),
                                  color: const Color(0x881C1C1E),
                                  onPressed: () => widget.onDetail(item),
                                  child: const Icon(
                                    CupertinoIcons.info,
                                    size: 19,
                                    color: Colors.white,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              );
            },
          ),
          if (_slides.length > 1)
            Positioned(
              left: 0,
              right: 0,
              bottom: 10,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: List.generate(_slides.length, (i) {
                  final active = i == _idx;
                  return AnimatedContainer(
                    duration: const Duration(milliseconds: 220),
                    margin: const EdgeInsets.symmetric(horizontal: 3),
                    width: active ? 16 : 5,
                    height: 5,
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(99),
                      color: active ? Colors.white : Colors.white30,
                    ),
                  );
                }),
              ),
            ),
        ],
      ),
    );
  }

  /// 桌面端：Infuse 8 macOS / Apple TV 16:9 满幅影院舞台（无网页感大黑框）
  Widget _buildDesktopStage(Size size) {
    final item = _slides[_idx.clamp(0, _slides.length - 1)];
    final heroH = (size.height * 0.60).clamp(430.0, 600.0);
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
            if (imgUrl != null && imgUrl.isNotEmpty)
              Positioned.fill(
                child: CachedNetworkImage(
                  key: ValueKey('desk_bg_${item.id}'),
                  imageUrl: imgUrl,
                  httpHeaders: widget.imageHeaders,
                  fit: BoxFit.cover,
                  alignment: const Alignment(0, -0.2),
                  placeholder: (_, __) => const CinemaShimmer(),
                  errorWidget: (_, __, ___) =>
                      Container(color: DongwenColors.bgElevatedDark),
                ),
              )
            else
              Positioned.fill(
                child: Container(color: DongwenColors.bgElevatedDark),
              ),

            // 底部丝滑融入纯黑画布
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
                      stops: const [0.0, 0.64, 1.0],
                    ),
                  ),
                ),
              ),
            ),

            // 左侧通高柔和阅读暗角
            Positioned(
              left: 0,
              top: 0,
              bottom: 0,
              width: (size.width - 224) * 0.48,
              child: IgnorePointer(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.centerLeft,
                      end: Alignment.centerRight,
                      colors: [
                        bg.withValues(alpha: 0.65),
                        bg.withValues(alpha: 0.22),
                        bg.withValues(alpha: 0.0),
                      ],
                      stops: const [0.0, 0.55, 1.0],
                    ),
                  ),
                ),
              ),
            ),

            // 左下角 Apple TV 极简排印区
            Positioned(
              left: 40,
              right: (size.width - 224) * 0.36,
              bottom: 34,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  _buildTitleOrLogo(item, centered: false, isWide: true),
                  const SizedBox(height: 12),
                  _buildMetaLine(item, centered: false),
                  if (item.tagline.isNotEmpty || item.overview.isNotEmpty) ...[
                    const SizedBox(height: 10),
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 500),
                      child: Text(
                        item.tagline.isNotEmpty ? item.tagline : item.overview,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 13.5,
                          height: 1.55,
                          color: Color(0xFFDCE1EB),
                          shadows: [
                            Shadow(color: Colors.black87, blurRadius: 10),
                          ],
                        ),
                      ),
                    ),
                  ],
                  const SizedBox(height: 18),
                  Row(
                    children: [
                      SizedBox(
                        height: 42,
                        child: CupertinoButton(
                          padding: const EdgeInsets.symmetric(horizontal: 24),
                          borderRadius: BorderRadius.circular(10),
                          color: Colors.white,
                          onPressed: () => widget.onPlay(item),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Icon(
                                CupertinoIcons.play_fill,
                                size: 15,
                                color: Colors.black,
                              ),
                              const SizedBox(width: 7),
                              Text(
                                item.type == MediaItemType.series
                                    ? '开始追剧'
                                    : '播放',
                                style: const TextStyle(
                                  color: Colors.black,
                                  fontSize: 14.5,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      SizedBox(
                        height: 42,
                        child: CupertinoButton(
                          padding: const EdgeInsets.symmetric(horizontal: 20),
                          borderRadius: BorderRadius.circular(10),
                          color: const Color(0x99242428),
                          onPressed: () => widget.onDetail(item),
                          child: const Text(
                            '更多信息',
                            style: TextStyle(
                              color: Colors.white,
                              fontSize: 14,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),

            // 右下角极简指示点 + 左右微切换（绝不堆砌笨重黑框）
            if (_slides.length > 1)
              Positioned(
                right: 40,
                bottom: 38,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: List.generate(_slides.length, (i) {
                    final active = i == _idx;
                    return MouseRegion(
                      cursor: SystemMouseCursors.click,
                      child: GestureDetector(
                        onTap: () => _goTo(i),
                        child: AnimatedContainer(
                          duration: const Duration(milliseconds: 220),
                          margin: const EdgeInsets.only(left: 7),
                          width: active ? 22 : 7,
                          height: 7,
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(99),
                            color: active
                                ? Colors.white
                                : Colors.white.withValues(alpha: 0.35),
                          ),
                        ),
                      ),
                    );
                  }),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildTitleOrLogo(
    MediaItem item, {
    required bool centered,
    required bool isWide,
  }) {
    final fallbackTitle = Text(
      item.name,
      maxLines: 2,
      textAlign: centered ? TextAlign.center : TextAlign.left,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        fontSize: isWide ? 40 : 28,
        fontWeight: FontWeight.w800,
        height: 1.12,
        letterSpacing: -0.8,
        color: Colors.white,
        shadows: const [Shadow(color: Colors.black87, blurRadius: 20)],
      ),
    );

    if (item.logoUrl == null || item.logoUrl!.isEmpty) {
      return fallbackTitle;
    }

    return ConstrainedBox(
      constraints: BoxConstraints(
        maxWidth: isWide ? 360 : 250,
        maxHeight: isWide ? 96 : 74,
      ),
      child: CachedNetworkImage(
        imageUrl: item.logoUrl!,
        httpHeaders: widget.imageHeaders,
        fit: BoxFit.contain,
        alignment: centered ? Alignment.bottomCenter : Alignment.bottomLeft,
        placeholder: (_, __) => fallbackTitle,
        errorWidget: (_, __, ___) => fallbackTitle,
      ),
    );
  }

  Widget _buildMetaLine(MediaItem item, {required bool centered}) {
    final parts = <String>[
      if (item.year != null) '${item.year}',
      if (item.genres.isNotEmpty) item.genres.take(2).join(' · '),
      if (item.runtimeText.isNotEmpty) item.runtimeText,
    ];

    return Wrap(
      alignment: centered ? WrapAlignment.center : WrapAlignment.start,
      spacing: 8,
      runSpacing: 6,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        if (item.communityRating != null && item.communityRating! > 0)
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(
                CupertinoIcons.star_fill,
                size: 13,
                color: DongwenColors.ratingAmber,
              ),
              const SizedBox(width: 4),
              Text(
                item.communityRating!.toStringAsFixed(1),
                style: const TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  color: Colors.white,
                ),
              ),
            ],
          ),
        if (parts.isNotEmpty)
          Text(
            parts.join(' · '),
            style: const TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w500,
              color: Color(0xFFDCE1EB),
            ),
          ),
        if (item.isRemux) const AppleSpecGlyph(text: 'REMUX', gold: true),
        if (item.videoTag.isNotEmpty)
          AppleSpecGlyph(text: item.videoTag.split(' ').first),
      ],
    );
  }
}
