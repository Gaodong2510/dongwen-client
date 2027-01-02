import 'dart:ui';

import 'package:flutter/cupertino.dart';

import '../models/media_models.dart';
import '../providers/app_state.dart';
import '../theme/dongwen_theme.dart';
import '../widgets/category_tile.dart';
import '../widgets/cinema_motion.dart';
import '../widgets/cinema_rail.dart';
import '../widgets/continue_card.dart';
import '../widgets/hero_banner.dart';
import '../widgets/line_switcher_sheet.dart';
import '../widgets/poster_card.dart';
import '../widgets/dongwen_pull_refresh.dart';
import 'collection_screen.dart';
import 'detail_screen.dart';
import 'diy_zone_screen.dart';
import 'player_screen.dart';

/// 2.0 旗舰影院级 120Hz 首屏：
/// - 视差主视觉舞台 + 滚动渐显毛玻璃顶栏（手机端）
/// - 骨架流光过渡 + 错峰弹性入场动效（继续观看 / 媒体库频道卡 / 最新入库 / 各分类精选横排）
class HomeScreen extends StatefulWidget {
  const HomeScreen({
    super.key,
    required this.appState,
    this.onOpenLibrary,
  });

  final AppState appState;
  final void Function(MediaLibrary library)? onOpenLibrary;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  final ScrollController _scrollCtrl = ScrollController();
  final ValueNotifier<double> _scrollOffset = ValueNotifier<double>(0);

  bool _loading = true;
  String? _error;
  int _loadedEpoch = -1;

  List<MediaLibrary> _libraries = [];
  List<MediaItem> _continueItems = [];
  List<MediaItem> _latestAll = [];
  final Map<String, List<MediaItem>> _latestByLib = {};

  @override
  void initState() {
    super.initState();
    _scrollCtrl.addListener(_onScroll);
    widget.appState.addListener(_onStateChanged);
    _load();
  }

  @override
  void dispose() {
    _scrollCtrl.removeListener(_onScroll);
    _scrollCtrl.dispose();
    _scrollOffset.dispose();
    widget.appState.removeListener(_onStateChanged);
    super.dispose();
  }

  void _onScroll() {
    if (!_scrollCtrl.hasClients) return;
    _scrollOffset.value = _scrollCtrl.offset;
  }

  void _onStateChanged() {
    if (widget.appState.sessionEpoch != _loadedEpoch) {
      _load();
    }
  }

  Future<void> _load() async {
    final adapter = widget.appState.adapter;
    if (adapter == null) return;
    final epoch = widget.appState.sessionEpoch;
    _loadedEpoch = epoch;
    if (mounted) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }

    try {
      final results = await Future.wait<dynamic>([
        adapter.getLibraries().catchError((_) => <MediaLibrary>[]),
        adapter.getContinueWatching(limit: 16).catchError((_) => <MediaItem>[]),
        adapter.getLatestItems(limit: 24).catchError((_) => <MediaItem>[]),
      ]);
      if (!mounted || widget.appState.sessionEpoch != epoch) return;

      final rawLibs = results[0] as List<MediaLibrary>;
      final diyLibs = rawLibs.where((l) => l.isDiyLibrary).toList();
      final otherLibs = rawLibs.where((l) => !l.isDiyLibrary).toList();
      final libs = [...diyLibs, ...otherLibs];
      if (libs.isNotEmpty) {
        widget.appState.updateCachedLibraries(libs);
      }
      final cont = results[1] as List<MediaItem>;
      final latest = results[2] as List<MediaItem>;

      setState(() {
        _libraries = libs;
        _continueItems = cont;
        _latestAll = latest;
        _latestByLib.clear();
        _loading = false;
      });

      // 分两波渐进并发加载：首屏可见的前 4 个频道先完成先上屏，避免单个大归档库拖慢整页海报墙
      Future<void> loadWave(Iterable<MediaLibrary> waveLibs) async {
        final waveMap = <String, List<MediaItem>>{};
        await Future.wait(
          waveLibs.map((lib) async {
            try {
              final list =
                  await adapter.getLatestItems(parentId: lib.id, limit: 12);
              if (list.isNotEmpty) {
                waveMap[lib.id] = list;
              }
            } catch (_) {}
          }),
        );
        if (!mounted || widget.appState.sessionEpoch != epoch) return;
        if (waveMap.isNotEmpty) {
          setState(() => _latestByLib.addAll(waveMap));
        }
      }

      final firstWave = libs.take(4).toList();
      final secondWave = libs.skip(4).toList();
      await loadWave(firstWave);
      if (secondWave.isNotEmpty) {
        await loadWave(secondWave);
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _loading = false;
      });
    }
  }

  List<MediaItem> get _heroSlides {
    final withBoth = _latestAll
        .where(
          (i) =>
              i.hasPortraitPoster &&
              i.backdropUrl != null &&
              i.backdropUrl!.isNotEmpty,
        )
        .toList();
    if (withBoth.length >= 3) return withBoth.take(6).toList();
    final withArt = _latestAll
        .where(
          (i) =>
              i.hasPortraitPoster ||
              (i.backdropUrl != null && i.backdropUrl!.isNotEmpty),
        )
        .toList();
    if (withArt.isNotEmpty) return withArt.take(6).toList();
    if (_latestAll.isNotEmpty) return _latestAll.take(6).toList();
    return _continueItems.take(6).toList();
  }

  String? _cleanArtForLibrary(MediaLibrary lib) {
    final items = _latestByLib[lib.id];
    if (items != null) {
      for (final it in items) {
        if (it.backdropUrl != null && it.backdropUrl!.isNotEmpty) {
          return it.backdropUrl;
        }
      }
      for (final it in items) {
        if (it.posterUrl != null && it.posterUrl!.isNotEmpty) {
          return it.posterUrl;
        }
      }
    }
    if (lib.imageUrl != null && lib.imageUrl!.isNotEmpty) {
      return lib.imageUrl;
    }
    return null;
  }

  void _openDetail(MediaItem item) {
    Navigator.of(context).push(
      CinemaPageRoute<void>(
        builder: (_) => item.type == MediaItemType.boxSet
            ? CollectionScreen(
                appState: widget.appState,
                collection: item,
              )
            : DetailScreen(
                appState: widget.appState,
                item: item,
              ),
      ),
    );
  }

  void _playItem(MediaItem item) {
    if (item.isDiyItem && !widget.appState.canPlayDiy) {
      showDiyUpgradeSheet(context);
      return;
    }
    if (item.type == MediaItemType.series) {
      _openDetail(item);
      return;
    }
    Navigator.of(context).push(
      PlayerPageRoute<void>(
        builder: (_) => PlayerScreen(
          appState: widget.appState,
          item: item,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final dw = context.dw;
    final adapter = widget.appState.adapter;
    final headers = adapter?.imageHeaders ?? const <String, String>{};
    final width = MediaQuery.sizeOf(context).width;
    final isWide = width >= 800;
    final hPad = isWide ? 40.0 : 16.0;
    // 黄金比例电影海报尺寸（手机一屏横排约显示 3 张完整高清海报 + 第 4 张自然露边，锐度与层次兼得）
    final cardW = isWide ? 140.0 : 108.0;
    final railH = cardW * 1.5 + 30;
    final posterSpacing = isWide ? 14.0 : 11.0;
    // 「继续观看」与媒体库卡片比例同步微调
    final contW = isWide ? 240.0 : 176.0;
    final contH = contW * 9 / 16 + 32;
    final catW = isWide ? 210.0 : 162.0;
    final catH = catW * 9 / 16 + 10;

    return Stack(
      children: [
        AnimatedSwitcher(
          duration: const Duration(milliseconds: 420),
          switchInCurve: Curves.easeOutCubic,
          child: (_loading && _latestAll.isEmpty)
              ? _buildCinemaSkeleton(isWide, hPad, cardW, dw)
              : (_error != null && _latestAll.isEmpty)
                  ? _buildErrorView(dw)
                  : DongwenPullRefresh(
                      key: const ValueKey('home_feed'),
                      onRefresh: _load,
                      backgroundColor: CupertinoColors.transparent,
                      topPadding: MediaQuery.paddingOf(context).top,
                      child: CustomScrollView(
                        controller: _scrollCtrl,
                        physics: const BouncingScrollPhysics(
                          parent: AlwaysScrollableScrollPhysics(),
                        ),
                        slivers: [
                          if (_heroSlides.isNotEmpty)
                            SliverToBoxAdapter(
                              child: HeroBanner(
                                items: _heroSlides,
                                imageHeaders: headers,
                                scrollOffset: _scrollOffset,
                                onPlay: _playItem,
                                onDetail: _openDetail,
                              ),
                            )
                          else
                            const SliverToBoxAdapter(
                              child: SizedBox(height: 68),
                            ),

                          // 1. 继续观看（收紧与大海报间距，尺寸精致紧凑）
                          if (_continueItems.isNotEmpty)
                            SliverToBoxAdapter(
                              child: StaggeredEntrance(
                                delay: const Duration(milliseconds: 60),
                                offsetY: 16,
                                child: Padding(
                                  padding: const EdgeInsets.only(
                                    top: 6,
                                    bottom: 18,
                                  ),
                                  child: CinemaRail(
                                    title: '继续观看',
                                    horizontalPadding: hPad,
                                    height: contH,
                                    spacing: 12,
                                    itemCount: _continueItems.length,
                                    itemBuilder: (_, i) {
                                      final item = _continueItems[i];
                                      return ContinueCard(
                                        item: item,
                                        width: contW,
                                        imageHeaders: headers,
                                        onPlay: () => _playItem(item),
                                        onDetail: () => _openDetail(item),
                                      );
                                    },
                                  ),
                                ),
                              ),
                            ),

                          // 2. 媒体库频道卡
                          if (_libraries.isNotEmpty)
                            SliverToBoxAdapter(
                              child: StaggeredEntrance(
                                delay: const Duration(milliseconds: 120),
                                offsetY: 16,
                                child: Padding(
                                  padding: EdgeInsets.only(
                                    top: _continueItems.isEmpty ? 8 : 0,
                                    bottom: 20,
                                  ),
                                  child: CinemaRail(
                                    title: '媒体库',
                                    horizontalPadding: hPad,
                                    height: catH,
                                    spacing: 14,
                                    itemCount: _libraries.length,
                                    itemBuilder: (_, i) {
                                      final lib = _libraries[i];
                                      return CategoryTile(
                                        library: lib,
                                        artUrl: _cleanArtForLibrary(lib),
                                        width: catW,
                                        imageHeaders: headers,
                                        onTap: () =>
                                            widget.onOpenLibrary?.call(lib),
                                      );
                                    },
                                  ),
                                ),
                              ),
                            ),

                          // 3. 最新入库
                          if (_latestAll.isNotEmpty)
                            SliverToBoxAdapter(
                              child: StaggeredEntrance(
                                delay: const Duration(milliseconds: 180),
                                offsetY: 20,
                                child: Padding(
                                  padding: const EdgeInsets.only(bottom: 24),
                                  child: CinemaRail(
                                    title: '最新入库',
                                    horizontalPadding: hPad,
                                    height: railH,
                                    spacing: posterSpacing,
                                    itemCount: _latestAll.length,
                                    itemBuilder: (_, i) => PosterCard(
                                      item: _latestAll[i],
                                      width: cardW,
                                      imageHeaders: headers,
                                      onTap: () => _openDetail(_latestAll[i]),
                                    ),
                                  ),
                                ),
                              ),
                            ),

                          // 4. 各片库精选横排（彩色艺术字分类标题）
                          for (int idx = 0; idx < _libraries.length; idx++)
                            if ((_latestByLib[_libraries[idx].id] ?? const [])
                                .isNotEmpty)
                              SliverToBoxAdapter(
                                child: StaggeredEntrance(
                                  delay: Duration(
                                    milliseconds:
                                        (210 + idx * 45).clamp(210, 460),
                                  ),
                                  offsetY: 18,
                                  child: Padding(
                                    padding: const EdgeInsets.only(bottom: 24),
                                    child: CinemaRail(
                                      title: _libraries[idx].name,
                                      artTitle: true,
                                      isRemux: _libraries[idx].isRemuxLibrary,
                                      subtitle: _libraries[idx].isDiyLibrary
                                          ? '典藏工坊 · 4K 杜比视界'
                                          : _libraries[idx].isRemuxLibrary
                                              ? '无损蓝光原盘'
                                              : null,
                                      horizontalPadding: hPad,
                                      height: railH,
                                      spacing: posterSpacing,
                                      onSeeAll: () => widget.onOpenLibrary
                                          ?.call(_libraries[idx]),
                                      itemCount:
                                          _latestByLib[_libraries[idx].id]!
                                              .length,
                                      itemBuilder: (_, i) => PosterCard(
                                        item:
                                            _latestByLib[_libraries[idx].id]![i],
                                        width: cardW,
                                        imageHeaders: headers,
                                        onTap: () => _openDetail(
                                          _latestByLib[_libraries[idx].id]![i],
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ),

                          const SliverToBoxAdapter(child: SizedBox(height: 108)),
                        ],
                      ),
                    ),
        ),

        // 手机端：滚动渐显毛玻璃悬浮顶栏（静止在顶部透明透出剧照，下滑丝滑浮现毛玻璃）
        if (!isWide) _buildMobileGlassTopBar(dw),
      ],
    );
  }

  Widget _buildMobileGlassTopBar(DongwenPalette dw) {
    return Positioned(
      top: 0,
      left: 0,
      right: 0,
      child: ValueListenableBuilder<double>(
        valueListenable: _scrollOffset,
        builder: (_, offset, __) {
          final t = ((offset - 180) / 140).clamp(0.0, 1.0);
          return ClipRect(
            child: BackdropFilter(
              filter: ImageFilter.blur(sigmaX: 20 * t, sigmaY: 20 * t),
              child: Container(
                decoration: BoxDecoration(
                  color: const Color(0xFF0A0F1E).withValues(alpha: 0.72 * t),
                  border: Border(
                    bottom: BorderSide(
                      color: dw.hairline.withValues(alpha: t),
                      width: 0.5,
                    ),
                  ),
                ),
                child: SafeArea(
                  bottom: false,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 6, 14, 7),
                    child: Row(
                      children: [
                        // 纯净品牌图标（已去掉旁边遮挡画面的文字）
                        const DongwenLogoMark(size: 30),
                        const Spacer(),
                        // 极简磨砂隐蔽线路小圆钮（不遮挡海报人物，点击可测速切线）
                        LinePillButton(
                          appState: widget.appState,
                          onSwitched: _load,
                          compact: true,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildCinemaSkeleton(
    bool isWide,
    double hPad,
    double cardW,
    DongwenPalette dw,
  ) {
    final size = MediaQuery.sizeOf(context);
    final heroH = isWide
        ? (size.height * 0.62).clamp(420.0, 580.0)
        : HeroBanner.computeMobilePortraitHeroHeight(size);
    return ListView(
      key: const ValueKey('home_skeleton'),
      physics: const NeverScrollableScrollPhysics(),
      padding: EdgeInsets.zero,
      children: [
        SizedBox(
          height: heroH,
          width: double.infinity,
          child: const CinemaShimmer(),
        ),
        const SizedBox(height: 22),
        Padding(
          padding: EdgeInsets.symmetric(horizontal: hPad),
          child: Row(
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(6),
                child: const SizedBox(
                  width: 96,
                  height: 20,
                  child: CinemaShimmer(),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),
        SizedBox(
          height: cardW * 1.5,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            physics: const NeverScrollableScrollPhysics(),
            padding: EdgeInsets.symmetric(horizontal: hPad),
            itemCount: 6,
            separatorBuilder: (_, __) => const SizedBox(width: 14),
            itemBuilder: (_, __) => ClipRRect(
              borderRadius: BorderRadius.circular(11),
              child: SizedBox(
                width: cardW,
                height: cardW * 1.5,
                child: const CinemaShimmer(),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildErrorView(DongwenPalette dw) {
    return Center(
      key: const ValueKey('home_error'),
      child: Padding(
        padding: const EdgeInsets.all(28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              CupertinoIcons.wifi_slash,
              size: 42,
              color: dw.textMuted,
            ),
            const SizedBox(height: 14),
            Text(
              '暂时无法连接媒体库',
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w600,
                color: dw.textPrimary,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              _error ?? '',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 12.5,
                color: dw.textMuted,
              ),
            ),
            const SizedBox(height: 18),
            CupertinoButton.filled(
              onPressed: _load,
              child: const Text('重试连接'),
            ),
          ],
        ),
      ),
    );
  }
}
