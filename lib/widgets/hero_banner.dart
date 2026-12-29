import 'dart:ui';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../models/media_models.dart';
import '../theme/dongwen_theme.dart';
import 'cinema_motion.dart';
import 'cinema_spec_badges.dart';
import 'progressive_blur_hero.dart';

/// 2.0 旗舰影院级 120Hz 首屏主视觉舞台（Apple TV+ × Infuse 8 Pro）：
/// - 滚动视差景深（下滑 0.36x 视差上移、下拉弹性微放大）
/// - 电影级溶解切换（Cross-Fade）+ Ken Burns 缓推横移呼吸镜头
/// - ClearLogo / 元数据 / 规格徽标 / 流光主播放键 错峰弹性编排入场
/// - 实时进度充能指示胶囊（7.5s 平滑充能，悬停或拖拽自动暂停）+ 桌面端缩略图导播条与左右切换浮钮
class HeroBanner extends StatefulWidget {
  const HeroBanner({
    super.key,
    required this.items,
    required this.onPlay,
    required this.onDetail,
    this.imageHeaders = const {},
    this.scrollOffset,
  });

  final List<MediaItem> items;
  final void Function(MediaItem item) onPlay;
  final void Function(MediaItem item) onDetail;
  final Map<String, String> imageHeaders;
  final ValueListenable<double>? scrollOffset;

  /// 计算手机竖屏 Hero 舞台高度：紧贴标准 2:3 竖版海报比例（~1.46× 宽），同时限制不超屏幕 70%，
  /// 彻底消除把 16:9 横图硬拉进高竖框导致的 67% 严重裁切。
  static double computeMobilePortraitHeroHeight(Size size) {
    final maxByHeight = (size.height * 0.70).clamp(460.0, 640.0);
    return (size.width * 1.46).clamp(460.0, maxByHeight);
  }

  @override
  State<HeroBanner> createState() => _HeroBannerState();
}

class _HeroBannerState extends State<HeroBanner> with TickerProviderStateMixin {
  static const _slideDuration = Duration(milliseconds: 7500);

  late final PageController _pageCtrl;
  late final AnimationController _progressCtrl;
  int _idx = 0;
  bool _hovering = false;
  bool _dragging = false;

  List<MediaItem> get _slides => widget.items.take(6).toList();

  @override
  void initState() {
    super.initState();
    _pageCtrl = PageController();
    _progressCtrl = AnimationController(vsync: this, duration: _slideDuration)
      ..addStatusListener((status) {
        if (status == AnimationStatus.completed && mounted) {
          _advanceNext();
        }
      });
    if (_slides.length > 1) {
      _progressCtrl.forward(from: 0);
    }
  }

  @override
  void didUpdateWidget(covariant HeroBanner oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_idx >= _slides.length) _idx = 0;
    if (_slides.length > 1 && !_progressCtrl.isAnimating && !_hovering) {
      _progressCtrl.forward(from: 0);
    }
  }

  @override
  void dispose() {
    _progressCtrl.dispose();
    _pageCtrl.dispose();
    super.dispose();
  }

  void _advanceNext() {
    if (_slides.length <= 1 || _hovering || _dragging) return;
    final next = (_idx + 1) % _slides.length;
    _goTo(next);
  }

  void _goTo(int next) {
    if (_slides.isEmpty) return;
    final clamped = ((next % _slides.length) + _slides.length) % _slides.length;
    if (clamped == _idx) {
      _progressCtrl.forward(from: 0);
      return;
    }
    if (_pageCtrl.hasClients) {
      _pageCtrl.animateToPage(
        clamped,
        duration: const Duration(milliseconds: 620),
        curve: Curves.easeOutExpo,
      );
    } else {
      setState(() => _idx = clamped);
    }
    _progressCtrl.forward(from: 0);
  }

  void _pauseProgress() {
    _progressCtrl.stop();
  }

  void _resumeProgress() {
    if (_slides.length > 1 && !_hovering && !_dragging && mounted) {
      _progressCtrl.forward();
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_slides.isEmpty) return const SizedBox.shrink();
    final size = MediaQuery.sizeOf(context);
    final isWide = size.width >= 800;

    return isWide ? _buildDesktopStage(size) : _buildMobilePortraitStage(size);
  }

  Widget _wrapParallax({
    required double heroH,
    required Widget child,
  }) {
    final notifier = widget.scrollOffset;
    if (notifier == null) return child;
    return ValueListenableBuilder<double>(
      valueListenable: notifier,
      child: child,
      builder: (_, offset, c) {
        final overscroll = offset < 0 ? (-offset).clamp(0.0, 180.0) : 0.0;
        final scrollDown = offset > 0 ? offset.clamp(0.0, heroH) : 0.0;
        final scale = 1.0 + (overscroll / 900.0);
        final translateY = scrollDown * 0.34;
        return Transform.translate(
          offset: Offset(0, translateY),
          child: Transform.scale(
            scale: scale,
            alignment: Alignment.topCenter,
            child: c,
          ),
        );
      },
    );
  }

  Widget _buildMobilePortraitStage(Size size) {
    final heroH = HeroBanner.computeMobilePortraitHeroHeight(size);
    final activeItem = _slides[_idx.clamp(0, _slides.length - 1)];

    return SizedBox(
      height: heroH,
      width: double.infinity,
      child: ClipRect(
        child: Stack(
          fit: StackFit.expand,
          children: [
            // 1. 视差滑动电影海报舞台（手机竖屏优先高清 2:3 竖版海报；无竖版海报时柔焦背景 + 完整 16:9 居中展示）
            _wrapParallax(
              heroH: heroH,
              child: NotificationListener<ScrollNotification>(
                onNotification: (n) {
                  if (n is ScrollStartNotification) {
                    _dragging = true;
                    _pauseProgress();
                  } else if (n is ScrollEndNotification) {
                    _dragging = false;
                    _resumeProgress();
                  }
                  return false;
                },
                child: PageView.builder(
                  controller: _pageCtrl,
                  physics: const BouncingScrollPhysics(),
                  itemCount: _slides.length,
                  onPageChanged: (i) {
                    setState(() => _idx = i);
                    _progressCtrl.forward(from: 0);
                  },
                  itemBuilder: (_, i) {
                    final item = _slides[i];
                    return GestureDetector(
                      onTap: () => widget.onDetail(item),
                      child: _buildMobilePortraitArtwork(item, heroH),
                    );
                  },
                ),
              ),
            ),

            // 2. 顶栏状态栏柔和护眼暗幕
            IgnorePointer(
              child: Align(
                alignment: Alignment.topCenter,
                child: Container(
                  height: 112,
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [
                        Colors.black.withValues(alpha: 0.56),
                        Colors.transparent,
                      ],
                    ),
                  ),
                ),
              ),
            ),

            // 3. 底部影院级柔雾过渡（配合海报渐进模糊层，保留柔和色彩光晕融入午夜画布）
            IgnorePointer(
              child: Align(
                alignment: Alignment.bottomCenter,
                child: Container(
                  height: heroH * 0.56,
                  decoration: const BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [
                        Color(0x000A0F1E),
                        Color(0x520A0F1E),
                        Color(0xCA0A0F1E),
                        Color(0xFF0A0F1E),
                      ],
                      stops: [0.0, 0.40, 0.78, 1.0],
                    ),
                  ),
                ),
              ),
            ),

            // 4. 错峰弹性编排内容层（随轮播丝滑切换入场）
            Positioned(
              left: 22,
              right: 22,
              bottom: 24,
              child: AnimatedSwitcher(
                duration: const Duration(milliseconds: 520),
                switchInCurve: Curves.easeOutExpo,
                switchOutCurve: Curves.easeInCubic,
                transitionBuilder: (child, anim) {
                  final slide = Tween<Offset>(
                    begin: const Offset(0, 0.08),
                    end: Offset.zero,
                  ).animate(anim);
                  return FadeTransition(
                    opacity: anim,
                    child: SlideTransition(position: slide, child: child),
                  );
                },
                child: _buildHeroContentBlock(
                  activeItem,
                  centered: true,
                  isWide: false,
                ),
              ),
            ),

            // 5. 120Hz 实时进度充能指示胶囊
            if (_slides.length > 1)
              Positioned(
                left: 0,
                right: 0,
                bottom: 6,
                child: _buildProgressPills(centered: true),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildMobilePortraitArtwork(MediaItem item, double heroH) {
    final portraitUrl = item.portraitHeroUrl;
    final fallbackBackdrop = item.backdropUrl;
    if (portraitUrl == null || portraitUrl.isEmpty) {
      return Container(color: DongwenColors.bgElevatedDark);
    }
    if (!item.hasPortraitPoster) {
      return _buildMobileLandscapeFallback(portraitUrl, heroH);
    }
    return KenBurnsFrame(
      key: ValueKey('mob_kb_${item.id}'),
      maxScale: 1.028,
      panOffset: const Offset(0, -4),
      child: ProgressiveBlurHeroArtwork(
        blurSigma: 24.0,
        startFraction: 0.40,
        fullBlurFraction: 0.72,
        artwork: CachedNetworkImage(
          imageUrl: portraitUrl,
          httpHeaders: widget.imageHeaders,
          fit: BoxFit.cover,
          filterQuality: FilterQuality.medium,
          alignment: const Alignment(0, -0.35),
          placeholder: (_, __) => const CinemaShimmer(),
          errorWidget: (_, __, ___) {
            if (fallbackBackdrop != null &&
                fallbackBackdrop.isNotEmpty &&
                fallbackBackdrop != portraitUrl) {
              return _buildMobileLandscapeFallback(fallbackBackdrop, heroH);
            }
            return Container(color: DongwenColors.bgElevatedDark);
          },
        ),
      ),
    );
  }

  /// 无竖版海报（或仅有 16:9 横图）时的兜底舞台：柔焦氛围铺底 + 上部完整 16:9 剧照，杜绝 3 倍暴力横裁
  Widget _buildMobileLandscapeFallback(String url, double heroH) {
    return Stack(
      fit: StackFit.expand,
      children: [
        ImageFiltered(
          imageFilter: ImageFilter.blur(sigmaX: 26, sigmaY: 26),
          child: CachedNetworkImage(
            imageUrl: url,
            httpHeaders: widget.imageHeaders,
            fit: BoxFit.cover,
            errorWidget: (_, __, ___) =>
                Container(color: DongwenColors.bgElevatedDark),
          ),
        ),
        const ColoredBox(color: Color(0x6B0A0F1E)),
        Align(
          alignment: const Alignment(0, -0.32),
          child: AspectRatio(
            aspectRatio: 16 / 9,
            child: ShaderMask(
              shaderCallback: (rect) => const LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [
                  Colors.transparent,
                  Colors.white,
                  Colors.white,
                  Colors.transparent,
                ],
                stops: [0.0, 0.08, 0.86, 1.0],
              ).createShader(rect),
              blendMode: BlendMode.dstIn,
              child: CachedNetworkImage(
                imageUrl: url,
                httpHeaders: widget.imageHeaders,
                fit: BoxFit.cover,
                filterQuality: FilterQuality.medium,
                alignment: Alignment.center,
                placeholder: (_, __) => const CinemaShimmer(),
                errorWidget: (_, __, ___) =>
                    Container(color: DongwenColors.bgElevatedDark),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildDesktopStage(Size size) {
    final item = _slides[_idx.clamp(0, _slides.length - 1)];
    final heroH = (size.height * 0.72).clamp(510.0, 700.0);
    final imgUrl = item.landscapeHeroUrl;

    return MouseRegion(
      onEnter: (_) {
        setState(() => _hovering = true);
        _pauseProgress();
      },
      onExit: (_) {
        setState(() => _hovering = false);
        _resumeProgress();
      },
      child: SizedBox(
        height: heroH,
        width: double.infinity,
        child: ClipRect(
          child: Stack(
            fit: StackFit.expand,
            children: [
              // 1. 电影级溶解切换 + Ken Burns + 滚动视差背景
              _wrapParallax(
                heroH: heroH,
                child: AnimatedSwitcher(
                  duration: const Duration(milliseconds: 850),
                  switchInCurve: Curves.easeOutCubic,
                  switchOutCurve: Curves.easeInCubic,
                  child: imgUrl != null && imgUrl.isNotEmpty
                      ? SizedBox.expand(
                          key: ValueKey('desk_stage_${item.id}'),
                          child: KenBurnsFrame(
                            maxScale: 1.045,
                            panOffset: const Offset(10, -5),
                            child: ProgressiveBlurHeroArtwork(
                              blurSigma: 16.0,
                              startFraction: 0.62,
                              fullBlurFraction: 0.94,
                              artwork: CachedNetworkImage(
                                imageUrl: imgUrl,
                                httpHeaders: widget.imageHeaders,
                                fit: BoxFit.cover,
                                filterQuality: FilterQuality.medium,
                                alignment: const Alignment(0, -0.2),
                                placeholder: (_, __) => const CinemaShimmer(),
                                errorWidget: (_, __, ___) => Container(
                                  color: DongwenColors.bgElevatedDark,
                                ),
                              ),
                            ),
                          ),
                        )
                      : Container(
                          key: ValueKey('desk_empty_${item.id}'),
                          color: DongwenColors.bgElevatedDark,
                        ),
                ),
              ),

              // 2. 底部影院渐暗（丝滑融入午夜混合色磨砂画布）
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                height: heroH * 0.58,
                child: const IgnorePointer(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [
                          Color(0x000A0F1E),
                          Color(0x940A0F1E),
                          Color(0xE40A0F1E),
                          Color(0xFF0A0F1E),
                        ],
                        stops: [0.0, 0.48, 0.85, 1.0],
                      ),
                    ),
                  ),
                ),
              ),

              // 3. 左侧文字护眼暗角
              Positioned(
                left: 0,
                top: 0,
                bottom: 0,
                width: (size.width - 224) * 0.54,
                child: IgnorePointer(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.centerLeft,
                        end: Alignment.centerRight,
                        colors: [
                          Colors.black.withValues(alpha: 0.78),
                          Colors.black.withValues(alpha: 0.34),
                          Colors.transparent,
                        ],
                        stops: const [0.0, 0.56, 1.0],
                      ),
                    ),
                  ),
                ),
              ),

              // 4. 左侧错峰入场 ClearLogo / 规格徽标 / 流光按钮
              Positioned(
                left: 40,
                right: (size.width - 224) * 0.36,
                bottom: 42,
                child: AnimatedSwitcher(
                  duration: const Duration(milliseconds: 520),
                  switchInCurve: Curves.easeOutExpo,
                  switchOutCurve: Curves.easeInCubic,
                  layoutBuilder: (currentChild, previousChildren) => Stack(
                    alignment: Alignment.bottomLeft,
                    children: [
                      ...previousChildren,
                      if (currentChild != null) currentChild,
                    ],
                  ),
                  transitionBuilder: (child, anim) {
                    final slide = Tween<Offset>(
                      begin: const Offset(0, 0.08),
                      end: Offset.zero,
                    ).animate(anim);
                    return FadeTransition(
                      opacity: anim,
                      child: SlideTransition(position: slide, child: child),
                    );
                  },
                  child: _buildHeroContentBlock(
                    item,
                    centered: false,
                    isWide: true,
                  ),
                ),
              ),

              // 5. 右下角：桌面端电影缩略图导播条 + 充能进度胶囊
              if (_slides.length > 1)
                Positioned(
                  right: 38,
                  bottom: 36,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: List.generate(_slides.length, (i) {
                          final s = _slides[i];
                          final active = i == _idx;
                          final thumb = s.backdropUrl ?? s.posterUrl;
                          return MouseRegion(
                            cursor: SystemMouseCursors.click,
                            child: GestureDetector(
                              onTap: () => _goTo(i),
                              child: AnimatedContainer(
                                duration: const Duration(milliseconds: 280),
                                curve: Curves.easeOutCubic,
                                margin: const EdgeInsets.only(left: 8),
                                width: active ? 76 : 54,
                                height: active ? 44 : 34,
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(8),
                                  border: Border.all(
                                    color: active
                                        ? Colors.white
                                        : Colors.white.withValues(alpha: 0.22),
                                    width: active ? 1.8 : 0.8,
                                  ),
                                  boxShadow: active
                                      ? [
                                          BoxShadow(
                                            color: Colors.black
                                                .withValues(alpha: 0.6),
                                            blurRadius: 14,
                                            offset: const Offset(0, 4),
                                          ),
                                        ]
                                      : null,
                                ),
                                child: ClipRRect(
                                  borderRadius: BorderRadius.circular(6.5),
                                  child: Stack(
                                    fit: StackFit.expand,
                                    children: [
                                      if (thumb != null && thumb.isNotEmpty)
                                        CachedNetworkImage(
                                          imageUrl: thumb,
                                          httpHeaders: widget.imageHeaders,
                                          fit: BoxFit.cover,
                                        )
                                      else
                                        Container(
                                          color: DongwenColors.bgElevatedDark,
                                        ),
                                      AnimatedContainer(
                                        duration:
                                            const Duration(milliseconds: 250),
                                        color: active
                                            ? Colors.transparent
                                            : Colors.black
                                                .withValues(alpha: 0.42),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          );
                        }),
                      ),
                      const SizedBox(height: 12),
                      _buildProgressPills(centered: false),
                    ],
                  ),
                ),

              // 6. 桌面端悬停左右玻璃切换浮钮
              if (_slides.length > 1) ...[
                Positioned(
                  left: 14,
                  top: 0,
                  bottom: 0,
                  child: Center(
                    child: AnimatedOpacity(
                      duration: const Duration(milliseconds: 200),
                      opacity: _hovering ? 1.0 : 0.0,
                      child: IgnorePointer(
                        ignoring: !_hovering,
                        child: _heroNavBtn(
                          CupertinoIcons.chevron_left,
                          () => _goTo(_idx - 1),
                        ),
                      ),
                    ),
                  ),
                ),
                Positioned(
                  right: 14,
                  top: 0,
                  bottom: 0,
                  child: Center(
                    child: AnimatedOpacity(
                      duration: const Duration(milliseconds: 200),
                      opacity: _hovering ? 1.0 : 0.0,
                      child: IgnorePointer(
                        ignoring: !_hovering,
                        child: _heroNavBtn(
                          CupertinoIcons.chevron_right,
                          () => _goTo(_idx + 1),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _heroNavBtn(IconData icon, VoidCallback onTap) {
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: CinemaPressScale(
        onTap: onTap,
        pressedScale: 0.9,
        child: ClipOval(
          child: BackdropFilter(
            filter: ImageFilter.blur(sigmaX: 16, sigmaY: 16),
            child: Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                color: Colors.black.withValues(alpha: 0.42),
                shape: BoxShape.circle,
                border: Border.all(
                  color: Colors.white.withValues(alpha: 0.22),
                  width: 0.8,
                ),
              ),
              alignment: Alignment.center,
              child: Icon(icon, color: Colors.white, size: 18),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildHeroContentBlock(
    MediaItem item, {
    required bool centered,
    required bool isWide,
  }) {
    final primarySource =
        item.mediaSources.isNotEmpty ? item.mediaSources.first : null;

    return Column(
      key: ValueKey('hero_content_${item.id}'),
      crossAxisAlignment:
          centered ? CrossAxisAlignment.center : CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        _buildTitleOrLogo(item, centered: centered, isWide: isWide),
        const SizedBox(height: 11),
        _buildMetaLine(item, centered: centered),
        const SizedBox(height: 9),
        CinemaSpecBadges(
          source: primarySource,
          isRemux: item.isRemux,
          onDark: true,
          centered: centered,
          showBitrate: false,
        ),
        if (isWide && (item.tagline.isNotEmpty || item.overview.isNotEmpty)) ...[
          const SizedBox(height: 11),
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
                shadows: [Shadow(color: Colors.black87, blurRadius: 10)],
              ),
            ),
          ),
        ],
        SizedBox(height: isWide ? 18 : 16),
        Row(
          mainAxisAlignment:
              centered ? MainAxisAlignment.center : MainAxisAlignment.start,
          children: [
            CinemaPressScale(
              onTap: () => widget.onPlay(item),
              child: CinemaSheenEffect(
                borderRadius: BorderRadius.circular(isWide ? 11 : 13),
                child: Container(
                  height: isWide ? 43 : 46,
                  padding: EdgeInsets.symmetric(horizontal: isWide ? 26 : 30),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(isWide ? 11 : 13),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.white.withValues(alpha: 0.2),
                        blurRadius: 18,
                        offset: const Offset(0, 4),
                      ),
                    ],
                  ),
                  alignment: Alignment.center,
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
                        item.type == MediaItemType.series ? '开始追剧' : '立即播放',
                        style: TextStyle(
                          color: Colors.black,
                          fontSize: isWide ? 14.5 : 15,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            const SizedBox(width: 11),
            CinemaPressScale(
              onTap: () => widget.onDetail(item),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(isWide ? 11 : 13),
                child: BackdropFilter(
                  filter: ImageFilter.blur(sigmaX: 16, sigmaY: 16),
                  child: Container(
                    height: isWide ? 43 : 46,
                    padding: EdgeInsets.symmetric(
                      horizontal: isWide ? 20 : 15,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.white.withValues(alpha: 0.16),
                      borderRadius: BorderRadius.circular(isWide ? 11 : 13),
                      border: Border.all(
                        color: Colors.white.withValues(alpha: 0.25),
                        width: 0.7,
                      ),
                    ),
                    alignment: Alignment.center,
                    child: isWide
                        ? const Text(
                            '更多信息',
                            style: TextStyle(
                              color: Colors.white,
                              fontSize: 14,
                              fontWeight: FontWeight.w600,
                            ),
                          )
                        : const Icon(
                            CupertinoIcons.info,
                            size: 19,
                            color: Colors.white,
                          ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildProgressPills({required bool centered}) {
    return AnimatedBuilder(
      animation: _progressCtrl,
      builder: (_, __) {
        return Row(
          mainAxisAlignment:
              centered ? MainAxisAlignment.center : MainAxisAlignment.end,
          mainAxisSize: MainAxisSize.min,
          children: List.generate(_slides.length, (i) {
            final active = i == _idx;
            return GestureDetector(
              onTap: () => _goTo(i),
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 280),
                curve: Curves.easeOutCubic,
                margin: const EdgeInsets.symmetric(horizontal: 3.5),
                width: active ? 28 : 6,
                height: 5.5,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(99),
                  color: Colors.white.withValues(alpha: active ? 0.28 : 0.34),
                ),
                child: active
                    ? Align(
                        alignment: Alignment.centerLeft,
                        child: FractionallySizedBox(
                          widthFactor: _progressCtrl.value.clamp(0.08, 1.0),
                          child: Container(
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(99),
                              color: Colors.white,
                              boxShadow: [
                                BoxShadow(
                                  color: Colors.white.withValues(alpha: 0.55),
                                  blurRadius: 6,
                                ),
                              ],
                            ),
                          ),
                        ),
                      )
                    : null,
              ),
            );
          }),
        );
      },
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
        fontSize: isWide ? 42 : 29,
        fontWeight: FontWeight.w800,
        height: 1.12,
        letterSpacing: -0.8,
        color: Colors.white,
        shadows: const [Shadow(color: Colors.black87, blurRadius: 22)],
      ),
    );

    if (item.logoUrl == null || item.logoUrl!.isEmpty) {
      return fallbackTitle;
    }

    return ConstrainedBox(
      constraints: BoxConstraints(
        maxWidth: isWide ? 380 : 260,
        maxHeight: isWide ? 100 : 78,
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
                size: 13.5,
                color: DongwenColors.ratingAmber,
              ),
              const SizedBox(width: 4),
              Text(
                item.communityRating!.toStringAsFixed(1),
                style: const TextStyle(
                  fontSize: 13.5,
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
      ],
    );
  }
}
