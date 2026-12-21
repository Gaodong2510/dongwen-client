import 'dart:async';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import '../models/qp_models.dart';
import '../models/server_profile.dart';
import '../providers/app_state.dart';
import '../services/dongwen_api.dart';
import '../services/qp_service.dart';
import '../theme/dongwen_theme.dart';
import '../widgets/cinema_motion.dart';
import '../widgets/qp_admin_queue_view.dart';
import '../widgets/qp_admin_torrent_sheet.dart';
import '../widgets/qp_media_sheet.dart';
import 'detail_screen.dart';

/// 冬温求片中心 & 管理员搜片下载工作台（100% 原生磨砂混合色 + 120Hz 丝滑动效）
class RequestHubScreen extends StatefulWidget {
  const RequestHubScreen({
    super.key,
    required this.appState,
    this.initialTab = 0,
    this.initialSearchQuery,
    this.initialTorrentContext,
  });

  final AppState appState;

  /// 0 = 发现求片, 1 = 我的/大家求片, 2 = 管理员搜片下载, 3 = 管理员求片管理
  final int initialTab;
  final String? initialSearchQuery;
  final AdminTorrentSearchContext? initialTorrentContext;

  @override
  State<RequestHubScreen> createState() => RequestHubScreenState();
}

class RequestHubScreenState extends State<RequestHubScreen> {
  final TextEditingController _searchCtrl = TextEditingController();
  final GlobalKey<QpAdminTorrentViewState> _torrentKey = GlobalKey();
  Timer? _debounce;

  DongwenQpApi? _api;
  int _loadedEpoch = -1;
  String _activePortalToken = '';
  bool _hasActivated = false;
  int _tab = 0;

  QpMeInfo? _me;
  QpStats? _stats;
  bool _pushLive = false;

  // 发现/搜索片单状态
  String _searchType = 'all';
  String _lastQuery = '';
  bool _searching = false;
  String _dtab = 'trending';
  String _mboard = 'hot';
  String _uboard = 'cn';
  bool _gridLoading = true;
  bool _resolving = false;
  String? _gridError;
  List<QpMediaCard> _gridItems = [];
  int _gridPage = 1;
  int _gridTotalPages = 1;
  String _gridNote = '';
  int _gridSeq = 0;

  // 求片记录子标签（mine / follow / pool）
  String _listSubTab = 'mine';
  String _poolSort = 'hot';
  bool _listLoading = false;
  List<QpRequestItem> _mineItems = [];
  int _mineTotal = 0;
  int _minePage = 1;
  List<QpRequestItem> _poolItems = [];
  int _poolTotal = 0;
  int _poolPage = 1;
  List<QpFollowItem> _followItems = [];

  AdminTorrentSearchContext? _pendingTorrentCtx;

  static const _discoverTabs = [
    ('trending', '本周热门'),
    ('updates', '每日更新'),
    ('movie', '电影'),
    ('tv', '剧集'),
    ('anime', '动漫'),
    ('variety', '综艺'),
    ('maoyan', '猫眼榜单'),
  ];

  static const _maoyanBoards = [
    ('hot', '热映口碑'),
    ('coming', '待映热度'),
    ('web', '网播热度'),
  ];

  static const _updateBoards = [
    ('cn', '国产剧'),
    ('kr', '韩剧'),
    ('jp', '日剧'),
    ('west', '欧美剧'),
    ('anime', '每日新番'),
    ('streaming', '流媒体电影'),
  ];

  bool get _isAdmin =>
      _me?.isAdmin == true ||
      widget.appState.activeProfile?.dongwen?.isAdmin == true;

  @override
  void initState() {
    super.initState();
    _tab = widget.initialTab;
    _pendingTorrentCtx = widget.initialTorrentContext;
    widget.appState.addListener(_onAppStateChanged);
    _syncApiClient(triggerLoad: false);
    if ((widget.initialSearchQuery != null &&
            widget.initialSearchQuery!.trim().isNotEmpty) ||
        widget.initialTorrentContext != null) {
      _hasActivated = true;
      _loadInitialData();
      if (widget.initialSearchQuery != null &&
          widget.initialSearchQuery!.trim().isNotEmpty) {
        _searchCtrl.text = widget.initialSearchQuery!.trim();
        _doSearch();
      }
    }
  }

  /// 切换到「求片」Tab 时懒加载（避免 App 冷启动后台并发抢网，遇上次网络异常自动重试恢复）
  void ensureLoaded() {
    if (!mounted) return;
    _syncApiClient(triggerLoad: false);
    if (_api == null) return;
    if (!_hasActivated) {
      _hasActivated = true;
      _loadInitialData();
      return;
    }
    if (_gridError != null || (_gridItems.isEmpty && !_gridLoading)) {
      _loadHeaderMeta();
      _loadGrid(1, append: false);
    }
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _searchCtrl.dispose();
    widget.appState.removeListener(_onAppStateChanged);
    super.dispose();
  }

  void openSearchQuery(String query) {
    _hasActivated = true;
    _syncApiClient(triggerLoad: false);
    setState(() => _tab = 0);
    _searchCtrl.text = query.trim();
    _loadHeaderMeta();
    _doSearch();
  }

  void openAdminTorrentSearch([AdminTorrentSearchContext? ctx]) {
    if (!_isAdmin) return;
    _hasActivated = true;
    _syncApiClient(triggerLoad: false);
    setState(() {
      _tab = 2;
      _pendingTorrentCtx = ctx;
    });
    if (ctx != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _torrentKey.currentState?.applyContext(ctx);
      });
    }
  }

  void _onAppStateChanged() {
    final latestToken = widget.appState.activeProfile?.dongwen?.portalToken ?? '';
    if (widget.appState.sessionEpoch != _loadedEpoch) {
      _syncApiClient(triggerLoad: _hasActivated);
    } else if (latestToken.isNotEmpty && latestToken != _activePortalToken) {
      _activePortalToken = latestToken;
      _api?.updateToken(latestToken);
      if (_hasActivated && _gridError != null) {
        _loadInitialData();
      }
    }
  }

  void _syncApiClient({required bool triggerLoad}) {
    _loadedEpoch = widget.appState.sessionEpoch;
    final profile = widget.appState.activeProfile;
    final token = profile?.dongwen?.portalToken ?? '';
    if (profile == null ||
        profile.type != ServerType.dongwen ||
        token.isEmpty) {
      _activePortalToken = '';
      setState(() {
        _api = null;
        _me = null;
        _stats = null;
        _gridItems = [];
        _gridLoading = false;
      });
      return;
    }
    _activePortalToken = token;
    _api = DongwenQpApi(
      portalToken: token,
      baseUrl: DongwenPortalApi.defaultPortalUrl,
      onRefreshToken: widget.appState.refreshDongwenPortalToken,
    );
    if (triggerLoad) {
      _loadInitialData();
    }
  }

  void _loadInitialData() {
    _loadHeaderMeta();
    _loadGrid(1, append: false);
    _loadUserList('mine', page: 1);
  }

  Future<void> _loadHeaderMeta() async {
    final api = _api;
    if (api == null) return;
    try {
      final results = await Future.wait<dynamic>([
        api.getMe().then<QpMeInfo?>((v) => v).catchError((_) => null),
        api.getStats().then<QpStats?>((v) => v).catchError((_) => null),
      ]);
      if (!mounted) return;
      final me = results[0] as QpMeInfo?;
      final stats = results[1] as QpStats?;
      setState(() {
        _me = me;
        _stats = stats;
      });
      if (me?.isAdmin == true) {
        final live = await api.adminGetPushLive();
        if (mounted) setState(() => _pushLive = live);
      }
    } catch (_) {}
  }

  Future<void> _loadGrid(int page, {required bool append}) async {
    final api = _api;
    if (api == null) return;
    final seq = ++_gridSeq;
    setState(() {
      _gridLoading = true;
      _gridError = null;
      if (!append) _gridItems = [];
    });

    try {
      QpPagedCards data;
      if (_searching) {
        data = await api.searchMedia(
          q: _lastQuery,
          type: _searchType,
          page: page,
        );
      } else if (_dtab == 'maoyan') {
        data = await api.getMaoyan(_mboard);
      } else if (_dtab == 'updates') {
        data = await api.getUpdates(board: _uboard, page: page);
      } else {
        data = await api.discover(tab: _dtab, page: page);
      }
      if (!mounted || seq != _gridSeq) return;
      String note = '';
      if (data.fallback.isNotEmpty) {
        note = data.fallback;
      } else if (_dtab == 'maoyan' && !_searching) {
        note = _mboard == 'web' ? '猫眼专业版 · 网播热度' : '猫眼 · 每 30 分钟更新';
      } else if (data.source == 'douban') {
        note = '数据来自豆瓣 · 实时同步片库状态';
      } else if (data.source == 'bangumi') {
        note = 'Bangumi 每日放送表';
      }
      setState(() {
        _gridItems = append ? [..._gridItems, ...data.items] : data.items;
        _gridPage = data.page;
        _gridTotalPages = data.totalPages;
        _gridNote = note;
        _gridLoading = false;
      });
    } catch (e) {
      if (!mounted || seq != _gridSeq) return;
      setState(() {
        _gridError = e.toString();
        _gridLoading = false;
      });
    }
  }

  void _doSearch() {
    final q = _searchCtrl.text.trim();
    if (q.isEmpty) {
      _clearSearch();
      return;
    }
    setState(() {
      _lastQuery = q;
      _searching = true;
    });
    _loadGrid(1, append: false);
  }

  void _clearSearch() {
    _searchCtrl.clear();
    setState(() {
      _lastQuery = '';
      _searching = false;
    });
    _loadGrid(1, append: false);
  }

  Future<void> _loadUserList(String scope, {int page = 1}) async {
    final api = _api;
    if (api == null) return;
    setState(() => _listLoading = true);
    try {
      if (scope == 'follow') {
        final list = await api.listFollow();
        if (!mounted) return;
        setState(() {
          _followItems = list;
          _listLoading = false;
        });
      } else {
        final data = await api.listRequests(
          scope: scope,
          page: page,
          sort: scope == 'pool' ? _poolSort : 'new',
        );
        if (!mounted) return;
        setState(() {
          if (scope == 'mine') {
            _mineItems = page > 1 ? [..._mineItems, ...data.items] : data.items;
            _mineTotal = data.total;
            _minePage = page;
          } else {
            _poolItems = page > 1 ? [..._poolItems, ...data.items] : data.items;
            _poolTotal = data.total;
            _poolPage = page;
          }
          _listLoading = false;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _listLoading = false);
    }
  }

  Future<void> _openCard(QpMediaCard raw) async {
    final api = _api;
    if (api == null || _resolving) return;
    var card = raw;
    final needsResolve = (card.source == 'maoyan' &&
            (card.doubanId == null || card.doubanId!.isEmpty)) ||
        (card.source == 'bangumi' &&
            card.tmdbId == null &&
            (card.doubanId == null || card.doubanId!.isEmpty));
    if (needsResolve) {
      setState(() => _resolving = true);
      final resolved = await api.resolveTitle(card);
      if (!mounted) return;
      setState(() => _resolving = false);
      if (resolved != null) {
        card = resolved;
      } else if (card.tmdbId == null) {
        _searchCtrl.text = card.title;
        _doSearch();
        return;
      }
    }

    await showQpMediaSheet(
      context,
      api: api,
      card: card,
      me: _me,
      onChanged: _refreshAfterMutation,
      onSearchTorrents: _isAdmin ? openAdminTorrentSearch : null,
      onOpenLibraryItem: _openLibraryItemById,
    );
  }

  Future<void> _openLibraryItemById(String itemId) async {
    final adapter = widget.appState.adapter;
    if (adapter == null) return;
    try {
      final item = await adapter.getItemDetail(itemId);
      if (!mounted) return;
      Navigator.of(context).push(
        CinemaPageRoute<void>(
          builder: (_) => DetailScreen(appState: widget.appState, item: item),
        ),
      );
    } catch (_) {}
  }

  void _refreshAfterMutation() {
    _loadHeaderMeta();
    if (_tab == 1) _loadUserList(_listSubTab, page: 1);
    if (_gridItems.isNotEmpty) _loadGrid(1, append: false);
  }

  Future<void> _withdraw(QpRequestItem req) async {
    final api = _api;
    if (api == null) return;
    try {
      await api.withdrawVote(req.id);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('已撤回求片'),
          backgroundColor: Color(0xEE18233C),
          behavior: SnackBarBehavior.floating,
        ),
      );
      _refreshAfterMutation();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(e.toString()),
          backgroundColor: DongwenColors.danger.withValues(alpha: 0.92),
          behavior: SnackBarBehavior.floating,
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final dw = context.dw;
    final width = MediaQuery.sizeOf(context).width;
    final isWide = width >= 800;
    final hPad = isWide ? 36.0 : 16.0;

    if (_api == null) {
      return SafeArea(
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(28),
            child: GlassSurface(
              borderRadius: BorderRadius.circular(18),
              padding: const EdgeInsets.all(24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(CupertinoIcons.sparkles, size: 38, color: dw.gold),
                  const SizedBox(height: 12),
                  Text(
                    '求片功能仅支持冬温官方账号',
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                      color: dw.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    '切换至冬温官方服务器即可一站式求片与追踪入库进度',
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 13, color: dw.textMuted),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }

    final tabs = <int, Widget>{
      0: const Padding(
        padding: EdgeInsets.symmetric(horizontal: 6),
        child: Text('发现求片', style: TextStyle(fontSize: 12.5)),
      ),
      1: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6),
        child: Text(
          _mineTotal > 0 ? '求片($_mineTotal)' : '我的求片',
          style: const TextStyle(fontSize: 12.5),
        ),
      ),
      if (_isAdmin) ...{
        2: const Padding(
          padding: EdgeInsets.symmetric(horizontal: 6),
          child: Text('搜片下载', style: TextStyle(fontSize: 12.5)),
        ),
        3: const Padding(
          padding: EdgeInsets.symmetric(horizontal: 6),
          child: Text('求片管理', style: TextStyle(fontSize: 12.5)),
        ),
      },
    };
    final safeTab = tabs.containsKey(_tab) ? _tab : 0;

    return SafeArea(
      bottom: false,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // 顶部高级磨砂头部：标题 + 统计胶囊
          Padding(
            padding: EdgeInsets.fromLTRB(hPad, isWide ? 22 : 12, hPad, 10),
            child: Row(
              children: [
                Text(
                  '求片中心',
                  style: TextStyle(
                    fontSize: isWide ? 28 : 24,
                    fontWeight: FontWeight.w800,
                    letterSpacing: -0.4,
                    color: dw.textPrimary,
                  ),
                ),
                if (_isAdmin) ...[
                  const SizedBox(width: 8),
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                    decoration: BoxDecoration(
                      gradient: DongwenColors.remuxGradient,
                      borderRadius: BorderRadius.circular(99),
                    ),
                    child: const Text(
                      'ADMIN',
                      style: TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.w900,
                        color: Color(0xFF1A1205),
                        letterSpacing: 0.6,
                      ),
                    ),
                  ),
                ],
                const Spacer(),
                if (_stats != null) _buildCompactStats(dw),
              ],
            ),
          ),

          // 顶部 Apple 风格毛玻璃分段控制器
          Padding(
            padding: EdgeInsets.fromLTRB(hPad, 0, hPad, 10),
            child: SizedBox(
              width: isWide ? 440 : double.infinity,
              child: CupertinoSlidingSegmentedControl<int>(
                groupValue: safeTab,
                backgroundColor: Colors.white.withValues(alpha: 0.07),
                thumbColor: const Color(0xFF243050),
                children: tabs,
                onValueChanged: (v) {
                  if (v == null) return;
                  setState(() => _tab = v);
                  if (v == 1) _loadUserList(_listSubTab, page: 1);
                },
              ),
            ),
          ),

          // 主内容区（120Hz 丝滑切换）
          Expanded(
            child: AnimatedSwitcher(
              duration: const Duration(milliseconds: 240),
              switchInCurve: Curves.easeOutCubic,
              child: switch (safeTab) {
                0 => _buildDiscoverTab(dw, width, isWide, hPad),
                1 => _buildRecordsTab(dw, hPad),
                2 => QpAdminTorrentView(
                    key: _torrentKey,
                    api: _api!,
                    initialContext: _pendingTorrentCtx,
                    onChanged: _refreshAfterMutation,
                  ),
                3 => QpAdminQueueView(
                    key: const ValueKey('admin_queue_view'),
                    api: _api!,
                    pushLive: _pushLive,
                    onChanged: _refreshAfterMutation,
                    onSearchTorrents: openAdminTorrentSearch,
                  ),
                _ => const SizedBox.shrink(),
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildCompactStats(DongwenPalette dw) {
    final s = _stats!;
    final quota = _isAdmin ? '∞' : '${s.quotaRemaining ?? '—'}';
    return GlassSurface(
      borderRadius: BorderRadius.circular(99),
      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 5),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            '处理中 ${s.inProgress ?? 0}',
            style: TextStyle(fontSize: 11, color: dw.textSecondary),
          ),
          Text(' · ', style: TextStyle(color: dw.textFaint, fontSize: 11)),
          Text(
            '入库 ${s.doneThisMonth ?? 0}',
            style: const TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w600,
              color: DongwenColors.success,
            ),
          ),
          Text(' · ', style: TextStyle(color: dw.textFaint, fontSize: 11)),
          Text(
            '余 $quota',
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w700,
              color: dw.gold,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildDiscoverTab(
    DongwenPalette dw,
    double width,
    bool isWide,
    double hPad,
  ) {
    final contentW = isWide ? width - 225 : width;
    // 求片中心采用舒展 3 列大海报排布（手机端海报清晰大气，角标与评分不拥挤）
    final cols =
        ((contentW - hPad * 2) / (isWide ? 164 : 114)).floor().clamp(3, 8);
    const crossSpacing = 12.0;
    final cellW =
        ((contentW - hPad * 2 - crossSpacing * (cols - 1)) / cols)
            .clamp(92.0, 240.0);
    final cellExtent = cellW * 1.5 + 32;

    return Column(
      key: const ValueKey('qp_discover_tab'),
      children: [
        // 搜索框 + 类型切换
        Padding(
          padding: EdgeInsets.fromLTRB(hPad, 0, hPad, 10),
          child: Row(
            children: [
              Expanded(
                child: CupertinoSearchTextField(
                  controller: _searchCtrl,
                  placeholder: '搜片名、原名或英文名求片…',
                  style: TextStyle(color: dw.textPrimary, fontSize: 14),
                  placeholderStyle:
                      TextStyle(color: dw.textFaint, fontSize: 13.5),
                  backgroundColor: Colors.white.withValues(alpha: 0.08),
                  borderRadius: BorderRadius.circular(11),
                  onChanged: (v) {
                    _debounce?.cancel();
                    if (v.trim().isEmpty) {
                      if (_searching) _clearSearch();
                      return;
                    }
                    _debounce =
                        Timer(const Duration(milliseconds: 650), _doSearch);
                  },
                  onSubmitted: (_) => _doSearch(),
                ),
              ),
              const SizedBox(width: 8),
              for (final t in const [
                ('all', '全'),
                ('movie', '影'),
                ('tv', '剧'),
              ])
                Padding(
                  padding: const EdgeInsets.only(left: 4),
                  child: GestureDetector(
                    onTap: () {
                      setState(() => _searchType = t.$1);
                      if (_searching) _loadGrid(1, append: false);
                    },
                    child: Container(
                      width: 30,
                      height: 34,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: _searchType == t.$1
                            ? dw.accent.withValues(alpha: 0.24)
                            : Colors.white.withValues(alpha: 0.06),
                        borderRadius: BorderRadius.circular(9),
                        border: Border.all(
                          color: _searchType == t.$1
                              ? dw.accent.withValues(alpha: 0.6)
                              : dw.hairline,
                          width: 0.6,
                        ),
                      ),
                      child: Text(
                        t.$2,
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: _searchType == t.$1
                              ? FontWeight.w700
                              : FontWeight.w500,
                          color: _searchType == t.$1
                              ? Colors.white
                              : dw.textMuted,
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),

        // 发现榜单横排标签 或 搜索结果操作条
        if (_searching)
          Padding(
            padding: EdgeInsets.fromLTRB(hPad, 0, hPad, 8),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    '「$_lastQuery」搜索结果',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w700,
                      color: dw.textPrimary,
                    ),
                  ),
                ),
                if (_isAdmin) ...[
                  CinemaPressScale(
                    onTap: () => openAdminTorrentSearch(
                      AdminTorrentSearchContext(
                        keyword: _lastQuery,
                        mediaType: _searchType,
                      ),
                    ),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 5,
                      ),
                      decoration: BoxDecoration(
                        color: dw.gold.withValues(alpha: 0.16),
                        borderRadius: BorderRadius.circular(99),
                        border: Border.all(
                          color: dw.gold.withValues(alpha: 0.5),
                          width: 0.6,
                        ),
                      ),
                      child: Text(
                        '直接搜种子',
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w700,
                          color: dw.gold,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                ],
                GestureDetector(
                  onTap: _clearSearch,
                  child: Text(
                    '返回发现',
                    style: TextStyle(fontSize: 12.5, color: dw.accent),
                  ),
                ),
              ],
            ),
          )
        else ...[
          SizedBox(
            height: 32,
            child: ListView(
              scrollDirection: Axis.horizontal,
              physics: const BouncingScrollPhysics(),
              padding: EdgeInsets.symmetric(horizontal: hPad),
              children: [
                for (final d in _discoverTabs)
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: GestureDetector(
                      onTap: () {
                        if (_dtab == d.$1) return;
                        setState(() => _dtab = d.$1);
                        _loadGrid(1, append: false);
                      },
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 160),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 5.5,
                        ),
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color: _dtab == d.$1
                              ? Colors.white
                              : Colors.white.withValues(alpha: 0.06),
                          borderRadius: BorderRadius.circular(99),
                          border: Border.all(
                            color: _dtab == d.$1
                                ? Colors.transparent
                                : dw.hairline,
                            width: 0.6,
                          ),
                        ),
                        child: Text(
                          d.$2,
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: _dtab == d.$1
                                ? FontWeight.w700
                                : FontWeight.w500,
                            color: _dtab == d.$1
                                ? Colors.black
                                : dw.textSecondary,
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          if (_dtab == 'maoyan' || _dtab == 'updates') ...[
            const SizedBox(height: 8),
            SizedBox(
              height: 28,
              child: ListView(
                scrollDirection: Axis.horizontal,
                physics: const BouncingScrollPhysics(),
                padding: EdgeInsets.symmetric(horizontal: hPad),
                children: [
                  for (final b in (_dtab == 'maoyan'
                      ? _maoyanBoards
                      : _updateBoards))
                    Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: GestureDetector(
                        onTap: () {
                          setState(() {
                            if (_dtab == 'maoyan') {
                              _mboard = b.$1;
                            } else {
                              _uboard = b.$1;
                            }
                          });
                          _loadGrid(1, append: false);
                        },
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 4,
                          ),
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            color: (_dtab == 'maoyan'
                                    ? _mboard == b.$1
                                    : _uboard == b.$1)
                                ? dw.gold.withValues(alpha: 0.18)
                                : Colors.white.withValues(alpha: 0.05),
                            borderRadius: BorderRadius.circular(99),
                            border: Border.all(
                              color: (_dtab == 'maoyan'
                                      ? _mboard == b.$1
                                      : _uboard == b.$1)
                                  ? dw.gold.withValues(alpha: 0.55)
                                  : dw.hairline,
                              width: 0.6,
                            ),
                          ),
                          child: Text(
                            b.$2,
                            style: TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w600,
                              color: (_dtab == 'maoyan'
                                      ? _mboard == b.$1
                                      : _uboard == b.$1)
                                  ? dw.gold
                                  : dw.textMuted,
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ],
          if (_gridNote.isNotEmpty)
            Padding(
              padding: EdgeInsets.fromLTRB(hPad, 6, hPad, 2),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  _gridNote,
                  style: TextStyle(fontSize: 11, color: dw.textFaint),
                ),
              ),
            ),
          const SizedBox(height: 6),
        ],

        // 海报网格
        Expanded(
          child: (_gridLoading && _gridItems.isEmpty) || _resolving
              ? const Center(child: CupertinoActivityIndicator(radius: 13))
              : _gridError != null && _gridItems.isEmpty
                  ? Center(
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              _gridError!,
                              textAlign: TextAlign.center,
                              style:
                                  TextStyle(color: dw.textMuted, fontSize: 13),
                            ),
                            const SizedBox(height: 12),
                            CupertinoButton.filled(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 20,
                                vertical: 8,
                              ),
                              onPressed: () => _loadGrid(1, append: false),
                              child: const Text('重试'),
                            ),
                          ],
                        ),
                      ),
                    )
                  : _gridItems.isEmpty
                      ? Center(
                          child: Text(
                            _searching
                                ? '未找到匹配影视，换个英文名或原名试试'
                                : '暂无榜单内容',
                            style: TextStyle(color: dw.textMuted, fontSize: 13),
                          ),
                        )
                      : RefreshIndicator(
                          onRefresh: () => _loadGrid(1, append: false),
                          color: dw.accent,
                          child: CustomScrollView(
                            physics: const BouncingScrollPhysics(
                              parent: AlwaysScrollableScrollPhysics(),
                            ),
                            slivers: [
                              SliverPadding(
                                padding: EdgeInsets.fromLTRB(
                                  hPad,
                                  4,
                                  hPad,
                                  16,
                                ),
                                sliver: SliverGrid(
                                  gridDelegate:
                                      SliverGridDelegateWithFixedCrossAxisCount(
                                    crossAxisCount: cols,
                                    crossAxisSpacing: crossSpacing,
                                    mainAxisSpacing: 16,
                                    mainAxisExtent: cellExtent,
                                  ),
                                  delegate: SliverChildBuilderDelegate(
                                    (_, i) => _buildQpPosterTile(
                                      _gridItems[i],
                                      cellW,
                                      dw,
                                    ),
                                    childCount: _gridItems.length,
                                  ),
                                ),
                              ),
                              if ((_dtab != 'maoyan' || _searching) &&
                                  _gridPage < _gridTotalPages)
                                SliverToBoxAdapter(
                                  child: Padding(
                                    padding: const EdgeInsets.only(bottom: 24),
                                    child: Center(
                                      child: CupertinoButton(
                                        onPressed: _gridLoading
                                            ? null
                                            : () => _loadGrid(
                                                  _gridPage + 1,
                                                  append: true,
                                                ),
                                        child: Text(
                                          _gridLoading ? '加载中…' : '加载更多',
                                          style: TextStyle(
                                            fontSize: 13.5,
                                            color: dw.gold,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              const SliverToBoxAdapter(
                                child: SizedBox(height: 96),
                              ),
                            ],
                          ),
                        ),
        ),
      ],
    );
  }

  Widget _buildQpPosterTile(
    QpMediaCard item,
    double width,
    DongwenPalette dw,
  ) {
    final posterH = width * 1.5;
    String? badgeText;
    Color badgeColor = dw.gold;
    if (item.inLibrary) {
      badgeText = '已有';
      badgeColor = DongwenColors.success;
    } else if (item.requestStatus == 'downloading') {
      badgeText = '下载中';
      badgeColor = DongwenColors.accentSoft;
    } else if (item.voteCount > 0) {
      badgeText = '${item.voteCount}人求';
      badgeColor = dw.gold;
    }

    return CinemaPressScale(
      onTap: () => _openCard(item),
      pressedScale: 0.95,
      child: SizedBox(
        width: width,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              width: width,
              height: posterH,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: dw.hairline, width: 0.6),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.38),
                    blurRadius: 10,
                    offset: const Offset(0, 4),
                  ),
                ],
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(9.4),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    if (item.poster != null)
                      CachedNetworkImage(
                        imageUrl: item.poster!,
                        fit: BoxFit.cover,
                        placeholder: (_, __) => const CinemaShimmer(),
                        errorWidget: (_, __, ___) =>
                            _posterPlaceholder(item.title, dw),
                      )
                    else
                      _posterPlaceholder(item.title, dw),

                    // 左上角状态角标（已有 / 下载中 / N人求）
                    if (badgeText != null)
                      Positioned(
                        top: 5,
                        left: 5,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 5.5,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: const Color(0xCC0A0F1E),
                            borderRadius: BorderRadius.circular(5),
                            border: Border.all(
                              color: badgeColor.withValues(alpha: 0.7),
                              width: 0.6,
                            ),
                          ),
                          child: Text(
                            badgeText,
                            style: TextStyle(
                              fontSize: 9,
                              fontWeight: FontWeight.w800,
                              color: badgeColor,
                            ),
                          ),
                        ),
                      ),

                    // 右下角评分微标
                    if (item.displayRating != null && item.displayRating! > 0)
                      Positioned(
                        right: 5,
                        bottom: 5,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 5,
                            vertical: 1.5,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.black.withValues(alpha: 0.68),
                            borderRadius: BorderRadius.circular(5),
                          ),
                          child: Text(
                            item.displayRating!.toStringAsFixed(1),
                            style: const TextStyle(
                              fontSize: 9.5,
                              fontWeight: FontWeight.w800,
                              color: DongwenColors.ratingAmber,
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 7),
            Text(
              item.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 12.8,
                fontWeight: FontWeight.w600,
                color: dw.textPrimary,
                height: 1.22,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _posterPlaceholder(String title, DongwenPalette dw) {
    return Container(
      color: const Color(0xFF172036),
      alignment: Alignment.center,
      padding: const EdgeInsets.all(6),
      child: Text(
        title,
        maxLines: 3,
        textAlign: TextAlign.center,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(fontSize: 10.5, color: dw.textMuted),
      ),
    );
  }

  Widget _buildRecordsTab(DongwenPalette dw, double hPad) {
    final showPool = _me?.qpPoolPublic != false || _isAdmin;
    return Column(
      key: const ValueKey('qp_records_tab'),
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(hPad, 2, hPad, 10),
          child: Row(
            children: [
              _subPill(
                '我的求片',
                _listSubTab == 'mine',
                () {
                  setState(() => _listSubTab = 'mine');
                  _loadUserList('mine', page: 1);
                },
                dw,
              ),
              const SizedBox(width: 8),
              _subPill(
                '追更中',
                _listSubTab == 'follow',
                () {
                  setState(() => _listSubTab = 'follow');
                  _loadUserList('follow');
                },
                dw,
              ),
              if (showPool) ...[
                const SizedBox(width: 8),
                _subPill(
                  '大家在求',
                  _listSubTab == 'pool',
                  () {
                    setState(() => _listSubTab = 'pool');
                    _loadUserList('pool', page: 1);
                  },
                  dw,
                ),
              ],
              const Spacer(),
              if (_listSubTab == 'pool')
                GestureDetector(
                  onTap: () {
                    setState(
                      () => _poolSort = _poolSort == 'hot' ? 'new' : 'hot',
                    );
                    _loadUserList('pool', page: 1);
                  },
                  child: Text(
                    _poolSort == 'hot' ? '按热门 ↓' : '按最新 ↓',
                    style: TextStyle(fontSize: 12, color: dw.gold),
                  ),
                ),
            ],
          ),
        ),
        Expanded(
          child: _listLoading &&
                  ((_listSubTab == 'mine' && _mineItems.isEmpty) ||
                      (_listSubTab == 'pool' && _poolItems.isEmpty) ||
                      (_listSubTab == 'follow' && _followItems.isEmpty))
              ? const Center(child: CupertinoActivityIndicator(radius: 13))
              : _listSubTab == 'follow'
                  ? _buildFollowList(dw, hPad)
                  : _buildRequestList(
                      isMine: _listSubTab == 'mine',
                      items:
                          _listSubTab == 'mine' ? _mineItems : _poolItems,
                      total:
                          _listSubTab == 'mine' ? _mineTotal : _poolTotal,
                      page: _listSubTab == 'mine' ? _minePage : _poolPage,
                      dw: dw,
                      hPad: hPad,
                    ),
        ),
      ],
    );
  }

  Widget _subPill(
    String label,
    bool active,
    VoidCallback onTap,
    DongwenPalette dw,
  ) {
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: BoxDecoration(
          color: active
              ? dw.accent.withValues(alpha: 0.22)
              : Colors.white.withValues(alpha: 0.06),
          borderRadius: BorderRadius.circular(99),
          border: Border.all(
            color: active ? dw.accent.withValues(alpha: 0.65) : dw.hairline,
            width: 0.65,
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 12,
            fontWeight: active ? FontWeight.w700 : FontWeight.w500,
            color: active ? Colors.white : dw.textSecondary,
          ),
        ),
      ),
    );
  }

  Widget _buildRequestList({
    required bool isMine,
    required List<QpRequestItem> items,
    required int total,
    required int page,
    required DongwenPalette dw,
    required double hPad,
  }) {
    if (items.isEmpty) {
      return Center(
        child: Text(
          isMine ? '还没有提交过求片，去发现页搜一部想看的吧' : '大家还没有在求的影片',
          style: TextStyle(color: dw.textMuted, fontSize: 13),
        ),
      );
    }

    return RefreshIndicator(
      onRefresh: () => _loadUserList(isMine ? 'mine' : 'pool', page: 1),
      color: dw.accent,
      child: ListView.builder(
        physics: const BouncingScrollPhysics(
          parent: AlwaysScrollableScrollPhysics(),
        ),
        padding: EdgeInsets.fromLTRB(hPad, 2, hPad, 112),
        itemCount: items.length + (items.length < total ? 1 : 0),
        itemBuilder: (_, i) {
          if (i >= items.length) {
            return Center(
              child: CupertinoButton(
                onPressed: () =>
                    _loadUserList(isMine ? 'mine' : 'pool', page: page + 1),
                child: Text('加载更多', style: TextStyle(color: dw.gold)),
              ),
            );
          }
          final r = items[i];
          final stColor = _statusColor(r.status);
          return Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: CinemaPressScale(
              pressedScale: 0.985,
              onTap: () => _openCard(
                QpMediaCard(
                  mediaType: r.mediaType,
                  tmdbId: r.tmdbId,
                  doubanId: r.doubanId,
                  title: r.title,
                  year: r.year,
                  poster: r.poster,
                ),
              ),
              child: GlassSurface(
                borderRadius: BorderRadius.circular(14),
                padding: const EdgeInsets.all(12),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    ClipRRect(
                      borderRadius: BorderRadius.circular(7),
                      child: SizedBox(
                        width: 46,
                        height: 68,
                        child: r.poster != null
                            ? CachedNetworkImage(
                                imageUrl: r.poster!,
                                fit: BoxFit.cover,
                                errorWidget: (_, __, ___) =>
                                    Container(color: const Color(0xFF1A2238)),
                              )
                            : Container(color: const Color(0xFF1A2238)),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            r.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 14.5,
                              fontWeight: FontWeight.w700,
                              color: dw.textPrimary,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            '${r.seasonLabel}${r.year != null ? ' · ${r.year}' : ''} · ${r.voteCount} 人在求 · ${formatQpRelativeTime(r.createdAt)}',
                            style: TextStyle(fontSize: 11.5, color: dw.textMuted),
                          ),
                          if (r.status == 'downloading' &&
                              r.progress != null) ...[
                            const SizedBox(height: 7),
                            ClipRRect(
                              borderRadius: BorderRadius.circular(99),
                              child: LinearProgressIndicator(
                                value: (r.progress! / 100.0).clamp(0.0, 1.0),
                                minHeight: 4,
                                backgroundColor:
                                    Colors.white.withValues(alpha: 0.1),
                                valueColor: const AlwaysStoppedAnimation(
                                  DongwenColors.accentSoft,
                                ),
                              ),
                            ),
                          ],
                          if (r.status == 'rejected' &&
                              (r.rejectReason?.isNotEmpty ?? false))
                            Padding(
                              padding: const EdgeInsets.only(top: 5),
                              child: Text(
                                '原因：${r.rejectReason}',
                                style: const TextStyle(
                                  fontSize: 11.5,
                                  color: DongwenColors.danger,
                                ),
                              ),
                            ),
                          if (isMine && (r.userMessage?.isNotEmpty ?? false))
                            Container(
                              margin: const EdgeInsets.only(top: 6),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                                vertical: 5,
                              ),
                              decoration: BoxDecoration(
                                color: dw.gold.withValues(alpha: 0.1),
                                borderRadius: BorderRadius.circular(6),
                                border: Border(
                                  left: BorderSide(color: dw.gold, width: 2),
                                ),
                              ),
                              child: Text(
                                '管理员留言：${r.userMessage}',
                                style: TextStyle(
                                  fontSize: 11.5,
                                  color: dw.textSecondary,
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 3,
                          ),
                          decoration: BoxDecoration(
                            color: stColor.withValues(alpha: 0.16),
                            borderRadius: BorderRadius.circular(99),
                            border: Border.all(
                              color: stColor.withValues(alpha: 0.45),
                              width: 0.6,
                            ),
                          ),
                          child: Text(
                            r.statusDisplay,
                            style: TextStyle(
                              fontSize: 10.5,
                              fontWeight: FontWeight.w700,
                              color: stColor,
                            ),
                          ),
                        ),
                        const SizedBox(height: 8),
                        if (r.status == 'done' && r.libraryItemId != null)
                          GestureDetector(
                            onTap: () => _openLibraryItemById(r.libraryItemId!),
                            child: Text(
                              '去观看 →',
                              style: TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w700,
                                color: dw.accent,
                              ),
                            ),
                          )
                        else if (isMine &&
                            r.status == 'pending' &&
                            r.votedByMe)
                          GestureDetector(
                            onTap: () => _withdraw(r),
                            child: Text(
                              '撤回',
                              style: TextStyle(
                                fontSize: 11.5,
                                color: dw.textMuted,
                              ),
                            ),
                          )
                        else if (!isMine &&
                            !r.votedByMe &&
                            const {'pending', 'approved', 'downloading'}
                                .contains(r.status))
                          Text(
                            '同求',
                            style: TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w700,
                              color: dw.gold,
                            ),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildFollowList(DongwenPalette dw, double hPad) {
    if (_followItems.isEmpty) {
      return Center(
        child: Text(
          '当前没有正在自动追更的影片',
          style: TextStyle(color: dw.textMuted, fontSize: 13),
        ),
      );
    }

    return RefreshIndicator(
      onRefresh: () => _loadUserList('follow'),
      color: dw.accent,
      child: ListView.builder(
        physics: const BouncingScrollPhysics(
          parent: AlwaysScrollableScrollPhysics(),
        ),
        padding: EdgeInsets.fromLTRB(hPad, 2, hPad, 112),
        itemCount: _followItems.length,
        itemBuilder: (_, i) {
          final f = _followItems[i];
          final lines = f.progressLines;
          final c = f.status == '已完结'
              ? DongwenColors.success
              : DongwenColors.accentSoft;
          return Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: GlassSurface(
              borderRadius: BorderRadius.circular(14),
              padding: const EdgeInsets.all(12),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(7),
                    child: SizedBox(
                      width: 44,
                      height: 64,
                      child: f.poster != null
                          ? CachedNetworkImage(
                              imageUrl: f.poster!,
                              fit: BoxFit.cover,
                            )
                          : Container(color: const Color(0xFF1A2238)),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '${f.title}${f.season != null ? ' · 第 ${f.season} 季' : ''}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w700,
                            color: dw.textPrimary,
                          ),
                        ),
                        const SizedBox(height: 3),
                        Text(
                          '${f.mediaType == 'movie' ? '电影' : '剧集'}${f.year != null ? ' · ${f.year}' : ''}${f.quality != null ? ' · ${f.quality == '2160p' ? '4K' : f.quality}' : ''}',
                          style: TextStyle(fontSize: 11.5, color: dw.textMuted),
                        ),
                        if (lines.isNotEmpty) ...[
                          const SizedBox(height: 5),
                          Text(
                            lines.join(' · '),
                            style: TextStyle(
                              fontSize: 11.5,
                              color: dw.textSecondary,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                    decoration: BoxDecoration(
                      color: c.withValues(alpha: 0.16),
                      borderRadius: BorderRadius.circular(99),
                      border: Border.all(
                        color: c.withValues(alpha: 0.45),
                        width: 0.6,
                      ),
                    ),
                    child: Text(
                      f.status,
                      style: TextStyle(
                        fontSize: 10.5,
                        fontWeight: FontWeight.w700,
                        color: c,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Color _statusColor(String status) {
    switch (status) {
      case 'done':
        return DongwenColors.success;
      case 'downloading':
        return DongwenColors.accentSoft;
      case 'approved':
        return DongwenColors.remuxGold;
      case 'rejected':
        return DongwenColors.danger;
      default:
        return DongwenColors.warning;
    }
  }
}
