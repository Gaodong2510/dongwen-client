import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import '../models/media_models.dart';
import '../providers/app_state.dart';
import '../theme/dongwen_theme.dart';
import '../widgets/poster_card.dart';
import 'detail_screen.dart';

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

  String get _pageTitle {
    if (_onlyFavorites) return '我的收藏';
    if (_selectedLibId != null) {
      for (final l in _libraries) {
        if (l.id == _selectedLibId) return l.name;
      }
    }
    return '片库';
  }

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    final isWide = width >= 800;
    final contentW = isWide ? width - 225 : width;
    final hPad = isWide ? 36.0 : 18.0;
    final headers =
        widget.appState.adapter?.imageHeaders ?? const <String, String>{};
    final cols =
        ((contentW - hPad * 2) / (isWide ? 172 : 122)).floor().clamp(3, 8);

    return SafeArea(
      bottom: false,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: EdgeInsets.fromLTRB(hPad, isWide ? 24 : 14, hPad, 12),
            child: Row(
              children: [
                Text(
                  _pageTitle,
                  style: const TextStyle(
                    fontSize: 30,
                    fontWeight: FontWeight.w700,
                    letterSpacing: -0.6,
                  ),
                ),
                const SizedBox(width: 10),
                if (_totalCount > 0)
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Text(
                      '$_totalCount',
                      style: const TextStyle(
                        fontSize: 14,
                        color: DongwenColors.textMutedDark,
                      ),
                    ),
                  ),
                const Spacer(),
                if (!isWide)
                  CupertinoButton(
                    padding: const EdgeInsets.symmetric(horizontal: 10),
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
                          : DongwenColors.textSecondaryDark,
                    ),
                  ),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  decoration: BoxDecoration(
                    color: DongwenColors.bgGroupedDark,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: DropdownButtonHideUnderline(
                    child: DropdownButton<String>(
                      value: _sortBy,
                      isDense: true,
                      borderRadius: BorderRadius.circular(12),
                      dropdownColor: DongwenColors.bgTertiaryDark,
                      style: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w500,
                        color: Colors.white,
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

          // 手机端提供横向分类筛选（桌面端侧栏已有全部片库直达）
          if (!isWide && _libraries.isNotEmpty) ...[
            SizedBox(
              height: 34,
              child: ListView(
                physics: const BouncingScrollPhysics(),
                padding: EdgeInsets.symmetric(horizontal: hPad),
                scrollDirection: Axis.horizontal,
                children: [
                  _libChip('全部', null, false),
                  const SizedBox(width: 8),
                  for (final lib in _libraries) ...[
                    _libChip(lib.name, lib.id, lib.isRemuxLibrary),
                    const SizedBox(width: 8),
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
                    ? const Center(
                        child: Text(
                          '当前分类暂无影片',
                          style: TextStyle(color: DongwenColors.textMutedDark),
                        ),
                      )
                    : RefreshIndicator(
                        onRefresh: _reloadItems,
                        child: GridView.builder(
                          controller: _scrollCtrl,
                          physics: const BouncingScrollPhysics(
                            parent: AlwaysScrollableScrollPhysics(),
                          ),
                          padding: EdgeInsets.fromLTRB(hPad, 6, hPad, 100),
                          gridDelegate:
                              SliverGridDelegateWithFixedCrossAxisCount(
                            crossAxisCount: cols,
                            crossAxisSpacing: 14,
                            mainAxisSpacing: 18,
                            childAspectRatio: 0.56,
                          ),
                          itemCount: _items.length + (_loadingMore ? 1 : 0),
                          itemBuilder: (_, i) {
                            if (i >= _items.length) {
                              return const Center(
                                child: CupertinoActivityIndicator(),
                              );
                            }
                            final item = _items[i];
                            return LayoutBuilder(
                              builder: (_, constraints) => PosterCard(
                                item: item,
                                width: constraints.maxWidth,
                                imageHeaders: headers,
                                onTap: () {
                                  Navigator.of(context).push(
                                    CupertinoPageRoute<void>(
                                      builder: (_) => DetailScreen(
                                        appState: widget.appState,
                                        item: item,
                                      ),
                                    ),
                                  );
                                },
                              ),
                            );
                          },
                        ),
                      ),
          ),
        ],
      ),
    );
  }

  Widget _libChip(String label, String? id, bool isRemux) {
    final selected = _selectedLibId == id && !_onlyFavorites;
    return GestureDetector(
      onTap: () {
        setState(() {
          _onlyFavorites = false;
          _selectedLibId = id;
        });
        _reloadItems();
      },
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 150),
        padding: const EdgeInsets.symmetric(horizontal: 14),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(9),
          color: selected
              ? (isRemux ? DongwenColors.remuxGold : Colors.white)
              : DongwenColors.bgGroupedDark,
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 13,
            fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
            color: selected
                ? Colors.black
                : (isRemux ? DongwenColors.remuxGold : Colors.white),
          ),
        ),
      ),
    );
  }
}
