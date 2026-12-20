import 'dart:async';

import 'package:flutter/material.dart';

import '../models/media_models.dart';
import '../providers/app_state.dart';
import '../theme/dongwen_theme.dart';
import '../widgets/poster_card.dart';
import 'detail_screen.dart';

class SearchScreen extends StatefulWidget {
  const SearchScreen({super.key, required this.appState});

  final AppState appState;

  @override
  State<SearchScreen> createState() => _SearchScreenState();
}

class _SearchScreenState extends State<SearchScreen> {
  final _ctrl = TextEditingController();
  Timer? _debounce;
  List<MediaItem> _results = [];
  bool _loading = false;
  bool _searched = false;

  @override
  void dispose() {
    _debounce?.cancel();
    _ctrl.dispose();
    super.dispose();
  }

  void _onChanged(String value) {
    _debounce?.cancel();
    if (value.trim().isEmpty) {
      setState(() {
        _results = [];
        _searched = false;
        _loading = false;
      });
      return;
    }
    _debounce = Timer(const Duration(milliseconds: 320), () => _search(value));
  }

  Future<void> _search(String query) async {
    final adapter = widget.appState.adapter;
    final q = query.trim();
    if (adapter == null || q.isEmpty) return;
    setState(() {
      _loading = true;
      _searched = true;
    });
    try {
      final res = await adapter.getItems(searchTerm: q, limit: 48);
      if (!mounted) return;
      setState(() {
        _results = res.items;
        _loading = false;
      });
    } catch (_) {
      if (mounted) setState(() => _loading = false);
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
            padding: EdgeInsets.fromLTRB(hPad, isWide ? 82 : 18, hPad, 20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  '搜索片库',
                  style: TextStyle(
                    fontSize: 30,
                    fontWeight: FontWeight.w800,
                    letterSpacing: -0.6,
                  ),
                ),
                const SizedBox(height: 16),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 660),
                  child: TextField(
                    controller: _ctrl,
                    onChanged: _onChanged,
                    onSubmitted: _search,
                    decoration: InputDecoration(
                      hintText: '搜索电影、剧集、REMUX 原盘片名...',
                      prefixIcon: const Icon(Icons.search_rounded),
                      suffixIcon: _ctrl.text.isNotEmpty
                          ? IconButton(
                              icon: const Icon(Icons.close_rounded, size: 19),
                              onPressed: () {
                                _ctrl.clear();
                                _onChanged('');
                              },
                            )
                          : null,
                    ),
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            child: _loading
                ? const Center(
                    child: CircularProgressIndicator(strokeWidth: 2.2),
                  )
                : !_searched
                    ? Center(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.movie_filter_outlined,
                              size: 50,
                              color: DongwenColors.textFaintDark
                                  .withValues(alpha: 0.7),
                            ),
                            const SizedBox(height: 14),
                            const Text(
                              '输入片名或关键词，瞬时检索当前媒体库',
                              style: TextStyle(
                                color: DongwenColors.textMutedDark,
                              ),
                            ),
                          ],
                        ),
                      )
                    : _results.isEmpty
                        ? const Center(
                            child: Text(
                              '未找到匹配影片',
                              style: TextStyle(
                                color: DongwenColors.textMutedDark,
                              ),
                            ),
                          )
                        : GridView.builder(
                            padding: EdgeInsets.fromLTRB(hPad, 4, hPad, 110),
                            gridDelegate:
                                SliverGridDelegateWithFixedCrossAxisCount(
                              crossAxisCount: cols,
                              crossAxisSpacing: 18,
                              mainAxisSpacing: 22,
                              childAspectRatio: 0.56,
                            ),
                            itemCount: _results.length,
                            itemBuilder: (_, i) {
                              final item = _results[i];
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
        ],
      ),
    );
  }
}
