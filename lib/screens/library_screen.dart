import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models/media_models.dart';
import '../providers/app_state.dart';
import '../theme/dongwen_theme.dart';
import '../widgets/cinema_motion.dart';
import '../widgets/dongwen_pull_refresh.dart';
import '../widgets/editorial_wordmark.dart';
import '../widgets/library_starfield_wall.dart';
import '../widgets/poster_card.dart';
import '../widgets/starfield_poster_galaxy.dart';
import 'collection_screen.dart';
import 'detail_screen.dart';
import 'player_screen.dart';

/// 极简杂志感片库页：
/// - 取消每个分类都套框与全员彩虹的视觉疲劳，改为通透无框横向排印导航条（底部细指示条）
/// - 仅特色频道（REMUX 原盘 / 动画日番）采用原创艺术字标，其余保持干净克制排印
/// - 精准锁定网格行高（mainAxisExtent = cellW * 1.5 + 34），无年月评分冗余，行距一丝不苟
class LibraryScreen extends StatefulWidget {
  const LibraryScreen({
    super.key,
    required this.appState,
    this.initialLibrary,
    this.initialFavoritesOnly = false,
    this.isActive = true,
    this.entryToken = 0,
  });

  final AppState appState;
  final MediaLibrary? initialLibrary;
  final bool initialFavoritesOnly;

  /// 当前片库 Tab 是否处于前台可见状态，用于控制星海漫游功耗与入场动效时机
  final bool isActive;

  /// 首页点击媒体库或重置入口时递增，确保必触发星海深空入场动效
  final int entryToken;

  @override
  State<LibraryScreen> createState() => _LibraryScreenState();
}

class _LibraryScreenState extends State<LibraryScreen>
    with SingleTickerProviderStateMixin {
  final _scrollCtrl = ScrollController();
  late final AnimationController _convergenceCtrl;

  List<MediaLibrary> _libraries = [];
  String? _selectedLibId;
  String _sortBy = 'DateLastContentAdded';
  bool _userPickedSort = false;
  bool _onlyFavorites = false;
  bool _galaxyMode = true;
  int _galaxyEntryToken = 0;
  int _convergenceSeed = 0;
  bool _pendingConvergence = false;

  String _defaultSortForLibrary(MediaLibrary? lib) {
    if (!_onlyFavorites &&
        lib != null &&
        lib.collectionType.toLowerCase() == 'movies') {
      return 'PremiereDate';
    }
    return 'DateLastContentAdded';
  }

  MediaLibrary? _findLibraryById(String? id) {
    if (id == null) return null;
    for (final l in _libraries) {
      if (l.id == id) return l;
    }
    if (widget.initialLibrary?.id == id) return widget.initialLibrary;
    return null;
  }

  final List<MediaItem> _items = [];
  int _totalCount = 0;
  bool _loading = true;
  bool _loadingMore = false;
  int _loadedEpoch = -1;

  @override
  void initState() {
    super.initState();
    _convergenceCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 780),
      value: 1.0,
    );
    _selectedLibId = widget.initialLibrary?.id;
    _onlyFavorites = widget.initialFavoritesOnly;
    _sortBy = _defaultSortForLibrary(widget.initialLibrary);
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
    final entryTriggered = widget.entryToken != oldWidget.entryToken;
    if (entryTriggered || libChanged || favChanged) {
      _selectedLibId = widget.initialLibrary?.id;
      _onlyFavorites = widget.initialFavoritesOnly;
      if (!_userPickedSort) {
        _sortBy = _defaultSortForLibrary(
          widget.initialLibrary ?? _findLibraryById(_selectedLibId),
        );
      }
      if (entryTriggered) {
        // 从首页点击媒体库进入时，默认切入星海影院视图并重播深空入场动效
        _galaxyMode = true;
        _galaxyEntryToken++;
      }
      _reloadItems();
    } else if (!oldWidget.isActive &&
        widget.isActive &&
        _pendingConvergence &&
        !_galaxyMode &&
        _items.isNotEmpty) {
      _playConvergence();
    }
  }

  @override
  void dispose() {
    widget.appState.removeListener(_onStateChanged);
    _scrollCtrl.dispose();
    _convergenceCtrl.dispose();
    super.dispose();
  }

  void _playConvergence() {
    if (!mounted) return;
    if (!widget.isActive) {
      _pendingConvergence = true;
      return;
    }
    _pendingConvergence = false;
    _convergenceSeed++;
    _convergenceCtrl.forward(from: 0.0);
  }

  void _openItemDetail(MediaItem item) {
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

  void _quickPlayItem(MediaItem item) {
    if (!item.type.isPlayable) {
      _openItemDetail(item);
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

  void _onStateChanged() {
    if (widget.appState.sessionEpoch != _loadedEpoch) {
      _selectedLibId = null;
      _userPickedSort = false;
      _sortBy = 'DateLastContentAdded';
      _initLoad();
      return;
    }
    if (mounted) setState(() {});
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
      setState(() {
        _libraries = libs;
        if (!_userPickedSort) {
          _sortBy = _defaultSortForLibrary(_activeLibrary);
        }
      });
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
      final isBoxSetLib =
          !_onlyFavorites && (_activeLibrary?.isBoxSetLibrary ?? false);
      final page = await adapter.getItems(
        parentId: _selectedLibId,
        startIndex: 0,
        limit: 60,
        sortBy: _sortBy,
        sortOrder: _sortBy == 'SortName' ? 'Ascending' : 'Descending',
        onlyFavorites: _onlyFavorites ? true : null,
        includeItemTypes: isBoxSetLib ? 'BoxSet' : null,
      );
      if (!mounted) return;
      setState(() {
        _items.addAll(page.items);
        _totalCount = page.totalCount;
        _loading = false;
      });
      if (_items.isNotEmpty && !_galaxyMode) {
        _playConvergence();
      }
    } catch (_) {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _loadMore() async {
    final adapter = widget.appState.adapter;
    if (adapter == null) return;
    setState(() => _loadingMore = true);
    try {
      final isBoxSetLib =
          !_onlyFavorites && (_activeLibrary?.isBoxSetLibrary ?? false);
      final page = await adapter.getItems(
        parentId: _selectedLibId,
        startIndex: _items.length,
        limit: 60,
        sortBy: _sortBy,
        sortOrder: _sortBy == 'SortName' ? 'Ascending' : 'Descending',
        onlyFavorites: _onlyFavorites ? true : null,
        includeItemTypes: isBoxSetLib ? 'BoxSet' : null,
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

  MediaLibrary? get _activeLibrary => _findLibraryById(_selectedLibId);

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
    final cellExtent = cellW * 1.5 + 34;

    return AnimatedSwitcher(
      duration: const Duration(milliseconds: 360),
      switchInCurve: Curves.easeOutCubic,
      switchOutCurve: Curves.easeInCubic,
      transitionBuilder: (child, animation) {
        final scale = Tween<double>(begin: 0.965, end: 1.0).animate(animation);
        return FadeTransition(
          opacity: animation,
          child: ScaleTransition(scale: scale, child: child),
        );
      },
      child: _galaxyMode
          ? StarfieldPosterGalaxy(
              key: const ValueKey('library_galaxy_view'),
              items: _items,
              imageHeaders: headers,
              title: _pageTitle,
              totalCount: _totalCount,
              isActive: widget.isActive,
              libraries: _libraries,
              selectedLibraryId: _selectedLibId,
              onlyFavorites: _onlyFavorites,
              sortBy: _sortBy,
              loading: _loading,
              enhancedEffects: widget.appState.settings.starfieldCinemaEffects,
              gyroParallaxEnabled:
                  widget.appState.settings.starfieldGyroParallax,
              entryToken: _galaxyEntryToken,
              onSelectLibrary: (id) {
                setState(() {
                  _onlyFavorites = false;
                  _selectedLibId = id;
                  if (!_userPickedSort) {
                    _sortBy = _defaultSortForLibrary(_findLibraryById(id));
                  }
                });
                _reloadItems();
              },
              onSelectFavorites: () {
                setState(() {
                  _onlyFavorites = true;
                  if (!_userPickedSort) {
                    _sortBy = 'DateLastContentAdded';
                  }
                });
                _reloadItems();
              },
              onChangeSort: (v) {
                setState(() {
                  _userPickedSort = true;
                  _sortBy = v;
                });
                _reloadItems();
              },
              onExitGalaxy: () {
                HapticFeedback.selectionClick();
                setState(() => _galaxyMode = false);
                if (_items.isNotEmpty) {
                  _playConvergence();
                }
              },
              onOpenDetail: _openItemDetail,
              onQuickPlay: _quickPlayItem,
              onRequestMore: () {
                if (!_loadingMore && _items.length < _totalCount) {
                  _loadMore();
                }
              },
            )
          : Stack(
              key: const ValueKey('library_grid_view'),
              fit: StackFit.expand,
              children: [
                if (dw.isDark)
                  AnimatedBuilder(
                    animation: _convergenceCtrl,
                    builder: (_, __) => StarfieldBackdrop(
                      drift: _convergenceCtrl.value * 0.14,
                      twinklePhase: _convergenceCtrl.value * 1.6,
                      opacity: 0.34,
                      starCount: 54,
                    ),
                  ),
                SafeArea(
                  bottom: false,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Padding(
                        padding:
                            EdgeInsets.fromLTRB(hPad, isWide ? 24 : 14, hPad, 10),
                        child: Row(
                          children: [
                            Expanded(
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                crossAxisAlignment: CrossAxisAlignment.baseline,
                                textBaseline: TextBaseline.alphabetic,
                                children: [
                                  Flexible(
                                    child: AnimatedSwitcher(
                                      duration:
                                          const Duration(milliseconds: 240),
                                      switchInCurve: Curves.easeOutCubic,
                                      child: EditorialLibraryWordmark(
                                        key: ValueKey(_pageTitle),
                                        name: _pageTitle,
                                        isRemux: _activeLibrary?.isRemuxLibrary ??
                                            false,
                                        active: true,
                                        fontSize: isWide ? 30 : 26,
                                      ),
                                    ),
                                  ),
                                  if (_totalCount > 0) ...[
                                    const SizedBox(width: 9),
                                    Text(
                                      '$_totalCount',
                                      style: TextStyle(
                                        fontSize: 13.5,
                                        fontWeight: FontWeight.w500,
                                        color: dw.textFaint,
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                            ),
                            if (_items.isNotEmpty)
                              Tooltip(
                                message: '星海漫游',
                                child: CupertinoButton(
                                  key: const ValueKey('library_galaxy_toggle'),
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 8,
                                    vertical: 4,
                                  ),
                                  minimumSize: Size.zero,
                                  onPressed: () {
                                    HapticFeedback.selectionClick();
                                    setState(() => _galaxyMode = true);
                                  },
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 8,
                                      vertical: 4,
                                    ),
                                    decoration: BoxDecoration(
                                      color: dw.isDark
                                          ? Colors.white.withValues(alpha: 0.08)
                                          : Colors.black.withValues(alpha: 0.05),
                                      borderRadius: BorderRadius.circular(99),
                                      border: Border.all(
                                        color: dw.hairline,
                                        width: 0.6,
                                      ),
                                    ),
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Icon(
                                          CupertinoIcons.sparkles,
                                          size: 14,
                                          color: dw.isDark
                                              ? const Color(0xFF93C5FD)
                                              : dw.accent,
                                        ),
                                        if (isWide) ...[
                                          const SizedBox(width: 5),
                                          Text(
                                            '星海',
                                            style: TextStyle(
                                              fontSize: 12,
                                              fontWeight: FontWeight.w600,
                                              color: dw.textSecondary,
                                            ),
                                          ),
                                        ],
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                            if (!isWide)
                              CupertinoButton(
                                padding:
                                    const EdgeInsets.symmetric(horizontal: 10),
                                minimumSize: Size.zero,
                                onPressed: () {
                                  setState(
                                      () => _onlyFavorites = !_onlyFavorites);
                                  _reloadItems();
                                },
                                child: Icon(
                                  _onlyFavorites
                                      ? CupertinoIcons.heart_fill
                                      : CupertinoIcons.heart,
                                  size: 19,
                                  color: _onlyFavorites
                                      ? DongwenColors.danger
                                      : dw.textMuted,
                                ),
                              ),
                            DropdownButtonHideUnderline(
                              child: DropdownButton<String>(
                                value: _sortBy,
                                isDense: true,
                                borderRadius: BorderRadius.circular(12),
                                dropdownColor: dw.surface,
                                iconEnabledColor: dw.textMuted,
                                style: TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w500,
                                  color: dw.textSecondary,
                                ),
                                items: const [
                                  DropdownMenuItem(
                                    value: 'DateLastContentAdded',
                                    child: Text('最新更新'),
                                  ),
                                  DropdownMenuItem(
                                    value: 'PremiereDate',
                                    child: Text('上映时间'),
                                  ),
                                  DropdownMenuItem(
                                    value: 'DateCreated',
                                    child: Text('最新入库'),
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
                                  setState(() {
                                    _userPickedSort = true;
                                    _sortBy = v;
                                  });
                                  _reloadItems();
                                },
                              ),
                            ),
                          ],
                        ),
                      ),

                      // 手机端：通透无框横向排印分类栏（仅特色分类以原创艺术字点睛，零累赘底框）
                      if (!isWide && _libraries.isNotEmpty) ...[
                        SizedBox(
                          height: 40,
                          child: ListView(
                            physics: const BouncingScrollPhysics(),
                            padding: EdgeInsets.symmetric(horizontal: hPad),
                            scrollDirection: Axis.horizontal,
                            children: [
                              _editorialTab('全部', null, false, dw),
                              const SizedBox(width: 22),
                              for (final lib in _libraries) ...[
                                _editorialTab(
                                    lib.name, lib.id, lib.isRemuxLibrary, dw),
                                const SizedBox(width: 22),
                              ],
                            ],
                          ),
                        ),
                        Divider(
                            height: 0.5, thickness: 0.5, color: dw.separator),
                        const SizedBox(height: 12),
                      ],

                      Expanded(
                        child: _loading
                            ? const Center(
                                child: CupertinoActivityIndicator(radius: 13))
                            : _items.isEmpty
                                ? Center(
                                    child: Text(
                                      '当前分类暂无影片',
                                      style: TextStyle(color: dw.textMuted),
                                    ),
                                  )
                                : LayoutBuilder(
                                    builder: (_, gridConstraints) {
                                      final viewportH =
                                          gridConstraints.maxHeight;
                                      return Stack(
                                        fit: StackFit.expand,
                                        children: [
                                          DongwenPullRefresh(
                                            onRefresh: _reloadItems,
                                            child: GridView.builder(
                                              controller: _scrollCtrl,
                                              physics:
                                                  const BouncingScrollPhysics(
                                                parent:
                                                    AlwaysScrollableScrollPhysics(),
                                              ),
                                              padding: EdgeInsets.fromLTRB(
                                                  hPad, 4, hPad, 108),
                                              gridDelegate:
                                                  SliverGridDelegateWithFixedCrossAxisCount(
                                                crossAxisCount: cols,
                                                crossAxisSpacing: crossSpacing,
                                                mainAxisSpacing: 16,
                                                mainAxisExtent: cellExtent,
                                              ),
                                              itemCount: _items.length +
                                                  (_loadingMore ? 1 : 0),
                                              itemBuilder: (_, i) {
                                                if (i >= _items.length) {
                                                  return const Center(
                                                    child:
                                                        CupertinoActivityIndicator(),
                                                  );
                                                }
                                                final item = _items[i];
                                                return LibraryAnimatedPosterTile(
                                                  index: i,
                                                  columns: cols,
                                                  convergence: _convergenceCtrl,
                                                  convergenceSeed:
                                                      _convergenceSeed,
                                                  scrollController: _scrollCtrl,
                                                  mainAxisExtent: cellExtent,
                                                  mainAxisSpacing: 16,
                                                  topPadding: 4,
                                                  viewportHeight: viewportH,
                                                  child: PosterCard(
                                                    item: item,
                                                    width: cellW,
                                                    imageHeaders: headers,
                                                    onTap: () =>
                                                        _openItemDetail(item),
                                                  ),
                                                );
                                              },
                                            ),
                                          ),
                                          if (dw.isDark)
                                            Positioned(
                                              left: 0,
                                              right: 0,
                                              bottom: 0,
                                              height: 44,
                                              child: IgnorePointer(
                                                child: DecoratedBox(
                                                  decoration: BoxDecoration(
                                                    gradient: LinearGradient(
                                                      begin:
                                                          Alignment.bottomCenter,
                                                      end: Alignment.topCenter,
                                                      colors: [
                                                        const Color(0xFF0A0F1E)
                                                            .withValues(
                                                                alpha: 0.72),
                                                        Colors.transparent,
                                                      ],
                                                    ),
                                                  ),
                                                ),
                                              ),
                                            ),
                                        ],
                                      );
                                    },
                                  ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
    );
  }

  Widget _editorialTab(
    String label,
    String? id,
    bool isRemux,
    DongwenPalette dw,
  ) {
    final selected = _selectedLibId == id && !_onlyFavorites;
    final indicatorColor = isRemux ? dw.gold : dw.textPrimary;

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () {
        setState(() {
          _onlyFavorites = false;
          _selectedLibId = id;
          if (!_userPickedSort) {
            _sortBy = _defaultSortForLibrary(_findLibraryById(id));
          }
        });
        _reloadItems();
      },
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          EditorialLibraryWordmark(
            name: label,
            isRemux: isRemux,
            active: selected,
            fontSize: selected ? 16 : 15,
          ),
          const SizedBox(height: 6),
          AnimatedContainer(
            duration: const Duration(milliseconds: 220),
            curve: Curves.easeOutCubic,
            width: selected ? 18 : 0,
            height: 2.5,
            decoration: BoxDecoration(
              color: indicatorColor,
              borderRadius: BorderRadius.circular(99),
            ),
          ),
        ],
      ),
    );
  }
}
