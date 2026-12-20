import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import '../models/media_models.dart';
import '../providers/app_state.dart';
import '../theme/dongwen_theme.dart';
import '../widgets/cinema_motion.dart';
import '../widgets/poster_card.dart';
import 'detail_screen.dart';

/// 片库浏览页：
/// - 顶部大标题与分类筛选胶囊全面升级为高质感彩色艺术字（CategoryArtText）
/// - 精确计算网格行高（mainAxisExtent = cellW * 1.5 + 34），配合极简无年月/评分海报卡，行间距一丝不苟
/// - 完整适配深色 OLED 与浅色 Apple 外观 + 弹簧按压与电影转场动画
class LibraryScreen extends StatefulWidget {
  const LibraryScreen({
    super.key,
    required this.appState,
    this.initialLibrary,
    this.initialFavoritesOnly = false,
  });

  final AppState appState;
  final MediaLibrary? initialLibrary;
  final bool initialFavoritesOnly;

  @override
  State<LibraryScreen> createState() => _LibraryScreenState();
}

class _LibraryScreenState extends State<LibraryScreen> {
  final _scrollCtrl = ScrollController();

  List<MediaLibrary> _libraries = [];
  String? _selectedLibId;
  String _sortBy = 'DateCreated';
  bool _onlyFavorites = false;

  final List<MediaItem> _items = [];
  int _totalCount = 0;
  bool _loading = true;
  bool _loadingMore = false;
  int _loadedEpoch = -1;

  @override
  void initState() {
    super.initState();
    _selectedLibId = widget.initialLibrary?.id;
    _onlyFavorites = widget.initialFavoritesOnly;
    _scrollCtrl.addListener(_onScroll);
    widget.appState.addListener(_onStateChanged);
    _initLoad();
  }

  @override
  void didUpdateWidget(covariant LibraryScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    final libChanged = widget.initialLibrary?.id != oldWidget.initialLibrary?.id;
    final favChanged =
        widget.initialFavoritesOnly != oldWidget.initialFavoritesOnly;
    if (libChanged || favChanged) {
      _selectedLibId = widget.initialLibrary?.id;
      _onlyFavorites = widget.initialFavoritesOnly;
      _reloadItems();
    }
  }

  @override
  void dispose() {
    widget.appState.removeListener(_onStateChanged);
    _scrollCtrl.dispose();
    super.dispose();
  }

  void _onStateChanged() {
    if (widget.appState.sessionEpoch != _loadedEpoch) {
      _selectedLibId = null;
      _initLoad();
    }
  }

  void _onScroll() {
    if (_loadingMore || _items.length >= _totalCount) return;
    if (_scrollCtrl.position.pixels >=
        _scrollCtrl.position.maxScrollExtent - 360) {
      _loadMore();
    }
  }

  Future<void> _initLoad() async {
    final adapter = widget.appState.adapter;
    if (adapter == null) return;
    _loadedEpoch = widget.appState.sessionEpoch;
    try {
      final libs = await adapter.getLibraries();
      if (!mounted) return;
      setState(() => _libraries = libs);
    } catch (_) {}
    await _reloadItems();
  }

  Future<void> _reloadItems() async {
    final adapter = widget.appState.adapter;
    if (adapter == null) return;
    setState(() {
      _loading = true;
      _items.clear();
      _totalCount = 0;
    });
    try {
      final page = await adapter.getItems(
        parentId: _selectedLibId,
        startIndex: 0,
        limit: 42,
        sortBy: _sortBy,
        sortOrder: _sortBy == 'SortName' ? 'Ascending' : 'Descending',
        onlyFavorites: _onlyFavorites ? true : null,
      );
      if (!mounted) return;
      setState(() {
        _items.addAll(page.items);
        _totalCount = page.totalCount;
        _loading = false;
      });
    } catch (_) {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _loadMore() async {
    final adapter = widget.appState.adapter;
    if (adapter == null) return;
    setState(() => _loadingMore = true);
    try {
      final page = await adapter.getItems(
        parentId: _selectedLibId,
        startIndex: _items.length,
        limit: 42,
        sortBy: _sortBy,
        sortOrder: _sortBy == 'SortName' ? 'Ascending' : 'Descending',
        onlyFavorites: _onlyFavorites ? true : null,
      );
      if (!mounted) return;
      setState(() {
        _items.addAll(page.items);
        _totalCount = page.totalCount;
        _loadingMore = false;
      });
    } catch (_) {
      if (mounted) setState(() => _loadingMore = false);
    }
  }

  MediaLibrary? get _activeLibrary {
    if (_selectedLibId == null) return null;
    for (final l in _libraries) {
      if (l.id == _selectedLibId) return l;
    }
    return null;
  }

  String get _pageTitle {
    if (_onlyFavorites) return '我的收藏';
    return _activeLibrary?.name ?? '全部片库';
  }

  @override
  Widget build(BuildContext context) {
    final dw = context.dw;
    final width = MediaQuery.sizeOf(context).width;
    final isWide = width >= 800;
    final contentW = isWide ? width - 225 : width;
    final hPad = isWide ? 36.0 : 16.0;
    final headers =
        widget.appState.adapter?.imageHeaders ?? const <String, String>{};
    final cols =
        ((contentW - hPad * 2) / (isWide ? 168 : 114)).floor().clamp(3, 8);
    const crossSpacing = 12.0;
    final cellW =
        ((contentW - hPad * 2 - crossSpacing * (cols - 1)) / cols)
            .clamp(80.0, 260.0);
    // 精确匹配 2:3 海报 + 8px 间距 + 单行片名，彻底杜绝行距偏移与遮挡
    final cellExtent = cellW * 1.5 + 34;

    final titleArt = CategoryArtStyle.forName(
      _pageTitle,
      isRemux: _activeLibrary?.isRemuxLibrary ?? false,
    );

    return SafeArea(
      bottom: false,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: EdgeInsets.fromLTRB(hPad, isWide ? 24 : 14, hPad, 12),
            child: Row(
              children: [
                // 顶部彩色艺术字大标题（切换分类时流畅过渡）
                Expanded(
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.baseline,
                    textBaseline: TextBaseline.alphabetic,
                    children: [
                      Flexible(
                        child: AnimatedSwitcher(
                          duration: const Duration(milliseconds: 260),
                          switchInCurve: Curves.easeOutCubic,
                          transitionBuilder: (child, anim) => FadeTransition(
                            opacity: anim,
                            child: SlideTransition(
                              position: Tween<Offset>(
                                begin: const Offset(0, 0.14),
                                end: Offset.zero,
                              ).animate(anim),
                              child: child,
                            ),
                          ),
                          child: CategoryArtText(
                            _pageTitle,
                            key: ValueKey(_pageTitle),
                            isRemux: _activeLibrary?.isRemuxLibrary ?? false,
                            fontSize: isWide ? 32 : 28,
                            fontWeight: FontWeight.w900,
                            letterSpacing: -0.4,
                          ),
                        ),
                      ),
                      if (_totalCount > 0) ...[
                        const SizedBox(width: 9),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 7,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: titleArt.glowColor.withValues(
                              alpha: dw.isDark ? 0.16 : 0.12,
                            ),
                            borderRadius: BorderRadius.circular(99),
                          ),
                          child: Text(
                            '$_totalCount',
                            style: TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w700,
                              color: titleArt.colorsFor(dw.isDark).first,
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                if (!isWide)
                  CupertinoButton(
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    minimumSize: Size.zero,
                    onPressed: () {
                      setState(() => _onlyFavorites = !_onlyFavorites);
                      _reloadItems();
                    },
                    child: Icon(
                      _onlyFavorites
                          ? CupertinoIcons.heart_fill
                          : CupertinoIcons.heart,
                      size: 20,
                      color: _onlyFavorites
                          ? DongwenColors.danger
                          : dw.textSecondary,
                    ),
                  ),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 11),
                  decoration: BoxDecoration(
                    color: dw.surface,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: dw.hairline, width: 0.5),
                  ),
                  child: DropdownButtonHideUnderline(
                    child: DropdownButton<String>(
                      value: _sortBy,
                      isDense: true,
                      borderRadius: BorderRadius.circular(12),
                      dropdownColor: dw.surface,
                      iconEnabledColor: dw.textMuted,
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: dw.textPrimary,
                      ),
                      items: const [
                        DropdownMenuItem(
                          value: 'DateCreated',
                          child: Text('最新入库'),
                        ),
                        DropdownMenuItem(
                          value: 'PremiereDate',
                          child: Text('上映年份'),
                        ),
                        DropdownMenuItem(
                          value: 'CommunityRating',
                          child: Text('最高评分'),
                        ),
                        DropdownMenuItem(
                          value: 'SortName',
                          child: Text('名称排序'),
                        ),
                      ],
                      onChanged: (v) {
                        if (v == null) return;
                        setState(() => _sortBy = v);
                        _reloadItems();
                      },
                    ),
                  ),
                ),
              ],
            ),
          ),

          // 手机端：横向彩色艺术字分类筛选条
          if (!isWide && _libraries.isNotEmpty) ...[
            SizedBox(
              height: 38,
              child: ListView(
                physics: const BouncingScrollPhysics(),
                padding: EdgeInsets.symmetric(horizontal: hPad),
                scrollDirection: Axis.horizontal,
                children: [
                  _libChip('全部', null, false, dw),
                  const SizedBox(width: 9),
                  for (final lib in _libraries) ...[
                    _libChip(lib.name, lib.id, lib.isRemuxLibrary, dw),
                    const SizedBox(width: 9),
                  ],
                ],
              ),
            ),
            const SizedBox(height: 14),
          ],

          Expanded(
            child: _loading
                ? const Center(child: CupertinoActivityIndicator(radius: 13))
                : _items.isEmpty
                    ? Center(
                        child: Text(
                          '当前分类暂无影片',
                          style: TextStyle(color: dw.textMuted),
                        ),
                      )
                    : RefreshIndicator(
                        onRefresh: _reloadItems,
                        color: dw.accent,
                        child: GridView.builder(
                          controller: _scrollCtrl,
                          physics: const BouncingScrollPhysics(
                            parent: AlwaysScrollableScrollPhysics(),
                          ),
                          padding: EdgeInsets.fromLTRB(hPad, 4, hPad, 108),
                          gridDelegate:
                              SliverGridDelegateWithFixedCrossAxisCount(
                            crossAxisCount: cols,
                            crossAxisSpacing: crossSpacing,
                            mainAxisSpacing: 16,
                            mainAxisExtent: cellExtent,
                          ),
                          itemCount: _items.length + (_loadingMore ? 1 : 0),
                          itemBuilder: (_, i) {
                            if (i >= _items.length) {
                              return const Center(
                                child: CupertinoActivityIndicator(),
                              );
                            }
                            final item = _items[i];
                            return PosterCard(
                              item: item,
                              width: cellW,
                              imageHeaders: headers,
                              onTap: () {
                                Navigator.of(context).push(
                                  CinemaPageRoute<void>(
                                    builder: (_) => DetailScreen(
                                      appState: widget.appState,
                                      item: item,
                                    ),
                                  ),
                                );
                              },
                            );
                          },
                        ),
                      ),
          ),
        ],
      ),
    );
  }

  Widget _libChip(
    String label,
    String? id,
    bool isRemux,
    DongwenPalette dw,
  ) {
    final selected = _selectedLibId == id && !_onlyFavorites;
    final art = CategoryArtStyle.forName(label, isRemux: isRemux);

    return CinemaPressScale(
      pressedScale: 0.93,
      onTap: () {
        setState(() {
          _onlyFavorites = false;
          _selectedLibId = id;
        });
        _reloadItems();
      },
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        curve: Curves.easeOutCubic,
        padding: const EdgeInsets.symmetric(horizontal: 14),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(11),
          color: selected
              ? art.glowColor.withValues(alpha: dw.isDark ? 0.22 : 0.14)
              : dw.surface,
          border: Border.all(
            color: selected
                ? art.glowColor.withValues(alpha: dw.isDark ? 0.85 : 0.65)
                : dw.hairline,
            width: selected ? 1.15 : 0.6,
          ),
          boxShadow: selected && dw.isDark
              ? [
                  BoxShadow(
                    color: art.glowColor.withValues(alpha: 0.22),
                    blurRadius: 12,
                  ),
                ]
              : null,
        ),
        child: CategoryArtText(
          label,
          isRemux: isRemux,
          fontSize: 13.5,
          fontWeight: selected ? FontWeight.w800 : FontWeight.w700,
          letterSpacing: -0.1,
          withGlow: selected,
        ),
      ),
    );
  }
}
