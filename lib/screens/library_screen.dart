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
  });

  final AppState appState;
  final MediaLibrary? initialLibrary;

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
    _scrollCtrl.addListener(_onScroll);
    widget.appState.addListener(_onStateChanged);
    _initLoad();
  }

  @override
  void didUpdateWidget(covariant LibraryScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.initialLibrary != null &&
        widget.initialLibrary!.id != oldWidget.initialLibrary?.id) {
      _selectedLibId = widget.initialLibrary!.id;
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

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    final isWide = width >= 760;
    final hPad = isWide ? 44.0 : 20.0;
    final headers =
        widget.appState.adapter?.imageHeaders ?? const <String, String>{};
    final cols =
        ((width - hPad * 2) / (isWide ? 182 : 128)).floor().clamp(3, 9);

    return SafeArea(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: EdgeInsets.fromLTRB(hPad, isWide ? 82 : 18, hPad, 16),
            child: Row(
              children: [
                const Text(
                  '片库',
                  style: TextStyle(
                    fontSize: 30,
                    fontWeight: FontWeight.w800,
                    letterSpacing: -0.6,
                  ),
                ),
                const SizedBox(width: 12),
                if (_totalCount > 0)
                  Text(
                    '$_totalCount 部作品',
                    style: const TextStyle(
                      fontSize: 13.5,
                      color: DongwenColors.textMutedDark,
                    ),
                  ),
                const Spacer(),
                _filterToggle(),
                const SizedBox(width: 10),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  decoration: BoxDecoration(
                    color: const Color(0x12FFFFFF),
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(color: DongwenColors.hairline),
                  ),
                  child: DropdownButtonHideUnderline(
                    child: DropdownButton<String>(
                      value: _sortBy,
                      isDense: true,
                      borderRadius: BorderRadius.circular(14),
                      dropdownColor: DongwenColors.bgElevatedDark,
                      style: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: DongwenColors.textDark,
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

          // 极简分类胶囊栏
          SizedBox(
            height: 38,
            child: ListView(
              padding: EdgeInsets.symmetric(horizontal: hPad),
              scrollDirection: Axis.horizontal,
              children: [
                _libChip('全部片库', null, false),
                const SizedBox(width: 10),
                for (final lib in _libraries) ...[
                  _libChip(lib.name, lib.id, lib.isRemuxLibrary),
                  const SizedBox(width: 10),
                ],
              ],
            ),
          ),
          const SizedBox(height: 18),

          Expanded(
            child: _loading
                ? const Center(
                    child: CircularProgressIndicator(strokeWidth: 2.2),
                  )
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
                          padding: EdgeInsets.fromLTRB(hPad, 4, hPad, 110),
                          gridDelegate:
                              SliverGridDelegateWithFixedCrossAxisCount(
                            crossAxisCount: cols,
                            crossAxisSpacing: 18,
                            mainAxisSpacing: 22,
                            childAspectRatio: 0.56,
                          ),
                          itemCount: _items.length + (_loadingMore ? 1 : 0),
                          itemBuilder: (_, i) {
                            if (i >= _items.length) {
                              return const Center(
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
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
                                    MaterialPageRoute<void>(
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

  Widget _filterToggle() {
    return GestureDetector(
      onTap: () {
        setState(() => _onlyFavorites = !_onlyFavorites);
        _reloadItems();
      },
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(999),
          color: _onlyFavorites
              ? DongwenColors.danger.withValues(alpha: 0.16)
              : const Color(0x12FFFFFF),
          border: Border.all(
            color: _onlyFavorites
                ? DongwenColors.danger.withValues(alpha: 0.55)
                : DongwenColors.hairline,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              _onlyFavorites
                  ? Icons.favorite_rounded
                  : Icons.favorite_border_rounded,
              size: 15,
              color: _onlyFavorites
                  ? DongwenColors.danger
                  : DongwenColors.textSecondaryDark,
            ),
            const SizedBox(width: 6),
            Text(
              '仅看收藏',
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                color: _onlyFavorites
                    ? Colors.white
                    : DongwenColors.textSecondaryDark,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _libChip(String label, String? id, bool isRemux) {
    final selected = _selectedLibId == id;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: () {
          if (_selectedLibId == id) return;
          setState(() => _selectedLibId = id);
          _reloadItems();
        },
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          padding: const EdgeInsets.symmetric(horizontal: 16),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(999),
            color: selected
                ? (isRemux ? DongwenColors.remuxGold : Colors.white)
                : const Color(0x10FFFFFF),
            border: Border.all(
              color: selected
                  ? Colors.transparent
                  : (isRemux
                      ? DongwenColors.remuxGold.withValues(alpha: 0.4)
                      : DongwenColors.hairline),
            ),
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 13,
              fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
              color: selected
                  ? DongwenColors.bgDark
                  : (isRemux
                      ? DongwenColors.remuxGold
                      : DongwenColors.textDark),
            ),
          ),
        ),
      ),
    );
  }
}
