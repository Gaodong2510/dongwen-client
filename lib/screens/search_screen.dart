import 'dart:async';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import '../models/media_models.dart';
import '../providers/app_state.dart';
import '../theme/dongwen_theme.dart';
import '../widgets/cinema_motion.dart';
import '../widgets/poster_card.dart';
import 'collection_screen.dart';
import 'detail_screen.dart';

/// 原生 iOS / Apple TV 搜索页（完整深浅双模式 + 精确网格行距 + 电影转场）
class SearchScreen extends StatefulWidget {
  const SearchScreen({
    super.key,
    required this.appState,
    this.onRequestMovie,
    this.onAdminSearchTorrents,
  });

  final AppState appState;
  final void Function(String query)? onRequestMovie;
  final void Function(String query)? onAdminSearchTorrents;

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
                Text(
                  '搜索',
                  style: TextStyle(
                    fontSize: 30,
                    fontWeight: FontWeight.w800,
                    letterSpacing: -0.6,
                    color: dw.textPrimary,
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
                    backgroundColor: dw.surface,
                    itemColor: dw.textMuted,
                    style: TextStyle(color: dw.textPrimary, fontSize: 15),
                    placeholderStyle: TextStyle(
                      color: dw.textMuted,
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
                    ? Center(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              CupertinoIcons.search,
                              size: 44,
                              color: dw.textFaint,
                            ),
                            const SizedBox(height: 12),
                            Text(
                              '输入片名，检索当前媒体库全部作品',
                              style: TextStyle(color: dw.textMuted),
                            ),
                          ],
                        ),
                      )
                    : _results.isEmpty
                        ? Center(
                            child: Padding(
                              padding: const EdgeInsets.all(24),
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(
                                    '片库暂未找到「${_ctrl.text.trim()}」',
                                    style: TextStyle(
                                      fontSize: 14,
                                      color: dw.textMuted,
                                    ),
                                  ),
                                  if (widget.onRequestMovie != null &&
                                      _ctrl.text.trim().isNotEmpty) ...[
                                    const SizedBox(height: 16),
                                    Wrap(
                                      spacing: 10,
                                      runSpacing: 10,
                                      alignment: WrapAlignment.center,
                                      children: [
                                        CinemaPressScale(
                                          onTap: () => widget.onRequestMovie!(
                                            _ctrl.text.trim(),
                                          ),
                                          child: Container(
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 16,
                                              vertical: 9,
                                            ),
                                            decoration: BoxDecoration(
                                              color: Colors.white,
                                              borderRadius:
                                                  BorderRadius.circular(99),
                                            ),
                                            child: const Row(
                                              mainAxisSize: MainAxisSize.min,
                                              children: [
                                                Icon(
                                                  CupertinoIcons.sparkles,
                                                  size: 14,
                                                  color: Colors.black,
                                                ),
                                                SizedBox(width: 6),
                                                Text(
                                                  '去求片中心提交',
                                                  style: TextStyle(
                                                    fontSize: 13,
                                                    fontWeight: FontWeight.w700,
                                                    color: Colors.black,
                                                  ),
                                                ),
                                              ],
                                            ),
                                          ),
                                        ),
                                        if (widget.onAdminSearchTorrents !=
                                            null)
                                          CinemaPressScale(
                                            onTap: () =>
                                                widget.onAdminSearchTorrents!(
                                              _ctrl.text.trim(),
                                            ),
                                            child: Container(
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                horizontal: 15,
                                                vertical: 9,
                                              ),
                                              decoration: BoxDecoration(
                                                color: dw.gold
                                                    .withValues(alpha: 0.16),
                                                borderRadius:
                                                    BorderRadius.circular(99),
                                                border: Border.all(
                                                  color: dw.gold
                                                      .withValues(alpha: 0.55),
                                                ),
                                              ),
                                              child: Row(
                                                mainAxisSize: MainAxisSize.min,
                                                children: [
                                                  Icon(
                                                    CupertinoIcons
                                                        .cloud_download,
                                                    size: 14,
                                                    color: dw.gold,
                                                  ),
                                                  const SizedBox(width: 6),
                                                  Text(
                                                    '管理员搜种子',
                                                    style: TextStyle(
                                                      fontSize: 13,
                                                      fontWeight:
                                                          FontWeight.w700,
                                                      color: dw.gold,
                                                    ),
                                                  ),
                                                ],
                                              ),
                                            ),
                                          ),
                                      ],
                                    ),
                                  ],
                                ],
                              ),
                            ),
                          )
                        : GridView.builder(
                            physics: const BouncingScrollPhysics(),
                            padding: EdgeInsets.fromLTRB(hPad, 4, hPad, 108),
                            gridDelegate:
                                SliverGridDelegateWithFixedCrossAxisCount(
                              crossAxisCount: cols,
                              crossAxisSpacing: crossSpacing,
                              mainAxisSpacing: 16,
                              mainAxisExtent: cellExtent,
                            ),
                            itemCount: _results.length,
                            itemBuilder: (_, i) {
                              final item = _results[i];
                              return PosterCard(
                                item: item,
                                width: cellW,
                                imageHeaders: headers,
                                onTap: () {
                                  Navigator.of(context).push(
                                    CinemaPageRoute<void>(
                                      builder: (_) =>
                                          item.type == MediaItemType.boxSet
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
                                },
                              );
                            },
                          ),
          ),
        ],
      ),
    );
  }
}
