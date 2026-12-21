import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import '../models/qp_models.dart';
import '../services/qp_service.dart';
import '../theme/dongwen_theme.dart';
import 'cinema_motion.dart';

/// 管理员专属：原生磨砂求片审批与资源推送队列（与冬温网页管理队列功能 100% 同步）
class QpAdminQueueView extends StatefulWidget {
  const QpAdminQueueView({
    super.key,
    required this.api,
    required this.pushLive,
    this.onChanged,
    this.onSearchTorrents,
  });

  final DongwenQpApi api;
  final bool pushLive;
  final VoidCallback? onChanged;
  final void Function(AdminTorrentSearchContext ctx)? onSearchTorrents;

  @override
  State<QpAdminQueueView> createState() => _QpAdminQueueViewState();
}

class _QpAdminQueueViewState extends State<QpAdminQueueView> {
  final TextEditingController _searchCtrl = TextEditingController();
  final TextEditingController _resKwCtrl = TextEditingController();

  String _status = 'pending';
  String _sort = 'hot';
  int _page = 1;
  int _total = 0;
  bool _loading = true;
  bool _busy = false;
  List<QpRequestItem> _items = [];

  int? _openId;
  List<QpEventItem> _events = [];
  bool _resSearching = false;
  bool _resLoaded = false;
  bool _resShowAll = false;
  String _resRuleGroup = '';
  List<QpTorrentItem> _resResults = [];
  List<QpSiteSearchError> _resErrors = [];
  bool _pushing = false;

  static const _statusFilters = [
    ('pending', '待处理'),
    ('approved', '已受理'),
    ('downloading', '下载中'),
    ('done', '已入库'),
    ('rejected', '未通过'),
    ('', '全部'),
  ];

  @override
  void initState() {
    super.initState();
    _reload();
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    _resKwCtrl.dispose();
    super.dispose();
  }

  Future<void> _reload() async {
    setState(() {
      _page = 1;
      _openId = null;
      _loading = true;
    });
    await _fetch(reset: true);
  }

  Future<void> _fetch({required bool reset}) async {
    try {
      final res = await widget.api.adminListRequests(
        status: _status.isEmpty ? null : _status,
        q: _searchCtrl.text.trim(),
        sort: _sort,
        page: _page,
      );
      if (!mounted) return;
      setState(() {
        _total = res.total;
        _items = reset ? res.items : [..._items, ...res.items];
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _loading = false);
      _toast(e.toString(), isError: true);
    }
  }

  void _toggle(QpRequestItem r) {
    if (_openId == r.id) {
      setState(() => _openId = null);
      return;
    }
    setState(() {
      _openId = r.id;
      _events = [];
      _resLoaded = false;
      _resResults = [];
      _resErrors = [];
      _resRuleGroup = '';
      _resShowAll = false;
      _resKwCtrl.clear();
    });
    _loadEvents(r.id);
  }

  Future<void> _loadEvents(int id) async {
    final evs = await widget.api.adminGetEvents(id);
    if (!mounted || _openId != id) return;
    setState(() => _events = evs);
  }

  void _replaceItem(QpRequestItem? updated) {
    if (updated == null) return;
    final idx = _items.indexWhere((e) => e.id == updated.id);
    if (idx >= 0) {
      setState(() => _items[idx] = updated);
    }
    widget.onChanged?.call();
  }

  Future<void> _runAction(
    Future<QpRequestItem?> Function() fn,
    String successMsg,
  ) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final item = await fn();
      if (!mounted) return;
      _replaceItem(item);
      _toast(successMsg);
      if (_openId != null) _loadEvents(_openId!);
    } catch (e) {
      _toast(e.toString(), isError: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _searchResources(QpRequestItem r, {String? keyword}) async {
    if (_resSearching) return;
    setState(() => _resSearching = true);
    try {
      final data = await widget.api.adminSearchRequestResources(
        r.id,
        keyword: keyword,
      );
      if (!mounted) return;
      setState(() {
        _resLoaded = true;
        _resResults = data.results;
        _resErrors = data.errors;
        _resRuleGroup = data.ruleGroup;
        if ((keyword == null || keyword.isEmpty) && data.keywords.isNotEmpty) {
          _resKwCtrl.text = data.keywords.first;
        }
        _resSearching = false;
      });
      _loadEvents(r.id);
    } catch (e) {
      if (!mounted) return;
      setState(() => _resSearching = false);
      _toast(e.toString(), isError: true);
    }
  }

  Future<void> _pushResource(QpRequestItem r, QpTorrentItem x) async {
    if (_pushing) return;
    final ok = await showCupertinoDialog<bool>(
      context: context,
      builder: (ctx) => CupertinoAlertDialog(
        title: Text(widget.pushLive ? '推送到下载器' : '演练推送'),
        content: Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Text(
            '${x.title}\n${formatQpBytes(x.sizeBytes)} · ${x.siteName}${widget.pushLive ? '' : '\n\n演练模式：只校验种子和目标库，不会真正下载。'}',
          ),
        ),
        actions: [
          CupertinoDialogAction(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('取消'),
          ),
          CupertinoDialogAction(
            isDefaultAction: true,
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(widget.pushLive ? '推送' : '演练'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => _pushing = true);
    try {
      final out = await widget.api.adminPushRequestResource(r.id, rid: x.rid);
      if (!mounted) return;
      _replaceItem(out.updatedRequest);
      if (out.dryRun) {
        _toast('演练通过：将进入「${out.targetLabel}」');
      } else if (out.alreadyExists) {
        _toast('下载器里已有该种子');
      } else {
        _toast('已推送下载，将进入「${out.targetLabel}」');
      }
      _loadEvents(r.id);
    } catch (e) {
      _toast(e.toString(), isError: true);
    } finally {
      if (mounted) setState(() => _pushing = false);
    }
  }

  Future<String?> _promptText({
    required String title,
    required String subtitle,
    required String placeholder,
    String initial = '',
  }) async {
    final ctrl = TextEditingController(text: initial);
    final res = await showCupertinoDialog<String>(
      context: context,
      builder: (ctx) => CupertinoAlertDialog(
        title: Text(title),
        content: Column(
          children: [
            const SizedBox(height: 6),
            Text(subtitle, style: const TextStyle(fontSize: 12.5)),
            const SizedBox(height: 10),
            CupertinoTextField(
              controller: ctrl,
              placeholder: placeholder,
              maxLength: 200,
              maxLines: 3,
              minLines: 1,
              style: const TextStyle(color: Colors.white, fontSize: 13.5),
            ),
          ],
        ),
        actions: [
          CupertinoDialogAction(
            onPressed: () => Navigator.of(ctx).pop(null),
            child: const Text('取消'),
          ),
          CupertinoDialogAction(
            isDefaultAction: true,
            onPressed: () => Navigator.of(ctx).pop(ctrl.text.trim()),
            child: const Text('确定'),
          ),
        ],
      ),
    );
    ctrl.dispose();
    return res;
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

  @override
  Widget build(BuildContext context) {
    final dw = context.dw;
    final isWide = MediaQuery.sizeOf(context).width >= 800;
    final hPad = isWide ? 36.0 : 16.0;

    return Column(
      children: [
        // 顶部状态筛选 + 关键词筛选
        Padding(
          padding: EdgeInsets.fromLTRB(hPad, 4, hPad, 10),
          child: Column(
            children: [
              SizedBox(
                height: 32,
                child: ListView(
                  scrollDirection: Axis.horizontal,
                  physics: const BouncingScrollPhysics(),
                  children: [
                    for (final f in _statusFilters)
                      Padding(
                        padding: const EdgeInsets.only(right: 7),
                        child: GestureDetector(
                          onTap: () {
                            setState(() => _status = f.$1);
                            _reload();
                          },
                          child: AnimatedContainer(
                            duration: const Duration(milliseconds: 160),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 6,
                            ),
                            alignment: Alignment.center,
                            decoration: BoxDecoration(
                              color: _status == f.$1
                                  ? dw.gold.withValues(alpha: 0.18)
                                  : Colors.white.withValues(alpha: 0.06),
                              borderRadius: BorderRadius.circular(99),
                              border: Border.all(
                                color: _status == f.$1
                                    ? dw.gold.withValues(alpha: 0.6)
                                    : dw.hairline,
                                width: 0.65,
                              ),
                            ),
                            child: Text(
                              f.$2,
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: _status == f.$1
                                    ? FontWeight.w700
                                    : FontWeight.w500,
                                color: _status == f.$1
                                    ? dw.gold
                                    : dw.textSecondary,
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: CupertinoSearchTextField(
                      controller: _searchCtrl,
                      placeholder: '按片名筛选求片…',
                      style: TextStyle(color: dw.textPrimary, fontSize: 13.5),
                      placeholderStyle:
                          TextStyle(color: dw.textFaint, fontSize: 13),
                      backgroundColor: Colors.white.withValues(alpha: 0.07),
                      borderRadius: BorderRadius.circular(10),
                      onSubmitted: (_) => _reload(),
                    ),
                  ),
                  const SizedBox(width: 8),
                  DropdownButtonHideUnderline(
                    child: DropdownButton<String>(
                      value: _sort,
                      isDense: true,
                      dropdownColor: const Color(0xFF162038),
                      style: TextStyle(fontSize: 12.5, color: dw.textSecondary),
                      items: const [
                        DropdownMenuItem(value: 'hot', child: Text('同求人数')),
                        DropdownMenuItem(value: 'new', child: Text('最新提交')),
                      ],
                      onChanged: (v) {
                        if (v == null) return;
                        setState(() => _sort = v);
                        _reload();
                      },
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),

        Expanded(
          child: _loading && _items.isEmpty
              ? const Center(child: CupertinoActivityIndicator(radius: 13))
              : _items.isEmpty
                  ? Center(
                      child: Text(
                        _status.isNotEmpty ? '该状态下暂无求片' : '暂无求片记录',
                        style: TextStyle(color: dw.textMuted, fontSize: 13.5),
                      ),
                    )
                  : RefreshIndicator(
                      onRefresh: _reload,
                      color: dw.accent,
                      child: ListView.builder(
                        physics: const BouncingScrollPhysics(
                          parent: AlwaysScrollableScrollPhysics(),
                        ),
                        padding: EdgeInsets.fromLTRB(hPad, 2, hPad, 112),
                        itemCount:
                            _items.length + (_items.length < _total ? 1 : 0),
                        itemBuilder: (_, i) {
                          if (i >= _items.length) {
                            return Padding(
                              padding: const EdgeInsets.symmetric(vertical: 12),
                              child: Center(
                                child: CupertinoButton(
                                  onPressed: _loading
                                      ? null
                                      : () {
                                          _page += 1;
                                          _fetch(reset: false);
                                        },
                                  child: Text(
                                    _loading ? '加载中…' : '加载更多',
                                    style: TextStyle(color: dw.gold),
                                  ),
                                ),
                              ),
                            );
                          }
                          return Padding(
                            padding: const EdgeInsets.only(bottom: 10),
                            child: _buildAdminRequestCard(_items[i], dw),
                          );
                        },
                      ),
                    ),
        ),
      ],
    );
  }

  Widget _buildAdminRequestCard(QpRequestItem r, DongwenPalette dw) {
    final expanded = _openId == r.id;
    final stColor = _statusColor(r.status);

    return GlassSurface(
      borderRadius: BorderRadius.circular(14),
      padding: const EdgeInsets.all(13),
      borderColor:
          expanded ? dw.gold.withValues(alpha: 0.45) : dw.hairline,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => _toggle(r),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(7),
                  child: SizedBox(
                    width: 44,
                    height: 64,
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
                        '${r.seasonLabel}${r.year != null ? ' · ${r.year}' : ''} · ${r.createdByUsername ?? ''} · ${r.voteCount} 人 · ${formatQpRelativeTime(r.createdAt)}',
                        maxLines: 2,
                        style: TextStyle(fontSize: 11.5, color: dw.textMuted),
                      ),
                      if (r.status == 'downloading' && r.progress != null) ...[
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
                    const SizedBox(height: 6),
                    Icon(
                      expanded
                          ? CupertinoIcons.chevron_up
                          : CupertinoIcons.chevron_down,
                      size: 15,
                      color: dw.textFaint,
                    ),
                  ],
                ),
              ],
            ),
          ),

          if (expanded) ...[
            const SizedBox(height: 12),
            Divider(height: 0.5, thickness: 0.5, color: dw.separator),
            const SizedBox(height: 10),

            // 投票人备注列表
            if (r.votes.isNotEmpty) ...[
              for (final v in r.votes)
                Padding(
                  padding: const EdgeInsets.only(bottom: 4),
                  child: Text(
                    '${v.username}：${(v.note?.isNotEmpty ?? false) ? v.note : '（无备注）'}',
                    style: TextStyle(fontSize: 12, color: dw.textSecondary),
                  ),
                ),
              const SizedBox(height: 6),
            ],

            if (r.rejectReason?.isNotEmpty ?? false)
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Text(
                  '拒绝原因：${r.rejectReason}',
                  style: const TextStyle(
                    fontSize: 12,
                    color: DongwenColors.danger,
                  ),
                ),
              ),
            if (r.adminNote?.isNotEmpty ?? false)
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Text(
                  '内部备注：${r.adminNote}',
                  style: TextStyle(fontSize: 12, color: dw.textMuted),
                ),
              ),
            if (r.userMessage?.isNotEmpty ?? false)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(
                  '给求片人的留言：${r.userMessage}',
                  style: TextStyle(fontSize: 12, color: dw.gold),
                ),
              ),

            // 操作按钮组
            Wrap(
              spacing: 7,
              runSpacing: 7,
              children: [
                if (r.status == 'pending')
                  _cmdBtn(
                    '批准',
                    primary: true,
                    onTap: () => _runAction(
                      () => widget.api.adminApproveRequest(r.id),
                      '已批准',
                    ),
                  ),
                if (r.isTv &&
                    const {'pending', 'approved', 'downloading', 'done'}
                        .contains(r.status)) ...[
                  _cmdBtn(
                    r.status == 'pending' ? '批准并追更 4K' : '追更 4K',
                    accent: DongwenColors.accentSoft,
                    onTap: () => _runAction(
                      () => widget.api.adminApproveRequest(
                        r.id,
                        follow: true,
                        quality: '2160p',
                      ),
                      '已开启 4K 追更',
                    ),
                  ),
                  _cmdBtn(
                    r.status == 'pending' ? '追更 1080p' : '追更 1080p',
                    onTap: () => _runAction(
                      () => widget.api.adminApproveRequest(
                        r.id,
                        follow: true,
                        quality: '1080p',
                      ),
                      '已开启 1080p 追更',
                    ),
                  ),
                ],
                if (const {'pending', 'approved', 'downloading'}
                        .contains(r.status) ||
                    (r.status == 'done' && !r.isTv))
                  _cmdBtn(
                    _resSearching
                        ? '搜索中…'
                        : (r.status == 'done' ? '加版本' : '搜资源'),
                    accent: dw.gold,
                    onTap: _resSearching ? null : () => _searchResources(r),
                  ),
                if (widget.onSearchTorrents != null)
                  _cmdBtn(
                    '全网搜种子',
                    accent: dw.gold,
                    onTap: () => widget.onSearchTorrents!(
                      AdminTorrentSearchContext(
                        keyword: r.title,
                        mediaType: r.mediaType,
                        tmdbId: r.tmdbId,
                        title: r.title,
                        originalTitle: r.originalTitle,
                        year: r.year,
                        poster: r.poster,
                        season: r.season,
                        inLibrary: r.status == 'done',
                      ),
                    ),
                  ),
                if (const {'pending', 'approved', 'downloading'}
                    .contains(r.status))
                  _cmdBtn(
                    '标记已入库',
                    accent: DongwenColors.success,
                    onTap: () => _runAction(
                      () => widget.api.adminMarkDoneRequest(r.id),
                      '已标记入库并通知求片人',
                    ),
                  ),
                if (const {'done', 'rejected'}.contains(r.status))
                  _cmdBtn(
                    '重新打开',
                    onTap: () => _runAction(
                      () => widget.api.adminReopenRequest(r.id),
                      '已重新打开',
                    ),
                  ),
                if (const {'pending', 'approved'}.contains(r.status))
                  _cmdBtn(
                    '拒绝',
                    accent: DongwenColors.danger,
                    onTap: () async {
                      final reason = await _promptText(
                        title: '拒绝《${r.title}》',
                        subtitle: '拒绝原因会通知所有求这部片的用户',
                        placeholder: '例如：暂无高清片源',
                      );
                      if (reason == null || reason.isEmpty) return;
                      await _runAction(
                        () => widget.api.adminRejectRequest(r.id, reason),
                        '已拒绝',
                      );
                    },
                  ),
                _cmdBtn(
                  '给求片人留言',
                  onTap: () async {
                    final text = await _promptText(
                      title: '给求片人留言',
                      subtitle: '会发到求片用户的站内通知，不改变求片状态',
                      placeholder: '例如：已开启追更，出源会自动入库',
                    );
                    if (text == null || text.isEmpty) return;
                    await _runAction(
                      () => widget.api.adminUserMessageRequest(r.id, text),
                      '已发送留言',
                    );
                  },
                ),
                _cmdBtn(
                  '内部备注',
                  onTap: () async {
                    final text = await _promptText(
                      title: '管理员内部备注',
                      subtitle: '仅管理员可见',
                      placeholder: '备注信息',
                      initial: r.adminNote ?? '',
                    );
                    if (text == null) return;
                    await _runAction(
                      () => widget.api.adminNoteRequest(r.id, text),
                      '备注已保存',
                    );
                  },
                ),
              ],
            ),

            // 内联搜资源结果面板
            if (_resLoaded) ...[
              const SizedBox(height: 12),
              Divider(height: 0.5, thickness: 0.5, color: dw.separator),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: CupertinoSearchTextField(
                      controller: _resKwCtrl,
                      placeholder: '换个关键词重搜',
                      style: TextStyle(color: dw.textPrimary, fontSize: 12.5),
                      backgroundColor: Colors.white.withValues(alpha: 0.06),
                      onSubmitted: (v) => _searchResources(r, keyword: v),
                    ),
                  ),
                  const SizedBox(width: 8),
                  _cmdBtn(
                    '重搜',
                    onTap: () =>
                        _searchResources(r, keyword: _resKwCtrl.text.trim()),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Row(
                children: [
                  Text(
                    '规则组：${_resRuleGroup.isEmpty ? '默认' : _resRuleGroup} · 共 ${_resResults.length} 条',
                    style: TextStyle(fontSize: 11, color: dw.textFaint),
                  ),
                  const Spacer(),
                  GestureDetector(
                    onTap: () => setState(() => _resShowAll = !_resShowAll),
                    child: Text(
                      _resShowAll ? '仅看合规' : '显示全部',
                      style: TextStyle(fontSize: 11.5, color: dw.gold),
                    ),
                  ),
                ],
              ),
              for (final e in _resErrors)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(
                    '${e.siteName}：${qpSiteErrorLabel(e.error)}',
                    style: const TextStyle(
                      fontSize: 11,
                      color: DongwenColors.warning,
                    ),
                  ),
                ),
              const SizedBox(height: 8),
              ..._buildInlineResources(r, dw),
            ],

            // 时间线事件
            if (_events.isNotEmpty) ...[
              const SizedBox(height: 10),
              Divider(height: 0.5, thickness: 0.5, color: dw.separator),
              const SizedBox(height: 8),
              for (final ev in _events.take(8))
                Padding(
                  padding: const EdgeInsets.only(bottom: 3),
                  child: Text(
                    '${formatQpRelativeTime(ev.createdAt)} · ${ev.actorName} · ${ev.displayText}',
                    style: TextStyle(fontSize: 11, color: dw.textFaint),
                  ),
                ),
            ],
          ],
        ],
      ),
    );
  }

  List<Widget> _buildInlineResources(QpRequestItem r, DongwenPalette dw) {
    final list = (_resShowAll
            ? _resResults
            : _resResults.where((x) => x.ruleOk).toList())
        .take(30)
        .toList();
    if (list.isEmpty) {
      return [
        Text(
          '暂无${_resShowAll ? '' : '符合规则的'}候选资源',
          style: TextStyle(fontSize: 12, color: dw.textFaint),
        ),
      ];
    }
    return list
        .map(
          (x) => Container(
            margin: const EdgeInsets.only(bottom: 8),
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: 0.045),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: dw.hairline, width: 0.5),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  x.title,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: x.ruleOk ? dw.textPrimary : dw.textMuted,
                  ),
                ),
                const SizedBox(height: 5),
                Row(
                  children: [
                    Text(
                      '${x.siteName} · ${formatQpBytes(x.sizeBytes)} · 做种 ${x.seeders} · ${x.score.round()}分',
                      style: TextStyle(fontSize: 11, color: dw.textMuted),
                    ),
                    const Spacer(),
                    _cmdBtn(
                      '推送',
                      primary: x.ruleOk,
                      onTap: _pushing ? null : () => _pushResource(r, x),
                    ),
                  ],
                ),
              ],
            ),
          ),
        )
        .toList();
  }

  Widget _cmdBtn(
    String label, {
    bool primary = false,
    Color? accent,
    VoidCallback? onTap,
  }) {
    final bg = primary
        ? Colors.white
        : (accent != null
            ? accent.withValues(alpha: 0.16)
            : Colors.white.withValues(alpha: 0.08));
    final fg = primary ? Colors.black : (accent ?? Colors.white);
    return Opacity(
      opacity: onTap == null ? 0.45 : 1,
      child: CinemaPressScale(
        onTap: onTap,
        pressedScale: 0.94,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5.5),
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(99),
            border: Border.all(
              color: primary
                  ? Colors.transparent
                  : (accent?.withValues(alpha: 0.45) ??
                      Colors.white.withValues(alpha: 0.16)),
              width: 0.6,
            ),
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w700,
              color: fg,
            ),
          ),
        ),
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
