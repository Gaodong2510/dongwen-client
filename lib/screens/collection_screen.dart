import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import '../models/media_models.dart';
import '../providers/app_state.dart';
import '../theme/dongwen_theme.dart';
import '../widgets/cinema_motion.dart';
import '../widgets/dongwen_pull_refresh.dart';
import '../widgets/poster_card.dart';
import 'detail_screen.dart';

/// 合集（BoxSet）内容页：展示合集封面、简介以及收录的全部影片/剧集
class CollectionScreen extends StatefulWidget {
  const CollectionScreen({
    super.key,
    required this.appState,
    required this.collection,
  });

  final AppState appState;
  final MediaItem collection;

  @override
  State<CollectionScreen> createState() => _CollectionScreenState();
}

class _CollectionScreenState extends State<CollectionScreen> {
  final _scrollCtrl = ScrollController();

  late MediaItem _collection;
  final List<MediaItem> _members = [];
  int _totalCount = 0;
  bool _loading = true;
  bool _loadingMore = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _collection = widget.collection;
    _scrollCtrl.addListener(_onScroll);
    _load();
  }

  @override
  void dispose() {
    _scrollCtrl.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (_loadingMore || _members.length >= _totalCount) return;
    if (_scrollCtrl.position.pixels >=
        _scrollCtrl.position.maxScrollExtent - 320) {
      _loadMore();
    }
  }

  Future<void> _load() async {
    final adapter = widget.appState.adapter;
    if (adapter == null) return;
    setState(() {
      _loading = true;
      _error = null;
      _members.clear();
      _totalCount = 0;
    });

    try {
      final results = await Future.wait<dynamic>([
        adapter.getItemDetail(_collection.id).catchError((_) => _collection),
        adapter.getItems(
          parentId: _collection.id,
          startIndex: 0,
          limit: 100,
          sortBy: 'PremiereDate',
          sortOrder: 'Ascending',
          includeItemTypes: 'Movie,Series',
        ),
      ]);
      if (!mounted) return;
      final detail = results[0] as MediaItem;
      final page = results[1] as PagedItems;
      setState(() {
        _collection = detail;
        _members.addAll(page.items);
        _totalCount = page.totalCount;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString().replaceFirst('Exception: ', '');
        _loading = false;
      });
    }
  }

  Future<void> _loadMore() async {
    final adapter = widget.appState.adapter;
    if (adapter == null) return;
    setState(() => _loadingMore = true);
    try {
      final page = await adapter.getItems(
        parentId: _collection.id,
        startIndex: _members.length,
        limit: 100,
        sortBy: 'PremiereDate',
        sortOrder: 'Ascending',
        includeItemTypes: 'Movie,Series',
      );
      if (!mounted) return;
      setState(() {
        _members.addAll(page.items);
        _totalCount = page.totalCount;
        _loadingMore = false;
      });
    } catch (_) {
      if (mounted) setState(() => _loadingMore = false);
    }
  }

  void _openMember(MediaItem item) {
    Navigator.of(context).push(
      CinemaPageRoute<void>(
        builder: (_) => item.type == MediaItemType.boxSet
            ? CollectionScreen(appState: widget.appState, collection: item)
            : DetailScreen(appState: widget.appState, item: item),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final dw = context.dw;
    final width = MediaQuery.sizeOf(context).width;
    final isWide = width >= 800;
    final hPad = isWide ? 36.0 : 16.0;
    final headers =
        widget.appState.adapter?.imageHeaders ?? const <String, String>{};
    final cols =
        ((width - hPad * 2) / (isWide ? 168 : 114)).floor().clamp(3, 8);
    const crossSpacing = 12.0;
    final cellW = ((width - hPad * 2 - crossSpacing * (cols - 1)) / cols)
        .clamp(80.0, 260.0);
    final cellExtent = cellW * 1.5 + 34;

    final heroUrl = _collection.backdropUrl ?? _collection.posterUrl;

    return Scaffold(
      backgroundColor: dw.canvas,
      body: SafeArea(
        bottom: false,
        child: Column(
          children: [
            // 顶部返回栏
            Padding(
              padding: EdgeInsets.fromLTRB(hPad - 8, 8, hPad, 6),
              child: Row(
                children: [
                  IconButton(
                    icon: Icon(
                      Icons.arrow_back_ios_new_rounded,
                      size: 19,
                      color: dw.textPrimary,
                    ),
                    onPressed: () => Navigator.of(context).maybePop(),
                  ),
                  Expanded(
                    child: Text(
                      _collection.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w600,
                        color: dw.textPrimary,
                      ),
                    ),
                  ),
                  if (_totalCount > 0)
                    Text(
                      '共 $_totalCount 部',
                      style: TextStyle(
                        fontSize: 12.5,
                        color: dw.textMuted,
                      ),
                    ),
                ],
              ),
            ),
            Divider(height: 0.5, thickness: 0.5, color: dw.separator),

            Expanded(
              child: DongwenPullRefresh(
                onRefresh: _load,
                child: CustomScrollView(
                  controller: _scrollCtrl,
                  physics: const BouncingScrollPhysics(
                    parent: AlwaysScrollableScrollPhysics(),
                  ),
                  slivers: [
                    // 合集头图与简介
                    if (heroUrl != null && heroUrl.isNotEmpty ||
                        _collection.overview.isNotEmpty)
                      SliverToBoxAdapter(
                        child: Padding(
                          padding: EdgeInsets.fromLTRB(hPad, 14, hPad, 16),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              if (_collection.posterUrl != null &&
                                  _collection.posterUrl!.isNotEmpty)
                                ClipRRect(
                                  borderRadius: BorderRadius.circular(10),
                                  child: CachedNetworkImage(
                                    imageUrl: _collection.posterUrl!,
                                    httpHeaders: headers,
                                    width: isWide ? 112 : 84,
                                    height: isWide ? 168 : 126,
                                    fit: BoxFit.cover,
                                    errorWidget: (_, __, ___) => Container(
                                      width: isWide ? 112 : 84,
                                      height: isWide ? 168 : 126,
                                      color: dw.surfaceElevated,
                                      child: Icon(
                                        Icons.collections_bookmark_rounded,
                                        color: dw.textFaint,
                                      ),
                                    ),
                                  ),
                                ),
                              if (_collection.posterUrl != null &&
                                  _collection.posterUrl!.isNotEmpty)
                                const SizedBox(width: 14),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 8,
                                        vertical: 3,
                                      ),
                                      decoration: BoxDecoration(
                                        color: dw.accent.withValues(alpha: 0.14),
                                        borderRadius: BorderRadius.circular(6),
                                      ),
                                      child: Text(
                                        '系列合集',
                                        style: TextStyle(
                                          fontSize: 11,
                                          fontWeight: FontWeight.w600,
                                          color: dw.accent,
                                        ),
                                      ),
                                    ),
                                    const SizedBox(height: 8),
                                    Text(
                                      _collection.name,
                                      style: TextStyle(
                                        fontSize: isWide ? 22 : 18,
                                        fontWeight: FontWeight.w700,
                                        color: dw.textPrimary,
                                      ),
                                    ),
                                    if (_collection.overview.isNotEmpty) ...[
                                      const SizedBox(height: 6),
                                      Text(
                                        _collection.overview,
                                        maxLines: 4,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          fontSize: 13,
                                          height: 1.45,
                                          color: dw.textSecondary,
                                        ),
                                      ),
                                    ],
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),

                    if (_loading)
                      const SliverFillRemaining(
                        hasScrollBody: false,
                        child: Center(
                          child: CupertinoActivityIndicator(radius: 13),
                        ),
                      )
                    else if (_error != null)
                      SliverFillRemaining(
                        hasScrollBody: false,
                        child: Center(
                          child: Padding(
                            padding: const EdgeInsets.all(24),
                            child: Text(
                              '加载合集失败：$_error',
                              style: TextStyle(color: dw.textMuted),
                              textAlign: TextAlign.center,
                            ),
                          ),
                        ),
                      )
                    else if (_members.isEmpty)
                      SliverFillRemaining(
                        hasScrollBody: false,
                        child: Center(
                          child: Text(
                            '该合集暂无收录影片',
                            style: TextStyle(color: dw.textMuted),
                          ),
                        ),
                      )
                    else
                      SliverPadding(
                        padding: EdgeInsets.fromLTRB(hPad, 4, hPad, 88),
                        sliver: SliverGrid(
                          gridDelegate:
                              SliverGridDelegateWithFixedCrossAxisCount(
                            crossAxisCount: cols,
                            crossAxisSpacing: crossSpacing,
                            mainAxisSpacing: 16,
                            mainAxisExtent: cellExtent,
                          ),
                          delegate: SliverChildBuilderDelegate(
                            (_, i) {
                              if (i >= _members.length) {
                                return const Center(
                                  child: CupertinoActivityIndicator(),
                                );
                              }
                              final item = _members[i];
                              return PosterCard(
                                item: item,
                                width: cellW,
                                imageHeaders: headers,
                                onTap: () => _openMember(item),
                              );
                            },
                            childCount:
                                _members.length + (_loadingMore ? 1 : 0),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
