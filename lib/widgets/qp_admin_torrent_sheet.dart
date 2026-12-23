import 'dart:ui';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../models/qp_models.dart';
import '../services/qp_service.dart';
import '../theme/dongwen_theme.dart';
import 'dongwen_pull_refresh.dart';
import 'cinema_motion.dart';

/// 管理员专属：原生磨砂 PT 搜片下载工作台（站点筛选 / 分辨率与免费过滤 / 自动匹配 TMDB / 一键推送下载 / 实时下载队列）
class QpAdminTorrentView extends StatefulWidget {
  const QpAdminTorrentView({
    super.key,
    required this.api,
    this.initialContext,
    this.onChanged,
  });

  final DongwenQpApi api;
  final AdminTorrentSearchContext? initialContext;
  final VoidCallback? onChanged;

  @override
  State<QpAdminTorrentView> createState() => QpAdminTorrentViewState();
}

class QpAdminTorrentViewState extends State<QpAdminTorrentView> {
  final TextEditingController _kwCtrl = TextEditingController();
  final TextEditingController _seasonCtrl = TextEditingController();

  bool _showDownloads = false;

  String _mediaType = 'all';
  List<QpTorrentSite> _sites = [];
  final Set<String> _selectedSites = {};
  bool _pushLive = false;

  AdminTorrentSearchContext? _target;
  bool _searching = false;
  bool _searched = false;
  List<QpTorrentItem> _results = [];
  List<QpSiteSearchError> _errors = [];
  String _resFilter = 'all';
  String _sortBy = 'score';
  bool _onlyRuleOk = false;
  bool _onlyFree = false;
  final Map<String, String> _pushedLabel = {};
  bool _followBusy = false;

  // 下载队列状态
  bool _dlLoading = false;
  bool _dlOnline = true;
  String _dlMessage = '';
  List<QpDownloadTask> _downloads = [];

  @override
  void initState() {
    super.initState();
    _loadSites();
    if (widget.initialContext != null) {
      applyContext(widget.initialContext!);
    }
  }

  @override
  void dispose() {
    _kwCtrl.dispose();
    _seasonCtrl.dispose();
    super.dispose();
  }

  void applyContext(AdminTorrentSearchContext ctx) {
    setState(() {
      _showDownloads = false;
      if (ctx.tmdbId != null) {
        _target = ctx;
        _mediaType = ctx.mediaType == 'movie' ? 'movie' : 'tv';
        _kwCtrl.text = (ctx.keyword ?? ctx.title ?? ctx.originalTitle ?? '').trim();
        _seasonCtrl.text =
            _mediaType == 'tv' ? '${ctx.season ?? 1}' : '';
      } else {
        _target = null;
        _mediaType =
            (ctx.mediaType == 'movie' || ctx.mediaType == 'tv') ? ctx.mediaType : 'all';
        _kwCtrl.text = (ctx.keyword ?? ctx.title ?? '').trim();
        _seasonCtrl.clear();
      }
    });
    if (_kwCtrl.text.trim().isNotEmpty) {
      _doSearch();
    }
  }

  Future<void> _loadSites() async {
    try {
      final res = await widget.api.adminGetTorrentSites();
      if (!mounted) return;
      setState(() {
        _sites = res.sites;
        _pushLive = res.pushLive;
      });
    } catch (_) {}
  }

  Future<void> _loadDownloads() async {
    setState(() => _dlLoading = true);
    try {
      final res = await widget.api.adminGetDownloads();
      if (!mounted) return;
      setState(() {
        _dlOnline = res.online;
        _dlMessage = res.message;
        _downloads = res.items;
        _dlLoading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _dlLoading = false;
        _dlOnline = false;
        _dlMessage = e.toString();
      });
    }
  }

  Future<void> _doSearch() async {
    final kw = _kwCtrl.text.trim();
    if (kw.isEmpty || _searching) return;
    setState(() {
      _searching = true;
      _searched = true;
      _results = [];
      _errors = [];
    });
    try {
      final seasonNum = int.tryParse(_seasonCtrl.text.trim());
      final res = await widget.api.adminDirectSearchTorrents(
        keyword: kw,
        mediaType: _mediaType,
        tmdbId: _target?.tmdbId,
        year: _target?.year,
        season: _mediaType == 'tv' ? seasonNum : null,
        sites: _selectedSites.toList(),
      );
      if (!mounted) return;
      setState(() {
        _results = res.results;
        _errors = res.errors;
        _searching = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _searching = false);
      _toast(e.toString(), isError: true);
    }
  }

  Future<void> _startFollowTarget(String quality) async {
    final t = _target;
    if (_followBusy || t == null || t.tmdbId == null || t.mediaType != 'tv') {
      return;
    }
    final season = int.tryParse(_seasonCtrl.text.trim()) ?? t.season ?? 1;
    if (season < 1 || season > 100) {
      _toast('请填写 1–100 的有效季号', isError: true);
      return;
    }
    setState(() => _followBusy = true);
    try {
      await widget.api.adminFollowTv(
        tmdbId: t.tmdbId!,
        season: season,
        quality: quality,
      );
      if (!mounted) return;
      _toast('已开启第 $season 季追更（${quality == '2160p' ? '4K' : '1080p'}）');
      widget.onChanged?.call();
    } catch (e) {
      _toast(e.toString(), isError: true);
    } finally {
      if (mounted) setState(() => _followBusy = false);
    }
  }

  List<String> get _quickKeywords {
    final t = _target;
    if (t == null) return const [];
    final out = <String>[];
    void add(String? s) {
      final v = (s ?? '').trim();
      if (v.isNotEmpty && !out.contains(v)) out.add(v);
    }

    add(t.title);
    add(t.originalTitle);
    if (t.originalTitle != null && t.year != null) {
      add('${t.originalTitle} ${t.year}');
    }
    add(t.tmdbTitle);
    final season = int.tryParse(_seasonCtrl.text.trim()) ?? t.season;
    if (t.mediaType == 'tv' && season != null && season >= 0) {
      final sc = 'S${season.toString().padLeft(2, '0')}';
      if (t.title != null) add('${t.title} $sc');
      if (t.originalTitle != null) add('${t.originalTitle} $sc');
    }
    return out.take(6).toList();
  }

  List<QpTorrentItem> get _filteredResults {
    var list = _results.where((x) {
      if (_onlyRuleOk && !x.ruleOk) return false;
      if (_onlyFree && !x.isFree) return false;
      if (_resFilter != 'all' && x.resolutionBucket != _resFilter) return false;
      return true;
    }).toList();

    int tmRank(QpTorrentItem x) => x.targetMatch == false ? 1 : 0;
    if (_sortBy == 'seeders') {
      list.sort((a, b) {
        final r = tmRank(a).compareTo(tmRank(b));
        return r != 0 ? r : b.seeders.compareTo(a.seeders);
      });
    } else if (_sortBy == 'size_desc') {
      list.sort((a, b) {
        final r = tmRank(a).compareTo(tmRank(b));
        return r != 0 ? r : b.sizeBytes.compareTo(a.sizeBytes);
      });
    } else if (_sortBy == 'size_asc') {
      list.sort((a, b) {
        final r = tmRank(a).compareTo(tmRank(b));
        return r != 0 ? r : a.sizeBytes.compareTo(b.sizeBytes);
      });
    }
    return list;
  }

  void _toast(String msg, {bool isError = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(msg),
        backgroundColor: isError
            ? DongwenColors.danger.withValues(alpha: 0.92)
            : const Color(0xEE18233C),
        behavior: SnackBarBehavior.floating,
        duration: const Duration(seconds: 2),
      ),
    );
  }

  Future<void> _openPushDialog(QpTorrentItem item) async {
    final result = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      barrierColor: Colors.black.withValues(alpha: 0.65),
      builder: (_) => _AdminPushTorrentSheet(
        api: widget.api,
        torrent: item,
        boundTarget: _target,
        boundSeason: int.tryParse(_seasonCtrl.text.trim()) ?? _target?.season,
        defaultMediaType: _mediaType,
        pushLive: _pushLive,
      ),
    );
    if (result != null && mounted) {
      setState(() => _pushedLabel[item.rid] = result);
      widget.onChanged?.call();
    }
  }

  @override
  Widget build(BuildContext context) {
    final dw = context.dw;
    final isWide = MediaQuery.sizeOf(context).width >= 800;
    final hPad = isWide ? 36.0 : 16.0;

    return Column(
      children: [
        // 顶部子模式切换：PT 搜种子 / 实时下载队列
        Padding(
          padding: EdgeInsets.fromLTRB(hPad, 4, hPad, 10),
          child: Row(
            children: [
              _subModePill(
                label: '全网搜种子',
                icon: CupertinoIcons.search,
                active: !_showDownloads,
                onTap: () => setState(() => _showDownloads = false),
              ),
              const SizedBox(width: 8),
              _subModePill(
                label: '下载队列',
                icon: CupertinoIcons.arrow_down_circle,
                active: _showDownloads,
                onTap: () {
                  setState(() => _showDownloads = true);
                  _loadDownloads();
                },
              ),
              const Spacer(),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                decoration: BoxDecoration(
                  color: (_pushLive ? DongwenColors.success : dw.gold)
                      .withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(99),
                  border: Border.all(
                    color: (_pushLive ? DongwenColors.success : dw.gold)
                        .withValues(alpha: 0.45),
                    width: 0.6,
                  ),
                ),
                child: Text(
                  _pushLive ? '真实推送已开' : '演练校验模式',
                  style: TextStyle(
                    fontSize: 10.5,
                    fontWeight: FontWeight.w700,
                    color: _pushLive ? DongwenColors.success : dw.gold,
                  ),
                ),
              ),
            ],
          ),
        ),
        Expanded(
          child: AnimatedSwitcher(
            duration: const Duration(milliseconds: 240),
            child: _showDownloads
                ? _buildDownloadsTab(dw, hPad)
                : _buildTorrentSearchTab(dw, hPad, isWide),
          ),
        ),
      ],
    );
  }

  Widget _subModePill({
    required String label,
    required IconData icon,
    required bool active,
    required VoidCallback onTap,
  }) {
    final dw = context.dw;
    return CinemaPressScale(
      onTap: onTap,
      pressedScale: 0.96,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
        decoration: BoxDecoration(
          color: active
              ? dw.gold.withValues(alpha: 0.18)
              : Colors.white.withValues(alpha: 0.06),
          borderRadius: BorderRadius.circular(99),
          border: Border.all(
            color: active ? dw.gold.withValues(alpha: 0.6) : dw.hairline,
            width: 0.7,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              icon,
              size: 13.5,
              color: active ? dw.gold : dw.textMuted,
            ),
            const SizedBox(width: 5),
            Text(
              label,
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: active ? FontWeight.w700 : FontWeight.w500,
                color: active ? dw.gold : dw.textSecondary,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildTorrentSearchTab(DongwenPalette dw, double hPad, bool isWide) {
    final shown = _filteredResults;
    final okCount = _results.where((x) => x.ruleOk).length;

    return ListView(
      key: const ValueKey('admin_torrent_search'),
      physics: const BouncingScrollPhysics(),
      padding: EdgeInsets.fromLTRB(hPad, 0, hPad, 112),
      children: [
        // 磨砂搜索框 + 类型切换
        GlassSurface(
          borderRadius: BorderRadius.circular(14),
          padding: const EdgeInsets.all(10),
          child: Column(
            children: [
              Row(
                children: [
                  Expanded(
                    child: CupertinoSearchTextField(
                      controller: _kwCtrl,
                      placeholder: '片名、英文名、S02E01 或压制组',
                      style: TextStyle(color: dw.textPrimary, fontSize: 14),
                      placeholderStyle:
                          TextStyle(color: dw.textFaint, fontSize: 13.5),
                      backgroundColor: Colors.white.withValues(alpha: 0.07),
                      borderRadius: BorderRadius.circular(10),
                      onSubmitted: (_) => _doSearch(),
                    ),
                  ),
                  const SizedBox(width: 8),
                  CinemaPressScale(
                    onTap: _searching ? null : _doSearch,
                    child: Container(
                      height: 36,
                      padding: const EdgeInsets.symmetric(horizontal: 15),
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        gradient: DongwenColors.remuxGradient,
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: _searching
                          ? const CupertinoActivityIndicator(
                              radius: 8,
                              color: Color(0xFF1A1205),
                            )
                          : const Text(
                              '搜种子',
                              style: TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w800,
                                color: Color(0xFF1A1205),
                              ),
                            ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  for (final opt in const [
                    ('all', '全部'),
                    ('tv', '剧集'),
                    ('movie', '电影'),
                  ]) ...[
                    _miniFilterChip(
                      label: opt.$2,
                      active: _mediaType == opt.$1,
                      onTap: () => setState(() => _mediaType = opt.$1),
                    ),
                    const SizedBox(width: 6),
                  ],
                  const Spacer(),
                  if (_sites.isNotEmpty)
                    Text(
                      _selectedSites.isEmpty
                          ? '全部 ${_sites.length} 站点'
                          : '已选 ${_selectedSites.length} 站点',
                      style: TextStyle(fontSize: 11.5, color: dw.textFaint),
                    ),
                ],
              ),
              if (_sites.isNotEmpty) ...[
                const SizedBox(height: 8),
                SizedBox(
                  height: 28,
                  child: ListView(
                    scrollDirection: Axis.horizontal,
                    physics: const BouncingScrollPhysics(),
                    children: [
                      _siteChip('全部站点', null, dw),
                      for (final s in _sites) _siteChip(s.name, s, dw),
                    ],
                  ),
                ),
              ],
            ],
          ),
        ),

        // 已关联的影视目标卡
        if (_target != null) ...[
          const SizedBox(height: 10),
          _buildBoundTargetCard(_target!, dw),
        ],

        // 结果筛选排序条
        if (_searched || _results.isNotEmpty) ...[
          const SizedBox(height: 12),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            physics: const BouncingScrollPhysics(),
            child: Row(
              children: [
                for (final rf in const [
                  ('all', '全部'),
                  ('2160p', '4K'),
                  ('1080p', '1080p'),
                  ('other', '其它'),
                ]) ...[
                  _miniFilterChip(
                    label: rf.$2,
                    active: _resFilter == rf.$1,
                    onTap: () => setState(() => _resFilter = rf.$1),
                  ),
                  const SizedBox(width: 6),
                ],
                const SizedBox(width: 4),
                _miniFilterChip(
                  label: '仅合规则',
                  active: _onlyRuleOk,
                  onTap: () => setState(() => _onlyRuleOk = !_onlyRuleOk),
                ),
                const SizedBox(width: 6),
                _miniFilterChip(
                  label: '仅免费',
                  active: _onlyFree,
                  accent: DongwenColors.success,
                  onTap: () => setState(() => _onlyFree = !_onlyFree),
                ),
                const SizedBox(width: 8),
                DropdownButtonHideUnderline(
                  child: DropdownButton<String>(
                    value: _sortBy,
                    isDense: true,
                    dropdownColor: const Color(0xFF162038),
                    style: TextStyle(fontSize: 12, color: dw.textSecondary),
                    items: const [
                      DropdownMenuItem(value: 'score', child: Text('综合排序')),
                      DropdownMenuItem(value: 'seeders', child: Text('做种最多')),
                      DropdownMenuItem(value: 'size_desc', child: Text('体积大→小')),
                      DropdownMenuItem(value: 'size_asc', child: Text('体积小→大')),
                    ],
                    onChanged: (v) {
                      if (v != null) setState(() => _sortBy = v);
                    },
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 6),
          Text(
            _searching
                ? '正在并发检索各 PT 站点…'
                : '共 ${_results.length} 条 · 符合规则 $okCount 条${shown.length != _results.length ? ' · 当前显示 ${shown.length} 条' : ''}',
            style: TextStyle(fontSize: 11.5, color: dw.textFaint),
          ),
        ],

        // 站点错误提示
        for (final err in _errors)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(
              '${err.siteName}：${qpSiteErrorLabel(err.error)}',
              style: TextStyle(
                fontSize: 11.5,
                color: DongwenColors.warning.withValues(alpha: 0.9),
              ),
            ),
          ),

        const SizedBox(height: 10),

        // 骨架屏 / 空状态 / 种子列表
        if (_searching)
          for (int i = 0; i < 4; i++)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(13),
                child: const SizedBox(height: 82, child: CinemaShimmer()),
              ),
            )
        else if (!_searched)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 42),
            child: Column(
              children: [
                Icon(
                  CupertinoIcons.cloud_download,
                  size: 40,
                  color: dw.textFaint,
                ),
                const SizedBox(height: 12),
                Text(
                  '输入片名、英文名或压制组直接搜 PT 种子',
                  style: TextStyle(fontSize: 13.5, color: dw.textMuted),
                ),
                const SizedBox(height: 4),
                Text(
                  '支持片库已有影片补充下载 4K / 杜比视界 / REMUX 版本',
                  style: TextStyle(fontSize: 12, color: dw.textFaint),
                ),
              ],
            ),
          )
        else if (shown.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 38),
            child: Center(
              child: Text(
                _results.isEmpty
                    ? '未搜到相关种子，建议换英文原名或简短片名重试'
                    : '当前筛选条件下无匹配，可放宽清晰度或免费过滤',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 13, color: dw.textMuted),
              ),
            ),
          )
        else
          for (int i = 0; i < shown.length; i++)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: _buildTorrentCard(shown[i], dw),
            ),
      ],
    );
  }

  Widget _siteChip(String name, QpTorrentSite? site, DongwenPalette dw) {
    final active = site == null
        ? _selectedSites.isEmpty
        : _selectedSites.contains(site.id);
    final unhealthy = site?.okLast == false;
    return Padding(
      padding: const EdgeInsets.only(right: 6),
      child: GestureDetector(
        onTap: () {
          setState(() {
            if (site == null) {
              _selectedSites.clear();
            } else if (_selectedSites.contains(site.id)) {
              _selectedSites.remove(site.id);
            } else {
              _selectedSites.add(site.id);
            }
          });
        },
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: active
                ? dw.gold.withValues(alpha: 0.16)
                : Colors.white.withValues(alpha: 0.05),
            borderRadius: BorderRadius.circular(99),
            border: Border.all(
              color: active ? dw.gold.withValues(alpha: 0.55) : dw.hairline,
              width: 0.6,
            ),
          ),
          child: Text(
            name,
            style: TextStyle(
              fontSize: 11.5,
              color: unhealthy
                  ? dw.textFaint
                  : (active ? dw.gold : dw.textSecondary),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildBoundTargetCard(
    AdminTorrentSearchContext t,
    DongwenPalette dw,
  ) {
    return GlassSurface(
      borderRadius: BorderRadius.circular(14),
      padding: const EdgeInsets.all(12),
      borderColor: dw.gold.withValues(alpha: 0.35),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              if (t.poster != null) ...[
                ClipRRect(
                  borderRadius: BorderRadius.circular(6),
                  child: CachedNetworkImage(
                    imageUrl: t.poster!,
                    width: 38,
                    height: 56,
                    fit: BoxFit.cover,
                  ),
                ),
                const SizedBox(width: 11),
              ],
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      t.title ?? '',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                        color: dw.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      children: [
                        if (t.year != null) _specBadge('${t.year}', dw.textMuted),
                        _specBadge(
                          t.mediaType == 'tv' ? '剧集' : '电影',
                          dw.textMuted,
                        ),
                        if (t.tmdbId != null)
                          _specBadge('tmdb:${t.tmdbId}', DongwenColors.accentSoft),
                        if (t.inLibrary)
                          _specBadge('片库已有', DongwenColors.success),
                      ],
                    ),
                  ],
                ),
              ),
              CupertinoButton(
                padding: EdgeInsets.zero,
                minimumSize: const Size(28, 28),
                onPressed: () => setState(() => _target = null),
                child: Icon(
                  CupertinoIcons.xmark_circle_fill,
                  size: 18,
                  color: dw.textFaint,
                ),
              ),
            ],
          ),
          if (_quickKeywords.isNotEmpty) ...[
            const SizedBox(height: 9),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final q in _quickKeywords)
                  GestureDetector(
                    onTap: () {
                      _kwCtrl.text = q;
                      _doSearch();
                    },
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 9,
                        vertical: 4,
                      ),
                      decoration: BoxDecoration(
                        color: _kwCtrl.text.trim() == q
                            ? dw.gold.withValues(alpha: 0.18)
                            : Colors.white.withValues(alpha: 0.06),
                        borderRadius: BorderRadius.circular(99),
                        border: Border.all(
                          color: _kwCtrl.text.trim() == q
                              ? dw.gold.withValues(alpha: 0.55)
                              : dw.hairline,
                          width: 0.6,
                        ),
                      ),
                      child: Text(
                        q,
                        style: TextStyle(
                          fontSize: 11.5,
                          color: _kwCtrl.text.trim() == q
                              ? dw.gold
                              : dw.textSecondary,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ],
          if (t.mediaType == 'tv' && t.tmdbId != null) ...[
            const SizedBox(height: 10),
            Row(
              children: [
                Text(
                  '目标季',
                  style: TextStyle(fontSize: 12, color: dw.textMuted),
                ),
                const SizedBox(width: 8),
                SizedBox(
                  width: 56,
                  height: 30,
                  child: TextField(
                    controller: _seasonCtrl,
                    keyboardType: TextInputType.number,
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 13, color: dw.textPrimary),
                    decoration: InputDecoration(
                      contentPadding: EdgeInsets.zero,
                      filled: true,
                      fillColor: Colors.white.withValues(alpha: 0.07),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(8),
                        borderSide: BorderSide(color: dw.hairline, width: 0.6),
                      ),
                    ),
                  ),
                ),
                const Spacer(),
                _miniFilterChip(
                  label: '追更 4K',
                  active: true,
                  accent: DongwenColors.accentSoft,
                  onTap: () => _startFollowTarget('2160p'),
                ),
                const SizedBox(width: 6),
                _miniFilterChip(
                  label: '追更 1080p',
                  active: false,
                  onTap: () => _startFollowTarget('1080p'),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildTorrentCard(QpTorrentItem x, DongwenPalette dw) {
    final pushed = _pushedLabel[x.rid];
    return Opacity(
      opacity: x.ruleOk ? 1.0 : 0.7,
      child: GlassSurface(
        borderRadius: BorderRadius.circular(14),
        padding: const EdgeInsets.all(13),
        borderColor: x.isRemux
            ? dw.gold.withValues(alpha: 0.42)
            : dw.hairline,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              x.title,
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: dw.textPrimary,
                height: 1.38,
              ),
            ),
            if (x.subtitle.isNotEmpty) ...[
              const SizedBox(height: 3),
              Text(
                x.subtitle,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 11.5,
                  color: dw.textMuted,
                  height: 1.35,
                ),
              ),
            ],
            const SizedBox(height: 8),
            Wrap(
              spacing: 5,
              runSpacing: 5,
              children: [
                if (x.siteName.isNotEmpty) _specBadge(x.siteName, dw.textPrimary),
                for (final tag in x.displayTags)
                  _specBadge(
                    tag,
                    tag.toUpperCase().contains('REMUX') ||
                            tag.toUpperCase().contains('DV')
                        ? dw.gold
                        : DongwenColors.accentSoft,
                  ),
                if (x.promo != null && x.promo!.isNotEmpty)
                  _specBadge(qpPromoLabel(x.promo), DongwenColors.success),
                if (x.hr) _specBadge('H&R', DongwenColors.danger),
                if (x.targetMatch == false)
                  _specBadge('非目标剧', DongwenColors.warning)
                else if (!x.ruleOk)
                  _specBadge('规则外', dw.textFaint),
              ],
            ),
            if (!x.ruleOk && x.rejectReasons.isNotEmpty) ...[
              const SizedBox(height: 5),
              Text(
                x.rejectReasons.join('；'),
                style: TextStyle(fontSize: 11, color: dw.textFaint),
              ),
            ],
            const SizedBox(height: 10),
            Row(
              children: [
                Text(
                  formatQpBytes(x.sizeBytes),
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: dw.textSecondary,
                  ),
                ),
                const SizedBox(width: 12),
                Text(
                  '做种 ${x.seeders}',
                  style: TextStyle(
                    fontSize: 12,
                    color: x.seeders > 0
                        ? DongwenColors.success
                        : dw.textFaint,
                  ),
                ),
                const SizedBox(width: 12),
                Text(
                  '${x.score.round()} 分',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: dw.gold,
                  ),
                ),
                const Spacer(),
                CinemaPressScale(
                  onTap: () => _openPushDialog(x),
                  pressedScale: 0.94,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 13,
                      vertical: 6.5,
                    ),
                    decoration: BoxDecoration(
                      color: pushed != null
                          ? DongwenColors.success.withValues(alpha: 0.16)
                          : (x.ruleOk
                              ? Colors.white
                              : Colors.white.withValues(alpha: 0.12)),
                      borderRadius: BorderRadius.circular(99),
                      border: pushed != null
                          ? Border.all(
                              color:
                                  DongwenColors.success.withValues(alpha: 0.5),
                            )
                          : null,
                    ),
                    child: Text(
                      pushed ?? '推送下载',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: pushed != null
                            ? DongwenColors.success
                            : (x.ruleOk ? Colors.black : Colors.white),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildDownloadsTab(DongwenPalette dw, double hPad) {
    if (_dlLoading && _downloads.isEmpty) {
      return const Center(
        key: ValueKey('dl_loading'),
        child: CupertinoActivityIndicator(radius: 13),
      );
    }
    return DongwenPullRefresh(
      key: const ValueKey('dl_list'),
      onRefresh: _loadDownloads,
      child: ListView(
        physics: const BouncingScrollPhysics(
          parent: AlwaysScrollableScrollPhysics(),
        ),
        padding: EdgeInsets.fromLTRB(hPad, 4, hPad, 112),
        children: [
          if (!_dlOnline)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: GlassSurface(
                borderRadius: BorderRadius.circular(12),
                padding: const EdgeInsets.all(12),
                borderColor: DongwenColors.danger.withValues(alpha: 0.4),
                child: Text(
                  '下载代理离线：${_dlMessage.isEmpty ? '请检查下载节点状态' : _dlMessage}',
                  style: const TextStyle(
                    fontSize: 12.5,
                    color: DongwenColors.danger,
                  ),
                ),
              ),
            ),
          if (_downloads.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 48),
              child: Center(
                child: Text(
                  '当前没有进行中的 DONGWEN 下载任务',
                  style: TextStyle(fontSize: 13.5, color: dw.textMuted),
                ),
              ),
            )
          else
            for (final task in _downloads)
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: GlassSurface(
                  borderRadius: BorderRadius.circular(14),
                  padding: const EdgeInsets.all(13),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              task.requestTitle ?? task.name,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 13.5,
                                fontWeight: FontWeight.w700,
                                color: dw.textPrimary,
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          _specBadge(
                            task.stateLabel,
                            task.normalizedProgress >= 0.999
                                ? DongwenColors.success
                                : DongwenColors.accentSoft,
                          ),
                        ],
                      ),
                      if (task.requestTitle != null &&
                          task.name != task.requestTitle) ...[
                        const SizedBox(height: 3),
                        Text(
                          task.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 11, color: dw.textFaint),
                        ),
                      ],
                      const SizedBox(height: 9),
                      ClipRRect(
                        borderRadius: BorderRadius.circular(99),
                        child: LinearProgressIndicator(
                          value: task.normalizedProgress,
                          minHeight: 5,
                          backgroundColor: Colors.white.withValues(alpha: 0.1),
                          valueColor: AlwaysStoppedAnimation(
                            task.normalizedProgress >= 0.999
                                ? DongwenColors.success
                                : DongwenColors.accentSoft,
                          ),
                        ),
                      ),
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          Text(
                            '${(task.normalizedProgress * 100).toStringAsFixed(1)}%',
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                              color: dw.textPrimary,
                            ),
                          ),
                          const SizedBox(width: 10),
                          Text(
                            formatQpBytes(task.sizeBytes),
                            style: TextStyle(fontSize: 11.5, color: dw.textMuted),
                          ),
                          if (task.dlSpeed > 0) ...[
                            const SizedBox(width: 10),
                            Text(
                              '↓ ${formatQpSpeed(task.dlSpeed)}',
                              style: const TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w600,
                                color: DongwenColors.success,
                              ),
                            ),
                          ],
                          const Spacer(),
                          if (task.category.isNotEmpty)
                            Text(
                              task.category,
                              style: TextStyle(fontSize: 11, color: dw.gold),
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
        ],
      ),
    );
  }

  Widget _miniFilterChip({
    required String label,
    required bool active,
    required VoidCallback onTap,
    Color? accent,
  }) {
    final dw = context.dw;
    final c = accent ?? dw.gold;
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(
          color: active
              ? c.withValues(alpha: 0.16)
              : Colors.white.withValues(alpha: 0.05),
          borderRadius: BorderRadius.circular(99),
          border: Border.all(
            color: active ? c.withValues(alpha: 0.55) : dw.hairline,
            width: 0.6,
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 11.5,
            fontWeight: active ? FontWeight.w700 : FontWeight.w500,
            color: active ? c : dw.textSecondary,
          ),
        ),
      ),
    );
  }

  Widget _specBadge(String text, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2.5),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.13),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: color.withValues(alpha: 0.35), width: 0.55),
      ),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 10.5,
          fontWeight: FontWeight.w600,
          color: color,
        ),
      ),
    );
  }
}

/// 推送种子确认与 TMDB 归属匹配磨砂弹窗
class _AdminPushTorrentSheet extends StatefulWidget {
  const _AdminPushTorrentSheet({
    required this.api,
    required this.torrent,
    required this.boundTarget,
    required this.boundSeason,
    required this.defaultMediaType,
    required this.pushLive,
  });

  final DongwenQpApi api;
  final QpTorrentItem torrent;
  final AdminTorrentSearchContext? boundTarget;
  final int? boundSeason;
  final String defaultMediaType;
  final bool pushLive;

  @override
  State<_AdminPushTorrentSheet> createState() => _AdminPushTorrentSheetState();
}

class _AdminPushTorrentSheetState extends State<_AdminPushTorrentSheet> {
  final TextEditingController _tmdbQueryCtrl = TextEditingController();
  final TextEditingController _seasonCtrl = TextEditingController();
  final TextEditingController _episodesCtrl = TextEditingController();

  bool _resolving = true;
  bool _pushing = false;
  bool _searchingTmdb = false;
  bool _showPicker = false;
  bool _allowWithoutTmdb = false;
  String _mediaType = 'tv';
  QpMediaCard? _selected;
  List<QpMediaCard> _candidates = [];
  String _targetPreview = '';

  @override
  void initState() {
    super.initState();
    final b = widget.boundTarget;
    _mediaType = b?.mediaType ??
        (widget.defaultMediaType == 'movie' ? 'movie' : 'tv');
    if (b != null && b.tmdbId != null) {
      _selected = QpMediaCard(
        mediaType: b.mediaType,
        tmdbId: b.tmdbId,
        title: b.title ?? '',
        originalTitle: b.originalTitle,
        year: b.year,
        poster: b.poster,
        inLibrary: b.inLibrary,
      );
    }
    if (widget.boundSeason != null) {
      _seasonCtrl.text = '${widget.boundSeason}';
    } else if (_mediaType == 'tv') {
      _seasonCtrl.text = '1';
    }
    _resolveInitial();
  }

  @override
  void dispose() {
    _tmdbQueryCtrl.dispose();
    _seasonCtrl.dispose();
    _episodesCtrl.dispose();
    super.dispose();
  }

  Future<void> _resolveInitial() async {
    try {
      final res = await widget.api.adminResolveTorrentTarget(
        rid: widget.torrent.rid,
        title: widget.torrent.title,
        subtitle: widget.torrent.subtitle,
        mediaType: widget.boundTarget?.mediaType ?? widget.defaultMediaType,
        parsed: widget.torrent.parsed,
        tmdbId: widget.boundTarget?.tmdbId,
        season: widget.boundSeason,
      );
      if (!mounted) return;
      setState(() {
        if (res.selected != null) {
          _selected = res.selected;
          _mediaType = res.selected!.mediaType;
        } else if (res.inferredMediaType != null) {
          _mediaType = res.inferredMediaType!;
        }
        if (res.multiSeason && widget.boundSeason == null) {
          _seasonCtrl.clear();
        } else if (res.inferredSeason != null && widget.boundSeason == null) {
          _seasonCtrl.text = '${res.inferredSeason}';
        }
        _candidates = res.candidates;
        _targetPreview = res.targetPreview;
        _resolving = false;
      });
    } catch (_) {
      if (mounted) setState(() => _resolving = false);
    }
  }

  Future<void> _refreshPreview() async {
    if (_selected?.tmdbId == null) {
      setState(() => _targetPreview = '');
      return;
    }
    try {
      final res = await widget.api.adminResolveTorrentTarget(
        rid: widget.torrent.rid,
        title: widget.torrent.title,
        subtitle: widget.torrent.subtitle,
        mediaType: _mediaType,
        parsed: widget.torrent.parsed,
        tmdbId: _selected!.tmdbId,
        season: _mediaType == 'tv' ? int.tryParse(_seasonCtrl.text.trim()) : null,
      );
      if (mounted) setState(() => _targetPreview = res.targetPreview);
    } catch (_) {}
  }

  Future<void> _searchTmdb() async {
    final q = _tmdbQueryCtrl.text.trim();
    if (q.isEmpty || _searchingTmdb) return;
    setState(() => _searchingTmdb = true);
    try {
      final res = await widget.api.searchMedia(
        q: q,
        type: _mediaType,
        source: 'tmdb',
      );
      if (!mounted) return;
      setState(() {
        _candidates = res.items.take(6).toList();
        _searchingTmdb = false;
      });
    } catch (_) {
      if (mounted) setState(() => _searchingTmdb = false);
    }
  }

  List<int>? _parseEpisodes(String raw) {
    final s = raw.trim();
    if (s.isEmpty) return null;
    final out = <int>{};
    for (final part in s.split(RegExp(r'[\s,，、]+'))) {
      final m = RegExp(r'^(\d{1,4})\s*[-~]\s*(\d{1,4})$').firstMatch(part);
      if (m != null) {
        final a = int.parse(m.group(1)!);
        final b = int.parse(m.group(2)!);
        if (a > 0 && b >= a && b - a <= 200) {
          for (int i = a; i <= b; i++) {
            out.add(i);
          }
        }
        continue;
      }
      final n = int.tryParse(part);
      if (n != null && n > 0) out.add(n);
    }
    if (out.isEmpty) return null;
    final list = out.toList()..sort();
    return list;
  }

  Future<void> _confirmPush() async {
    if (_pushing) return;
    if (_selected == null && !_allowWithoutTmdb) return;
    setState(() => _pushing = true);
    try {
      final mType = _selected?.mediaType ?? _mediaType;
      final out = await widget.api.adminDirectPushTorrent(
        rid: widget.torrent.rid,
        mediaType: mType,
        tmdbId: _selected?.tmdbId,
        season: mType == 'tv' ? int.tryParse(_seasonCtrl.text.trim()) : null,
        episodes: mType == 'tv' ? _parseEpisodes(_episodesCtrl.text) : null,
        allowWithoutTmdb: _selected == null && _allowWithoutTmdb,
      );
      if (!mounted) return;
      String badge;
      String msg;
      if (out.dryRun) {
        badge = '演练通过';
        msg = '演练通过：将进入「${out.targetLabel}」';
      } else if (out.alreadyExists) {
        badge = '已在下载器';
        msg = '下载器里已有该种子，未重复添加';
      } else {
        badge = '已推送 ✓';
        msg = '已推送下载，将进入「${out.targetLabel}」';
      }
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(msg),
          backgroundColor: const Color(0xEE18233C),
          behavior: SnackBarBehavior.floating,
        ),
      );
      Navigator.of(context).pop(badge);
    } catch (e) {
      if (!mounted) return;
      setState(() => _pushing = false);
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
    final useBlur = !kIsWeb && defaultTargetPlatform != TargetPlatform.linux;
    const radius = BorderRadius.vertical(top: Radius.circular(24));

    final body = Container(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height * 0.88,
      ),
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xF511182D), Color(0xF60B1323)],
        ),
        borderRadius: radius,
        border: Border.all(color: dw.hairline, width: 0.7),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 14, 14, 10),
            child: Row(
              children: [
                Text(
                  widget.pushLive ? '推送种子到下载器' : '演练推送种子',
                  style: TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w800,
                    color: dw.textPrimary,
                  ),
                ),
                const Spacer(),
                CupertinoButton(
                  padding: EdgeInsets.zero,
                  minimumSize: const Size(32, 32),
                  onPressed: _pushing ? null : () => Navigator.of(context).pop(),
                  child: Icon(
                    CupertinoIcons.xmark_circle_fill,
                    size: 22,
                    color: dw.textFaint,
                  ),
                ),
              ],
            ),
          ),
          Divider(height: 0.5, thickness: 0.5, color: dw.separator),
          Flexible(
            child: SingleChildScrollView(
              physics: const BouncingScrollPhysics(),
              padding: EdgeInsets.fromLTRB(
                20,
                14,
                20,
                MediaQuery.viewInsetsOf(context).bottom + 20,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // 种子摘要
                  GlassSurface(
                    borderRadius: BorderRadius.circular(12),
                    padding: const EdgeInsets.all(12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          widget.torrent.title,
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: dw.textPrimary,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          '${widget.torrent.siteName} · ${formatQpBytes(widget.torrent.sizeBytes)} · 做种 ${widget.torrent.seeders}',
                          style: TextStyle(fontSize: 11.5, color: dw.textMuted),
                        ),
                      ],
                    ),
                  ),

                  if (!widget.pushLive) ...[
                    const SizedBox(height: 10),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: dw.gold.withValues(alpha: 0.1),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(
                          color: dw.gold.withValues(alpha: 0.35),
                        ),
                      ),
                      child: Text(
                        '当前为演练模式：只校验种子与整理路径，不会真实添加下载任务。',
                        style: TextStyle(fontSize: 12, color: dw.gold),
                      ),
                    ),
                  ],

                  const SizedBox(height: 16),
                  Row(
                    children: [
                      Text(
                        '整理归属（TMDB）',
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                          color: dw.textSecondary,
                        ),
                      ),
                      const Spacer(),
                      CupertinoSlidingSegmentedControl<String>(
                        groupValue: _mediaType,
                        thumbColor: Colors.white.withValues(alpha: 0.16),
                        backgroundColor: Colors.white.withValues(alpha: 0.06),
                        children: const {
                          'tv': Padding(
                            padding: EdgeInsets.symmetric(horizontal: 10),
                            child: Text('剧集', style: TextStyle(fontSize: 12)),
                          ),
                          'movie': Padding(
                            padding: EdgeInsets.symmetric(horizontal: 10),
                            child: Text('电影', style: TextStyle(fontSize: 12)),
                          ),
                        },
                        onValueChanged: (v) {
                          if (v == null) return;
                          setState(() => _mediaType = v);
                          _refreshPreview();
                        },
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),

                  if (_resolving)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 12),
                      child: Row(
                        children: [
                          const CupertinoActivityIndicator(radius: 9),
                          const SizedBox(width: 8),
                          Text(
                            '正在自动匹配 TMDB 与目标库路径…',
                            style: TextStyle(fontSize: 12.5, color: dw.textMuted),
                          ),
                        ],
                      ),
                    )
                  else if (_selected != null)
                    GlassSurface(
                      borderRadius: BorderRadius.circular(12),
                      padding: const EdgeInsets.all(10),
                      borderColor: dw.gold.withValues(alpha: 0.45),
                      child: Row(
                        children: [
                          if (_selected!.poster != null) ...[
                            ClipRRect(
                              borderRadius: BorderRadius.circular(6),
                              child: CachedNetworkImage(
                                imageUrl: _selected!.poster!,
                                width: 38,
                                height: 56,
                                fit: BoxFit.cover,
                              ),
                            ),
                            const SizedBox(width: 10),
                          ],
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  _selected!.title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 13.5,
                                    fontWeight: FontWeight.w700,
                                    color: dw.textPrimary,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  'tmdb:${_selected!.tmdbId} · ${_selected!.isTv ? '剧集' : '电影'}${_selected!.year != null ? ' · ${_selected!.year}' : ''}',
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    color: dw.textMuted,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          CupertinoButton(
                            padding: const EdgeInsets.symmetric(horizontal: 10),
                            minimumSize: Size.zero,
                            onPressed: () =>
                                setState(() => _showPicker = !_showPicker),
                            child: Text(
                              _showPicker ? '收起' : '更换',
                              style: TextStyle(fontSize: 12.5, color: dw.gold),
                            ),
                          ),
                        ],
                      ),
                    ),

                  if (_showPicker || (!_resolving && _selected == null)) ...[
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Expanded(
                          child: CupertinoSearchTextField(
                            controller: _tmdbQueryCtrl,
                            placeholder: '搜 TMDB 片名（支持中英文）',
                            style: TextStyle(color: dw.textPrimary, fontSize: 13),
                            backgroundColor: Colors.white.withValues(alpha: 0.07),
                            onSubmitted: (_) => _searchTmdb(),
                          ),
                        ),
                        const SizedBox(width: 8),
                        CupertinoButton(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 8,
                          ),
                          color: Colors.white.withValues(alpha: 0.12),
                          borderRadius: BorderRadius.circular(10),
                          onPressed: _searchingTmdb ? null : _searchTmdb,
                          child: Text(
                            _searchingTmdb ? '搜索中' : '查找',
                            style: const TextStyle(
                              fontSize: 12.5,
                              color: Colors.white,
                            ),
                          ),
                        ),
                      ],
                    ),
                    if (_candidates.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      for (final c in _candidates)
                        ListTile(
                          dense: true,
                          contentPadding:
                              const EdgeInsets.symmetric(horizontal: 6),
                          leading: c.poster != null
                              ? ClipRRect(
                                  borderRadius: BorderRadius.circular(4),
                                  child: CachedNetworkImage(
                                    imageUrl: c.poster!,
                                    width: 30,
                                    height: 44,
                                    fit: BoxFit.cover,
                                  ),
                                )
                              : null,
                          title: Text(
                            c.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 13,
                              color: dw.textPrimary,
                            ),
                          ),
                          subtitle: Text(
                            '${c.isTv ? '剧集' : '电影'}${c.year != null ? ' · ${c.year}' : ''} · tmdb:${c.tmdbId}',
                            style: TextStyle(fontSize: 11, color: dw.textFaint),
                          ),
                          trailing: c.inLibrary
                              ? const Text(
                                  '已有',
                                  style: TextStyle(
                                    fontSize: 11,
                                    color: DongwenColors.success,
                                  ),
                                )
                              : null,
                          onTap: () {
                            setState(() {
                              _selected = c;
                              _mediaType = c.mediaType;
                              _showPicker = false;
                            });
                            _refreshPreview();
                          },
                        ),
                    ],
                  ],

                  if (_mediaType == 'tv') ...[
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        SizedBox(
                          width: 96,
                          child: TextField(
                            controller: _seasonCtrl,
                            keyboardType: TextInputType.number,
                            style:
                                TextStyle(fontSize: 13, color: dw.textPrimary),
                            decoration: InputDecoration(
                              labelText: '季号(多季留空)',
                              labelStyle: TextStyle(
                                fontSize: 11,
                                color: dw.textFaint,
                              ),
                              filled: true,
                              fillColor: Colors.white.withValues(alpha: 0.06),
                              contentPadding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 10,
                              ),
                              border: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(10),
                                borderSide: BorderSide(color: dw.hairline),
                              ),
                            ),
                            onChanged: (_) => _refreshPreview(),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: TextField(
                            controller: _episodesCtrl,
                            style:
                                TextStyle(fontSize: 13, color: dw.textPrimary),
                            decoration: InputDecoration(
                              labelText: '指定集数（留空下全包，如 1-5）',
                              labelStyle: TextStyle(
                                fontSize: 11,
                                color: dw.textFaint,
                              ),
                              filled: true,
                              fillColor: Colors.white.withValues(alpha: 0.06),
                              contentPadding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 10,
                              ),
                              border: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(10),
                                borderSide: BorderSide(color: dw.hairline),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],

                  if (_targetPreview.isNotEmpty) ...[
                    const SizedBox(height: 12),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: Colors.white.withValues(alpha: 0.04),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: dw.hairline, width: 0.6),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '整理入库目标预览',
                            style: TextStyle(fontSize: 11, color: dw.textFaint),
                          ),
                          const SizedBox(height: 3),
                          Text(
                            _targetPreview,
                            style: TextStyle(
                              fontSize: 12,
                              color: dw.gold,
                              fontFamily: 'monospace',
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],

                  if (_selected == null) ...[
                    const SizedBox(height: 8),
                    CheckboxListTile(
                      value: _allowWithoutTmdb,
                      onChanged: (v) =>
                          setState(() => _allowWithoutTmdb = v == true),
                      contentPadding: EdgeInsets.zero,
                      controlAffinity: ListTileControlAffinity.leading,
                      activeColor: dw.gold,
                      title: Text(
                        '暂不关联 TMDB，直接推给下载器（可能进入未分类）',
                        style: TextStyle(fontSize: 12, color: dw.textMuted),
                      ),
                    ),
                  ],

                  const SizedBox(height: 18),
                  SizedBox(
                    width: double.infinity,
                    height: 46,
                    child: CupertinoButton(
                      padding: EdgeInsets.zero,
                      color: (_selected != null || _allowWithoutTmdb)
                          ? Colors.white
                          : Colors.white.withValues(alpha: 0.2),
                      borderRadius: BorderRadius.circular(12),
                      onPressed:
                          (_pushing || (_selected == null && !_allowWithoutTmdb))
                              ? null
                              : _confirmPush,
                      child: _pushing
                          ? const CupertinoActivityIndicator(color: Colors.black)
                          : Text(
                              widget.pushLive ? '确认推送下载' : '确认演练推送',
                              style: const TextStyle(
                                fontSize: 14.5,
                                fontWeight: FontWeight.w800,
                                color: Colors.black,
                              ),
                            ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );

    if (!useBlur) return ClipRRect(borderRadius: radius, child: body);
    return ClipRRect(
      borderRadius: radius,
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 28, sigmaY: 28),
        child: body,
      ),
    );
  }
}
