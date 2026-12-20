import 'package:flutter/material.dart';

import '../models/media_models.dart';
import '../providers/app_state.dart';
import '../theme/dongwen_theme.dart';
import '../widgets/category_tile.dart';
import '../widgets/cinema_rail.dart';
import '../widgets/continue_card.dart';
import '../widgets/hero_banner.dart';
import '../widgets/line_switcher_sheet.dart';
import '../widgets/poster_card.dart';
import 'detail_screen.dart';
import 'player_screen.dart';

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
    widget.appState.addListener(_onStateChanged);
    _load();
  }

  @override
  void dispose() {
    widget.appState.removeListener(_onStateChanged);
    super.dispose();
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
      // 第一阶段：核心首屏数据秒出（不等待全部分类）
      final results = await Future.wait<dynamic>([
        adapter.getLibraries().catchError((_) => <MediaLibrary>[]),
        adapter.getContinueWatching(limit: 16).catchError((_) => <MediaItem>[]),
        adapter.getLatestItems(limit: 24).catchError((_) => <MediaItem>[]),
      ]);
      if (!mounted || widget.appState.sessionEpoch != epoch) return;

      final libs = results[0] as List<MediaLibrary>;
      final cont = results[1] as List<MediaItem>;
      final latest = results[2] as List<MediaItem>;

      setState(() {
        _libraries = libs;
        _continueItems = cont;
        _latestAll = latest;
        _latestByLib.clear();
        _loading = false;
      });

      // 第二阶段：后台静默并发加载各片库货架及代表剧照
      final topLibs = libs.take(8).toList();
      await Future.wait(
        topLibs.map((lib) async {
          try {
            final list =
                await adapter.getLatestItems(parentId: lib.id, limit: 16);
            if (!mounted || widget.appState.sessionEpoch != epoch) return;
            if (list.isNotEmpty) {
              setState(() => _latestByLib[lib.id] = list);
            }
          } catch (_) {}
        }),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _loading = false;
      });
    }
  }

  List<MediaItem> get _heroSlides {
    final withBackdrop = _latestAll
        .where((i) => i.backdropUrl != null && i.backdropUrl!.isNotEmpty)
        .toList();
    if (withBackdrop.isNotEmpty) return withBackdrop.take(6).toList();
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
    return null;
  }

  void _openDetail(MediaItem item) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => DetailScreen(
          appState: widget.appState,
          item: item,
        ),
      ),
    );
  }

  void _playItem(MediaItem item) {
    if (item.type == MediaItemType.series) {
      _openDetail(item);
      return;
    }
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => PlayerScreen(
          appState: widget.appState,
          item: item,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final adapter = widget.appState.adapter;
    final headers = adapter?.imageHeaders ?? const <String, String>{};
    final width = MediaQuery.sizeOf(context).width;
    final isWide = width >= 760;
    final hPad = isWide ? 48.0 : 20.0;
    final cardW = isWide ? 162.0 : 132.0;
    final railH = cardW * 1.5 + 62;
    final contW = isWide ? 292.0 : 248.0;
    final contH = contW * 9 / 16 + 40;
    final catW = isWide ? 236.0 : 190.0;
    final catH = catW * 9 / 16 + 12;

    return Stack(
      children: [
        if (_loading && _latestAll.isEmpty)
          const Center(child: CircularProgressIndicator(strokeWidth: 2.2))
        else if (_error != null && _latestAll.isEmpty)
          _buildErrorView()
        else
          RefreshIndicator(
            onRefresh: _load,
            color: DongwenColors.accent,
            child: CustomScrollView(
              physics: const AlwaysScrollableScrollPhysics(),
              slivers: [
                if (_heroSlides.isNotEmpty)
                  SliverToBoxAdapter(
                    child: HeroBanner(
                      items: _heroSlides,
                      imageHeaders: headers,
                      onPlay: _playItem,
                      onDetail: _openDetail,
                    ),
                  )
                else
                  SliverToBoxAdapter(child: SizedBox(height: isWide ? 96 : 76)),

                // 1. 继续观看（Apple TV+ Up Next 16:9 剧照宽卡）
                if (_continueItems.isNotEmpty)
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: const EdgeInsets.only(top: 4, bottom: 26),
                      child: CinemaRail(
                        title: '继续观看',
                        horizontalPadding: hPad,
                        height: contH,
                        spacing: 18,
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

                // 2. 媒体库 16:9 纯净剧照频道卡（零双文字重叠）
                if (_libraries.isNotEmpty)
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: const EdgeInsets.only(bottom: 28),
                      child: CinemaRail(
                        title: '媒体库',
                        horizontalPadding: hPad,
                        height: catH,
                        spacing: 16,
                        itemCount: _libraries.length,
                        itemBuilder: (_, i) {
                          final lib = _libraries[i];
                          return CategoryTile(
                            library: lib,
                            artUrl: _cleanArtForLibrary(lib),
                            width: catW,
                            imageHeaders: headers,
                            onTap: () => widget.onOpenLibrary?.call(lib),
                          );
                        },
                      ),
                    ),
                  ),

                // 3. 最新入库
                if (_latestAll.isNotEmpty)
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: const EdgeInsets.only(bottom: 24),
                      child: CinemaRail(
                        title: '最新入库',
                        horizontalPadding: hPad,
                        height: railH,
                        spacing: 18,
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

                // 4. 各片库精选横排
                for (final lib in _libraries)
                  if ((_latestByLib[lib.id] ?? const []).isNotEmpty)
                    SliverToBoxAdapter(
                      child: Padding(
                        padding: const EdgeInsets.only(bottom: 24),
                        child: CinemaRail(
                          title: lib.name,
                          subtitle: lib.isRemuxLibrary ? '无损蓝光原盘' : null,
                          horizontalPadding: hPad,
                          height: railH,
                          spacing: 18,
                          onSeeAll: () => widget.onOpenLibrary?.call(lib),
                          itemCount: _latestByLib[lib.id]!.length,
                          itemBuilder: (_, i) => PosterCard(
                            item: _latestByLib[lib.id]![i],
                            width: cardW,
                            imageHeaders: headers,
                            onTap: () => _openDetail(_latestByLib[lib.id]![i]),
                          ),
                        ),
                      ),
                    ),

                const SliverToBoxAdapter(child: SizedBox(height: 110)),
              ],
            ),
          ),

        // 仅手机端在首页显示顶部品牌标与线路药丸（桌面端统一由 MainShell 悬浮顶栏承担）
        if (!isWide)
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            child: SafeArea(
              bottom: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
                child: Row(
                  children: [
                    const DongwenLogoMark(size: 26),
                    const SizedBox(width: 9),
                    const Text(
                      'DONGWEN',
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 3.5,
                        color: Colors.white,
                      ),
                    ),
                    const Spacer(),
                    LinePillButton(
                      appState: widget.appState,
                      onSwitched: _load,
                    ),
                  ],
                ),
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildErrorView() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(
              Icons.cloud_off_rounded,
              size: 46,
              color: DongwenColors.textMutedDark,
            ),
            const SizedBox(height: 14),
            Text(
              '连接媒体库失败',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 6),
            Text(
              _error ?? '',
              textAlign: TextAlign.center,
              style: const TextStyle(
                fontSize: 12.5,
                color: DongwenColors.textMutedDark,
              ),
            ),
            const SizedBox(height: 18),
            ElevatedButton.icon(
              onPressed: _load,
              icon: const Icon(Icons.refresh_rounded, size: 18),
              label: const Text('重试连接'),
            ),
          ],
        ),
      ),
    );
  }
}
