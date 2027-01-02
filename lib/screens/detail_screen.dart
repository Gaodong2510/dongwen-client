import 'dart:async';
import 'dart:ui';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models/media_models.dart';
import '../providers/app_state.dart';
import '../services/desktop_window_service.dart';
import '../services/download_service.dart';
import '../theme/dongwen_theme.dart';
import '../widgets/cinema_motion.dart';
import '../widgets/cinema_rail.dart';
import '../widgets/cinema_spec_badges.dart';
import '../widgets/poster_card.dart';
import '../widgets/progressive_blur_hero.dart';
import 'diy_zone_screen.dart';
import 'downloads_screen.dart';
import 'player_screen.dart';

/// 杂志级极简重构 Apple TV+ / Infuse 8 电影详情页：
/// - 彻底摒弃「蓝框套黑框、规格重复堆三遍」的冗余设计
/// - 上半部：高画幅全出血视差舞台（浅色模式下以大圆角影院画幅平滑过渡，零割裂感）+ ClearLogo + 单行精铸单色规格标 + 极简行动栏
/// - 下半部：无边框呼吸感杂志排印（3 行折叠简介 -> 极细分隔文件规格条 -> 选集 -> 演职员 -> 更多类似影片 -> 底部无框影片信息）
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
  final _seasonScrollCtrl = ScrollController();
  double _scrollOffset = 0;

  late MediaItem _item;
  bool _loading = true;
  bool _isFavorite = false;
  bool _overviewExpanded = false;

  int _selectedSourceIdx = 0;
  List<MediaItem> _seasons = [];
  final Map<String, GlobalKey> _seasonKeys = {};
  String? _selectedSeasonId;
  List<MediaItem> _episodes = [];
  bool _loadingEpisodes = false;
  bool _canScrollSeasonsLeft = false;
  bool _canScrollSeasonsRight = false;

  List<MediaItem> _similarItems = [];

  @override
  void initState() {
    super.initState();
    _item = widget.item;
    _isFavorite = widget.item.isFavorite;
    _scrollCtrl.addListener(_onScroll);
    _seasonScrollCtrl.addListener(_syncSeasonScrollArrows);
    HardwareKeyboard.instance.addHandler(_onDetailHardwareKey);
    _loadDetail();
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_onDetailHardwareKey);
    _scrollCtrl.removeListener(_onScroll);
    _scrollCtrl.dispose();
    _seasonScrollCtrl.removeListener(_syncSeasonScrollArrows);
    _seasonScrollCtrl.dispose();
    super.dispose();
  }

  void _syncSeasonScrollArrows() {
    if (!mounted || !_seasonScrollCtrl.hasClients) return;
    final pos = _seasonScrollCtrl.position;
    final left = pos.pixels > 4;
    final right = pos.pixels < pos.maxScrollExtent - 4;
    if (left != _canScrollSeasonsLeft || right != _canScrollSeasonsRight) {
      setState(() {
        _canScrollSeasonsLeft = left;
        _canScrollSeasonsRight = right;
      });
    }
  }

  void _scrollSeasonBarBy(double delta) {
    if (!_seasonScrollCtrl.hasClients) return;
    final pos = _seasonScrollCtrl.position;
    final target = (pos.pixels + delta).clamp(0.0, pos.maxScrollExtent);
    _seasonScrollCtrl.animateTo(
      target,
      duration: const Duration(milliseconds: 260),
      curve: Curves.easeOutCubic,
    );
  }

  void _scrollSeasonIntoView(String seasonId) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final ctx = _seasonKeys[seasonId]?.currentContext;
      if (ctx != null) {
        Scrollable.ensureVisible(
          ctx,
          alignment: 0.45,
          duration: const Duration(milliseconds: 260),
          curve: Curves.easeOutCubic,
        );
      } else if (_seasonScrollCtrl.hasClients && _seasons.isNotEmpty) {
        final idx = _seasons.indexWhere((s) => s.id == seasonId);
        if (idx >= 0) {
          final maxExt = _seasonScrollCtrl.position.maxScrollExtent;
          final frac = _seasons.length > 1
              ? (idx / (_seasons.length - 1)).clamp(0.0, 1.0)
              : 0.0;
          _seasonScrollCtrl.animateTo(
            maxExt * frac,
            duration: const Duration(milliseconds: 260),
            curve: Curves.easeOutCubic,
          );
        }
      }
      _syncSeasonScrollArrows();
    });
  }

  void _stepSeason(int delta) {
    if (_seasons.length <= 1) return;
    final curIdx = _seasons.indexWhere((s) => s.id == _selectedSeasonId);
    final baseIdx = curIdx < 0 ? 0 : curIdx;
    final nextIdx = (baseIdx + delta).clamp(0, _seasons.length - 1);
    if (nextIdx == curIdx) return;
    final target = _seasons[nextIdx];
    unawaited(_selectSeason(target.id));
    _scrollSeasonIntoView(target.id);
  }

  bool _onDetailHardwareKey(KeyEvent event) {
    if (!mounted || event is! KeyDownEvent || _seasons.length <= 1) {
      return false;
    }
    final route = ModalRoute.of(context);
    if (route != null && !route.isCurrent) return false;
    final focusWidget = FocusManager.instance.primaryFocus?.context?.widget;
    if (focusWidget is EditableText) return false;
    // 桌面端（Windows / Linux / macOS）在剧集详情页直接支持左右方向键切换多季，彻底解决十几季无法切换问题
    if (!DesktopWindowService.isDesktopPlatform) return false;
    if (event.logicalKey == LogicalKeyboardKey.arrowRight) {
      _stepSeason(1);
      return true;
    }
    if (event.logicalKey == LogicalKeyboardKey.arrowLeft) {
      _stepSeason(-1);
      return true;
    }
    return false;
  }

  void _onScroll() {
    if (!mounted) return;
    setState(() => _scrollOffset = _scrollCtrl.offset);
  }

  Future<void> _loadDetail() async {
    final adapter = widget.appState.adapter;
    if (adapter == null) return;
    final initialIsSeries = _item.type == MediaItemType.series;
    // 剧集页并行拉取详情与分季/选集列表，缩短半秒以上加载等待
    final seasonsFut = initialIsSeries ? _loadSeasons(_item.id) : null;
    try {
      final full = await adapter.getItemDetail(_item.id);
      if (!mounted) return;
      setState(() {
        _item = full;
        _isFavorite = full.isFavorite;
        _loading = false;
      });
      _loadSimilar(full);
      if (full.type == MediaItemType.series) {
        if (seasonsFut != null) {
          await seasonsFut;
        } else {
          await _loadSeasons(full.id);
        }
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
      setState(() {
        _seasons = seasons;
        _seasonKeys.clear();
        for (final s in seasons) {
          _seasonKeys[s.id] = GlobalKey();
        }
      });
      WidgetsBinding.instance.addPostFrameCallback((_) => _syncSeasonScrollArrows());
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
    if ((_item.isDiyItem || target.isDiyItem) && !widget.appState.canPlayDiy) {
      showDiyUpgradeSheet(context);
      return;
    }
    Navigator.of(context).push(
      PlayerPageRoute<void>(
        builder: (_) => PlayerScreen(
          appState: widget.appState,
          item: target,
          initialMediaSourceId: mediaSourceId,
          playlist: _item.type == MediaItemType.series ? _episodes : null,
        ),
      ),
    );
  }

  void _openDownloads() {
    Navigator.of(context).push(
      CinemaPageRoute<void>(
        builder: (_) => DownloadsScreen(appState: widget.appState),
      ),
    );
  }

  Future<void> _handleDownloadItem(
    MediaItem target, {
    MediaSourceInfo? preferredSource,
  }) async {
    if ((_item.isDiyItem || target.isDiyItem) && !widget.appState.canPlayDiy) {
      await showDiyUpgradeSheet(context);
      return;
    }
    final profile = widget.appState.activeProfile;
    if (profile == null) return;
    if (!DownloadService.canDownloadForProfile(profile)) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(DownloadService.basicTierBlockedMessage),
          duration: Duration(seconds: 4),
        ),
      );
      return;
    }

    final svc = DownloadService.instance;
    final existing = svc.findByItemId(
      target.id,
      mediaSourceId: preferredSource?.id,
    );
    if (existing != null) {
      if (existing.status == DownloadStatus.completed) {
        final offlineItem = svc.toOfflineMediaItem(existing);
        if (!mounted) return;
        Navigator.of(context).push(
          PlayerPageRoute<void>(
            builder: (_) => PlayerScreen(
              appState: widget.appState,
              item: offlineItem,
            ),
          ),
        );
        return;
      }
      if (existing.isActive) {
        _openDownloads();
        return;
      }
      svc.resume(existing.id);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('已继续下载「${target.displayTitle}」'),
            action: SnackBarAction(label: '查看', onPressed: _openDownloads),
          ),
        );
      }
      return;
    }

    MediaSourceInfo? source = preferredSource ??
        (target.mediaSources.isNotEmpty ? target.mediaSources.first : null);
    if (source == null || source.streamUrl.isEmpty) {
      final adapter = widget.appState.adapter;
      if (adapter == null) return;
      try {
        final info = await adapter.getPlaybackInfo(target.id);
        source = info.primarySource;
      } catch (_) {}
    }
    if (source == null || source.streamUrl.isEmpty) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('未获取到可下载的媒体源，请稍后重试')),
        );
      }
      return;
    }

    try {
      await svc.enqueue(profile: profile, item: target, source: source);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('已加入离线下载：${target.displayTitle}'),
          action: SnackBarAction(label: '管理下载', onPressed: _openDownloads),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(e.toString().replaceFirst('Exception: ', ''))),
      );
    }
  }

  Widget _buildDownloadActionButton({
    required MediaItem target,
    MediaSourceInfo? source,
    required bool isWide,
    bool compact = false,
  }) {
    final canDownload =
        DownloadService.canDownloadForProfile(widget.appState.activeProfile);
    return AnimatedBuilder(
      animation: DownloadService.instance,
      builder: (context, _) {
        final task = DownloadService.instance.findByItemId(
          target.id,
          mediaSourceId: source?.id,
        );
        final status = task?.status;

        Widget iconWidget;
        String label = '下载';
        Color borderColor = Colors.white.withValues(alpha: 0.18);
        if (status == DownloadStatus.completed) {
          iconWidget = const Icon(
            CupertinoIcons.checkmark_alt_circle_fill,
            size: 19,
            color: DongwenColors.success,
          );
          label = '已缓存';
          borderColor = DongwenColors.success.withValues(alpha: 0.45);
        } else if (status == DownloadStatus.downloading ||
            status == DownloadStatus.queued) {
          final prog = (task != null && task.totalBytes > 0) ? task.progress : null;
          iconWidget = SizedBox(
            width: 18,
            height: 18,
            child: CircularProgressIndicator(
              value: prog,
              strokeWidth: 2.2,
              color: DongwenColors.accent,
              backgroundColor: Colors.white24,
            ),
          );
          label = prog != null ? '${(prog * 100).round()}%' : '队列中';
          borderColor = DongwenColors.accent.withValues(alpha: 0.45);
        } else if (status == DownloadStatus.paused ||
            status == DownloadStatus.failed) {
          iconWidget = Icon(
            CupertinoIcons.arrow_clockwise,
            size: 18,
            color: status == DownloadStatus.failed
                ? DongwenColors.danger
                : DongwenColors.warning,
          );
          label = status == DownloadStatus.failed ? '重试' : '继续';
        } else {
          iconWidget = Icon(
            CupertinoIcons.arrow_down_to_line,
            size: compact ? 18 : 19,
            color: canDownload
                ? (compact ? context.dw.textSecondary : Colors.white)
                : (compact ? context.dw.textFaint : Colors.white54),
          );
        }

        if (compact) {
          return IconButton(
            tooltip: status == DownloadStatus.completed ? '离线播放' : '离线下载',
            onPressed: () => unawaited(
              _handleDownloadItem(target, preferredSource: source),
            ),
            icon: iconWidget,
          );
        }

        if (!isWide) {
          return CinemaPressScale(
            onTap: () => unawaited(
              _handleDownloadItem(target, preferredSource: source),
            ),
            child: Container(
              width: 48,
              height: 48,
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: borderColor, width: 0.6),
              ),
              alignment: Alignment.center,
              child: iconWidget,
            ),
          );
        }

        return CinemaPressScale(
          onTap: () => unawaited(
            _handleDownloadItem(target, preferredSource: source),
          ),
          child: Container(
            height: 44,
            padding: const EdgeInsets.symmetric(horizontal: 16),
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: 0.14),
              borderRadius: BorderRadius.circular(11),
              border: Border.all(color: borderColor, width: 0.6),
            ),
            alignment: Alignment.center,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                iconWidget,
                const SizedBox(width: 6),
                Text(
                  label,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 14,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ],
            ),
          ),
        );
      },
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

  void _showVersionPicker(List<MediaSourceInfo> sources) {
    final dw = context.dw;
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (ctx) {
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 0, 14, 14),
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 460),
                child: Container(
                  decoration: BoxDecoration(
                    color: dw.isDark ? const Color(0xFF141416) : dw.canvas,
                    borderRadius: BorderRadius.circular(22),
                    border: Border.all(color: dw.hairline, width: 0.6),
                  ),
                  padding: const EdgeInsets.fromLTRB(18, 12, 18, 18),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Center(
                        child: Container(
                          width: 36,
                          height: 4,
                          decoration: BoxDecoration(
                            color: dw.textFaint,
                            borderRadius: BorderRadius.circular(99),
                          ),
                        ),
                      ),
                      const SizedBox(height: 16),
                      Text(
                        '选择片源版本与码率',
                        style: TextStyle(
                          fontSize: 16.5,
                          fontWeight: FontWeight.w700,
                          color: dw.textPrimary,
                        ),
                      ),
                      const SizedBox(height: 12),
                      Container(
                        decoration: BoxDecoration(
                          color: dw.surface,
                          borderRadius: BorderRadius.circular(14),
                        ),
                        child: Column(
                          children: [
                            for (int i = 0; i < sources.length; i++) ...[
                              InkWell(
                                borderRadius: BorderRadius.vertical(
                                  top: i == 0
                                      ? const Radius.circular(14)
                                      : Radius.zero,
                                  bottom: i == sources.length - 1
                                      ? const Radius.circular(14)
                                      : Radius.zero,
                                ),
                                onTap: () {
                                  setState(() => _selectedSourceIdx = i);
                                  Navigator.of(ctx).pop();
                                },
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 16,
                                    vertical: 13,
                                  ),
                                  child: Row(
                                    children: [
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            Text(
                                              sources[i].versionSummary,
                                              style: TextStyle(
                                                fontSize: 14.5,
                                                fontWeight: FontWeight.w600,
                                                color: dw.textPrimary,
                                              ),
                                            ),
                                            if (sources[i].name.isNotEmpty)
                                              Padding(
                                                padding:
                                                    const EdgeInsets.only(top: 3),
                                                child: Text(
                                                  sources[i].name,
                                                  maxLines: 1,
                                                  overflow:
                                                      TextOverflow.ellipsis,
                                                  style: TextStyle(
                                                    fontSize: 11.5,
                                                    color: dw.textMuted,
                                                  ),
                                                ),
                                              ),
                                          ],
                                        ),
                                      ),
                                      if (i == _selectedSourceIdx)
                                        Icon(
                                          CupertinoIcons.checkmark_alt,
                                          size: 18,
                                          color: dw.accent,
                                        ),
                                    ],
                                  ),
                                ),
                              ),
                              if (i < sources.length - 1)
                                Divider(
                                  height: 0.5,
                                  thickness: 0.5,
                                  indent: 16,
                                  color: dw.separator,
                                ),
                            ],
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
      },
    );
  }

  Widget _buildDetailHeroArtwork({
    required String? artwork,
    required Map<String, String> headers,
    required bool isWide,
    required bool usePortraitPoster,
  }) {
    if (artwork == null || artwork.isEmpty) {
      return Container(color: DongwenColors.bgElevatedDark);
    }
    if (!isWide && !usePortraitPoster) {
      return _buildMobileBackdropFallback(artwork, headers);
    }
    final fallbackBackdrop = _item.backdropUrl;
    final image = CachedNetworkImage(
      imageUrl: artwork,
      httpHeaders: headers,
      fit: BoxFit.cover,
      filterQuality: FilterQuality.medium,
      alignment: usePortraitPoster
          ? const Alignment(0, -0.35)
          : const Alignment(0, -0.2),
      placeholder: (_, __) => const CinemaShimmer(),
      errorWidget: (_, __, ___) {
        if (!isWide &&
            fallbackBackdrop != null &&
            fallbackBackdrop.isNotEmpty &&
            fallbackBackdrop != artwork) {
          return _buildMobileBackdropFallback(fallbackBackdrop, headers);
        }
        return Container(color: DongwenColors.bgElevatedDark);
      },
    );
    return ProgressiveBlurHeroArtwork(
      artwork: image,
      blurSigma: isWide ? 16.0 : 24.0,
      startFraction: isWide ? 0.62 : 0.40,
      fullBlurFraction: isWide ? 0.94 : 0.72,
    );
  }

  Widget _buildMobileBackdropFallback(
    String url,
    Map<String, String> headers,
  ) {
    return Stack(
      fit: StackFit.expand,
      children: [
        ImageFiltered(
          imageFilter: ImageFilter.blur(sigmaX: 26, sigmaY: 26),
          child: CachedNetworkImage(
            imageUrl: url,
            httpHeaders: headers,
            fit: BoxFit.cover,
            errorWidget: (_, __, ___) =>
                Container(color: DongwenColors.bgElevatedDark),
          ),
        ),
        const ColoredBox(color: Color(0x6B0A0F1E)),
        Align(
          alignment: const Alignment(0, -0.30),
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
                httpHeaders: headers,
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

  @override
  Widget build(BuildContext context) {
    final dw = context.dw;
    final headers =
        widget.appState.adapter?.imageHeaders ?? const <String, String>{};
    final size = MediaQuery.sizeOf(context);
    final isWide = size.width >= 800;
    final hPad = isWide ? 48.0 : 20.0;

    final artwork = isWide ? _item.landscapeHeroUrl : _item.portraitHeroUrl;
    final usePortraitPoster = !isWide && _item.hasPortraitPoster;
    final heroH = isWide
        ? (size.height * 0.65).clamp(480.0, 660.0)
        : (size.width * 1.42)
            .clamp(440.0, (size.height * 0.66).clamp(440.0, 620.0));

    final sources = _item.mediaSources;
    final currentSource = sources.isNotEmpty
        ? sources[_selectedSourceIdx.clamp(0, sources.length - 1)]
        : null;

    final parallaxY = _scrollOffset > 0 ? (_scrollOffset * 0.34) : 0.0;
    final pullScale = _scrollOffset < 0
        ? (1.0 + (-_scrollOffset / 360.0)).clamp(1.0, 1.24)
        : 1.0;
    final stickyBarOpacity =
        ((_scrollOffset - heroH * 0.54) / 100.0).clamp(0.0, 1.0);

    final heroRadius = dw.isDark
        ? BorderRadius.zero
        : const BorderRadius.vertical(bottom: Radius.circular(28));

    return DongwenAtmosphericCanvas(
      child: Scaffold(
        backgroundColor: Colors.transparent,
        body: Stack(
        children: [
          CustomScrollView(
            controller: _scrollCtrl,
            physics: const BouncingScrollPhysics(
              parent: AlwaysScrollableScrollPhysics(),
            ),
            slivers: [
              // 1. 纯净高画幅影院主舞台
              SliverToBoxAdapter(
                child: Container(
                  height: heroH,
                  decoration: BoxDecoration(
                    borderRadius: heroRadius,
                    boxShadow: !dw.isDark
                        ? [
                            BoxShadow(
                              color: Colors.black.withValues(alpha: 0.14),
                              blurRadius: 28,
                              offset: const Offset(0, 12),
                            ),
                          ]
                        : null,
                  ),
                  child: ClipRRect(
                    borderRadius: heroRadius,
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        Transform.translate(
                          offset: Offset(0, parallaxY),
                          child: Transform.scale(
                            scale: pullScale,
                            alignment: Alignment.topCenter,
                            child: _buildDetailHeroArtwork(
                              artwork: artwork,
                              headers: headers,
                              isWide: isWide,
                              usePortraitPoster: usePortraitPoster,
                            ),
                          ),
                        ),

                        // 顶部状态栏极淡保护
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
                                    Colors.black.withValues(alpha: 0.54),
                                    Colors.transparent,
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),

                        // 底部柔和电影渐黑幕（配合渐进式模糊层自然融入画布，保留氛围光感）
                        Positioned(
                          left: 0,
                          right: 0,
                          bottom: 0,
                          height: heroH * (isWide ? 0.60 : 0.58),
                          child: IgnorePointer(
                            child: DecoratedBox(
                              decoration: BoxDecoration(
                                gradient: LinearGradient(
                                  begin: Alignment.topCenter,
                                  end: Alignment.bottomCenter,
                                  colors: const [
                                    Color(0x000A0F1E),
                                    Color(0x520A0F1E),
                                    Color(0xCA0A0F1E),
                                    Color(0xFF0A0F1E),
                                  ],
                                  stops: const [0.0, 0.40, 0.78, 1.0],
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
                                      Colors.black.withValues(alpha: 0.68),
                                      Colors.black.withValues(alpha: 0.2),
                                      Colors.transparent,
                                    ],
                                    stops: const [0.0, 0.55, 1.0],
                                  ),
                                ),
                              ),
                            ),
                          ),

                        // 极简排印：ClearLogo + 单行信息 + 紧凑单色规格徽标 + 行动条
                        Positioned(
                          left: hPad,
                          right: isWide ? size.width * 0.34 : hPad,
                          bottom: 26,
                          child: StaggeredEntrance(
                            duration: const Duration(milliseconds: 420),
                            offsetY: 16,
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
                                CinemaSpecBadges(
                                  source: currentSource,
                                  isRemux: _item.isRemux,
                                  onDark: true,
                                  centered: !isWide,
                                ),
                                const SizedBox(height: 20),
                                _buildActionRow(sources, currentSource, isWide),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),

              // 2. 杂志感呼吸正文区（无多余蓝框/灰框：3 行折叠简介 + 极细规格信息行）
              SliverToBoxAdapter(
                child: Padding(
                  padding: EdgeInsets.fromLTRB(
                    hPad,
                    dw.isDark ? 14 : 24,
                    hPad,
                    22,
                  ),
                  child: StaggeredEntrance(
                    delay: const Duration(milliseconds: 90),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        _buildCollapsibleOverview(dw),
                        if (currentSource != null) ...[
                          const SizedBox(height: 18),
                          _buildMinimalFileStrip(sources, currentSource, dw),
                        ],
                      ],
                    ),
                  ),
                ),
              ),

              // 3. 剧集分季选集（无框极简列表）
              if (_item.type == MediaItemType.series)
                SliverToBoxAdapter(
                  child: Padding(
                    padding: EdgeInsets.fromLTRB(hPad, 0, hPad, 26),
                    child: _buildSeriesSection(headers, isWide, dw),
                  ),
                ),

              // 4. 演职员表（直接悬浮于画布，零卡片累赘）
              if (_item.people.isNotEmpty)
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.only(bottom: 24),
                    child: StaggeredEntrance(
                      delay: const Duration(milliseconds: 140),
                      child: CinemaRail(
                        title: '演职员',
                        horizontalPadding: hPad,
                        height: 134,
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
                      delay: const Duration(milliseconds: 190),
                      child: CinemaRail(
                        title: '更多类似影片',
                        horizontalPadding: hPad,
                        height: (isWide ? 140.0 : 108.0) * 1.5 + 30,
                        spacing: isWide ? 14 : 11,
                        itemCount: _similarItems.length,
                        itemBuilder: (_, i) => PosterCard(
                          item: _similarItems[i],
                          width: isWide ? 140.0 : 108.0,
                          imageHeaders: headers,
                          onTap: () => _openSimilar(_similarItems[i]),
                        ),
                      ),
                    ),
                  ),
                ),

              // 6. Apple TV+ 风格底部静谧无框「影片信息」
              SliverToBoxAdapter(
                child: Padding(
                  padding: EdgeInsets.fromLTRB(hPad, 0, hPad, 40),
                  child: _buildQuietCreditsFooter(currentSource, dw),
                ),
              ),

              if (_loading)
                const SliverToBoxAdapter(
                  child: Padding(
                    padding: EdgeInsets.symmetric(vertical: 16),
                    child: Center(child: CupertinoActivityIndicator()),
                  ),
                ),
            ],
          ),

          // 上滑渐显毛玻璃悬浮顶栏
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
                          : Colors.black.withValues(alpha: 0.44),
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: stickyBarOpacity > 0.5 && !dw.isDark
                            ? Colors.black.withValues(alpha: 0.08)
                            : Colors.white.withValues(alpha: 0.16),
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
        maxHeight: isWide ? 106 : 82,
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
      if (_item.genres.isNotEmpty) _item.genres.take(2).join(' / '),
      if (_item.runtimeText.isNotEmpty) _item.runtimeText,
    ];

    return Wrap(
      alignment: centered ? WrapAlignment.center : WrapAlignment.start,
      spacing: 8,
      runSpacing: 4,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        if (_item.communityRating != null && _item.communityRating! > 0)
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
                _item.communityRating!.toStringAsFixed(1),
                style: const TextStyle(
                  fontSize: 13,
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
              color: Colors.white.withValues(alpha: 0.8),
            ),
          ),
      ],
    );
  }

  Widget _buildActionRow(
    List<MediaSourceInfo> sources,
    MediaSourceInfo? currentSource,
    bool isWide,
  ) {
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

    Widget buildVersionBtn({bool fullWidth = false}) {
      if (sources.length <= 1) return const SizedBox.shrink();
      final label = currentSource?.resolutionTag.isNotEmpty == true
          ? '${currentSource!.resolutionTag} 版本'
          : '${sources.length} 版本';
      return CinemaPressScale(
        onTap: () => _showVersionPicker(sources),
        child: Container(
          height: isWide ? 44 : 46,
          width: fullWidth ? double.infinity : null,
          padding: const EdgeInsets.symmetric(horizontal: 14),
          decoration: BoxDecoration(
            color: Colors.white.withValues(alpha: 0.14),
            borderRadius: BorderRadius.circular(isWide ? 11 : 14),
            border: Border.all(
              color: Colors.white.withValues(alpha: 0.18),
              width: 0.6,
            ),
          ),
          alignment: Alignment.center,
          child: Row(
            mainAxisSize: fullWidth ? MainAxisSize.max : MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Flexible(
                child: Text(
                  fullWidth ? '切换片源 · $label' : label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  softWrap: false,
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: Colors.white,
                  ),
                ),
              ),
              const SizedBox(width: 4),
              const Icon(
                CupertinoIcons.chevron_up_chevron_down,
                size: 12,
                color: Colors.white70,
              ),
            ],
          ),
        ),
      );
    }

    if (!isWide) {
      final playButton = CinemaPressScale(
        onTap: targetToPlay == null
            ? null
            : () => _startPlay(
                  targetToPlay,
                  mediaSourceId: isSeries ? null : currentSource?.id,
                ),
        child: Container(
          height: 48,
          padding: const EdgeInsets.symmetric(horizontal: 14),
          decoration: BoxDecoration(
            color: targetToPlay == null ? Colors.white38 : Colors.white,
            borderRadius: BorderRadius.circular(14),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.3),
                blurRadius: 14,
                offset: const Offset(0, 5),
              ),
            ],
          ),
          alignment: Alignment.center,
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(
                CupertinoIcons.play_fill,
                size: 16,
                color: Colors.black,
              ),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  playLabel,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  softWrap: false,
                  style: const TextStyle(
                    color: Colors.black,
                    fontSize: 15.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
        ),
      );

      final favButton = CinemaPressScale(
        onTap: _toggleFav,
        child: Container(
          width: 48,
          height: 48,
          decoration: BoxDecoration(
            color: Colors.white.withValues(alpha: 0.14),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: Colors.white.withValues(alpha: 0.18),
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
      );

      return LayoutBuilder(
        builder: (context, constraints) {
          final hasVersion = sources.length > 1;
          final hasDownload = !isSeries && !kIsWeb;
          // 窄屏竖屏有多版本时，若强行排成一行会挤压主播放按钮导致「继续播放 08:24」与「4K 版本」重叠；
          // 宽度不足时将多版本按钮自然折到第二行，保证任意宽度均不重叠、不截断。
          final stackVersionRow = hasVersion && constraints.maxWidth < 430;
          final primaryRow = Row(
            children: [
              Expanded(child: playButton),
              if (hasVersion && !stackVersionRow) ...[
                const SizedBox(width: 10),
                buildVersionBtn(),
              ],
              if (hasDownload) ...[
                const SizedBox(width: 10),
                _buildDownloadActionButton(
                  target: _item,
                  source: currentSource,
                  isWide: false,
                ),
              ],
              const SizedBox(width: 10),
              favButton,
            ],
          );
          if (!stackVersionRow) return primaryRow;
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              primaryRow,
              const SizedBox(height: 10),
              buildVersionBtn(fullWidth: true),
            ],
          );
        },
      );
    }

    return Wrap(
      spacing: 10,
      runSpacing: 10,
      crossAxisAlignment: WrapCrossAlignment.center,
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
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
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
        if (sources.length > 1) buildVersionBtn(),
        if (!isSeries && !kIsWeb)
          _buildDownloadActionButton(
            target: _item,
            source: currentSource,
            isWide: true,
          ),
        CinemaPressScale(
          onTap: _toggleFav,
          child: Container(
            height: 44,
            padding: const EdgeInsets.symmetric(horizontal: 18),
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: 0.14),
              borderRadius: BorderRadius.circular(11),
              border: Border.all(
                color: Colors.white.withValues(alpha: 0.18),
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

  /// 极简可折叠简介（无外框，呼吸感排印，默认 3 行）
  Widget _buildCollapsibleOverview(DongwenPalette dw) {
    final text = _item.overview.trim();
    if (text.isEmpty && _item.tagline.isEmpty) return const SizedBox.shrink();
    final isLong = text.length > 76;

    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 760),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (_item.tagline.isNotEmpty) ...[
            Text(
              _item.tagline,
              style: TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w600,
                letterSpacing: -0.1,
                color: dw.textPrimary,
              ),
            ),
            const SizedBox(height: 8),
          ],
          if (text.isNotEmpty)
            AnimatedSize(
              duration: const Duration(milliseconds: 260),
              curve: Curves.easeOutCubic,
              alignment: Alignment.topLeft,
              child: Text(
                text,
                maxLines: _overviewExpanded ? null : 3,
                overflow: _overviewExpanded
                    ? TextOverflow.visible
                    : TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 14.2,
                  height: 1.68,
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
                      _overviewExpanded ? '收起' : '更多',
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: dw.accent,
                      ),
                    ),
                    const SizedBox(width: 2),
                    Icon(
                      _overviewExpanded
                          ? CupertinoIcons.chevron_up
                          : CupertinoIcons.chevron_down,
                      size: 12,
                      color: dw.accent,
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }

  /// 重构后的高质感磨砂媒体规格卡（自适应网格无截断 + 图标化视觉层次 + 多版本切换条）
  Widget _buildMinimalFileStrip(
    List<MediaSourceInfo> sources,
    MediaSourceInfo src,
    DongwenPalette dw,
  ) {
    final metrics = <(IconData, String, String, Color?)>[
      if (src.sizeLabel.isNotEmpty)
        (CupertinoIcons.archivebox, '体积', src.sizeLabel, null),
      if (src.bitrateLabel.isNotEmpty)
        (CupertinoIcons.speedometer, '码率', src.bitrateLabel, DongwenColors.accentSoft),
      if (src.videoCodecTag.isNotEmpty)
        (CupertinoIcons.film, '视频编码', src.videoCodecTag, null),
      if (src.container.isNotEmpty)
        (CupertinoIcons.doc_richtext, '封装格式', src.container.toUpperCase(), null),
      if (src.audioTag.isNotEmpty)
        (CupertinoIcons.waveform, '音频规格', src.audioTag, dw.gold),
      if (src.subtitleTracks.isNotEmpty)
        (CupertinoIcons.captions_bubble, '字幕轨道', '${src.subtitleTracks.length} 条', null),
    ];
    if (metrics.isEmpty && sources.length <= 1) return const SizedBox.shrink();

    final cardTint = dw.isDark
        ? const Color(0xB813192A)
        : Colors.white.withValues(alpha: 0.88);
    final cardBorder = dw.isDark
        ? Colors.white.withValues(alpha: 0.10)
        : dw.hairline;
    final tileFill = dw.isDark
        ? Colors.white.withValues(alpha: 0.045)
        : Colors.black.withValues(alpha: 0.035);
    final tileBorder = dw.isDark
        ? Colors.white.withValues(alpha: 0.07)
        : Colors.black.withValues(alpha: 0.06);

    return GlassSurface(
      borderRadius: BorderRadius.circular(16),
      blur: 20,
      tint: cardTint,
      borderColor: cardBorder,
      padding: const EdgeInsets.fromLTRB(14, 13, 14, 13),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (metrics.isNotEmpty)
            LayoutBuilder(
              builder: (_, constraints) {
                final maxW = constraints.maxWidth;
                final cols = maxW >= 540 ? 6 : (maxW >= 300 ? 3 : 2);
                const gap = 10.0;
                final tileW = (maxW - gap * (cols - 1)) / cols;
                return Wrap(
                  spacing: gap,
                  runSpacing: 10,
                  children: [
                    for (final m in metrics)
                      SizedBox(
                        width: tileW,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 8,
                          ),
                          decoration: BoxDecoration(
                            color: tileFill,
                            borderRadius: BorderRadius.circular(11),
                            border: Border.all(
                              color: tileBorder,
                              width: 0.5,
                            ),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Row(
                                children: [
                                  Icon(
                                    m.$1,
                                    size: 11.5,
                                    color: (m.$4 ?? dw.textFaint)
                                        .withValues(alpha: 0.85),
                                  ),
                                  const SizedBox(width: 4),
                                  Expanded(
                                    child: Text(
                                      m.$2,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 10.5,
                                        color: dw.textFaint,
                                        letterSpacing: 0.2,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 4),
                              Text(
                                m.$3,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w700,
                                  fontFeatures: const [
                                    FontFeature.tabularFigures(),
                                  ],
                                  color: m.$4 ?? dw.textPrimary,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                  ],
                );
              },
            ),
          if (sources.length > 1) ...[
            if (metrics.isNotEmpty) ...[
              const SizedBox(height: 11),
              Divider(height: 0.5, thickness: 0.5, color: dw.separator),
              const SizedBox(height: 10),
            ],
            CinemaPressScale(
              pressedScale: 0.985,
              onTap: () => _showVersionPicker(sources),
              child: Row(
                children: [
                  Icon(
                    CupertinoIcons.layers_alt_fill,
                    size: 14,
                    color: dw.gold,
                  ),
                  const SizedBox(width: 7),
                  Expanded(
                    child: Text(
                      '多码率片源 · 当前 ${src.resolutionTag.isNotEmpty ? src.resolutionTag : src.sizeLabel}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        color: dw.textSecondary,
                      ),
                    ),
                  ),
                  Text(
                    '切换 (${sources.length})',
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w700,
                      color: dw.accent,
                    ),
                  ),
                  const SizedBox(width: 2),
                  Icon(
                    CupertinoIcons.chevron_right,
                    size: 13,
                    color: dw.accent,
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  /// 底部 Apple TV+ 风格极简无框影片信息区
  Widget _buildQuietCreditsFooter(MediaSourceInfo? src, DongwenPalette dw) {
    final directors = _item.people
        .where((p) => p.type.toLowerCase() == 'director')
        .map((p) => p.name)
        .take(3)
        .join(' / ');

    final audioSummary = src == null
        ? ''
        : (src.audioTracks.isNotEmpty
            ? src.audioTracks.take(3).map((a) => a.displayLabel).join(' / ')
            : src.audioTag);

    final rows = <(String, String)>[
      if (directors.isNotEmpty) ('导演', directors),
      if (_item.studios.isNotEmpty) ('制片', _item.studios.take(3).join(' · ')),
      if (audioSummary.isNotEmpty) ('音轨', audioSummary),
      if (src != null && src.subtitleTracks.isNotEmpty)
        ('字幕', '共 ${src.subtitleTracks.length} 条可选字幕'),
      if (src != null && src.name.isNotEmpty) ('片源', src.name),
    ];

    if (rows.isEmpty) return const SizedBox.shrink();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Divider(height: 0.5, thickness: 0.5, color: dw.separator),
        const SizedBox(height: 18),
        Text(
          '影片信息',
          style: TextStyle(
            fontSize: 17,
            fontWeight: FontWeight.w700,
            letterSpacing: -0.2,
            color: dw.textPrimary,
          ),
        ),
        const SizedBox(height: 12),
        for (int i = 0; i < rows.length; i++) ...[
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 7),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  width: 48,
                  child: Text(
                    rows[i].$1,
                    style: TextStyle(
                      fontSize: 12.5,
                      color: dw.textMuted,
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    rows[i].$2,
                    style: TextStyle(
                      fontSize: 13,
                      color: dw.textSecondary,
                      height: 1.45,
                    ),
                  ),
                ),
              ],
            ),
          ),
          if (i < rows.length - 1)
            Divider(height: 0.5, thickness: 0.5, color: dw.separator),
        ],
      ],
    );
  }

  Widget _buildPersonCard(
    MediaPerson p,
    Map<String, String> headers,
    DongwenPalette dw,
  ) {
    return SizedBox(
      width: 82,
      child: Column(
        children: [
          Container(
            width: 70,
            height: 70,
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
                      filterQuality: FilterQuality.medium,
                      placeholder: (_, __) => const CinemaShimmer(),
                      errorWidget: (_, __, ___) => _personInitial(p.name, dw),
                    )
                  : _personInitial(p.name, dw),
            ),
          ),
          const SizedBox(height: 7),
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

  void _showAllSeasonsPicker(DongwenPalette dw) {
    if (_seasons.isEmpty) return;
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (ctx) {
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 0, 14, 14),
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(
                  maxWidth: 520,
                  maxHeight: 480,
                ),
                child: Container(
                  decoration: BoxDecoration(
                    color: dw.isDark ? const Color(0xFF141822) : dw.canvas,
                    borderRadius: BorderRadius.circular(22),
                    border: Border.all(color: dw.hairline, width: 0.7),
                  ),
                  padding: const EdgeInsets.fromLTRB(18, 12, 18, 18),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Center(
                        child: Container(
                          width: 36,
                          height: 4,
                          decoration: BoxDecoration(
                            color: dw.textFaint,
                            borderRadius: BorderRadius.circular(99),
                          ),
                        ),
                      ),
                      const SizedBox(height: 14),
                      Row(
                        children: [
                          Text(
                            '选择季数（共 ${_seasons.length} 季）',
                            style: TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.w700,
                              color: dw.textPrimary,
                            ),
                          ),
                          const Spacer(),
                          IconButton(
                            onPressed: () => Navigator.of(ctx).pop(),
                            icon: Icon(
                              Icons.close_rounded,
                              size: 20,
                              color: dw.textMuted,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Flexible(
                        child: SingleChildScrollView(
                          child: Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: [
                              for (final s in _seasons)
                                Builder(
                                  builder: (_) {
                                    final active = s.id == _selectedSeasonId;
                                    return InkWell(
                                      key: ValueKey('season_picker_item_${s.id}'),
                                      borderRadius: BorderRadius.circular(10),
                                      onTap: () {
                                        Navigator.of(ctx).pop();
                                        unawaited(_selectSeason(s.id));
                                        _scrollSeasonIntoView(s.id);
                                      },
                                      child: Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 14,
                                          vertical: 9,
                                        ),
                                        decoration: BoxDecoration(
                                          color: active
                                              ? dw.accent.withValues(alpha: 0.22)
                                              : dw.surface,
                                          borderRadius:
                                              BorderRadius.circular(10),
                                          border: Border.all(
                                            color: active
                                                ? dw.accent
                                                : dw.hairline,
                                            width: active ? 1.2 : 0.6,
                                          ),
                                        ),
                                        child: Text(
                                          s.name,
                                          style: TextStyle(
                                            fontSize: 13.5,
                                            fontWeight: active
                                                ? FontWeight.w700
                                                : FontWeight.w500,
                                            color: active
                                                ? dw.accent
                                                : dw.textPrimary,
                                          ),
                                        ),
                                      ),
                                    );
                                  },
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
          ),
        );
      },
    );
  }

  Widget _seasonArrowButton({
    required Key key,
    required IconData icon,
    required String tooltip,
    required VoidCallback onTap,
    required DongwenPalette dw,
  }) {
    return Tooltip(
      message: tooltip,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          key: key,
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: SizedBox(
            width: 26,
            height: 28,
            child: Center(
              child: Icon(icon, size: 16, color: dw.textMuted),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildSeriesSection(
    Map<String, String> headers,
    bool isWide,
    DongwenPalette dw,
  ) {
    // 手机端原生左右触控滑动切季，绝不堆砌箭头与「共 N 季」胶囊遮挡排印；
    // 桌面宽屏在季数溢出时提供极简无框左右微箭头，并在超长剧集（≥8 季）时提供轻量文本跳季入口。
    final showLeftArrow = isWide && _canScrollSeasonsLeft;
    final showRightArrow = isWide && _canScrollSeasonsRight;
    final showAllPicker = isWide && _seasons.length >= 8;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (_seasons.isNotEmpty) ...[
          SizedBox(
            height: 40,
            child: Row(
              children: [
                if (showLeftArrow) ...[
                  _seasonArrowButton(
                    key: const ValueKey('detail_seasons_scroll_left'),
                    icon: CupertinoIcons.chevron_left,
                    tooltip: '向左查看前面季数',
                    onTap: () => _scrollSeasonBarBy(-260),
                    dw: dw,
                  ),
                  const SizedBox(width: 4),
                ],
                Expanded(
                  child: Listener(
                    onPointerSignal: (event) {
                      if (event is PointerScrollEvent &&
                          _seasonScrollCtrl.hasClients &&
                          _seasonScrollCtrl.position.maxScrollExtent > 0) {
                        final rawDelta = event.scrollDelta.dx.abs() > 0.1
                            ? event.scrollDelta.dx
                            : event.scrollDelta.dy;
                        if (rawDelta.abs() > 0.1) {
                          GestureBinding.instance.pointerSignalResolver
                              .register(event, (PointerSignalEvent e) {
                            if (!_seasonScrollCtrl.hasClients) return;
                            final pos = _seasonScrollCtrl.position;
                            final next = (pos.pixels + rawDelta)
                                .clamp(0.0, pos.maxScrollExtent);
                            _seasonScrollCtrl.jumpTo(next);
                            _syncSeasonScrollArrows();
                          });
                        }
                      }
                    },
                    child: NotificationListener<ScrollMetricsNotification>(
                      onNotification: (_) {
                        _syncSeasonScrollArrows();
                        return false;
                      },
                      child: ListView.separated(
                        key: const ValueKey('detail_seasons_list'),
                        controller: _seasonScrollCtrl,
                        padding: EdgeInsets.zero,
                        physics: const BouncingScrollPhysics(),
                        scrollDirection: Axis.horizontal,
                        itemCount: _seasons.length,
                        separatorBuilder: (_, __) => const SizedBox(width: 20),
                        itemBuilder: (_, i) {
                          final s = _seasons[i];
                          final active = s.id == _selectedSeasonId;
                          return MouseRegion(
                            cursor: SystemMouseCursors.click,
                            child: Focus(
                              onKeyEvent: (_, ev) {
                                if (ev is! KeyDownEvent) {
                                  return KeyEventResult.ignored;
                                }
                                if (ev.logicalKey ==
                                    LogicalKeyboardKey.arrowRight) {
                                  _stepSeason(1);
                                  return KeyEventResult.handled;
                                }
                                if (ev.logicalKey ==
                                    LogicalKeyboardKey.arrowLeft) {
                                  _stepSeason(-1);
                                  return KeyEventResult.handled;
                                }
                                if (ev.logicalKey == LogicalKeyboardKey.enter ||
                                    ev.logicalKey ==
                                        LogicalKeyboardKey.select ||
                                    ev.logicalKey == LogicalKeyboardKey.space) {
                                  unawaited(_selectSeason(s.id));
                                  return KeyEventResult.handled;
                                }
                                return KeyEventResult.ignored;
                              },
                              child: GestureDetector(
                                key: _seasonKeys[s.id],
                                behavior: HitTestBehavior.opaque,
                                onTap: () {
                                  unawaited(_selectSeason(s.id));
                                  _scrollSeasonIntoView(s.id);
                                },
                                child: Column(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  children: [
                                    Text(
                                      s.name,
                                      style: TextStyle(
                                        fontSize: 15,
                                        fontWeight: active
                                            ? FontWeight.w700
                                            : FontWeight.w500,
                                        color: active
                                            ? dw.textPrimary
                                            : dw.textMuted,
                                      ),
                                    ),
                                    const SizedBox(height: 5),
                                    AnimatedContainer(
                                      duration:
                                          const Duration(milliseconds: 200),
                                      width: active ? 20 : 0,
                                      height: 2.5,
                                      decoration: BoxDecoration(
                                        color: dw.textPrimary,
                                        borderRadius: BorderRadius.circular(99),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          );
                        },
                      ),
                    ),
                  ),
                ),
                if (showRightArrow) ...[
                  const SizedBox(width: 4),
                  _seasonArrowButton(
                    key: const ValueKey('detail_seasons_scroll_right'),
                    icon: CupertinoIcons.chevron_right,
                    tooltip: '向右查看后续季数',
                    onTap: () => _scrollSeasonBarBy(260),
                    dw: dw,
                  ),
                ],
                if (showAllPicker) ...[
                  const SizedBox(width: 10),
                  MouseRegion(
                    cursor: SystemMouseCursors.click,
                    child: GestureDetector(
                      key: const ValueKey('detail_all_seasons_btn'),
                      behavior: HitTestBehavior.opaque,
                      onTap: () => _showAllSeasonsPicker(dw),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 4,
                          vertical: 6,
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              '共 ${_seasons.length} 季',
                              style: TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w500,
                                color: dw.textMuted,
                              ),
                            ),
                            const SizedBox(width: 3),
                            Icon(
                              CupertinoIcons.chevron_down,
                              size: 11,
                              color: dw.textFaint,
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 4),
        ],
        if (_loadingEpisodes)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 28),
            child: Center(child: CupertinoActivityIndicator()),
          )
        else
          ListView.separated(
            padding: EdgeInsets.zero,
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            itemCount: _episodes.length,
            separatorBuilder: (_, __) => Divider(
              height: 0.5,
              thickness: 0.5,
              color: dw.separator,
            ),
            itemBuilder: (_, i) {
              final ep = _episodes[i];
              return CinemaPressScale(
                pressedScale: 0.985,
                onTap: () => _startPlay(ep),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 12),
                  child: Row(
                    children: [
                      ClipRRect(
                        borderRadius: BorderRadius.circular(9),
                        child: SizedBox(
                          width: isWide ? 186 : 126,
                          height: isWide ? 105 : 71,
                          child: Stack(
                            fit: StackFit.expand,
                            children: [
                              if (ep.thumbUrl != null)
                                CachedNetworkImage(
                                  imageUrl: ep.thumbUrl!,
                                  httpHeaders: headers,
                                  fit: BoxFit.cover,
                                  filterQuality: FilterQuality.medium,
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
                                    size: 13,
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
                                    minHeight: 2.5,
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
                                      fontSize: 12,
                                      fontWeight: FontWeight.w700,
                                      color: dw.textMuted,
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
                                    size: 15,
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
                      if (!kIsWeb)
                        _buildDownloadActionButton(
                          target: ep,
                          isWide: isWide,
                          compact: true,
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
