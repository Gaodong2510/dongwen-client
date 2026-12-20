import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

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
      CinemaPageRoute<void>(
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
      CinemaPageRoute<void>(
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
    final hPad = isWide ? 40.0 : 18.0;
    final cardW = isWide ? 156.0 : 120.0;
    final railH = cardW * 1.5 + 36;
    final contW = isWide ? 276.0 : 236.0;
    final contH = contW * 9 / 16 + 40;
    final catW = isWide ? 222.0 : 176.0;
    final catH = catW * 9 / 16 + 10;

    return Stack(
      children: [
        if (_loading && _latestAll.isEmpty)
          const Center(child: CupertinoActivityIndicator(radius: 14))
        else if (_error != null && _latestAll.isEmpty)
          _buildErrorView(dw)
        else
          RefreshIndicator(
            onRefresh: _load,
            color: dw.accent,
            child: CustomScrollView(
              physics: const BouncingScrollPhysics(
                parent: AlwaysScrollableScrollPhysics(),
              ),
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
                  const SliverToBoxAdapter(child: SizedBox(height: 60)),

                // 1. 继续观看（Apple TV+ Up Next）
                if (_continueItems.isNotEmpty)
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: const EdgeInsets.only(top: 16, bottom: 22),
                      child: CinemaRail(
                        title: '继续观看',
                        horizontalPadding: hPad,
                        height: contH,
                        spacing: 16,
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

                // 2. 媒体库频道卡
                if (_libraries.isNotEmpty)
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: EdgeInsets.only(
                        top: _continueItems.isEmpty ? 16 : 0,
                        bottom: 24,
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
                      padding: const EdgeInsets.only(bottom: 22),
                      child: CinemaRail(
                        title: '最新入库',
                        horizontalPadding: hPad,
                        height: railH,
                        spacing: 14,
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

                // 4. 各片库精选横排（彩色艺术字分类标题）
                for (final lib in _libraries)
                  if ((_latestByLib[lib.id] ?? const []).isNotEmpty)
                    SliverToBoxAdapter(
                      child: Padding(
                        padding: const EdgeInsets.only(bottom: 22),
                        child: CinemaRail(
                          title: lib.name,
                          artTitle: true,
                          isRemux: lib.isRemuxLibrary,
                          subtitle: lib.isRemuxLibrary ? '无损蓝光原盘' : null,
                          horizontalPadding: hPad,
                          height: railH,
                          spacing: 14,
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

                const SliverToBoxAdapter(child: SizedBox(height: 100)),
              ],
            ),
          ),

        // 手机端：右上角极克制线路状态胶囊
        if (!isWide)
          Positioned(
            top: 0,
            right: 0,
            child: SafeArea(
              bottom: false,
              child: Padding(
                padding: const EdgeInsets.only(top: 10, right: 16),
                child: LinePillButton(
                  appState: widget.appState,
                  onSwitched: _load,
                ),
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildErrorView(DongwenPalette dw) {
    return Center(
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
