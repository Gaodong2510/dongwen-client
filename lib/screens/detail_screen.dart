import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import '../models/media_models.dart';
import '../providers/app_state.dart';
import '../theme/dongwen_theme.dart';
import '../widgets/cinema_rail.dart';
import 'player_screen.dart';

/// Apple TV+ / Infuse 8 1:1 电影详情页：
/// - 手机端：顶部全出血大画幅 + 居中 ClearLogo + 通栏纯白「播放」按钮 + 单色 Apple 规格标 + 演职员 + 选集
/// - 桌面端：左对齐 ClearLogo + 精致双栏规格 + 圆形演职员头像墙 + 分季 16:9 选集卡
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
  late MediaItem _item;
  bool _loading = true;
  bool _isFavorite = false;

  int _selectedSourceIdx = 0;
  List<MediaItem> _seasons = [];
  String? _selectedSeasonId;
  List<MediaItem> _episodes = [];
  bool _loadingEpisodes = false;

  @override
  void initState() {
    super.initState();
    _item = widget.item;
    _isFavorite = widget.item.isFavorite;
    _loadDetail();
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
      if (full.type == MediaItemType.series) {
        await _loadSeasons(full.id);
      }
    } catch (_) {
      if (mounted) setState(() => _loading = false);
    }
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
      CupertinoPageRoute<void>(
        builder: (_) => PlayerScreen(
          appState: widget.appState,
          item: target,
          initialMediaSourceId: mediaSourceId,
          playlist: _item.type == MediaItemType.series ? _episodes : null,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final headers =
        widget.appState.adapter?.imageHeaders ?? const <String, String>{};
    final size = MediaQuery.sizeOf(context);
    final isWide = size.width >= 800;
    final hPad = isWide ? 48.0 : 20.0;
    final bg = Theme.of(context).scaffoldBackgroundColor;
    // 优先使用无烘焙文字的电影剧照，确保居中 ClearLogo 干净通透
    final artwork = _item.backdropUrl ?? _item.posterUrl;
    final heroH = (size.height * (isWide ? 0.62 : 0.54)).clamp(380.0, 600.0);

    final sources = _item.mediaSources;
    final currentSource = sources.isNotEmpty
        ? sources[_selectedSourceIdx.clamp(0, sources.length - 1)]
        : null;

    return Scaffold(
      backgroundColor: bg,
      body: Stack(
        children: [
          CustomScrollView(
            physics: const BouncingScrollPhysics(),
            slivers: [
              // 1. 全出血主视觉舞台 + ClearLogo + 主 CTA
              SliverToBoxAdapter(
                child: SizedBox(
                  height: heroH,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      if (artwork != null && artwork.isNotEmpty)
                        Positioned.fill(
                          child: CachedNetworkImage(
                            imageUrl: artwork,
                            httpHeaders: headers,
                            fit: BoxFit.cover,
                            alignment: const Alignment(0, -0.18),
                            placeholder: (_, __) => const CinemaShimmer(),
                            errorWidget: (_, __, ___) =>
                                Container(color: DongwenColors.bgElevatedDark),
                          ),
                        )
                      else
                        Positioned.fill(
                          child: Container(color: DongwenColors.bgElevatedDark),
                        ),

                      // 底部自然融进纯黑画布
                      Positioned(
                        left: 0,
                        right: 0,
                        bottom: 0,
                        height: heroH * 0.62,
                        child: IgnorePointer(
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
                                    bg.withValues(alpha: 0.68),
                                    bg.withValues(alpha: 0.22),
                                    bg.withValues(alpha: 0.0),
                                  ],
                                  stops: const [0.0, 0.55, 1.0],
                                ),
                              ),
                            ),
                          ),
                        ),

                      Positioned(
                        left: hPad,
                        right: isWide ? size.width * 0.36 : hPad,
                        bottom: 24,
                        child: Column(
                          crossAxisAlignment: isWide
                              ? CrossAxisAlignment.start
                              : CrossAxisAlignment.center,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            _buildTitleOrLogo(headers, isWide),
                            const SizedBox(height: 10),
                            _buildMetaRow(currentSource, centered: !isWide),
                            if (_item.tagline.isNotEmpty) ...[
                              const SizedBox(height: 8),
                              Text(
                                _item.tagline,
                                textAlign:
                                    isWide ? TextAlign.left : TextAlign.center,
                                style: const TextStyle(
                                  fontSize: 13.5,
                                  color: DongwenColors.textSecondaryDark,
                                ),
                              ),
                            ],
                            const SizedBox(height: 18),
                            _buildActionRow(currentSource, isWide),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),

              // 2. 简介、版本与媒体规格区
              SliverToBoxAdapter(
                child: Padding(
                  padding: EdgeInsets.fromLTRB(hPad, 8, hPad, 22),
                  child: isWide
                      ? Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Expanded(
                              flex: 13,
                              child: _buildOverviewAndVersions(
                                sources,
                                currentSource,
                              ),
                            ),
                            const SizedBox(width: 40),
                            Expanded(
                              flex: 7,
                              child: _buildFactsCard(currentSource),
                            ),
                          ],
                        )
                      : Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            _buildOverviewAndVersions(sources, currentSource),
                            const SizedBox(height: 18),
                            _buildFactsCard(currentSource),
                          ],
                        ),
                ),
              ),

              // 3. 剧集分季选集区
              if (_item.type == MediaItemType.series)
                SliverToBoxAdapter(
                  child: Padding(
                    padding: EdgeInsets.fromLTRB(hPad, 4, hPad, 26),
                    child: _buildSeriesSection(headers, isWide),
                  ),
                ),

              // 4. 演职员表
              if (_item.people.isNotEmpty)
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.only(bottom: 30),
                    child: CinemaRail(
                      title: '演职员',
                      horizontalPadding: hPad,
                      height: 142,
                      spacing: 16,
                      itemCount: _item.people.length,
                      itemBuilder: (_, i) =>
                          _buildPersonCard(_item.people[i], headers),
                    ),
                  ),
                ),

              if (_loading)
                const SliverToBoxAdapter(
                  child: Padding(
                    padding: EdgeInsets.symmetric(vertical: 18),
                    child: Center(child: CupertinoActivityIndicator()),
                  ),
                ),
              const SliverToBoxAdapter(child: SizedBox(height: 44)),
            ],
          ),

          // 左上角极简圆形返回钮
          Positioned(
            top: 0,
            left: 0,
            child: SafeArea(
              child: Padding(
                padding: EdgeInsets.fromLTRB(isWide ? 24 : 14, 12, 0, 0),
                child: GestureDetector(
                  onTap: () => Navigator.of(context).pop(),
                  child: Container(
                    width: 36,
                    height: 36,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.48),
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: Colors.white.withValues(alpha: 0.16),
                        width: 0.6,
                      ),
                    ),
                    child: const Icon(
                      CupertinoIcons.chevron_left,
                      size: 19,
                      color: Colors.white,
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
            fontSize: isWide ? 40 : 28,
            fontWeight: FontWeight.w800,
            height: 1.12,
            letterSpacing: -0.8,
            color: Colors.white,
          ),
        ),
        if (_item.originalTitle.isNotEmpty &&
            _item.originalTitle != _item.name)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(
              _item.originalTitle,
              textAlign: isWide ? TextAlign.left : TextAlign.center,
              style: const TextStyle(
                fontSize: 13,
                color: DongwenColors.textMutedDark,
              ),
            ),
          ),
      ],
    );

    if (_item.logoUrl == null || _item.logoUrl!.isEmpty) return fallback;

    return ConstrainedBox(
      constraints: BoxConstraints(
        maxWidth: isWide ? 380 : 260,
        maxHeight: isWide ? 104 : 76,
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

  Widget _buildMetaRow(MediaSourceInfo? src, {required bool centered}) {
    final textParts = <String>[
      if (_item.year != null) '${_item.year}',
      if (_item.genres.isNotEmpty) _item.genres.take(2).join(' · '),
      if (_item.runtimeText.isNotEmpty) _item.runtimeText,
    ];

    final codecs = <String>[
      if (src != null && src.resolutionTag.isNotEmpty) src.resolutionTag,
      if (src != null && src.videoRangeTag.isNotEmpty) src.videoRangeTag,
      if (src != null &&
          src.audioTracks.isNotEmpty &&
          src.audioTracks.first.codec.isNotEmpty)
        src.audioTracks.first.codec.toUpperCase(),
      if (src != null && src.sizeLabel.isNotEmpty) src.sizeLabel,
    ];

    return Wrap(
      alignment: centered ? WrapAlignment.center : WrapAlignment.start,
      spacing: 8,
      runSpacing: 6,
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
            style: const TextStyle(
              fontSize: 13,
              color: DongwenColors.textSecondaryDark,
            ),
          ),
        if (_item.isRemux) const AppleSpecGlyph(text: 'REMUX', gold: true),
        for (final c in codecs) AppleSpecGlyph(text: c),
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
      // 手机端：Apple TV iOS 通栏纯白大按钮 + 收藏按钮
      return Row(
        children: [
          Expanded(
            child: SizedBox(
              height: 48,
              child: CupertinoButton(
                padding: EdgeInsets.zero,
                borderRadius: BorderRadius.circular(12),
                color: Colors.white,
                disabledColor: Colors.white38,
                onPressed: targetToPlay == null
                    ? null
                    : () => _startPlay(
                          targetToPlay,
                          mediaSourceId: isSeries ? null : currentSource?.id,
                        ),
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
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(width: 10),
          SizedBox(
            width: 48,
            height: 48,
            child: CupertinoButton(
              padding: EdgeInsets.zero,
              borderRadius: BorderRadius.circular(12),
              color: DongwenColors.bgGroupedDark,
              onPressed: _toggleFav,
              child: Icon(
                _isFavorite ? CupertinoIcons.heart_fill : CupertinoIcons.heart,
                size: 20,
                color: _isFavorite ? DongwenColors.danger : Colors.white,
              ),
            ),
          ),
        ],
      );
    }

    return Row(
      children: [
        SizedBox(
          height: 44,
          child: CupertinoButton(
            padding: const EdgeInsets.symmetric(horizontal: 28),
            borderRadius: BorderRadius.circular(11),
            color: Colors.white,
            disabledColor: Colors.white38,
            onPressed: targetToPlay == null
                ? null
                : () => _startPlay(
                      targetToPlay,
                      mediaSourceId: isSeries ? null : currentSource?.id,
                    ),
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
          child: CupertinoButton(
            padding: const EdgeInsets.symmetric(horizontal: 18),
            borderRadius: BorderRadius.circular(11),
            color: const Color(0x99242428),
            onPressed: _toggleFav,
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

  Widget _buildOverviewAndVersions(
    List<MediaSourceInfo> sources,
    MediaSourceInfo? current,
  ) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (_item.overview.isNotEmpty) ...[
          Text(
            _item.overview,
            style: const TextStyle(
              fontSize: 14.5,
              height: 1.7,
              color: DongwenColors.textSecondaryDark,
            ),
          ),
          const SizedBox(height: 18),
        ],
        if (sources.length > 1) ...[
          const Text(
            '片源版本',
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w600,
              color: DongwenColors.textMutedDark,
            ),
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: List.generate(sources.length, (i) {
              final s = sources[i];
              final selected = i == _selectedSourceIdx;
              return GestureDetector(
                onTap: () => setState(() => _selectedSourceIdx = i),
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 150),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 13,
                    vertical: 8,
                  ),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(10),
                    color: selected
                        ? Colors.white
                        : DongwenColors.bgGroupedDark,
                  ),
                  child: Text(
                    s.sizeLabel.isNotEmpty
                        ? '${s.name} · ${s.sizeLabel}'
                        : s.name,
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      color: selected ? Colors.black : Colors.white,
                    ),
                  ),
                ),
              );
            }),
          ),
        ],
      ],
    );
  }

  Widget _buildFactsCard(MediaSourceInfo? src) {
    final directors = _item.people
        .where((p) => p.type.toLowerCase() == 'director')
        .map((p) => p.name)
        .take(3)
        .join(' / ');

    final rows = <(String, String)>[
      if (directors.isNotEmpty) ('导演', directors),
      if (_item.studios.isNotEmpty) ('制片', _item.studios.take(2).join(' · ')),
      if (src != null && src.videoTracks.isNotEmpty)
        (
          '视频',
          [
            src.resolutionTag,
            src.videoTracks.first.codec.toUpperCase(),
            src.videoRangeTag,
          ].where((e) => e.isNotEmpty).join(' · '),
        ),
      if (src != null && src.audioTracks.isNotEmpty)
        (
          '音轨',
          src.audioTracks.take(2).map((a) => a.displayLabel).join(' / '),
        ),
      if (src != null && src.subtitleTracks.isNotEmpty)
        ('字幕', '共 ${src.subtitleTracks.length} 条可选字幕'),
    ];

    if (rows.isEmpty) return const SizedBox.shrink();

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: DongwenColors.bgGroupedDark,
        borderRadius: BorderRadius.circular(14),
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
                    style: const TextStyle(
                      fontSize: 12.5,
                      color: DongwenColors.textMutedDark,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    rows[i].$2,
                    style: const TextStyle(
                      fontSize: 13,
                      color: Colors.white,
                    ),
                  ),
                ),
              ],
            ),
            if (i < rows.length - 1) const SizedBox(height: 10),
          ],
        ],
      ),
    );
  }

  Widget _buildPersonCard(MediaPerson p, Map<String, String> headers) {
    return SizedBox(
      width: 88,
      child: Column(
        children: [
          Container(
            width: 74,
            height: 74,
            decoration: const BoxDecoration(
              shape: BoxShape.circle,
              color: DongwenColors.bgGroupedDark,
            ),
            child: ClipOval(
              child: (p.imageUrl != null && p.imageUrl!.isNotEmpty)
                  ? CachedNetworkImage(
                      imageUrl: p.imageUrl!,
                      httpHeaders: headers,
                      fit: BoxFit.cover,
                      placeholder: (_, __) => const CinemaShimmer(),
                      errorWidget: (_, __, ___) => _personInitial(p.name),
                    )
                  : _personInitial(p.name),
            ),
          ),
          const SizedBox(height: 8),
          Text(
            p.name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.center,
            style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w500),
          ),
          if (p.role.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text(
                p.role,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: const TextStyle(
                  fontSize: 11,
                  color: DongwenColors.textMutedDark,
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _personInitial(String name) {
    return Center(
      child: Text(
        name.isNotEmpty ? name.substring(0, 1) : '?',
        style: const TextStyle(
          fontSize: 22,
          fontWeight: FontWeight.w600,
          color: DongwenColors.textMutedDark,
        ),
      ),
    );
  }

  Widget _buildSeriesSection(Map<String, String> headers, bool isWide) {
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
                return GestureDetector(
                  onTap: () => _selectSeason(s.id),
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 150),
                    padding: const EdgeInsets.symmetric(horizontal: 15),
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(9),
                      color:
                          active ? Colors.white : DongwenColors.bgGroupedDark,
                    ),
                    child: Text(
                      s.name,
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: active ? Colors.black : Colors.white,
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
              return InkWell(
                borderRadius: BorderRadius.circular(13),
                onTap: () => _startPlay(ep),
                child: Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: DongwenColors.bgGroupedDark,
                    borderRadius: BorderRadius.circular(13),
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
                                    color: DongwenColors.bgTertiaryDark,
                                  ),
                                )
                              else
                                Container(color: DongwenColors.bgTertiaryDark),
                              Center(
                                child: Container(
                                  padding: const EdgeInsets.all(6),
                                  decoration: BoxDecoration(
                                    color: Colors.black.withValues(alpha: 0.45),
                                    shape: BoxShape.circle,
                                  ),
                                  child: const Icon(
                                    CupertinoIcons.play_fill,
                                    color: Colors.white,
                                    size: 15,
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
                                    style: const TextStyle(
                                      fontSize: 12.5,
                                      fontWeight: FontWeight.w600,
                                      color: DongwenColors.accent,
                                    ),
                                  ),
                                Expanded(
                                  child: Text(
                                    ep.name,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      fontSize: 14.5,
                                      fontWeight: FontWeight.w600,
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
                                  style: const TextStyle(
                                    fontSize: 12,
                                    color: DongwenColors.textMutedDark,
                                  ),
                                ),
                              ),
                            if (ep.overview.isNotEmpty)
                              Padding(
                                padding: const EdgeInsets.only(top: 5),
                                child: Text(
                                  ep.overview,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontSize: 12,
                                    height: 1.4,
                                    color: DongwenColors.textMutedDark,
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
