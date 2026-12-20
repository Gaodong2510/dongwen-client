import 'dart:ui';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../models/media_models.dart';
import '../providers/app_state.dart';
import '../theme/dongwen_theme.dart';
import '../widgets/cinema_motion.dart';
import '../widgets/cinema_rail.dart';
import '../widgets/cinema_spec_badges.dart';
import '../widgets/poster_card.dart';
import 'player_screen.dart';

/// 重构版 Apple TV+ / Infuse 8 电影详情页：
/// - 高画幅全出血海报/剧照舞台（支持滚动视差 + 下拉弹性放大 + 上滑浮现毛玻璃顶栏）
/// - 定制 4K UHD / 杜比视界 / HDR / REMUX 原盘 / Atmos / 码率 图形徽标组
/// - 简介默认精简 3 行可丝滑展开/收起，彻底释放首屏空间
/// - 独立「片源版本与码率」选择条 + 完整深浅双模式适配
/// - 底部新增「更多类似影片」横排智能推荐导航
class DetailScreen extends StatefulWidget {
  const DetailScreen({
    super.key,
    required this.appState,
    required this.item,
  });

  final AppState appState;
  final MediaItem item;

  @override
  State<DetailScreen> createState() => _DetailScreenState();
}

class _DetailScreenState extends State<DetailScreen> {
  final _scrollCtrl = ScrollController();
  double _scrollOffset = 0;

  late MediaItem _item;
  bool _loading = true;
  bool _isFavorite = false;
  bool _overviewExpanded = false;

  int _selectedSourceIdx = 0;
  List<MediaItem> _seasons = [];
  String? _selectedSeasonId;
  List<MediaItem> _episodes = [];
  bool _loadingEpisodes = false;

  List<MediaItem> _similarItems = [];

  @override
  void initState() {
    super.initState();
    _item = widget.item;
    _isFavorite = widget.item.isFavorite;
    _scrollCtrl.addListener(_onScroll);
    _loadDetail();
  }

  @override
  void dispose() {
    _scrollCtrl.removeListener(_onScroll);
    _scrollCtrl.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (!mounted) return;
    setState(() => _scrollOffset = _scrollCtrl.offset);
  }

  Future<void> _loadDetail() async {
    final adapter = widget.appState.adapter;
    if (adapter == null) return;
    try {
      final full = await adapter.getItemDetail(_item.id);
      if (!mounted) return;
      setState(() {
        _item = full;
        _isFavorite = full.isFavorite;
        _loading = false;
      });
      // 并行加载剧集与类似影片推荐
      _loadSimilar(full);
      if (full.type == MediaItemType.series) {
        await _loadSeasons(full.id);
      }
    } catch (_) {
      if (mounted) setState(() => _loading = false);
      _loadSimilar(_item);
    }
  }

  Future<void> _loadSimilar(MediaItem target) async {
    final adapter = widget.appState.adapter;
    if (adapter == null) return;
    try {
      final list = await adapter.getSimilarItems(target, limit: 12);
      if (mounted && list.isNotEmpty) {
        setState(() => _similarItems = list);
      }
    } catch (_) {}
  }

  Future<void> _loadSeasons(String seriesId) async {
    final adapter = widget.appState.adapter;
    if (adapter == null) return;
    setState(() => _loadingEpisodes = true);
    try {
      final seasons = await adapter.getSeasons(seriesId);
      if (!mounted) return;
      setState(() => _seasons = seasons);
      if (seasons.isNotEmpty) {
        await _selectSeason(seasons.first.id);
      } else {
        final eps = await adapter.getEpisodes(seriesId);
        if (mounted) {
          setState(() {
            _episodes = eps;
            _loadingEpisodes = false;
          });
        }
      }
    } catch (_) {
      if (mounted) setState(() => _loadingEpisodes = false);
    }
  }

  Future<void> _selectSeason(String seasonId) async {
    final adapter = widget.appState.adapter;
    if (adapter == null) return;
    setState(() {
      _selectedSeasonId = seasonId;
      _loadingEpisodes = true;
    });
    try {
      final eps = await adapter.getEpisodes(_item.id, seasonId: seasonId);
      if (!mounted) return;
      setState(() {
        _episodes = eps;
        _loadingEpisodes = false;
      });
    } catch (_) {
      if (mounted) setState(() => _loadingEpisodes = false);
    }
  }

  Future<void> _toggleFav() async {
    final adapter = widget.appState.adapter;
    if (adapter == null) return;
    final next = !_isFavorite;
    setState(() => _isFavorite = next);
    try {
      await adapter.setFavorite(_item.id, next);
    } catch (_) {
      if (mounted) setState(() => _isFavorite = !next);
    }
  }

  void _startPlay(MediaItem target, {String? mediaSourceId}) {
    Navigator.of(context).push(
      CinemaPageRoute<void>(
        builder: (_) => PlayerScreen(
          appState: widget.appState,
          item: target,
          initialMediaSourceId: mediaSourceId,
          playlist: _item.type == MediaItemType.series ? _episodes : null,
        ),
      ),
    );
  }

  void _openSimilar(MediaItem target) {
    Navigator.of(context).push(
      CinemaPageRoute<void>(
        builder: (_) => DetailScreen(
          appState: widget.appState,
          item: target,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final dw = context.dw;
    final headers =
        widget.appState.adapter?.imageHeaders ?? const <String, String>{};
    final size = MediaQuery.sizeOf(context);
    final isWide = size.width >= 800;
    final hPad = isWide ? 48.0 : 20.0;

    // 更大更有张力的影院画幅（桌面 16:9 剧照，手机 66% 屏幕大画幅）
    final artwork = isWide
        ? (_item.backdropUrl ?? _item.posterUrl)
        : (_item.backdropUrl ?? _item.posterUrl);
    final heroH = (size.height * (isWide ? 0.65 : 0.66)).clamp(480.0, 680.0);

    final sources = _item.mediaSources;
    final currentSource = sources.isNotEmpty
        ? sources[_selectedSourceIdx.clamp(0, sources.length - 1)]
        : null;

    // 视差偏移与下拉弹性放大
    final parallaxY = _scrollOffset > 0 ? (_scrollOffset * 0.34) : 0.0;
    final pullScale = _scrollOffset < 0
        ? (1.0 + (-_scrollOffset / 360.0)).clamp(1.0, 1.24)
        : 1.0;
    final stickyBarOpacity =
        ((_scrollOffset - heroH * 0.52) / 110.0).clamp(0.0, 1.0);

    return Scaffold(
      backgroundColor: dw.canvas,
      body: Stack(
        children: [
          CustomScrollView(
            controller: _scrollCtrl,
            physics: const BouncingScrollPhysics(
              parent: AlwaysScrollableScrollPhysics(),
            ),
            slivers: [
              // 1. 高画幅视差电影主舞台（浅色模式下同样保持深色影院护字暗幕，杜绝白底吞字）
              SliverToBoxAdapter(
                child: SizedBox(
                  height: heroH,
                  child: ClipRect(
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        Transform.translate(
                          offset: Offset(0, parallaxY),
                          child: Transform.scale(
                            scale: pullScale,
                            alignment: Alignment.topCenter,
                            child: artwork != null && artwork.isNotEmpty
                                ? CachedNetworkImage(
                                    imageUrl: artwork,
                                    httpHeaders: headers,
                                    fit: BoxFit.cover,
                                    alignment: const Alignment(0, -0.2),
                                    placeholder: (_, __) =>
                                        const CinemaShimmer(),
                                    errorWidget: (_, __, ___) => Container(
                                      color: DongwenColors.bgElevatedDark,
                                    ),
                                  )
                                : Container(
                                    color: DongwenColors.bgElevatedDark,
                                  ),
                          ),
                        ),

                        // 顶部状态栏轻微护字压暗
                        Positioned(
                          top: 0,
                          left: 0,
                          right: 0,
                          height: 110,
                          child: IgnorePointer(
                            child: DecoratedBox(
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

                        // 底部始终采用电影级深色暗幕，确保 ClearLogo / 评分 / 杜比4K徽标 / 按钮在深浅双模式下都对比度拉满
                        Positioned(
                          left: 0,
                          right: 0,
                          bottom: 0,
                          height: heroH * 0.66,
                          child: IgnorePointer(
                            child: DecoratedBox(
                              decoration: BoxDecoration(
                                gradient: LinearGradient(
                                  begin: Alignment.topCenter,
                                  end: Alignment.bottomCenter,
                                  colors: dw.isDark
                                      ? const [
                                          Color(0x00000000),
                                          Color(0xA6000000),
                                          Color(0xF0000000),
                                          Color(0xFF000000),
                                        ]
                                      : const [
                                          Color(0x00000000),
                                          Color(0x880B0D12),
                                          Color(0xD80B0D12),
                                          Color(0xEA0B0D12),
                                        ],
                                  stops: const [0.0, 0.45, 0.84, 1.0],
                                ),
                              ),
                            ),
                          ),
                        ),

                        if (isWide)
                          Positioned(
                            left: 0,
                            top: 0,
                            bottom: 0,
                            width: size.width * 0.48,
                            child: IgnorePointer(
                              child: DecoratedBox(
                                decoration: BoxDecoration(
                                  gradient: LinearGradient(
                                    begin: Alignment.centerLeft,
                                    end: Alignment.centerRight,
                                    colors: [
                                      Colors.black.withValues(alpha: 0.7),
                                      Colors.black.withValues(alpha: 0.24),
                                      Colors.transparent,
                                    ],
                                    stops: const [0.0, 0.55, 1.0],
                                  ),
                                ),
                              ),
                            ),
                          ),

                        // 舞台排印内容（带优雅错峰浮现动效）
                        Positioned(
                          left: hPad,
                          right: isWide ? size.width * 0.34 : hPad,
                          bottom: 26,
                          child: StaggeredEntrance(
                            duration: const Duration(milliseconds: 420),
                            offsetY: 18,
                            child: Column(
                              crossAxisAlignment: isWide
                                  ? CrossAxisAlignment.start
                                  : CrossAxisAlignment.center,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                _buildTitleOrLogo(headers, isWide),
                                const SizedBox(height: 11),
                                _buildMetaLine(centered: !isWide),
                                const SizedBox(height: 10),
                                // 杜比视界 / 4K UHD / REMUX 原盘 / HDR / Atmos / 码率 定制图形徽标组
                                CinemaSpecBadges(
                                  source: currentSource,
                                  isRemux: _item.isRemux,
                                  onDark: true,
                                  centered: !isWide,
                                ),
                                const SizedBox(height: 18),
                                _buildActionRow(currentSource, isWide),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),

              // 2. 片源版本与码率选择区 + 精简可折叠简介 + 规格卡
              SliverToBoxAdapter(
                child: Padding(
                  padding: EdgeInsets.fromLTRB(hPad, 20, hPad, 22),
                  child: StaggeredEntrance(
                    delay: const Duration(milliseconds: 90),
                    child: isWide
                        ? Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Expanded(
                                flex: 13,
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    if (sources.isNotEmpty) ...[
                                      _buildVersionBitrateSection(
                                        sources,
                                        dw,
                                      ),
                                      const SizedBox(height: 20),
                                    ],
                                    _buildCollapsibleOverview(dw),
                                  ],
                                ),
                              ),
                              const SizedBox(width: 36),
                              Expanded(
                                flex: 7,
                                child: _buildFactsCard(currentSource, dw),
                              ),
                            ],
                          )
                        : Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              if (sources.isNotEmpty) ...[
                                _buildVersionBitrateSection(sources, dw),
                                const SizedBox(height: 18),
                              ],
                              _buildCollapsibleOverview(dw),
                              const SizedBox(height: 18),
                              _buildFactsCard(currentSource, dw),
                            ],
                          ),
                  ),
                ),
              ),

              // 3. 剧集分季选集区
              if (_item.type == MediaItemType.series)
                SliverToBoxAdapter(
                  child: Padding(
                    padding: EdgeInsets.fromLTRB(hPad, 2, hPad, 24),
                    child: _buildSeriesSection(headers, isWide, dw),
                  ),
                ),

              // 4. 演职员表
              if (_item.people.isNotEmpty)
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.only(bottom: 24),
                    child: StaggeredEntrance(
                      delay: const Duration(milliseconds: 150),
                      child: CinemaRail(
                        title: '演职员',
                        horizontalPadding: hPad,
                        height: 138,
                        spacing: 16,
                        itemCount: _item.people.length,
                        itemBuilder: (_, i) =>
                            _buildPersonCard(_item.people[i], headers, dw),
                      ),
                    ),
                  ),
                ),

              // 5. 更多类似影片推荐导航
              if (_similarItems.isNotEmpty)
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.only(bottom: 28),
                    child: StaggeredEntrance(
                      delay: const Duration(milliseconds: 210),
                      child: CinemaRail(
                        title: '更多类似影片',
                        horizontalPadding: hPad,
                        height: (isWide ? 152.0 : 120.0) * 1.5 + 38,
                        spacing: 14,
                        itemCount: _similarItems.length,
                        itemBuilder: (_, i) => PosterCard(
                          item: _similarItems[i],
                          width: isWide ? 152.0 : 120.0,
                          imageHeaders: headers,
                          onTap: () => _openSimilar(_similarItems[i]),
                        ),
                      ),
                    ),
                  ),
                ),

              if (_loading)
                const SliverToBoxAdapter(
                  child: Padding(
                    padding: EdgeInsets.symmetric(vertical: 16),
                    child: Center(child: CupertinoActivityIndicator()),
                  ),
                ),
              const SliverToBoxAdapter(child: SizedBox(height: 44)),
            ],
          ),

          // 上滑后渐显的毛玻璃悬浮顶栏（含片名与快捷播放）
          if (stickyBarOpacity > 0.01)
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: Opacity(
                opacity: stickyBarOpacity,
                child: _buildStickyTopBar(dw, currentSource, isWide),
              ),
            ),

          // 左上角极简返回按钮
          Positioned(
            top: 0,
            left: 0,
            child: SafeArea(
              bottom: false,
              child: Padding(
                padding: EdgeInsets.fromLTRB(isWide ? 24 : 14, 10, 0, 0),
                child: CinemaPressScale(
                  onTap: () => Navigator.of(context).pop(),
                  child: Container(
                    width: 36,
                    height: 36,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: stickyBarOpacity > 0.5 && !dw.isDark
                          ? Colors.black.withValues(alpha: 0.08)
                          : Colors.black.withValues(alpha: 0.48),
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: stickyBarOpacity > 0.5 && !dw.isDark
                            ? Colors.black.withValues(alpha: 0.08)
                            : Colors.white.withValues(alpha: 0.18),
                        width: 0.6,
                      ),
                    ),
                    child: Icon(
                      CupertinoIcons.chevron_left,
                      size: 19,
                      color: stickyBarOpacity > 0.5 && !dw.isDark
                          ? dw.textPrimary
                          : Colors.white,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildStickyTopBar(
    DongwenPalette dw,
    MediaSourceInfo? currentSource,
    bool isWide,
  ) {
    final isSeries = _item.type == MediaItemType.series;
    final targetToPlay =
        isSeries ? (_episodes.isNotEmpty ? _episodes.first : null) : _item;
    final useBlur = !kIsWeb && defaultTargetPlatform != TargetPlatform.linux;

    final bar = Container(
      decoration: BoxDecoration(
        color: dw.tabBarBg,
        border: Border(
          bottom: BorderSide(color: dw.separator, width: 0.5),
        ),
      ),
      child: SafeArea(
        bottom: false,
        child: SizedBox(
          height: 54,
          child: Padding(
            padding: EdgeInsets.only(left: isWide ? 72 : 60, right: 16),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    _item.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                      color: dw.textPrimary,
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                if (targetToPlay != null)
                  CinemaPressScale(
                    onTap: () => _startPlay(
                      targetToPlay,
                      mediaSourceId: isSeries ? null : currentSource?.id,
                    ),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 7,
                      ),
                      decoration: BoxDecoration(
                        color: dw.primaryBtnBg,
                        borderRadius: BorderRadius.circular(99),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            CupertinoIcons.play_fill,
                            size: 12,
                            color: dw.primaryBtnFg,
                          ),
                          const SizedBox(width: 5),
                          Text(
                            '播放',
                            style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w600,
                              color: dw.primaryBtnFg,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );

    if (!useBlur) return bar;
    return ClipRect(
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 24, sigmaY: 24),
        child: bar,
      ),
    );
  }

  Widget _buildTitleOrLogo(Map<String, String> headers, bool isWide) {
    final fallback = Column(
      crossAxisAlignment:
          isWide ? CrossAxisAlignment.start : CrossAxisAlignment.center,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          _item.name,
          maxLines: 2,
          textAlign: isWide ? TextAlign.left : TextAlign.center,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: isWide ? 42 : 30,
            fontWeight: FontWeight.w800,
            height: 1.12,
            letterSpacing: -0.8,
            color: Colors.white,
            shadows: const [Shadow(color: Colors.black87, blurRadius: 20)],
          ),
        ),
        if (_item.originalTitle.isNotEmpty &&
            _item.originalTitle != _item.name)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(
              _item.originalTitle,
              textAlign: isWide ? TextAlign.left : TextAlign.center,
              style: TextStyle(
                fontSize: 13,
                color: Colors.white.withValues(alpha: 0.72),
              ),
            ),
          ),
      ],
    );

    if (_item.logoUrl == null || _item.logoUrl!.isEmpty) return fallback;

    return ConstrainedBox(
      constraints: BoxConstraints(
        maxWidth: isWide ? 380 : 270,
        maxHeight: isWide ? 108 : 84,
      ),
      child: CachedNetworkImage(
        imageUrl: _item.logoUrl!,
        httpHeaders: headers,
        fit: BoxFit.contain,
        alignment: isWide ? Alignment.bottomLeft : Alignment.bottomCenter,
        placeholder: (_, __) => fallback,
        errorWidget: (_, __, ___) => fallback,
      ),
    );
  }

  Widget _buildMetaLine({required bool centered}) {
    final textParts = <String>[
      if (_item.year != null) '${_item.year}',
      if (_item.genres.isNotEmpty) _item.genres.take(3).join(' · '),
      if (_item.runtimeText.isNotEmpty) _item.runtimeText,
    ];

    return Wrap(
      alignment: centered ? WrapAlignment.center : WrapAlignment.start,
      spacing: 8,
      runSpacing: 5,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        if (_item.communityRating != null && _item.communityRating! > 0)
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
                _item.communityRating!.toStringAsFixed(1),
                style: const TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w700,
                  color: Colors.white,
                ),
              ),
            ],
          ),
        if (textParts.isNotEmpty)
          Text(
            textParts.join(' · '),
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w500,
              color: Colors.white.withValues(alpha: 0.84),
            ),
          ),
      ],
    );
  }

  Widget _buildActionRow(MediaSourceInfo? currentSource, bool isWide) {
    final isSeries = _item.type == MediaItemType.series;
    final targetToPlay = isSeries
        ? (_episodes.isNotEmpty ? _episodes.first : null)
        : _item;
    final hasResume = !isSeries && _item.playbackPosition.inSeconds > 10;
    final playLabel = isSeries
        ? (_episodes.isNotEmpty
            ? '播放 ${_episodes.first.episodeCode.isNotEmpty ? _episodes.first.episodeCode : "第 1 集"}'
            : '加载剧集中...')
        : (hasResume ? '继续播放 ${_fmt(_item.playbackPosition)}' : '立即播放');

    if (!isWide) {
      return Row(
        children: [
          Expanded(
            child: CinemaPressScale(
              onTap: targetToPlay == null
                  ? null
                  : () => _startPlay(
                        targetToPlay,
                        mediaSourceId: isSeries ? null : currentSource?.id,
                      ),
              child: Container(
                height: 48,
                decoration: BoxDecoration(
                  color: targetToPlay == null ? Colors.white38 : Colors.white,
                  borderRadius: BorderRadius.circular(13),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.35),
                      blurRadius: 16,
                      offset: const Offset(0, 6),
                    ),
                  ],
                ),
                alignment: Alignment.center,
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    const Icon(
                      CupertinoIcons.play_fill,
                      size: 16,
                      color: Colors.black,
                    ),
                    const SizedBox(width: 8),
                    Text(
                      playLabel,
                      style: const TextStyle(
                        color: Colors.black,
                        fontSize: 15.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(width: 10),
          CinemaPressScale(
            onTap: _toggleFav,
            child: Container(
              width: 48,
              height: 48,
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: 0.16),
                borderRadius: BorderRadius.circular(13),
                border: Border.all(
                  color: Colors.white.withValues(alpha: 0.22),
                  width: 0.6,
                ),
              ),
              alignment: Alignment.center,
              child: AnimatedSwitcher(
                duration: const Duration(milliseconds: 220),
                transitionBuilder: (child, anim) =>
                    ScaleTransition(scale: anim, child: child),
                child: Icon(
                  _isFavorite
                      ? CupertinoIcons.heart_fill
                      : CupertinoIcons.heart,
                  key: ValueKey(_isFavorite),
                  size: 20,
                  color: _isFavorite ? DongwenColors.danger : Colors.white,
                ),
              ),
            ),
          ),
        ],
      );
    }

    return Row(
      children: [
        CinemaPressScale(
          onTap: targetToPlay == null
              ? null
              : () => _startPlay(
                    targetToPlay,
                    mediaSourceId: isSeries ? null : currentSource?.id,
                  ),
          child: Container(
            height: 44,
            padding: const EdgeInsets.symmetric(horizontal: 28),
            decoration: BoxDecoration(
              color: targetToPlay == null ? Colors.white38 : Colors.white,
              borderRadius: BorderRadius.circular(11),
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
                const SizedBox(width: 8),
                Text(
                  playLabel,
                  style: const TextStyle(
                    color: Colors.black,
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(width: 10),
        CinemaPressScale(
          onTap: _toggleFav,
          child: Container(
            height: 44,
            padding: const EdgeInsets.symmetric(horizontal: 18),
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: 0.16),
              borderRadius: BorderRadius.circular(11),
              border: Border.all(
                color: Colors.white.withValues(alpha: 0.2),
                width: 0.6,
              ),
            ),
            alignment: Alignment.center,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  _isFavorite
                      ? CupertinoIcons.heart_fill
                      : CupertinoIcons.heart,
                  size: 17,
                  color: _isFavorite ? DongwenColors.danger : Colors.white,
                ),
                const SizedBox(width: 6),
                Text(
                  _isFavorite ? '已收藏' : '收藏',
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 14,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  /// 片源版本与码率区块（单片源清晰显示码率/规格，多片源一键切换）
  Widget _buildVersionBitrateSection(
    List<MediaSourceInfo> sources,
    DongwenPalette dw,
  ) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Text(
              sources.length > 1 ? '片源版本与码率（${sources.length} 个版本）' : '片源码率与规格',
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: dw.textMuted,
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        SizedBox(
          height: 68,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            physics: const BouncingScrollPhysics(),
            itemCount: sources.length,
            separatorBuilder: (_, __) => const SizedBox(width: 10),
            itemBuilder: (_, i) {
              final s = sources[i];
              final selected = i == _selectedSourceIdx;
              final topTags = <String>[
                if (s.resolutionTag.isNotEmpty) s.resolutionTag,
                if (s.isRemux)
                  'REMUX 原盘'
                else if (s.sourceTypeTag.isNotEmpty)
                  s.sourceTypeTag,
                if (s.hasDolbyVision) '杜比视界',
                if (s.hdrTag.isNotEmpty) s.hdrTag,
              ];
              final subParts = <String>[
                if (s.bitrateLabel.isNotEmpty) s.bitrateLabel,
                if (s.sizeLabel.isNotEmpty) s.sizeLabel,
                if (s.videoCodecTag.isNotEmpty) s.videoCodecTag,
                if (s.container.isNotEmpty) s.container.toUpperCase(),
              ];

              return CinemaPressScale(
                onTap: () => setState(() => _selectedSourceIdx = i),
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 180),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 10,
                  ),
                  decoration: BoxDecoration(
                    color: selected
                        ? dw.accent.withValues(alpha: dw.isDark ? 0.18 : 0.1)
                        : dw.surface,
                    borderRadius: BorderRadius.circular(13),
                    border: Border.all(
                      color: selected ? dw.accent : dw.hairline,
                      width: selected ? 1.2 : 0.6,
                    ),
                    boxShadow: !dw.isDark
                        ? [
                            BoxShadow(
                              color: Colors.black.withValues(alpha: 0.04),
                              blurRadius: 10,
                              offset: const Offset(0, 3),
                            ),
                          ]
                        : null,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (selected) ...[
                            Icon(
                              CupertinoIcons.checkmark_circle_fill,
                              size: 14,
                              color: dw.accent,
                            ),
                            const SizedBox(width: 6),
                          ],
                          Text(
                            topTags.isNotEmpty
                                ? topTags.join(' · ')
                                : (s.name.isNotEmpty ? s.name : '默认片源'),
                            style: TextStyle(
                              fontSize: 13.5,
                              fontWeight: FontWeight.w700,
                              color: selected ? dw.accent : dw.textPrimary,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 4),
                      Text(
                        subParts.isNotEmpty
                            ? subParts.join(' · ')
                            : s.name,
                        style: TextStyle(
                          fontSize: 11.5,
                          fontFeatures: const [FontFeature.tabularFigures()],
                          color: dw.textMuted,
                        ),
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
      ],
    );
  }

  /// 精简可折叠剧情简介（默认仅 3 行，支持丝滑展开）
  Widget _buildCollapsibleOverview(DongwenPalette dw) {
    final text = _item.overview.trim();
    if (text.isEmpty) return const SizedBox.shrink();
    final isLong = text.length > 78;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (_item.tagline.isNotEmpty) ...[
          Text(
            '“${_item.tagline}”',
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w600,
              color: dw.textPrimary,
            ),
          ),
          const SizedBox(height: 8),
        ],
        AnimatedSize(
          duration: const Duration(milliseconds: 260),
          curve: Curves.easeOutCubic,
          alignment: Alignment.topLeft,
          child: Text(
            text,
            maxLines: _overviewExpanded ? null : 3,
            overflow:
                _overviewExpanded ? TextOverflow.visible : TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 14,
              height: 1.65,
              color: dw.textSecondary,
            ),
          ),
        ),
        if (isLong)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: GestureDetector(
              onTap: () =>
                  setState(() => _overviewExpanded = !_overviewExpanded),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    _overviewExpanded ? '收起简介' : '展开全文',
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: dw.accent,
                    ),
                  ),
                  const SizedBox(width: 3),
                  Icon(
                    _overviewExpanded
                        ? CupertinoIcons.chevron_up
                        : CupertinoIcons.chevron_down,
                    size: 13,
                    color: dw.accent,
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildFactsCard(MediaSourceInfo? src, DongwenPalette dw) {
    final directors = _item.people
        .where((p) => p.type.toLowerCase() == 'director')
        .map((p) => p.name)
        .take(3)
        .join(' / ');

    final videoSummary = src == null
        ? ''
        : [
            src.resolutionTag,
            src.videoCodecTag,
            if (src.hasDolbyVision) 'Dolby Vision',
            src.hdrTag,
          ].where((e) => e.isNotEmpty).join(' · ');

    final audioSummary = src == null
        ? ''
        : (src.audioTracks.isNotEmpty
            ? src.audioTracks.take(2).map((a) => a.displayLabel).join(' / ')
            : src.audioTag);

    final rows = <(String, String)>[
      if (directors.isNotEmpty) ('导演', directors),
      if (_item.studios.isNotEmpty) ('制片', _item.studios.take(2).join(' · ')),
      if (videoSummary.isNotEmpty) ('画质', videoSummary),
      if (src != null && src.bitrateLabel.isNotEmpty)
        (
          '码率',
          [
            src.bitrateLabel,
            if (src.sizeLabel.isNotEmpty) src.sizeLabel,
            if (src.container.isNotEmpty) src.container.toUpperCase(),
          ].join(' · '),
        ),
      if (audioSummary.isNotEmpty) ('音轨', audioSummary),
      if (src != null && src.subtitleTracks.isNotEmpty)
        ('字幕', '共 ${src.subtitleTracks.length} 条可选字幕'),
    ];

    if (rows.isEmpty) return const SizedBox.shrink();

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: dw.surface,
        borderRadius: BorderRadius.circular(15),
        border: Border.all(color: dw.hairline, width: 0.5),
        boxShadow: !dw.isDark
            ? [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.04),
                  blurRadius: 12,
                  offset: const Offset(0, 4),
                ),
              ]
            : null,
      ),
      child: Column(
        children: [
          for (int i = 0; i < rows.length; i++) ...[
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  width: 44,
                  child: Text(
                    rows[i].$1,
                    style: TextStyle(
                      fontSize: 12.5,
                      color: dw.textMuted,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    rows[i].$2,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w500,
                      color: dw.textPrimary,
                    ),
                  ),
                ),
              ],
            ),
            if (i < rows.length - 1)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 9),
                child: Divider(
                  height: 0.5,
                  thickness: 0.5,
                  color: dw.separator,
                ),
              ),
          ],
        ],
      ),
    );
  }

  Widget _buildPersonCard(
    MediaPerson p,
    Map<String, String> headers,
    DongwenPalette dw,
  ) {
    return SizedBox(
      width: 84,
      child: Column(
        children: [
          Container(
            width: 72,
            height: 72,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: dw.surface,
              border: Border.all(color: dw.hairline, width: 0.5),
            ),
            child: ClipOval(
              child: (p.imageUrl != null && p.imageUrl!.isNotEmpty)
                  ? CachedNetworkImage(
                      imageUrl: p.imageUrl!,
                      httpHeaders: headers,
                      fit: BoxFit.cover,
                      placeholder: (_, __) => const CinemaShimmer(),
                      errorWidget: (_, __, ___) => _personInitial(p.name, dw),
                    )
                  : _personInitial(p.name, dw),
            ),
          ),
          const SizedBox(height: 8),
          Text(
            p.name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w600,
              color: dw.textPrimary,
            ),
          ),
          if (p.role.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text(
                p.role,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 11,
                  color: dw.textMuted,
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _personInitial(String name, DongwenPalette dw) {
    return Center(
      child: Text(
        name.isNotEmpty ? name.substring(0, 1) : '?',
        style: TextStyle(
          fontSize: 22,
          fontWeight: FontWeight.w600,
          color: dw.textMuted,
        ),
      ),
    );
  }

  Widget _buildSeriesSection(
    Map<String, String> headers,
    bool isWide,
    DongwenPalette dw,
  ) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (_seasons.isNotEmpty) ...[
          SizedBox(
            height: 36,
            child: ListView.separated(
              physics: const BouncingScrollPhysics(),
              scrollDirection: Axis.horizontal,
              itemCount: _seasons.length,
              separatorBuilder: (_, __) => const SizedBox(width: 8),
              itemBuilder: (_, i) {
                final s = _seasons[i];
                final active = s.id == _selectedSeasonId;
                return CinemaPressScale(
                  onTap: () => _selectSeason(s.id),
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 160),
                    padding: const EdgeInsets.symmetric(horizontal: 15),
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(10),
                      color: active ? dw.primaryBtnBg : dw.surface,
                      border: Border.all(
                        color: active ? Colors.transparent : dw.hairline,
                        width: 0.5,
                      ),
                    ),
                    child: Text(
                      s.name,
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: active ? dw.primaryBtnFg : dw.textPrimary,
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
          const SizedBox(height: 16),
        ],
        if (_loadingEpisodes)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 28),
            child: Center(child: CupertinoActivityIndicator()),
          )
        else
          ListView.separated(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            itemCount: _episodes.length,
            separatorBuilder: (_, __) => const SizedBox(height: 10),
            itemBuilder: (_, i) {
              final ep = _episodes[i];
              return CinemaPressScale(
                pressedScale: 0.98,
                onTap: () => _startPlay(ep),
                child: Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: dw.surface,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: dw.hairline, width: 0.5),
                  ),
                  child: Row(
                    children: [
                      ClipRRect(
                        borderRadius: BorderRadius.circular(9),
                        child: SizedBox(
                          width: isWide ? 190 : 128,
                          height: isWide ? 107 : 72,
                          child: Stack(
                            fit: StackFit.expand,
                            children: [
                              if (ep.thumbUrl != null)
                                CachedNetworkImage(
                                  imageUrl: ep.thumbUrl!,
                                  httpHeaders: headers,
                                  fit: BoxFit.cover,
                                  placeholder: (_, __) => const CinemaShimmer(),
                                  errorWidget: (_, __, ___) => Container(
                                    color: dw.surfaceElevated,
                                  ),
                                )
                              else
                                Container(color: dw.surfaceElevated),
                              Center(
                                child: Container(
                                  padding: const EdgeInsets.all(6),
                                  decoration: BoxDecoration(
                                    color: Colors.black.withValues(alpha: 0.48),
                                    shape: BoxShape.circle,
                                  ),
                                  child: const Icon(
                                    CupertinoIcons.play_fill,
                                    color: Colors.white,
                                    size: 14,
                                  ),
                                ),
                              ),
                              if (ep.progress > 0.02)
                                Positioned(
                                  left: 0,
                                  right: 0,
                                  bottom: 0,
                                  child: LinearProgressIndicator(
                                    value: ep.progress,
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
                      const SizedBox(width: 14),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                if (ep.episodeCode.isNotEmpty)
                                  Text(
                                    '${ep.episodeCode}  ',
                                    style: TextStyle(
                                      fontSize: 12.5,
                                      fontWeight: FontWeight.w700,
                                      color: dw.accent,
                                    ),
                                  ),
                                Expanded(
                                  child: Text(
                                    ep.name,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 14.5,
                                      fontWeight: FontWeight.w600,
                                      color: dw.textPrimary,
                                    ),
                                  ),
                                ),
                                if (ep.played)
                                  const Icon(
                                    CupertinoIcons.check_mark_circled_solid,
                                    size: 16,
                                    color: DongwenColors.success,
                                  ),
                              ],
                            ),
                            if (ep.runtimeText.isNotEmpty)
                              Padding(
                                padding: const EdgeInsets.only(top: 3),
                                child: Text(
                                  ep.runtimeText,
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: dw.textMuted,
                                  ),
                                ),
                              ),
                            if (ep.overview.isNotEmpty)
                              Padding(
                                padding: const EdgeInsets.only(top: 4),
                                child: Text(
                                  ep.overview,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 12,
                                    height: 1.4,
                                    color: dw.textMuted,
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
      ],
    );
  }

  String _fmt(Duration d) {
    final h = d.inHours;
    final m = d.inMinutes.remainder(60).toString().padLeft(2, '0');
    final s = d.inSeconds.remainder(60).toString().padLeft(2, '0');
    return h > 0 ? '$h:$m:$s' : '$m:$s';
  }
}
