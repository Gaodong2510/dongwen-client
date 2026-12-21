import 'dart:ui';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../models/qp_models.dart';
import '../services/qp_service.dart';
import '../theme/dongwen_theme.dart';
import 'cinema_motion.dart';

/// 原生磨砂影视求片详情抽屉（支持电影求片/同求/撤回、剧集分季求片、豆瓣候选对齐、管理员一键追更与搜种子）
Future<void> showQpMediaSheet(
  BuildContext context, {
  required DongwenQpApi api,
  required QpMediaCard card,
  required QpMeInfo? me,
  VoidCallback? onChanged,
  void Function(AdminTorrentSearchContext ctx)? onSearchTorrents,
  void Function(String libraryItemId)? onOpenLibraryItem,
}) {
  final isWide = MediaQuery.sizeOf(context).width >= 760;
  if (isWide) {
    return showGeneralDialog<void>(
      context: context,
      barrierDismissible: true,
      barrierLabel: '关闭详情',
      barrierColor: Colors.black.withValues(alpha: 0.6),
      transitionDuration: const Duration(milliseconds: 280),
      pageBuilder: (_, __, ___) => Align(
        alignment: Alignment.centerRight,
        child: Material(
          color: Colors.transparent,
          child: SizedBox(
            width: 520,
            height: double.infinity,
            child: _QpMediaSheetBody(
              api: api,
              initialCard: card,
              me: me,
              isWide: true,
              onChanged: onChanged,
              onSearchTorrents: onSearchTorrents,
              onOpenLibraryItem: onOpenLibraryItem,
            ),
          ),
        ),
      ),
      transitionBuilder: (_, anim, __, child) {
        final curved = CurvedAnimation(parent: anim, curve: Curves.easeOutExpo);
        return SlideTransition(
          position: Tween<Offset>(
            begin: const Offset(0.14, 0),
            end: Offset.zero,
          ).animate(curved),
          child: FadeTransition(opacity: curved, child: child),
        );
      },
    );
  }

  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    barrierColor: Colors.black.withValues(alpha: 0.62),
    builder: (_) => FractionallySizedBox(
      heightFactor: 0.88,
      child: _QpMediaSheetBody(
        api: api,
        initialCard: card,
        me: me,
        isWide: false,
        onChanged: onChanged,
        onSearchTorrents: onSearchTorrents,
        onOpenLibraryItem: onOpenLibraryItem,
      ),
    ),
  );
}

class _QpMediaSheetBody extends StatefulWidget {
  const _QpMediaSheetBody({
    required this.api,
    required this.initialCard,
    required this.me,
    required this.isWide,
    this.onChanged,
    this.onSearchTorrents,
    this.onOpenLibraryItem,
  });

  final DongwenQpApi api;
  final QpMediaCard initialCard;
  final QpMeInfo? me;
  final bool isWide;
  final VoidCallback? onChanged;
  final void Function(AdminTorrentSearchContext ctx)? onSearchTorrents;
  final void Function(String libraryItemId)? onOpenLibraryItem;

  @override
  State<_QpMediaSheetBody> createState() => _QpMediaSheetBodyState();
}

class _QpMediaSheetBodyState extends State<_QpMediaSheetBody> {
  final TextEditingController _noteCtrl = TextEditingController();
  late QpMediaCard _card;
  QpMediaDetail? _detail;
  bool _loading = true;
  bool _busy = false;
  String? _error;

  bool get _isAdmin => widget.me?.isAdmin == true;
  bool get _canSubmit => widget.me?.qpEnabled != false;

  @override
  void initState() {
    super.initState();
    _card = widget.initialCard;
    _load();
  }

  @override
  void dispose() {
    _noteCtrl.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      QpMediaDetail d;
      if (_card.doubanId != null && _card.doubanId!.isNotEmpty) {
        d = await widget.api.getDoubanDetail(
          doubanId: _card.doubanId!,
          mediaType: _card.mediaType,
        );
      } else if (_card.tmdbId != null) {
        d = await widget.api.getMediaDetail(
          mediaType: _card.mediaType,
          tmdbId: _card.tmdbId!,
        );
      } else {
        throw QpApiException('缺少影视资料编号，请通过搜索重试');
      }
      if (!mounted) return;
      setState(() {
        _detail = d;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _loading = false;
      });
    }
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

  Future<void> _pickCandidate(QpMediaCard cand) async {
    if (cand.tmdbId == null) return;
    final keep = _detail;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final d = await widget.api.getMediaDetail(
        mediaType: cand.mediaType,
        tmdbId: cand.tmdbId!,
      );
      if (!mounted) return;
      setState(() {
        _detail = QpMediaDetail(
          mediaType: d.mediaType,
          title: (d.mediaType == 'tv' && (keep?.baseTitle?.isNotEmpty ?? false))
              ? keep!.baseTitle!
              : (keep?.title.isNotEmpty == true ? keep!.title : d.title),
          tmdbId: d.tmdbId,
          doubanId: keep?.doubanId ?? d.doubanId,
          originalTitle: d.originalTitle,
          tmdbTitle: d.tmdbTitle,
          baseTitle: keep?.baseTitle ?? d.baseTitle,
          kindLabel: d.kindLabel,
          year: d.year ?? keep?.year,
          poster: keep?.poster ?? d.poster,
          backdrop: d.backdrop ?? keep?.backdrop,
          overview: keep?.overview.isNotEmpty == true ? keep!.overview : d.overview,
          doubanRating: keep?.doubanRating ?? d.doubanRating,
          voteAverage: d.voteAverage,
          genres: d.genres,
          inLibrary: d.inLibrary,
          libraryItemId: d.libraryItemId,
          votedByMe: d.votedByMe,
          isOngoing: d.isOngoing,
          seasonHint: keep?.seasonHint ?? d.seasonHint,
          request: d.request,
          seasons: d.seasons,
          tmdbCandidates: const [],
        );
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
      });
      _toast(e.toString(), isError: true);
    }
  }

  Future<void> _submit({int? season}) async {
    final d = _detail;
    if (_busy || d == null || d.tmdbId == null) return;
    setState(() => _busy = true);
    try {
      final merged = await widget.api.submitRequest(
        mediaType: d.mediaType,
        tmdbId: d.tmdbId!,
        doubanId: d.doubanId,
        season: d.isTv ? season : null,
        note: _noteCtrl.text.trim(),
      );
      _noteCtrl.clear();
      _toast(merged ? '已加入同求，入库后将通知你' : '求片已提交，入库后将通知你');
      widget.onChanged?.call();
      await _load();
    } catch (e) {
      _toast(e.toString(), isError: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _withdraw(QpRequestItem req) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await widget.api.withdrawVote(req.id);
      _toast('已撤回求片');
      widget.onChanged?.call();
      await _load();
    } catch (e) {
      _toast(e.toString(), isError: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _startFollow(int season, String quality) async {
    final d = _detail;
    if (_busy || d == null || d.tmdbId == null) return;
    setState(() => _busy = true);
    try {
      await widget.api.adminFollowTv(
        tmdbId: d.tmdbId!,
        season: season,
        quality: quality,
        doubanId: d.doubanId,
      );
      _toast('已开启第 $season 季追更（${quality == '2160p' ? '4K' : '1080p'}）');
      widget.onChanged?.call();
      await _load();
    } catch (e) {
      _toast(e.toString(), isError: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _triggerTorrentSearch({QpSeasonInfo? seasonObj}) {
    final d = _detail;
    final mType = d?.mediaType ?? _card.mediaType;
    final ctx = AdminTorrentSearchContext(
      keyword: d?.title ?? _card.title,
      mediaType: mType == 'tv' ? 'tv' : 'movie',
      tmdbId: d?.tmdbId ?? _card.tmdbId,
      title: d?.title ?? _card.title,
      originalTitle: d?.originalTitle ?? _card.originalTitle,
      tmdbTitle: d?.tmdbTitle,
      year: d?.year ?? _card.year,
      poster: d?.poster ?? _card.poster,
      season: mType == 'tv'
          ? (seasonObj?.seasonNumber ?? d?.seasonHint ?? _card.seasonHint)
          : null,
      inLibrary: seasonObj?.inLibrary ?? d?.inLibrary ?? _card.inLibrary,
      following: seasonObj?.following ?? false,
      followQuality: seasonObj?.followQuality,
    );
    Navigator.of(context).pop();
    widget.onSearchTorrents?.call(ctx);
  }

  @override
  Widget build(BuildContext context) {
    final dw = context.dw;
    final useBlur = !kIsWeb && defaultTargetPlatform != TargetPlatform.linux;
    final radius = widget.isWide
        ? const BorderRadius.horizontal(left: Radius.circular(20))
        : const BorderRadius.vertical(top: Radius.circular(24));

    final panel = Container(
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            Color(0xF011182D),
            Color(0xF2151529),
            Color(0xF40B1323),
          ],
        ),
        borderRadius: radius,
        border: Border.all(color: dw.hairline, width: 0.7),
      ),
      child: Column(
        children: [
          if (!widget.isWide)
            Padding(
              padding: const EdgeInsets.only(top: 10, bottom: 2),
              child: Container(
                width: 38,
                height: 4,
                decoration: BoxDecoration(
                  color: Colors.white.withValues(alpha: 0.24),
                  borderRadius: BorderRadius.circular(99),
                ),
              ),
            ),
          Expanded(
            child: Stack(
              children: [
                if (_loading)
                  _buildSkeleton()
                else if (_error != null)
                  _buildError(dw)
                else if (_detail != null)
                  _buildContent(_detail!, dw),

                // 右上角极简磨砂关闭按钮
                Positioned(
                  top: widget.isWide ? 18 : 10,
                  right: 16,
                  child: CinemaPressScale(
                    onTap: () => Navigator.of(context).pop(),
                    child: Container(
                      width: 34,
                      height: 34,
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: 0.48),
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: Colors.white.withValues(alpha: 0.18),
                          width: 0.6,
                        ),
                      ),
                      child: const Icon(
                        CupertinoIcons.xmark,
                        size: 16,
                        color: Colors.white,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );

    if (!useBlur) return ClipRRect(borderRadius: radius, child: panel);
    return ClipRRect(
      borderRadius: radius,
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 28, sigmaY: 28),
        child: panel,
      ),
    );
  }

  Widget _buildSkeleton() {
    return ListView(
      padding: const EdgeInsets.fromLTRB(22, 24, 22, 32),
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(10),
              child: const SizedBox(
                width: 96,
                height: 144,
                child: CinemaShimmer(),
              ),
            ),
            const SizedBox(width: 16),
            const Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(height: 14, width: 90, child: CinemaShimmer()),
                  SizedBox(height: 10),
                  SizedBox(height: 22, width: 180, child: CinemaShimmer()),
                  SizedBox(height: 10),
                  SizedBox(height: 14, width: 130, child: CinemaShimmer()),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: 22),
        const SizedBox(height: 64, child: CinemaShimmer()),
        const SizedBox(height: 18),
        const SizedBox(height: 52, child: CinemaShimmer()),
      ],
    );
  }

  Widget _buildError(DongwenPalette dw) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              CupertinoIcons.exclamationmark_circle,
              size: 38,
              color: dw.textMuted,
            ),
            const SizedBox(height: 12),
            Text(
              _error ?? '详情加载失败',
              textAlign: TextAlign.center,
              style: TextStyle(color: dw.textSecondary, fontSize: 13.5),
            ),
            const SizedBox(height: 16),
            CupertinoButton.filled(
              padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 10),
              onPressed: _load,
              child: const Text('重试', style: TextStyle(fontSize: 14)),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildContent(QpMediaDetail d, DongwenPalette dw) {
    final hintSeason =
        d.isTv ? (d.seasonHint ?? _card.seasonHint) : null;

    return SingleChildScrollView(
      physics: const BouncingScrollPhysics(),
      padding: EdgeInsets.fromLTRB(
        20,
        widget.isWide ? 24 : 14,
        20,
        MediaQuery.viewInsetsOf(context).bottom + 32,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // 顶部剧照氛围头部
          Stack(
            children: [
              if (d.backdrop != null)
                Positioned.fill(
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(14),
                    child: Opacity(
                      opacity: 0.22,
                      child: CachedNetworkImage(
                        imageUrl: d.backdrop!,
                        fit: BoxFit.cover,
                        errorWidget: (_, __, ___) => const SizedBox.shrink(),
                      ),
                    ),
                  ),
                ),
              Padding(
                padding: const EdgeInsets.fromLTRB(4, 10, 38, 10),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    // 海报
                    Container(
                      width: 96,
                      height: 144,
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: dw.hairline, width: 0.6),
                        boxShadow: [
                          BoxShadow(
                            color: Colors.black.withValues(alpha: 0.5),
                            blurRadius: 18,
                            offset: const Offset(0, 8),
                          ),
                        ],
                      ),
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(9.5),
                        child: d.poster != null
                            ? CachedNetworkImage(
                                imageUrl: d.poster!,
                                fit: BoxFit.cover,
                                placeholder: (_, __) => const CinemaShimmer(),
                                errorWidget: (_, __, ___) =>
                                    _posterFallback(d.title, dw),
                              )
                            : _posterFallback(d.title, dw),
                      ),
                    ),
                    const SizedBox(width: 16),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '${d.kindLabel ?? (d.isTv ? '剧集' : '电影')}${d.year != null ? ' · ${d.year}' : ''}',
                            style: TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w700,
                              color: dw.gold,
                              letterSpacing: 0.6,
                            ),
                          ),
                          const SizedBox(height: 5),
                          Text(
                            d.title,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 20,
                              fontWeight: FontWeight.w800,
                              color: dw.textPrimary,
                              height: 1.2,
                            ),
                          ),
                          if (d.originalTitle != null &&
                              d.originalTitle!.isNotEmpty &&
                              d.originalTitle != d.title) ...[
                            const SizedBox(height: 3),
                            Text(
                              d.originalTitle!,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 12,
                                color: dw.textMuted,
                              ),
                            ),
                          ],
                          const SizedBox(height: 8),
                          Wrap(
                            spacing: 6,
                            runSpacing: 6,
                            children: [
                              if (d.doubanRating != null)
                                _tagChip(
                                  '豆瓣 ${d.doubanRating!.toStringAsFixed(1)}',
                                  color: dw.gold,
                                )
                              else if (d.voteAverage != null)
                                _tagChip(
                                  'TMDB ${d.voteAverage!.toStringAsFixed(1)}',
                                  color: DongwenColors.accentSoft,
                                ),
                              for (final g in d.genres)
                                _tagChip(g, color: dw.textSecondary),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),

          if (d.overview.isNotEmpty) ...[
            const SizedBox(height: 14),
            Text(
              d.overview,
              maxLines: 5,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 13,
                height: 1.6,
                color: dw.textSecondary,
              ),
            ),
          ],

          const SizedBox(height: 18),
          Divider(height: 0.5, thickness: 0.5, color: dw.separator),
          const SizedBox(height: 16),

          // 情况 A: 豆瓣未自动匹配 TMDB 候选列表
          if (d.unmapped) _buildUnmappedSection(d, dw),

          // 情况 B: 电影操作栏
          if (!d.unmapped && !d.isTv) _buildMovieActions(d, dw),

          // 情况 C: 剧集分季列表
          if (!d.unmapped && d.isTv) _buildSeasonsSection(d, hintSeason, dw),

          // 备注输入框
          if (!d.unmapped) ...[
            const SizedBox(height: 18),
            Text(
              '求片备注（可选）',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: dw.textMuted,
              ),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _noteCtrl,
              maxLength: 200,
              maxLines: 2,
              style: TextStyle(fontSize: 13.5, color: dw.textPrimary),
              decoration: InputDecoration(
                hintText: '例如想要的版本、杜比视界或中文字幕需求',
                hintStyle: TextStyle(fontSize: 13, color: dw.textFaint),
                filled: true,
                fillColor: Colors.white.withValues(alpha: 0.06),
                counterStyle: TextStyle(fontSize: 11, color: dw.textFaint),
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 10,
                ),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: BorderSide(color: dw.hairline, width: 0.6),
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: BorderSide(color: dw.hairline, width: 0.6),
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: BorderSide(color: dw.accent, width: 1.0),
                ),
              ),
            ),
            if (widget.me != null)
              Text(
                _isAdmin
                    ? '${widget.me!.tierLabel} · 管理员无配额限制'
                    : '${widget.me!.tierLabel} · 当前剩余同时处理额度 ${widget.me!.activeRemaining ?? '—'} 部',
                style: TextStyle(fontSize: 11.5, color: dw.textFaint),
              ),
          ],
        ],
      ),
    );
  }

  Widget _buildUnmappedSection(QpMediaDetail d, DongwenPalette dw) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          '选择对应的资料库条目',
          style: TextStyle(
            fontSize: 14,
            fontWeight: FontWeight.w700,
            color: dw.textPrimary,
          ),
        ),
        const SizedBox(height: 4),
        Text(
          '自动匹配未命中 TMDB，请点选最相近的一条后再提交求片',
          style: TextStyle(fontSize: 12, color: dw.textMuted),
        ),
        const SizedBox(height: 12),
        if (d.tmdbCandidates.isEmpty)
          Text(
            '暂无自动候选，建议用英文原名搜索。',
            style: TextStyle(fontSize: 13, color: dw.textFaint),
          )
        else
          for (final c in d.tmdbCandidates)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: CinemaPressScale(
                onTap: () => _pickCandidate(c),
                child: GlassSurface(
                  borderRadius: BorderRadius.circular(12),
                  padding: const EdgeInsets.all(10),
                  child: Row(
                    children: [
                      ClipRRect(
                        borderRadius: BorderRadius.circular(6),
                        child: SizedBox(
                          width: 36,
                          height: 54,
                          child: c.poster != null
                              ? CachedNetworkImage(
                                  imageUrl: c.poster!,
                                  fit: BoxFit.cover,
                                )
                              : _posterFallback(c.title, dw),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              c.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 13.5,
                                fontWeight: FontWeight.w600,
                                color: dw.textPrimary,
                              ),
                            ),
                            if (c.originalTitle != null &&
                                c.originalTitle != c.title)
                              Text(
                                c.originalTitle!,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 11.5,
                                  color: dw.textFaint,
                                ),
                              ),
                          ],
                        ),
                      ),
                      Text(
                        '${c.isTv ? '剧集' : '电影'}${c.year != null ? ' · ${c.year}' : ''}',
                        style: TextStyle(fontSize: 11.5, color: dw.textMuted),
                      ),
                    ],
                  ),
                ),
              ),
            ),
        if (_isAdmin) ...[
          const SizedBox(height: 10),
          _actionPill(
            label: '按片名搜种子',
            icon: CupertinoIcons.cloud_download,
            accent: dw.gold,
            onTap: () => _triggerTorrentSearch(),
          ),
        ],
      ],
    );
  }

  Widget _buildMovieActions(QpMediaDetail d, DongwenPalette dw) {
    final req = d.request;
    return Wrap(
      spacing: 10,
      runSpacing: 10,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        if (d.inLibrary) ...[
          _statusPill('片库已有', DongwenColors.success),
          if (d.libraryItemId != null && widget.onOpenLibraryItem != null)
            _actionPill(
              label: '去观看',
              icon: CupertinoIcons.play_fill,
              primary: true,
              onTap: () {
                Navigator.of(context).pop();
                widget.onOpenLibraryItem!(d.libraryItemId!);
              },
            ),
        ] else if (req != null && req.status != 'rejected') ...[
          _statusPill(req.statusDisplay, _colorForStatus(req.status)),
          Text(
            '${req.voteCount} 人在求',
            style: TextStyle(fontSize: 12.5, color: dw.textMuted),
          ),
          if (!d.votedByMe)
            _actionPill(
              label: _busy ? '提交中…' : '同求',
              icon: CupertinoIcons.hand_thumbsup_fill,
              primary: true,
              onTap: _busy ? null : () => _submit(),
            )
          else if (req.status == 'pending')
            _actionPill(
              label: '撤回求片',
              icon: CupertinoIcons.arrow_uturn_left,
              onTap: _busy ? null : () => _withdraw(req),
            ),
        ] else ...[
          if (req?.status == 'rejected')
            Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: Text(
                '上次未通过：${req?.rejectReason ?? '—'}',
                style: TextStyle(fontSize: 12, color: DongwenColors.danger),
              ),
            ),
          _actionPill(
            label: _busy ? '提交中…' : '立即求片',
            icon: CupertinoIcons.sparkles,
            primary: true,
            onTap: (_busy || !_canSubmit) ? null : () => _submit(),
          ),
        ],
        if (_isAdmin && d.tmdbId != null)
          _actionPill(
            label: '管理员搜种子',
            icon: CupertinoIcons.cloud_download,
            accent: dw.gold,
            onTap: () => _triggerTorrentSearch(),
          ),
      ],
    );
  }

  Widget _buildSeasonsSection(
    QpMediaDetail d,
    int? hintSeason,
    DongwenPalette dw,
  ) {
    if (d.seasons.isEmpty) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('暂无分季信息', style: TextStyle(color: dw.textMuted, fontSize: 13)),
          if (_isAdmin && d.tmdbId != null) ...[
            const SizedBox(height: 10),
            _actionPill(
              label: '管理员搜种子',
              icon: CupertinoIcons.cloud_download,
              accent: dw.gold,
              onTap: () => _triggerTorrentSearch(),
            ),
          ],
        ],
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Text(
              '按季求片',
              style: TextStyle(
                fontSize: 14.5,
                fontWeight: FontWeight.w700,
                color: dw.textPrimary,
              ),
            ),
            const SizedBox(width: 8),
            Text(
              '入库以该季已播集数为准',
              style: TextStyle(fontSize: 11.5, color: dw.textFaint),
            ),
          ],
        ),
        const SizedBox(height: 12),
        for (final s in d.seasons) ...[
          _buildSeasonCard(d, s, hintSeason == s.seasonNumber, dw),
          const SizedBox(height: 10),
        ],
      ],
    );
  }

  Widget _buildSeasonCard(
    QpMediaDetail d,
    QpSeasonInfo s,
    bool isHint,
    DongwenPalette dw,
  ) {
    final req = s.request;
    final hasActiveReq = req != null &&
        !const {'rejected', 'cancelled', 'done'}.contains(req.status);
    final canFollow = _isAdmin &&
        d.tmdbId != null &&
        !s.following &&
        (d.isOngoing || !s.inLibrary);

    return GlassSurface(
      borderRadius: BorderRadius.circular(14),
      padding: const EdgeInsets.all(13),
      borderColor: isHint ? dw.gold.withValues(alpha: 0.55) : dw.hairline,
      tint: isHint ? dw.gold.withValues(alpha: 0.08) : null,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            s.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w700,
                              color: dw.textPrimary,
                            ),
                          ),
                        ),
                        if (isHint) ...[
                          const SizedBox(width: 6),
                          Text(
                            '当前季',
                            style: TextStyle(
                              fontSize: 10.5,
                              fontWeight: FontWeight.w700,
                              color: dw.gold,
                            ),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 3),
                    Wrap(
                      spacing: 10,
                      children: [
                        Text(
                          '共 ${s.episodeCount} 集',
                          style: TextStyle(fontSize: 11.5, color: dw.textMuted),
                        ),
                        if (s.airedEpisodes != null &&
                            s.airedEpisodes != s.episodeCount)
                          Text(
                            '已播 ${s.airedEpisodes}',
                            style: TextStyle(fontSize: 11.5, color: dw.textMuted),
                          ),
                        if (s.haveEpisodes > 0)
                          Text(
                            '片库 ${s.haveEpisodes}/${(s.airedEpisodes ?? 0) > s.haveEpisodes ? s.airedEpisodes : s.haveEpisodes}',
                            style: const TextStyle(
                              fontSize: 11.5,
                              color: DongwenColors.success,
                            ),
                          ),
                        if (s.year != null)
                          Text(
                            '${s.year}',
                            style: TextStyle(fontSize: 11.5, color: dw.textFaint),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
              if (s.inLibrary)
                _statusPill(
                  s.following
                      ? '追更中 · ${s.followQuality == '1080p' ? '1080p' : '4K'}'
                      : '片库已有',
                  s.following ? DongwenColors.accentSoft : DongwenColors.success,
                )
              else if (hasActiveReq)
                _statusPill(req.statusDisplay, _colorForStatus(req.status)),
            ],
          ),
          if (req?.status == 'rejected' && (req?.rejectReason?.isNotEmpty ?? false))
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                '未通过：${req!.rejectReason}',
                style: const TextStyle(fontSize: 11.5, color: DongwenColors.danger),
              ),
            ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              if (s.inLibrary &&
                  s.libraryItemId != null &&
                  widget.onOpenLibraryItem != null)
                _actionPill(
                  label: '去观看',
                  icon: CupertinoIcons.play_fill,
                  compact: true,
                  primary: true,
                  onTap: () {
                    Navigator.of(context).pop();
                    widget.onOpenLibraryItem!(s.libraryItemId!);
                  },
                )
              else if (hasActiveReq) ...[
                if (!s.votedByMe)
                  _actionPill(
                    label: '同求 · ${s.voteCount}',
                    compact: true,
                    primary: true,
                    onTap: _busy ? null : () => _submit(season: s.seasonNumber),
                  )
                else if (req.status == 'pending')
                  _actionPill(
                    label: '撤回',
                    compact: true,
                    onTap: _busy ? null : () => _withdraw(req),
                  ),
              ] else
                _actionPill(
                  label: s.partialInLibrary ? '求补全' : '求这一季',
                  icon: CupertinoIcons.sparkles,
                  compact: true,
                  primary: true,
                  onTap: (_busy || !_canSubmit)
                      ? null
                      : () => _submit(season: s.seasonNumber),
                ),
              if (canFollow) ...[
                _actionPill(
                  label: '追更 4K',
                  compact: true,
                  accent: DongwenColors.accentSoft,
                  onTap: _busy ? null : () => _startFollow(s.seasonNumber, '2160p'),
                ),
                _actionPill(
                  label: '追更 1080p',
                  compact: true,
                  onTap: _busy ? null : () => _startFollow(s.seasonNumber, '1080p'),
                ),
              ],
              if (_isAdmin && d.tmdbId != null)
                _actionPill(
                  label: '搜种子',
                  icon: CupertinoIcons.cloud_download,
                  compact: true,
                  accent: dw.gold,
                  onTap: () => _triggerTorrentSearch(seasonObj: s),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _posterFallback(String title, DongwenPalette dw) {
    return Container(
      color: const Color(0xFF1A2238),
      alignment: Alignment.center,
      padding: const EdgeInsets.all(6),
      child: Text(
        title.isEmpty ? '片' : title.substring(0, 1),
        style: TextStyle(
          fontSize: 22,
          fontWeight: FontWeight.w800,
          color: dw.textFaint,
        ),
      ),
    );
  }

  Widget _tagChip(String label, {required Color color}) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(99),
        border: Border.all(color: color.withValues(alpha: 0.35), width: 0.6),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w600,
          color: color,
        ),
      ),
    );
  }

  Widget _statusPill(String text, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.16),
        borderRadius: BorderRadius.circular(99),
        border: Border.all(color: color.withValues(alpha: 0.45), width: 0.7),
      ),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 11.5,
          fontWeight: FontWeight.w700,
          color: color,
        ),
      ),
    );
  }

  Widget _actionPill({
    required String label,
    IconData? icon,
    bool primary = false,
    bool compact = false,
    Color? accent,
    VoidCallback? onTap,
  }) {
    final bg = primary
        ? Colors.white
        : (accent != null
            ? accent.withValues(alpha: 0.16)
            : Colors.white.withValues(alpha: 0.1));
    final fg = primary ? Colors.black : (accent ?? Colors.white);
    final border = primary
        ? Colors.transparent
        : (accent?.withValues(alpha: 0.48) ??
            Colors.white.withValues(alpha: 0.18));

    return Opacity(
      opacity: onTap == null ? 0.45 : 1.0,
      child: CinemaPressScale(
        onTap: onTap,
        pressedScale: 0.95,
        child: Container(
          padding: EdgeInsets.symmetric(
            horizontal: compact ? 11 : 15,
            vertical: compact ? 6.5 : 9,
          ),
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(99),
            border: Border.all(color: border, width: 0.7),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (icon != null) ...[
                Icon(icon, size: compact ? 13 : 14.5, color: fg),
                const SizedBox(width: 5),
              ],
              Text(
                label,
                style: TextStyle(
                  fontSize: compact ? 12 : 13,
                  fontWeight: FontWeight.w700,
                  color: fg,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Color _colorForStatus(String st) {
    switch (st) {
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
