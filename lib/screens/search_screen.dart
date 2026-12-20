import 'dart:async';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import '../models/media_models.dart';
import '../providers/app_state.dart';
import '../theme/dongwen_theme.dart';
import '../widgets/poster_card.dart';
import 'detail_screen.dart';

/// 原生 iOS / Apple TV 搜索页（CupertinoSearchTextField + 弹性瀑布流）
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
    _debounce = Timer(const Duration(milliseconds: 300), () => _search(value));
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
            padding: EdgeInsets.fromLTRB(hPad, isWide ? 24 : 14, hPad, 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  '搜索',
                  style: TextStyle(
                    fontSize: 30,
                    fontWeight: FontWeight.w700,
                    letterSpacing: -0.6,
                  ),
                ),
                const SizedBox(height: 14),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 620),
                  child: CupertinoSearchTextField(
                    controller: _ctrl,
                    onChanged: _onChanged,
                    onSubmitted: _search,
                    placeholder: '电影、剧集、REMUX 原盘...',
                    backgroundColor: DongwenColors.bgGroupedDark,
                    style: const TextStyle(color: Colors.white, fontSize: 15),
                    placeholderStyle: const TextStyle(
                      color: DongwenColors.textMutedDark,
                      fontSize: 15,
                    ),
                    borderRadius: BorderRadius.circular(11),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 11,
                    ),
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            child: _loading
                ? const Center(child: CupertinoActivityIndicator(radius: 13))
                : !_searched
                    ? const Center(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              CupertinoIcons.search,
                              size: 44,
                              color: DongwenColors.textFaintDark,
                            ),
                            SizedBox(height: 12),
                            Text(
                              '输入片名，检索当前媒体库全部作品',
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
                            physics: const BouncingScrollPhysics(),
                            padding: EdgeInsets.fromLTRB(hPad, 4, hPad, 100),
                            gridDelegate:
                                SliverGridDelegateWithFixedCrossAxisCount(
                              crossAxisCount: cols,
                              crossAxisSpacing: 14,
                              mainAxisSpacing: 18,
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
        ],
      ),
    );
  }
}
