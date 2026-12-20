import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';

import '../models/media_models.dart';
import '../providers/app_state.dart';
import '../theme/dongwen_theme.dart';
import '../widgets/cinema_rail.dart';
import 'player_screen.dart';

/// Apple TV+ × Infuse 商业级影院详情页：
/// 全出血高清剧照 + 官方 ClearLogo + 规格铭牌条 + 双栏信息区 + 演职员头像墙 + 分季剧照选集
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
      MaterialPageRoute<void>(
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
    final isWide = size.width >= 820;
    final hPad = isWide ? 52.0 : 20.0;
    final bg = Theme.of(context).scaffoldBackgroundColor;
    final backdrop = _item.backdropUrl ?? _item.posterUrl;
    final heroH = (size.height * (isWide ? 0.64 : 0.48)).clamp(360.0, 600.0);

    final sources = _item.mediaSources;
    final currentSource = sources.isNotEmpty
        ? sources[_selectedSourceIdx.clamp(0, sources.length - 1)]
        : null;

    return Scaffold(
      body: Stack(
        children: [
          CustomScrollView(
            slivers: [
              // 1. 全出血剧照舞台 + ClearLogo + 主 CTA
              SliverToBoxAdapter(
                child: SizedBox(
                  height: heroH,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      if (backdrop != null && backdrop.isNotEmpty)
                        Positioned.fill(
                          child: CachedNetworkImage(
                            imageUrl: backdrop,
                            httpHeaders: headers,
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
                      Positioned(
                        left: hPad,
                        right: isWide ? size.width * 0.34 : hPad,
                        bottom: 28,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            _buildTitleOrLogo(headers, isWide),
                            const SizedBox(height: 12),
                            _buildMetaRow(currentSource),
                            if (_item.tagline.isNotEmpty) ...[
                              const SizedBox(height: 10),
                              Text(
                                _item.tagline,
                                style: const TextStyle(
                                  fontSize: 14.5,
                                  fontStyle: FontStyle.italic,
                                  color: Color(0xFFD5DCE8),
                                ),
                              ),
                            ],
                            const SizedBox(height: 20),
                            _buildActionRow(currentSource),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),

              // 2. 双栏内容与规格信息区
              SliverToBoxAdapter(
                child: Padding(
                  padding: EdgeInsets.fromLTRB(hPad, 12, hPad, 24),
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
                            const SizedBox(width: 48),
                            Expanded(
                              flex: 7,
                              child: _buildFactsColumn(currentSource),
                            ),
                          ],
                        )
                      : Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            _buildOverviewAndVersions(sources, currentSource),
                            const SizedBox(height: 20),
                            _buildFactsColumn(currentSource),
                          ],
                        ),
                ),
              ),

              // 3. 剧集分季选集区
              if (_item.type == MediaItemType.series)
                SliverToBoxAdapter(
                  child: Padding(
                    padding: EdgeInsets.fromLTRB(hPad, 8, hPad, 28),
                    child: _buildSeriesSection(headers, isWide),
                  ),
                ),

              // 4. 演职员表（圆形人像横滑货架）
              if (_item.people.isNotEmpty)
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.only(bottom: 32),
                    child: CinemaRail(
                      title: '演职员',
                      horizontalPadding: hPad,
                      height: 146,
                      spacing: 18,
                      itemCount: _item.people.length,
                      itemBuilder: (_, i) =>
                          _buildPersonCard(_item.people[i], headers),
                    ),
                  ),
                ),

              if (_loading)
                const SliverToBoxAdapter(
                  child: Padding(
                    padding: EdgeInsets.symmetric(vertical: 20),
                    child: Center(
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                  ),
                ),
              const SliverToBoxAdapter(child: SizedBox(height: 48)),
            ],
          ),

          // 左上角悬浮磨砂返回钮
          Positioned(
            top: 0,
            left: 0,
            child: SafeArea(
              child: Padding(
                padding: EdgeInsets.fromLTRB(isWide ? 24 : 14, 14, 0, 0),
                child: Material(
                  color: Colors.transparent,
                  child: InkWell(
                    borderRadius: BorderRadius.circular(999),
                    onTap: () => Navigator.of(context).pop(),
                    child: const GlassSurface(
                      borderRadius: BorderRadius.all(Radius.circular(999)),
                      blur: 20,
                      tint: Color(0x990D1018),
                      padding: EdgeInsets.all(11),
                      child: Icon(
                        Icons.arrow_back_ios_new_rounded,
                        size: 18,
                        color: Colors.white,
                      ),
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
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          _item.name,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: isWide ? 44 : 28,
            fontWeight: FontWeight.w800,
            height: 1.12,
            letterSpacing: -1.0,
            color: Colors.white,
          ),
        ),
        if (_item.originalTitle.isNotEmpty &&
            _item.originalTitle != _item.name)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(
              _item.originalTitle,
              style: const TextStyle(
                fontSize: 13.5,
                color: DongwenColors.textSecondaryDark,
              ),
            ),
          ),
      ],
    );

    if (_item.logoUrl == null || _item.logoUrl!.isEmpty) return fallback;

    return ConstrainedBox(
      constraints: BoxConstraints(
        maxWidth: isWide ? 420 : 260,
        maxHeight: isWide ? 112 : 76,
      ),
      child: CachedNetworkImage(
        imageUrl: _item.logoUrl!,
        httpHeaders: headers,
        fit: BoxFit.contain,
        alignment: Alignment.bottomLeft,
        placeholder: (_, __) => fallback,
        errorWidget: (_, __, ___) => fallback,
      ),
    );
  }

  Widget _buildMetaRow(MediaSourceInfo? src) {
    final textParts = <String>[
      if (_item.year != null) '${_item.year}',
      if (_item.genres.isNotEmpty) _item.genres.take(3).join(' / '),
      if (_item.runtimeText.isNotEmpty) _item.runtimeText,
    ];

    final codecBadges = <String>[
      if (src != null && src.resolutionTag.isNotEmpty) src.resolutionTag,
      if (src != null && src.videoRangeTag.isNotEmpty) src.videoRangeTag,
      if (src != null &&
          src.audioTracks.isNotEmpty &&
          src.audioTracks.first.codec.isNotEmpty)
        src.audioTracks.first.codec.toUpperCase(),
      if (src != null && src.sizeLabel.isNotEmpty) src.sizeLabel,
    ];

    return Wrap(
      spacing: 10,
      runSpacing: 8,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        if (_item.communityRating != null && _item.communityRating! > 0)
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(
                Icons.star_rounded,
                size: 16,
                color: DongwenColors.ratingAmber,
              ),
              const SizedBox(width: 4),
              Text(
                _item.communityRating!.toStringAsFixed(1),
                style: const TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                  color: Colors.white,
                ),
              ),
            ],
          ),
        if (textParts.isNotEmpty)
          Text(
            textParts.join('  ·  '),
            style: const TextStyle(
              fontSize: 13.5,
              color: Color(0xFFD2D8E4),
            ),
          ),
        if (_item.isRemux)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2.5),
            decoration: BoxDecoration(
              gradient: DongwenColors.remuxGradient,
              borderRadius: BorderRadius.circular(5),
            ),
            child: const Text(
              'REMUX',
              style: TextStyle(
                fontSize: 10.5,
                fontWeight: FontWeight.w900,
                color: Color(0xFF1A1205),
                letterSpacing: 0.6,
              ),
            ),
          ),
        for (final b in codecBadges)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2.5),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(5),
              border: Border.all(
                color: Colors.white.withValues(alpha: 0.42),
                width: 0.8,
              ),
            ),
            child: Text(
              b,
              style: const TextStyle(
                fontSize: 10.5,
                fontWeight: FontWeight.w700,
                color: Colors.white,
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildActionRow(MediaSourceInfo? currentSource) {
    final isSeries = _item.type == MediaItemType.series;
    final targetToPlay = isSeries
        ? (_episodes.isNotEmpty ? _episodes.first : null)
        : _item;
    final hasResume = !isSeries && _item.playbackPosition.inSeconds > 10;

    return Wrap(
      spacing: 12,
      runSpacing: 10,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        ElevatedButton.icon(
          onPressed: targetToPlay == null
              ? null
              : () => _startPlay(
                    targetToPlay,
                    mediaSourceId: isSeries ? null : currentSource?.id,
                  ),
          icon: const Icon(Icons.play_arrow_rounded, size: 22),
          label: Text(
            isSeries
                ? (_episodes.isNotEmpty
                    ? '播放 ${_episodes.first.episodeCode.isNotEmpty ? _episodes.first.episodeCode : "第 1 集"}'
                    : '加载剧集中...')
                : (hasResume
                    ? '继续播放 ${_fmt(_item.playbackPosition)}'
                    : '立即播放'),
          ),
          style: ElevatedButton.styleFrom(
            padding: const EdgeInsets.symmetric(horizontal: 30, vertical: 15),
          ),
        ),
        Material(
          color: Colors.transparent,
          child: InkWell(
            borderRadius: BorderRadius.circular(999),
            onTap: _toggleFav,
            child: GlassSurface(
              borderRadius: BorderRadius.circular(999),
              blur: 20,
              tint: const Color(0x48FFFFFF),
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 13),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    _isFavorite
                        ? Icons.favorite_rounded
                        : Icons.favorite_border_rounded,
                    size: 18,
                    color: _isFavorite ? DongwenColors.danger : Colors.white,
                  ),
                  const SizedBox(width: 7),
                  Text(
                    _isFavorite ? '已收藏' : '加入收藏',
                    style: const TextStyle(
                      fontSize: 13.5,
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
              fontSize: 15,
              height: 1.75,
              color: Color(0xFFC5CDD9),
            ),
          ),
          const SizedBox(height: 22),
        ],
        if (sources.length > 1) ...[
          const Text(
            '片源版本',
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w700,
              color: DongwenColors.textMutedDark,
            ),
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 10,
            runSpacing: 10,
            children: List.generate(sources.length, (i) {
              final s = sources[i];
              final selected = i == _selectedSourceIdx;
              return GestureDetector(
                onTap: () => setState(() => _selectedSourceIdx = i),
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 160),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 9,
                  ),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(12),
                    color: selected
                        ? Colors.white
                        : const Color(0x12FFFFFF),
                    border: Border.all(
                      color: selected
                          ? Colors.transparent
                          : DongwenColors.hairline,
                    ),
                  ),
                  child: Text(
                    s.sizeLabel.isNotEmpty
                        ? '${s.name} · ${s.sizeLabel}'
                        : s.name,
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      color: selected
                          ? DongwenColors.bgDark
                          : DongwenColors.textDark,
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

  Widget _buildFactsColumn(MediaSourceInfo? src) {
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
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: DongwenColors.bgElevatedDark,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: DongwenColors.hairline),
      ),
      child: Column(
        children: [
          for (int i = 0; i < rows.length; i++) ...[
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  width: 48,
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
                      color: DongwenColors.textDark,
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
      width: 92,
      child: Column(
        children: [
          Container(
            width: 78,
            height: 78,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: DongwenColors.bgCardDark,
              border: Border.all(color: DongwenColors.hairline),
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
          const SizedBox(height: 9),
          Text(
            p.name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.center,
            style: const TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w600,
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
          fontWeight: FontWeight.w700,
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
            height: 38,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: _seasons.length,
              separatorBuilder: (_, __) => const SizedBox(width: 10),
              itemBuilder: (_, i) {
                final s = _seasons[i];
                final active = s.id == _selectedSeasonId;
                return MouseRegion(
                  cursor: SystemMouseCursors.click,
                  child: GestureDetector(
                    onTap: () => _selectSeason(s.id),
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 160),
                      padding: const EdgeInsets.symmetric(horizontal: 18),
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(999),
                        color: active ? Colors.white : const Color(0x12FFFFFF),
                      ),
                      child: Text(
                        s.name,
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                          color: active
                              ? DongwenColors.bgDark
                              : DongwenColors.textDark,
                        ),
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
          const SizedBox(height: 18),
        ],
        if (_loadingEpisodes)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 28),
            child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
          )
        else
          ListView.separated(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            itemCount: _episodes.length,
            separatorBuilder: (_, __) => const SizedBox(height: 12),
            itemBuilder: (_, i) {
              final ep = _episodes[i];
              return InkWell(
                borderRadius: BorderRadius.circular(14),
                onTap: () => _startPlay(ep),
                child: Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: DongwenColors.bgElevatedDark,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: DongwenColors.hairline),
                  ),
                  child: Row(
                    children: [
                      ClipRRect(
                        borderRadius: BorderRadius.circular(10),
                        child: SizedBox(
                          width: isWide ? 200 : 136,
                          height: isWide ? 112 : 76,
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
                                    color: DongwenColors.bgCardDark,
                                  ),
                                )
                              else
                                Container(color: DongwenColors.bgCardDark),
                              Center(
                                child: GlassSurface(
                                  borderRadius: BorderRadius.circular(999),
                                  blur: 10,
                                  tint: Colors.black.withValues(alpha: 0.45),
                                  padding: const EdgeInsets.all(7),
                                  child: const Icon(
                                    Icons.play_arrow_rounded,
                                    color: Colors.white,
                                    size: 19,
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
                      const SizedBox(width: 16),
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
                                      fontWeight: FontWeight.w700,
                                      color: DongwenColors.accent,
                                    ),
                                  ),
                                Expanded(
                                  child: Text(
                                    ep.name,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      fontSize: 15,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                                if (ep.played)
                                  const Icon(
                                    Icons.check_circle_rounded,
                                    size: 16,
                                    color: DongwenColors.success,
                                  ),
                              ],
                            ),
                            if (ep.runtimeText.isNotEmpty)
                              Padding(
                                padding: const EdgeInsets.only(top: 4),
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
                                padding: const EdgeInsets.only(top: 6),
                                child: Text(
                                  ep.overview,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontSize: 12.5,
                                    height: 1.45,
                                    color: DongwenColors.textSecondaryDark,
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
