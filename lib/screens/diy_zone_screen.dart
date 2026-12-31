import 'dart:async';
import 'dart:math' as math;
import 'dart:ui';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../models/media_models.dart';
import '../providers/app_state.dart';
import '../services/dongwen_api.dart';
import '../theme/dongwen_theme.dart';
import '../widgets/cinema_motion.dart';
import '../widgets/dongwen_pull_refresh.dart';
import '../widgets/editorial_wordmark.dart';
import '../widgets/progressive_blur_hero.dart';
import 'detail_screen.dart';
import 'player_screen.dart';

/// 极简取景框菱形微徽标（拉丝香槟金，用于 DIY 典藏频道弹窗与空态识别）
class AtelierApertureEmblem extends StatelessWidget {
  const AtelierApertureEmblem({
    super.key,
    this.size = 16,
    this.color = DongwenColors.remuxGold,
  });

  final double size;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: size,
      height: size,
      child: CustomPaint(
        painter: _ApertureEmblemPainter(color: color),
      ),
    );
  }
}

class _ApertureEmblemPainter extends CustomPainter {
  const _ApertureEmblemPainter({required this.color});

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    final pad = w * 0.08;
    final arm = w * 0.25;
    final stroke = Paint()
      ..color = color.withValues(alpha: 0.92)
      ..style = PaintingStyle.stroke
      ..strokeWidth = (w * 0.09).clamp(1.2, 2.0)
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;

    canvas.drawPath(
      Path()
        ..moveTo(pad, pad + arm)
        ..lineTo(pad, pad)
        ..lineTo(pad + arm, pad),
      stroke,
    );
    canvas.drawPath(
      Path()
        ..moveTo(w - pad - arm, pad)
        ..lineTo(w - pad, pad)
        ..lineTo(w - pad, pad + arm),
      stroke,
    );
    canvas.drawPath(
      Path()
        ..moveTo(w - pad, h - pad - arm)
        ..lineTo(w - pad, h - pad)
        ..lineTo(w - pad - arm, h - pad),
      stroke,
    );
    canvas.drawPath(
      Path()
        ..moveTo(pad + arm, h - pad)
        ..lineTo(pad, h - pad)
        ..lineTo(pad, h - pad - arm),
      stroke,
    );

    final diamond = Path()
      ..moveTo(w * 0.5, h * 0.22)
      ..lineTo(w * 0.78, h * 0.5)
      ..lineTo(w * 0.5, h * 0.78)
      ..lineTo(w * 0.22, h * 0.5)
      ..close();
    canvas.drawPath(diamond, Paint()..color = color);
  }

  @override
  bool shouldRepaint(covariant _ApertureEmblemPainter oldDelegate) =>
      oldDelegate.color != color;
}

/// 公共弹窗：非三网优化账号点击播放/下载 DIY 典藏片库时弹出原生磨砂升级引导
Future<void> showDiyUpgradeSheet(BuildContext context) async {
  final dw = context.dw;
  final isWide = MediaQuery.sizeOf(context).width >= 680;
  final content = _DiyUpgradeSheetCard(
    dw: dw,
    onUpgrade: () async {
      Navigator.of(context).pop();
      final uri = Uri.parse('https://www.dongwen.cc/subscribe');
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    },
    onCancel: () => Navigator.of(context).pop(),
  );

  if (isWide) {
    await showDialog<void>(
      context: context,
      barrierColor: Colors.black.withValues(alpha: 0.68),
      builder: (_) => Dialog(
        backgroundColor: Colors.transparent,
        insetPadding: const EdgeInsets.all(24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: content,
        ),
      ),
    );
  } else {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      barrierColor: Colors.black.withValues(alpha: 0.68),
      builder: (_) => SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 0, 14, 14),
          child: content,
        ),
      ),
    );
  }
}

/// 冬温客户端原生「DIY 专区」：
/// - 紧致画册排版节奏：雕塑感香槟金艺术字「DIY 专区」+ 原创曜石棱镜徽章 → 原生磨砂分段规格栏 → 满幅圆角横版大海报（首屏同框）→ 手机 2 列 / 桌面 4-5 列纯净大尺寸 2:3 竖版海报墙
/// - 视觉材质 100% 贴合客户端 Apple TV+ 风格：DongwenAtmosphericCanvas 午夜曜石蓝 × 烟紫极光 × 拉丝香槟流金 × GlassSurface 磨砂玻璃 × 渐进雾化底衬 × Apple 纯白主播放键
/// - 双源数据融合：冬温账号实时同步官网 `/api/media/diy` 精准分类、技术规格与三网优化播放权限，离线/第三方服务器自动本地回退识别
class DiyZoneScreen extends StatefulWidget {
  const DiyZoneScreen({
    super.key,
    required this.appState,
    required this.library,
    this.portalApi,
  });

  final AppState appState;
  final MediaLibrary library;
  final DongwenPortalApi? portalApi;

  @override
  State<DiyZoneScreen> createState() => _DiyZoneScreenState();
}

enum _DiyCategory { all, webdl, remux, encode }

class _DiyEntry {
  const _DiyEntry({
    required this.item,
    required this.category,
    required this.specTokens,
    this.episodeCount,
  });

  final MediaItem item;
  final _DiyCategory category;
  final List<String> specTokens;
  final int? episodeCount;

  String get specLine =>
      specTokens.isEmpty ? '高码精品' : specTokens.join(' · ');

  String get categoryTag => switch (category) {
        _DiyCategory.remux => 'REMUX',
        _DiyCategory.webdl => 'WEB-DL',
        _ => '精压',
      };
}

class _DiyZoneScreenState extends State<DiyZoneScreen> {
  final ScrollController _scrollCtrl = ScrollController();
  final ValueNotifier<double> _scrollOffset = ValueNotifier<double>(0);

  bool _loading = true;
  bool _hasLoaded = false;
  List<_DiyEntry> _entries = [];
  _DiyCategory _activeCat = _DiyCategory.all;
  int _spotlightIdx = 0;
  String _updatedAt = '';
  bool? _serverCanPlay;

  bool get _canPlay => _serverCanPlay ?? widget.appState.canPlayDiy;

  @override
  void initState() {
    super.initState();
    _scrollCtrl.addListener(_onScroll);
    _load();
  }

  @override
  void dispose() {
    _scrollCtrl.removeListener(_onScroll);
    _scrollCtrl.dispose();
    _scrollOffset.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (_scrollCtrl.hasClients) {
      _scrollOffset.value = _scrollCtrl.offset;
    }
  }

  static final _remuxRe = RegExp(
    r'\bremux\b|bdmv|\.iso(?:\b|$)|原盘|uhd[.\s_-]*blu-?ray',
    caseSensitive: false,
  );
  static final _webdlRe = RegExp(
    r'\bweb[.\s_-]?dl\b|\bwebrip\b|\b(?:nf|amzn|dsnp|atvp|hmax|hulu|pmtp|ma)\b',
    caseSensitive: false,
  );
  static final _dvRe = RegExp(
    r'(?:^|[.\s_\-\[])(?:dv|dovi|dolby[.\s_-]?vision)(?:$|[.\s_\-\]])',
    caseSensitive: false,
  );
  static final _hdrRe =
      RegExp(r'\bhdr10\+|\bhdr10\b|\bhdr\b|\bhlg\b', caseSensitive: false);
  static final _subRe =
      RegExp(r'diy|中英|双语|简英|繁英|cht|chs|chi|zho', caseSensitive: false);

  static _DiyCategory _parseCategory(String raw) {
    switch (raw.trim().toLowerCase()) {
      case 'remux':
        return _DiyCategory.remux;
      case 'webdl':
        return _DiyCategory.webdl;
      default:
        return _DiyCategory.encode;
    }
  }

  static List<String> _splitSpecLine(String line) {
    return line
        .split('·')
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .take(4)
        .toList();
  }

  _DiyEntry _classifyLocal(MediaItem item, MediaItem? sampleEp) {
    final target = sampleEp ?? item;
    final buf = StringBuffer()
      ..write(item.path)
      ..write(' ')
      ..write(target.path);
    for (final s in target.mediaSources) {
      buf
        ..write(' ')
        ..write(s.name)
        ..write(' ')
        ..write(s.path);
    }
    final joined = buf.toString();
    final upper = joined.toUpperCase();

    final _DiyCategory cat;
    if (item.isRemux || target.isRemux || _remuxRe.hasMatch(joined)) {
      cat = _DiyCategory.remux;
    } else if (_webdlRe.hasMatch(joined)) {
      cat = _DiyCategory.webdl;
    } else {
      cat = _DiyCategory.encode;
    }

    final src =
        target.mediaSources.isNotEmpty ? target.mediaSources.first : null;

    String res = src?.resolutionTag ?? '';
    if (res.isEmpty) {
      if (upper.contains('2160P') ||
          upper.contains('4K') ||
          upper.contains('UHD')) {
        res = '4K';
      } else if (upper.contains('1080P')) {
        res = '1080P';
      }
    }

    String hdr = '';
    if (src != null && src.hasDolbyVision) {
      hdr = '杜比视界';
    } else if (src != null && src.hdrTag.isNotEmpty) {
      hdr = src.hdrTag;
    } else if (_dvRe.hasMatch(joined)) {
      hdr = '杜比视界';
    } else if (_hdrRe.hasMatch(joined)) {
      hdr = 'HDR';
    }

    String sub = '';
    if (src != null && src.subtitleTracks.isNotEmpty) {
      final langs =
          src.subtitleTracks.map((t) => t.language.toLowerCase()).toSet();
      final titles = src.subtitleTracks.map((t) => t.title).join(' ');
      if (titles.contains('双语') ||
          titles.contains('中英') ||
          (langs.any((l) => l.startsWith('zh') || l.startsWith('chi')) &&
              langs.any((l) => l.startsWith('en')))) {
        sub = '双语字幕';
      } else if (langs.any((l) => l.startsWith('zh') || l.startsWith('chi')) ||
          titles.contains('简') ||
          titles.contains('繁')) {
        sub = '中文字幕';
      }
    }
    if (sub.isEmpty && _subRe.hasMatch(joined)) {
      sub = '双语字幕';
    }

    String audio = src?.audioTag ?? '';
    if (audio.isEmpty) {
      if (upper.contains('TRUEHD') && upper.contains('ATMOS')) {
        audio = 'TrueHD Atmos';
      } else if (upper.contains('TRUEHD')) {
        audio = 'TrueHD';
      } else if (upper.contains('ATMOS')) {
        audio = '杜比全景声';
      } else if (upper.contains('DDP') ||
          upper.contains('DD+') ||
          upper.contains('EAC3')) {
        audio = 'DD+';
      } else if (upper.contains('DTS')) {
        audio = 'DTS-HD';
      }
    }

    final tokens =
        [res, sub, hdr, audio].where((e) => e.isNotEmpty).take(4).toList();
    return _DiyEntry(
      item: item,
      category: cat,
      specTokens: tokens,
    );
  }

  Future<void> _load() async {
    final adapter = widget.appState.adapter;
    if (adapter == null) return;
    if (mounted) setState(() => _loading = true);
    try {
      final portalToken = widget.appState.activeProfile?.dongwen?.portalToken;
      final portalApi = widget.portalApi ??
          (portalToken != null && portalToken.isNotEmpty
              ? DongwenPortalApi()
              : null);

      final futureItems = adapter.getItems(
        parentId: widget.library.id,
        startIndex: 0,
        limit: 300,
        sortBy: 'DateCreated',
        sortOrder: 'Descending',
      );
      final futurePortal = (portalApi != null &&
              portalToken != null &&
              portalToken.isNotEmpty)
          ? portalApi.fetchDiyZone(portalToken).catchError((_) => null)
          : Future<DiyZonePayload?>.value(null);

      final results = await Future.wait<dynamic>([futureItems, futurePortal]);
      final page = results[0] as PagedItems;
      final portalPayload = results[1] as DiyZonePayload?;
      final items = page.items;
      final itemById = <String, MediaItem>{
        for (final it in items) it.id: it,
      };

      String latestDate = portalPayload?.updatedAt ?? '';
      final list = <_DiyEntry>[];

      if (portalPayload != null && portalPayload.items.isNotEmpty) {
        final seen = <String>{};
        for (final meta in portalPayload.items) {
          seen.add(meta.embyId);
          final localItem = itemById[meta.embyId];
          final effectiveItem = localItem ??
              MediaItem(
                id: meta.embyId,
                name: meta.name,
                type: meta.type.toLowerCase() == 'series'
                    ? MediaItemType.series
                    : MediaItemType.movie,
                year: meta.year,
                communityRating: meta.rating,
                overview: meta.overview,
                genres: meta.genres,
                parentId: widget.library.id,
                dateCreated: meta.dateCreated,
                isRemux: meta.category == 'remux',
              );
          list.add(
            _DiyEntry(
              item: effectiveItem,
              category: _parseCategory(meta.category),
              specTokens: _splitSpecLine(meta.specLine),
              episodeCount: meta.episodeCount,
            ),
          );
        }
        for (final it in items) {
          if (!seen.contains(it.id)) {
            list.insert(0, _classifyLocal(it, null));
          }
        }
      } else {
        final epSamples = <String, MediaItem>{};
        final seriesList =
            items.where((e) => e.type == MediaItemType.series).take(30).toList();
        if (seriesList.isNotEmpty) {
          await Future.wait(
            seriesList.map((s) async {
              try {
                final eps = await adapter.getEpisodes(s.id);
                if (eps.isNotEmpty) epSamples[s.id] = eps.first;
              } catch (_) {}
            }),
          );
        }

        String latestRaw = '';
        for (final it in items) {
          if (it.dateCreated.compareTo(latestRaw) > 0) {
            latestRaw = it.dateCreated;
          }
          list.add(_classifyLocal(it, epSamples[it.id]));
        }
        if (latestDate.isEmpty && latestRaw.length >= 10) {
          latestDate = latestRaw.substring(5, 10);
        }
      }

      if (!mounted) return;
      setState(() {
        _entries = list;
        _updatedAt = latestDate;
        if (portalPayload != null) {
          _serverCanPlay = portalPayload.canPlay;
        }
        _spotlightIdx = 0;
        _loading = false;
        _hasLoaded = true;
      });
    } catch (_) {
      if (mounted) {
        setState(() {
          _loading = false;
          _hasLoaded = true;
        });
      }
    }
  }

  int _countFor(_DiyCategory c) {
    if (c == _DiyCategory.all) return _entries.length;
    return _entries.where((e) => e.category == c).length;
  }

  List<_DiyEntry> get _filtered {
    if (_activeCat == _DiyCategory.all) return _entries;
    return _entries.where((e) => e.category == _activeCat).toList();
  }

  void _selectCategory(_DiyCategory cat) {
    if (_activeCat == cat) return;
    HapticFeedback.selectionClick();
    setState(() {
      _activeCat = cat;
      _spotlightIdx = 0;
    });
  }

  void _openDetail(MediaItem item) {
    Navigator.of(context).push(
      CinemaPageRoute<void>(
        builder: (_) => DetailScreen(appState: widget.appState, item: item),
      ),
    );
  }

  void _handleQuickPlay(_DiyEntry entry) {
    if (!_canPlay) {
      showDiyUpgradeSheet(context);
      return;
    }
    if (entry.item.type == MediaItemType.series) {
      _openDetail(entry.item);
      return;
    }
    Navigator.of(context).push(
      PlayerPageRoute<void>(
        builder: (_) => PlayerScreen(
          appState: widget.appState,
          item: entry.item,
        ),
      ),
    );
  }

  String _sectionTitleOf(_DiyCategory c) => switch (c) {
        _DiyCategory.all => '全部作品',
        _DiyCategory.webdl => 'WEB-DL 精选',
        _DiyCategory.remux => 'REMUX 原盘',
        _DiyCategory.encode => '精压典藏',
      };

  @override
  Widget build(BuildContext context) {
    final dw = context.dw;
    final headers =
        widget.appState.adapter?.imageHeaders ?? const <String, String>{};
    final width = MediaQuery.sizeOf(context).width;
    final safePad = MediaQuery.paddingOf(context);
    final topInset = safePad.top;
    final isWide = width >= 820;
    final hPad = isWide ? 36.0 : 16.0;
    final leftPad = hPad + safePad.left;
    final rightPad = hPad + safePad.right;
    final canPlay = _canPlay;
    final filtered = _filtered;
    final spotlightPool = filtered.take(5).toList();
    final safeSpotIdx = spotlightPool.isEmpty
        ? 0
        : _spotlightIdx.clamp(0, spotlightPool.length - 1);
    final featured =
        spotlightPool.isNotEmpty ? spotlightPool[safeSpotIdx] : null;

    // 竖版大海报画册列数：手机 2 列大海报（首屏直接可见），平板 3-4 列，桌面全宽自适应 5-7 列
    final cols = width >= 1640
        ? 7
        : width >= 1320
            ? 6
            : width >= 1040
                ? 5
                : width >= 780
                    ? 4
                    : width >= 540
                        ? 3
                        : 2;
    final crossSpacing = isWide ? 18.0 : 14.0;
    final contentW = width - leftPad - rightPad;
    final cellW =
        ((contentW - crossSpacing * (cols - 1)) / cols).clamp(110.0, 280.0);
    final cellExtent = cellW * 1.5 + 48;

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: const SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        statusBarIconBrightness: Brightness.light,
        statusBarBrightness: Brightness.dark,
        systemNavigationBarColor: Colors.transparent,
        systemNavigationBarIconBrightness: Brightness.light,
      ),
      child: DongwenAtmosphericCanvas(
        child: Scaffold(
          key: const ValueKey('diy_zone_screen'),
          backgroundColor: Colors.transparent,
          body: Stack(
            fit: StackFit.expand,
            children: [
              // 全沉浸滚动画布：移除 SafeArea 硬裁切并透明透出 DongwenAtmosphericCanvas，
              // 让状态栏与页面背景无缝融为一体，彻底消除状态栏上下双色断层。
              DongwenPullRefresh(
                onRefresh: _load,
                backgroundColor: Colors.transparent,
                topPadding: topInset,
                child: CustomScrollView(
                  controller: _scrollCtrl,
                  physics: const BouncingScrollPhysics(
                    parent: AlwaysScrollableScrollPhysics(),
                  ),
                  slivers: [
                    // 给系统状态栏与顶部悬浮返回胶囊留出紧致间距
                    SliverToBoxAdapter(
                      child: SizedBox(height: topInset + (isWide ? 52 : 48)),
                    ),

                    // 1. 扉页抬头（左：与原盘专区一脉相承的雕塑香槟金艺术字「DIY 专区」+ 作品数/更新日；右：原创冬温曜石香槟棱镜徽章）
                    SliverToBoxAdapter(
                      child: Padding(
                        padding: EdgeInsets.fromLTRB(
                          leftPad,
                          isWide ? 8 : 2,
                          rightPad,
                          16,
                        ),
                        child: _buildMasthead(isWide, dw),
                      ),
                    ),

                    // 2. 原生磨砂玻璃分段规格筛选栏（全部 / WEB-DL / REMUX / 精压）
                    SliverToBoxAdapter(
                      child: Padding(
                        padding: EdgeInsets.fromLTRB(leftPad, 0, rightPad, 18),
                        child: _buildSegmentedFilterBar(
                          isWide: isWide,
                          canPlay: canPlay,
                          dw: dw,
                        ),
                      ),
                    ),

                    // 加载骨架屏（同构满幅横版大海报 + 2 列竖版大海报网格）
                    if (_loading && !_hasLoaded)
                      SliverToBoxAdapter(
                        child: _buildSkeleton(
                          hPad: leftPad,
                          isWide: isWide,
                          cols: cols,
                          crossSpacing: crossSpacing,
                        ),
                      )
                    else ...[
                      // 3. 横着的大海报：满幅圆角电影宽幅主视觉卡（渐进柔焦底衬 + ClearLogo/片名 + 规格 + Apple 纯白播放胶囊）
                      if (featured != null)
                        SliverToBoxAdapter(
                          child: Padding(
                            padding: EdgeInsets.fromLTRB(
                              leftPad,
                              0,
                              rightPad,
                              spotlightPool.length > 1 ? 18 : 24,
                            ),
                            child: _HeroLandscapeSpotlight(
                              entries: spotlightPool,
                              currentIndex: safeSpotIdx,
                              imageHeaders: headers,
                              isWide: isWide,
                              canPlay: canPlay,
                              onSelectIndex: (idx) {
                                if (idx == safeSpotIdx) return;
                                HapticFeedback.selectionClick();
                                setState(() => _spotlightIdx = idx);
                              },
                              onPlay: () => _handleQuickPlay(featured),
                              onDetail: () => _openDetail(featured.item),
                            ),
                          ),
                        ),

                      // 4. 全部作品标题行
                      SliverToBoxAdapter(
                        child: Padding(
                          padding: EdgeInsets.fromLTRB(leftPad, 0, rightPad, 14),
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            crossAxisAlignment: CrossAxisAlignment.baseline,
                            textBaseline: TextBaseline.alphabetic,
                            children: [
                              Text(
                                _sectionTitleOf(_activeCat),
                                style: TextStyle(
                                  fontSize: 18.5,
                                  fontWeight: FontWeight.w700,
                                  letterSpacing: -0.2,
                                  color: dw.textPrimary,
                                ),
                              ),
                              if (filtered.isNotEmpty)
                                Text(
                                  '${filtered.length} 部',
                                  style: TextStyle(
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.w500,
                                    color: dw.textMuted,
                                    fontFeatures: const [
                                      FontFeature.tabularFigures(),
                                    ],
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ),

                      // 5. 竖着的大海报：手机 2 列 / 桌面全宽 5-7 列大尺寸零角标纯净 2:3 海报墙
                      if (filtered.isEmpty)
                        SliverToBoxAdapter(
                          child: _buildEmptyState(leftPad, dw),
                        )
                      else
                        SliverPadding(
                          padding: EdgeInsets.fromLTRB(
                            leftPad,
                            0,
                            rightPad,
                            88 + safePad.bottom,
                          ),
                          sliver: SliverGrid(
                            gridDelegate:
                                SliverGridDelegateWithFixedCrossAxisCount(
                              crossAxisCount: cols,
                              crossAxisSpacing: crossSpacing,
                              mainAxisSpacing: 20,
                              mainAxisExtent: cellExtent,
                            ),
                            delegate: SliverChildBuilderDelegate(
                              (_, i) => _LargePosterCard(
                                entry: filtered[i],
                                width: cellW,
                                imageHeaders: headers,
                                onTap: () => _openDetail(filtered[i].item),
                              ),
                              childCount: filtered.length,
                            ),
                          ),
                        ),
                    ],
                  ],
                ),
              ),

              // 悬浮客户端磨砂返回栏（静止透明沉浸融入画布，下滑自动浮现毛玻璃底与艺术字标题）
              _buildFloatingTopBar(
                topInset: topInset,
                leftPad: leftPad,
                rightPad: rightPad,
                isWide: isWide,
                canPlay: canPlay,
                dw: dw,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildFloatingTopBar({
    required double topInset,
    required double leftPad,
    required double rightPad,
    required bool isWide,
    required bool canPlay,
    required DongwenPalette dw,
  }) {
    final useBlur = !kIsWeb && defaultTargetPlatform != TargetPlatform.linux;
    return Positioned(
      top: 0,
      left: 0,
      right: 0,
      child: ValueListenableBuilder<double>(
        valueListenable: _scrollOffset,
        builder: (_, offset, __) {
          final t = ((offset - 40) / 80).clamp(0.0, 1.0);
          final inner = Padding(
            padding: EdgeInsets.fromLTRB(leftPad, topInset + 8, rightPad, 8),
            child: Row(
                  children: [
                    MouseRegion(
                      cursor: SystemMouseCursors.click,
                      child: CinemaPressScale(
                        pressedScale: 0.93,
                        onTap: () => Navigator.of(context).maybePop(),
                        child: Container(
                          height: 34,
                          padding: const EdgeInsets.symmetric(horizontal: 12),
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(999),
                            color: Colors.white
                                .withValues(alpha: 0.08 + 0.05 * t),
                            border: Border.all(
                              color: Colors.white.withValues(alpha: 0.16),
                              width: 0.7,
                            ),
                          ),
                          child: const Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                CupertinoIcons.arrow_left,
                                size: 15,
                                color: Colors.white,
                              ),
                              SizedBox(width: 5),
                              Text(
                                '返回',
                                style: TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w600,
                                  color: Colors.white,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Opacity(
                        opacity: t,
                        child: const Align(
                          alignment: Alignment.centerLeft,
                          child: EditorialLibraryWordmark(
                            name: 'DIY 专区',
                            active: true,
                            fontSize: 16.5,
                            forceDark: true,
                          ),
                        ),
                      ),
                    ),
                    if (!isWide && _hasLoaded && !canPlay)
                      _PreviewGatePill(
                        compact: true,
                        onTap: () => showDiyUpgradeSheet(context),
                      ),
                  ],
                ),
          );

          final bar = Container(
            decoration: BoxDecoration(
              color: const Color(0xFF0A0F1E).withValues(alpha: 0.80 * t),
              border: Border(
                bottom: BorderSide(
                  color: dw.hairline.withValues(alpha: t),
                  width: 0.5,
                ),
              ),
            ),
            child: inner,
          );

          if (!useBlur || t <= 0.01) return bar;
          return ClipRect(
            child: BackdropFilter(
              filter: ImageFilter.blur(sigmaX: 20 * t, sigmaY: 20 * t),
              child: bar,
            ),
          );
        },
      ),
    );
  }

  Widget _buildMasthead(bool isWide, DongwenPalette dw) {
    final count = _entries.length;
    final dateText = _updatedAt.isNotEmpty ? '$_updatedAt 更新' : '持续更新';

    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // 雕塑感香槟金艺术字「DIY 专区」（与原盘专区艺术字一脉相承）
              EditorialLibraryWordmark(
                key: const ValueKey('diy_masthead_wordmark'),
                name: 'DIY 专区',
                active: true,
                fontSize: isWide ? 36 : 30,
                forceDark: true,
              ),
              const SizedBox(height: 8),
              Wrap(
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 6,
                runSpacing: 4,
                children: [
                  Text.rich(
                    TextSpan(
                      children: [
                        TextSpan(
                          text: '$count',
                          style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w700,
                            color: dw.textPrimary,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                        TextSpan(
                          text: ' 部作品',
                          style: TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w500,
                            color: dw.textMuted,
                          ),
                        ),
                      ],
                    ),
                  ),
                  Text(
                    '·',
                    style: TextStyle(
                      fontSize: 13.5,
                      color: dw.textFaint,
                    ),
                  ),
                  Text(
                    dateText,
                    style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w500,
                      color: dw.textMuted,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                  if (isWide) ...[
                    Text(
                      '·',
                      style: TextStyle(
                        fontSize: 13.5,
                        color: dw.textFaint,
                      ),
                    ),
                    Text(
                      '精校中字 · 杜比视界 · 原盘母带',
                      style: TextStyle(
                        fontSize: 13,
                        color: dw.gold.withValues(alpha: 0.82),
                      ),
                    ),
                  ],
                ],
              ),
            ],
          ),
        ),
        const SizedBox(width: 14),
        // 右侧原创冬温曜石 × 拉丝香槟金电影棱镜徽章（原创超椭圆雕塑质感，契合客户端视觉）
        _DongwenAtelierSeal(size: isWide ? 80 : 68),
      ],
    );
  }

  Widget _buildSegmentedFilterBar({
    required bool isWide,
    required bool canPlay,
    required DongwenPalette dw,
  }) {
    final segments = [
      ('全部', _DiyCategory.all),
      ('WEB-DL', _DiyCategory.webdl),
      ('REMUX', _DiyCategory.remux),
      ('精压', _DiyCategory.encode),
    ];

    final capsule = GlassSurface(
      borderRadius: BorderRadius.circular(14),
      blur: 18,
      tint: const Color(0xA6141C32),
      borderColor: Colors.white.withValues(alpha: 0.11),
      padding: const EdgeInsets.all(4),
      child: LayoutBuilder(
        builder: (_, constraints) {
          final hasBoundedW =
              constraints.hasBoundedWidth && constraints.maxWidth.isFinite;
          final row = Row(
            mainAxisSize: isWide ? MainAxisSize.min : MainAxisSize.max,
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              for (int i = 0; i < segments.length; i++) ...[
                if (i > 0) SizedBox(width: isWide ? 4 : 2),
                _segmentItem(segments[i].$1, segments[i].$2, dw),
              ],
            ],
          );

          if (isWide) return row;
          return SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            physics: const BouncingScrollPhysics(),
            child: ConstrainedBox(
              constraints: BoxConstraints(
                minWidth: hasBoundedW ? constraints.maxWidth : 0,
              ),
              child: row,
            ),
          );
        },
      ),
    );

    if (!isWide) return capsule;

    return Row(
      children: [
        capsule,
        const Spacer(),
        if (_hasLoaded && !canPlay)
          _PreviewGatePill(
            onTap: () => showDiyUpgradeSheet(context),
          ),
      ],
    );
  }

  Widget _segmentItem(String label, _DiyCategory cat, DongwenPalette dw) {
    final active = _activeCat == cat;
    final count = _countFor(cat);
    final isRemux = cat == _DiyCategory.remux;

    final activeFill = isRemux
        ? DongwenColors.remuxGold.withValues(alpha: 0.16)
        : Colors.white.withValues(alpha: 0.13);
    final activeBorder = isRemux
        ? DongwenColors.remuxGold.withValues(alpha: 0.38)
        : Colors.white.withValues(alpha: 0.18);
    final activeTextColor = isRemux ? dw.gold : Colors.white;
    final badgeFill = active
        ? (isRemux
            ? DongwenColors.remuxGold.withValues(alpha: 0.22)
            : Colors.white.withValues(alpha: 0.16))
        : Colors.white.withValues(alpha: 0.07);
    final badgeTextColor = active
        ? (isRemux ? dw.gold : Colors.white.withValues(alpha: 0.92))
        : dw.textMuted;

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        key: ValueKey('diy_tab_${cat.name}'),
        behavior: HitTestBehavior.opaque,
        onTap: () => _selectCategory(cat),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOutCubic,
          padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 7.5),
          decoration: BoxDecoration(
            color: active ? activeFill : Colors.transparent,
            borderRadius: BorderRadius.circular(10.5),
            border: Border.all(
              color: active ? activeBorder : Colors.transparent,
              width: 0.7,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                label,
                style: TextStyle(
                  fontSize: 13.5,
                  fontWeight: active ? FontWeight.w700 : FontWeight.w500,
                  color: active ? activeTextColor : dw.textSecondary,
                ),
              ),
              const SizedBox(width: 5),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 5.5, vertical: 1.5),
                decoration: BoxDecoration(
                  color: badgeFill,
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Text(
                  '$count',
                  style: TextStyle(
                    fontSize: 10.5,
                    fontWeight: FontWeight.w700,
                    color: badgeTextColor,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildEmptyState(double hPad, DongwenPalette dw) {
    final isTotallyEmpty = _entries.isEmpty;
    return Padding(
      padding: EdgeInsets.fromLTRB(hPad, 16, hPad, 64),
      child: GlassSurface(
        borderRadius: BorderRadius.circular(18),
        padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 40),
        child: Column(
          children: [
            const AtelierApertureEmblem(
              size: 26,
              color: DongwenColors.remuxGold,
            ),
            const SizedBox(height: 14),
            Text(
              isTotallyEmpty ? 'DIY 专区正在归档入库' : '当前分类暂未收录作品',
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w700,
                color: dw.textPrimary,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              isTotallyEmpty
                  ? '精选 4K 杜比视界与精校中字片源正在同步中，稍后下拉刷新即可呈现。'
                  : '切换到「全部」即可浏览所有已归档的 DIY 典藏作品。',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 13,
                height: 1.55,
                color: dw.textMuted,
              ),
            ),
            if (_activeCat != _DiyCategory.all) ...[
              const SizedBox(height: 16),
              CupertinoButton(
                padding:
                    const EdgeInsets.symmetric(horizontal: 18, vertical: 8),
                color: Colors.white.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(10),
                onPressed: () => _selectCategory(_DiyCategory.all),
                child: const Text(
                  '查看全部作品',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: Colors.white,
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildSkeleton({
    required double hPad,
    required bool isWide,
    required int cols,
    required double crossSpacing,
  }) {
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: hPad),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(20),
            child: isWide
                ? const SizedBox(
                    height: 332,
                    width: double.infinity,
                    child: CinemaShimmer(),
                  )
                : const AspectRatio(
                    aspectRatio: 16 / 10,
                    child: CinemaShimmer(),
                  ),
          ),
          const SizedBox(height: 24),
          GridView.builder(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: cols,
              crossAxisSpacing: crossSpacing,
              mainAxisSpacing: 20,
              childAspectRatio: 0.58,
            ),
            itemCount: isWide ? 5 : 4,
            itemBuilder: (_, __) => Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(14),
                    child: const CinemaShimmer(),
                  ),
                ),
                const SizedBox(height: 9),
                ClipRRect(
                  borderRadius: BorderRadius.circular(4),
                  child: const SizedBox(
                    width: 100,
                    height: 12,
                    child: CinemaShimmer(),
                  ),
                ),
                const SizedBox(height: 6),
                ClipRRect(
                  borderRadius: BorderRadius.circular(4),
                  child: const SizedBox(
                    width: 138,
                    height: 10,
                    child: CinemaShimmer(),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// 原创冬温曜石 × 拉丝香槟金超椭圆电影棱镜徽章（100% 客户端原生基因，非光盘造型）
class _DongwenAtelierSeal extends StatelessWidget {
  const _DongwenAtelierSeal({required this.size});

  final double size;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: size,
      height: size,
      child: CustomPaint(
        painter: _DongwenAtelierSealPainter(),
      ),
    );
  }
}

class _DongwenAtelierSealPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    final center = Offset(w * 0.5, h * 0.5);

    // 1. 柔和香槟金 + 午夜靛蓝外晕
    final auraPaint = Paint()
      ..shader = RadialGradient(
        colors: [
          DongwenColors.remuxGold.withValues(alpha: 0.24),
          const Color(0xFF7B8BFF).withValues(alpha: 0.12),
          Colors.transparent,
        ],
        stops: const [0.0, 0.58, 1.0],
      ).createShader(Rect.fromCircle(center: center, radius: w * 0.62));
    canvas.drawCircle(center, w * 0.62, auraPaint);

    // 2. 深空曜石超椭圆玻璃底座（与 Apple 原生圆角图标气质呼应）
    final inset = w * 0.07;
    final bodyRect = Rect.fromLTWH(inset, inset, w - inset * 2, h - inset * 2);
    final bodyRRect = RRect.fromRectAndRadius(
      bodyRect,
      Radius.circular(w * 0.24),
    );

    final bgPaint = Paint()
      ..shader = const LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [
          Color(0xFF202A48),
          Color(0xFF11182D),
          Color(0xFF090D1A),
        ],
        stops: [0.0, 0.55, 1.0],
      ).createShader(bodyRect);
    canvas.drawRRect(bodyRRect, bgPaint);

    // 左上微弱丝绸高光反光层
    canvas.save();
    canvas.clipRRect(bodyRRect);
    final sheenPaint = Paint()
      ..shader = RadialGradient(
        center: const Alignment(-0.72, -0.78),
        radius: 0.95,
        colors: [
          const Color(0xFFFFF5D6).withValues(alpha: 0.18),
          const Color(0xFFA78BFA).withValues(alpha: 0.06),
          Colors.transparent,
        ],
        stops: const [0.0, 0.48, 1.0],
      ).createShader(bodyRect);
    canvas.drawRect(bodyRect, sheenPaint);
    canvas.restore();

    // 3. 拉丝香槟流金金属斜切边框
    final rimPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = (w * 0.022).clamp(1.2, 1.8)
      ..shader = const LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [
          Color(0xFFFFF4CE),
          Color(0xFFE5C07B),
          Color(0x667C6335),
          Color(0x889BA8FF),
        ],
        stops: [0.0, 0.36, 0.72, 1.0],
      ).createShader(bodyRect);
    canvas.drawRRect(bodyRRect, rimPaint);

    // 4. 内部精密电影取景框微刻线 + 极细光圈弧
    final tickPad = w * 0.21;
    final tickArm = w * 0.10;
    final tickPaint = Paint()
      ..color = DongwenColors.remuxGold.withValues(alpha: 0.36)
      ..style = PaintingStyle.stroke
      ..strokeWidth = (w * 0.016).clamp(1.0, 1.4)
      ..strokeCap = StrokeCap.round;

    canvas.drawPath(
      Path()
        ..moveTo(tickPad, tickPad + tickArm)
        ..lineTo(tickPad, tickPad)
        ..lineTo(tickPad + tickArm, tickPad),
      tickPaint,
    );
    canvas.drawPath(
      Path()
        ..moveTo(w - tickPad - tickArm, tickPad)
        ..lineTo(w - tickPad, tickPad)
        ..lineTo(w - tickPad, tickPad + tickArm),
      tickPaint,
    );
    canvas.drawPath(
      Path()
        ..moveTo(w - tickPad, h - tickPad - tickArm)
        ..lineTo(w - tickPad, h - tickPad)
        ..lineTo(w - tickPad - tickArm, h - tickPad),
      tickPaint,
    );
    canvas.drawPath(
      Path()
        ..moveTo(tickPad + tickArm, h - tickPad)
        ..lineTo(tickPad, h - tickPad)
        ..lineTo(tickPad, h - tickPad - tickArm),
      tickPaint,
    );

    final innerRing = Paint()
      ..color = DongwenColors.remuxGold.withValues(alpha: 0.24)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 0.9;
    canvas.drawCircle(center, w * 0.26, innerRing);

    // 5. 中心香槟金日出地平线 × 棱镜星芒（呼应原盘/DIY 艺术字基因）
    final goldShader = const LinearGradient(
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
      colors: [
        Color(0xFFFFF6D6),
        Color(0xFFE6BE6B),
        Color(0xFFB88832),
      ],
    ).createShader(Rect.fromCircle(center: center, radius: w * 0.22));

    // 地平线半弧与水平微光轴
    final arcStroke = Paint()
      ..shader = goldShader
      ..style = PaintingStyle.stroke
      ..strokeWidth = (w * 0.028).clamp(1.5, 2.3)
      ..strokeCap = StrokeCap.round;
    final horizonY = h * 0.56;
    canvas.drawArc(
      Rect.fromCircle(center: Offset(w * 0.5, horizonY), radius: w * 0.16),
      math.pi,
      math.pi,
      false,
      arcStroke,
    );
    canvas.drawLine(
      Offset(w * 0.28, horizonY + h * 0.06),
      Offset(w * 0.72, horizonY + h * 0.06),
      arcStroke,
    );

    // 中心微型播放菱晶 + 右上星点
    final prism = Path()
      ..moveTo(w * 0.455, h * 0.425)
      ..lineTo(w * 0.575, h * 0.495)
      ..lineTo(w * 0.455, h * 0.565)
      ..close();
    canvas.drawPath(prism, Paint()..shader = goldShader);

    canvas.drawCircle(
      Offset(w * 0.67, h * 0.31),
      (w * 0.030).clamp(1.7, 2.6),
      Paint()..shader = goldShader,
    );
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

class _PreviewGatePill extends StatelessWidget {
  const _PreviewGatePill({
    required this.onTap,
    this.compact = false,
  });

  final VoidCallback onTap;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: CinemaPressScale(
        pressedScale: 0.96,
        onTap: onTap,
        child: Container(
          padding: EdgeInsets.symmetric(
            horizontal: compact ? 10 : 12,
            vertical: compact ? 5 : 5.5,
          ),
          decoration: BoxDecoration(
            color: DongwenColors.remuxGold.withValues(alpha: 0.12),
            borderRadius: BorderRadius.circular(999),
            border: Border.all(
              color: DongwenColors.remuxGold.withValues(alpha: 0.38),
              width: 0.8,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(
                CupertinoIcons.lock_fill,
                size: 11,
                color: DongwenColors.remuxGold,
              ),
              const SizedBox(width: 5),
              Text(
                compact ? '三网优化 · 预览' : '三网优化尊享 · 预览模式',
                style: TextStyle(
                  fontSize: compact ? 11.5 : 12,
                  fontWeight: FontWeight.w600,
                  color: DongwenColors.remuxGold.withValues(alpha: 0.96),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 横着的大海报：满幅圆角电影主视觉卡（单张饱满横版海报，与下方 2 列大尺寸竖版海报在手机首屏同框）
/// - 上半区 100% 原始锐度宽银幕剧照；下半区柔和 Apple TV+ 渐进高斯雾化 + 午夜蓝渐变暗衬
/// - 左下排印：香槟微光「最新收录 · 2026」→ ClearLogo 或粗体片名 → 规格参数
/// - 右下角 Apple 纯白「放映 / 解锁」圆角主按钮；多片支持左右滑动与顶角步进器切换
class _HeroLandscapeSpotlight extends StatefulWidget {
  const _HeroLandscapeSpotlight({
    required this.entries,
    required this.currentIndex,
    required this.imageHeaders,
    required this.isWide,
    required this.canPlay,
    required this.onSelectIndex,
    required this.onPlay,
    required this.onDetail,
  });

  final List<_DiyEntry> entries;
  final int currentIndex;
  final Map<String, String> imageHeaders;
  final bool isWide;
  final bool canPlay;
  final ValueChanged<int> onSelectIndex;
  final VoidCallback onPlay;
  final VoidCallback onDetail;

  @override
  State<_HeroLandscapeSpotlight> createState() =>
      _HeroLandscapeSpotlightState();
}

class _HeroLandscapeSpotlightState extends State<_HeroLandscapeSpotlight> {
  bool _hovered = false;

  void _step(int delta) {
    if (widget.entries.length <= 1) return;
    final next = (widget.currentIndex + delta + widget.entries.length) %
        widget.entries.length;
    widget.onSelectIndex(next);
  }

  @override
  Widget build(BuildContext context) {
    final entry = widget.entries[widget.currentIndex];
    final item = entry.item;
    final hasMulti = widget.entries.length > 1;
    final isRemux = entry.category == _DiyCategory.remux;
    final useBlur = !kIsWeb && defaultTargetPlatform != TargetPlatform.linux;

    final rawImg = item.backdropUrl ?? item.posterUrl;
    final imgUrl = (rawImg != null && rawImg.isNotEmpty)
        ? MediaItem.upgradeImageUrlResolution(
            rawImg,
            minMaxWidth: 1920,
            quality: 95,
          )
        : null;

    final rawLogo = item.logoUrl;
    final logoUrl = (rawLogo != null && rawLogo.isNotEmpty)
        ? MediaItem.upgradeImageUrlResolution(
            rawLogo,
            minMaxWidth: 900,
            quality: 94,
          )
        : null;

    final eyebrowParts = <String>[
      '最新收录',
      if (item.year != null) '${item.year}',
      if (isRemux) 'REMUX',
      if (entry.episodeCount != null && entry.episodeCount! > 0)
        '全 ${entry.episodeCount} 集',
    ];

    final cardPad = widget.isWide ? 24.0 : 16.0;

    final cardBody = Stack(
      fit: StackFit.expand,
      children: [
        // 1. 满幅高清宽屏剧照 + 下半区渐进式雾化柔衬
        AnimatedSwitcher(
          duration: const Duration(milliseconds: 420),
          switchInCurve: Curves.easeOutCubic,
          child: SizedBox.expand(
            key: ValueKey(item.id),
            child: ProgressiveBlurHeroArtwork(
              enableBlur: useBlur,
              blurSigma: 16.0,
              startFraction: 0.56,
              fullBlurFraction: 0.92,
              artwork: AnimatedScale(
                scale: _hovered ? 1.03 : 1.0,
                duration: const Duration(milliseconds: 560),
                curve: Curves.easeOutCubic,
                child: (imgUrl != null && imgUrl.isNotEmpty)
                    ? CachedNetworkImage(
                        imageUrl: imgUrl,
                        httpHeaders: widget.imageHeaders,
                        fit: BoxFit.cover,
                        width: double.infinity,
                        height: double.infinity,
                        filterQuality: FilterQuality.medium,
                        fadeInDuration: const Duration(milliseconds: 220),
                        errorWidget: (_, __, ___) =>
                            Container(color: DongwenColors.bgElevatedDark),
                      )
                    : Container(color: DongwenColors.bgElevatedDark),
              ),
            ),
          ),
        ),

        // 2. 午夜曜石蓝电影暗角渐变衬底（保证任意亮暗剧照上前景文字都清晰通透）
        const IgnorePointer(
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [
                  Color(0x160A0F1E),
                  Colors.transparent,
                  Color(0x780A0F1E),
                  Color(0xEB080C18),
                ],
                stops: [0.0, 0.36, 0.68, 1.0],
              ),
            ),
          ),
        ),

        // 3. 顶角轻盈展映步进器（多部作品时显示）
        if (hasMulti)
          Positioned(
            top: widget.isWide ? 14 : 11,
            right: widget.isWide ? 14 : 11,
            child: _SpotlightOverlayStepper(
              index: widget.currentIndex,
              total: widget.entries.length,
              onPrev: () => _step(-1),
              onNext: () => _step(1),
            ),
          ),

        // 4. 左下电影片名与规格排印 + 右下 Apple 纯白播放胶囊
        Positioned(
          left: cardPad,
          right: cardPad,
          bottom: cardPad,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Container(
                          width: 5.5,
                          height: 5.5,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: DongwenColors.remuxGold,
                            boxShadow: [
                              BoxShadow(
                                color: DongwenColors.remuxGold
                                    .withValues(alpha: 0.72),
                                blurRadius: 6,
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 7),
                        Flexible(
                          child: Text(
                            eyebrowParts.join(' · '),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: widget.isWide ? 12.5 : 11.5,
                              fontWeight: FontWeight.w600,
                              color: isRemux
                                  ? DongwenColors.remuxGold
                                      .withValues(alpha: 0.96)
                                  : Colors.white.withValues(alpha: 0.84),
                              letterSpacing: 0.2,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    if (logoUrl != null && logoUrl.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 3),
                        child: ConstrainedBox(
                          constraints: BoxConstraints(
                            maxHeight: widget.isWide ? 48 : 34,
                            maxWidth: widget.isWide ? 280 : 196,
                          ),
                          child: CachedNetworkImage(
                            imageUrl: logoUrl,
                            httpHeaders: widget.imageHeaders,
                            fit: BoxFit.contain,
                            alignment: Alignment.centerLeft,
                            filterQuality: FilterQuality.medium,
                            errorWidget: (_, __, ___) =>
                                _heroTitle(item.name, widget.isWide),
                          ),
                        ),
                      )
                    else
                      _heroTitle(item.name, widget.isWide),
                    const SizedBox(height: 4.5),
                    Text(
                      entry.specLine,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: widget.isWide ? 13.5 : 12,
                        fontWeight: FontWeight.w500,
                        color: Colors.white.withValues(alpha: 0.78),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              MouseRegion(
                cursor: SystemMouseCursors.click,
                child: CinemaPressScale(
                  pressedScale: 0.94,
                  onTap: widget.onPlay,
                  child: Container(
                    key: const ValueKey('diy_spotlight_play_btn'),
                    height: widget.isWide ? 40 : 35,
                    padding: EdgeInsets.symmetric(
                      horizontal: widget.isWide ? 18 : 13,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(999),
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black.withValues(alpha: 0.40),
                          blurRadius: 16,
                          offset: const Offset(0, 6),
                        ),
                      ],
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          widget.canPlay
                              ? CupertinoIcons.play_fill
                              : CupertinoIcons.lock_fill,
                          size: widget.isWide ? 13.5 : 12,
                          color: Colors.black,
                        ),
                        const SizedBox(width: 5.5),
                        Text(
                          widget.canPlay
                              ? (widget.isWide ? '开始放映' : '放映')
                              : (widget.isWide ? '升级解锁' : '解锁'),
                          style: TextStyle(
                            fontSize: widget.isWide ? 13.5 : 12.5,
                            fontWeight: FontWeight.w700,
                            color: Colors.black,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );

    return Column(
      children: [
        MouseRegion(
          cursor: SystemMouseCursors.click,
          onEnter: (_) => setState(() => _hovered = true),
          onExit: (_) => setState(() => _hovered = false),
          child: GestureDetector(
            onTap: widget.onDetail,
            onHorizontalDragEnd: hasMulti
                ? (d) {
                    final vx = d.primaryVelocity ?? 0;
                    if (vx < -200) _step(1);
                    if (vx > 200) _step(-1);
                  }
                : null,
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 260),
              curve: Curves.easeOutCubic,
              transform: Matrix4.translationValues(0, _hovered ? -2.0 : 0.0, 0),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(20),
                border: Border.all(
                  color: _hovered
                      ? DongwenColors.remuxGold.withValues(alpha: 0.56)
                      : Colors.white.withValues(alpha: 0.14),
                  width: _hovered ? 1.0 : 0.7,
                ),
                boxShadow: [
                  BoxShadow(
                    color:
                        Colors.black.withValues(alpha: _hovered ? 0.62 : 0.44),
                    blurRadius: _hovered ? 36 : 24,
                    offset: Offset(0, _hovered ? 16 : 10),
                    spreadRadius: -6,
                  ),
                ],
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(19.2),
                child: widget.isWide
                    ? SizedBox(
                        height: (MediaQuery.sizeOf(context).width * 0.24)
                            .clamp(332.0, 430.0),
                        width: double.infinity,
                        child: cardBody,
                      )
                    : AspectRatio(
                        aspectRatio: 16 / 10,
                        child: cardBody,
                      ),
              ),
            ),
          ),
        ),
        if (hasMulti) ...[
          const SizedBox(height: 10),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              for (int i = 0; i < widget.entries.length; i++)
                GestureDetector(
                  key: ValueKey('diy_spotlight_dot_$i'),
                  behavior: HitTestBehavior.opaque,
                  onTap: () => widget.onSelectIndex(i),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 3.5,
                      vertical: 3,
                    ),
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 220),
                      curve: Curves.easeOutCubic,
                      width: i == widget.currentIndex ? 18 : 5.5,
                      height: 3.5,
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(99),
                        color: i == widget.currentIndex
                            ? Colors.white
                            : Colors.white.withValues(alpha: 0.28),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ],
      ],
    );
  }

  Widget _heroTitle(String name, bool isWide) {
    return Text(
      name,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        fontSize: isWide ? 30 : 23,
        fontWeight: FontWeight.w800,
        letterSpacing: -0.45,
        color: Colors.white,
        height: 1.16,
        shadows: [
          Shadow(
            color: Colors.black.withValues(alpha: 0.52),
            blurRadius: 12,
            offset: const Offset(0, 2),
          ),
        ],
      ),
    );
  }
}

class _SpotlightOverlayStepper extends StatelessWidget {
  const _SpotlightOverlayStepper({
    required this.index,
    required this.total,
    required this.onPrev,
    required this.onNext,
  });

  final int index;
  final int total;
  final VoidCallback onPrev;
  final VoidCallback onNext;

  @override
  Widget build(BuildContext context) {
    final cur = '${index + 1}'.padLeft(2, '0');
    final tot = '$total'.padLeft(2, '0');
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3.5),
      decoration: BoxDecoration(
        color: const Color(0x8C0A0F1E),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(
          color: Colors.white.withValues(alpha: 0.16),
          width: 0.65,
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          GestureDetector(
            key: const ValueKey('diy_spotlight_prev'),
            behavior: HitTestBehavior.opaque,
            onTap: onPrev,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
              child: Icon(
                CupertinoIcons.chevron_left,
                size: 12.5,
                color: Colors.white.withValues(alpha: 0.86),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            child: Text(
              '$cur/$tot',
              style: TextStyle(
                fontSize: 10.5,
                fontWeight: FontWeight.w700,
                color: Colors.white.withValues(alpha: 0.88),
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ),
          GestureDetector(
            key: const ValueKey('diy_spotlight_next'),
            behavior: HitTestBehavior.opaque,
            onTap: onNext,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
              child: Icon(
                CupertinoIcons.chevron_right,
                size: 12.5,
                color: Colors.white.withValues(alpha: 0.86),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 竖着的大海报：2:3 零角标纯净大画册卡片（手机 2 列 / 电脑 4-5 列）
class _LargePosterCard extends StatefulWidget {
  const _LargePosterCard({
    required this.entry,
    required this.width,
    required this.imageHeaders,
    required this.onTap,
  });

  final _DiyEntry entry;
  final double width;
  final Map<String, String> imageHeaders;
  final VoidCallback onTap;

  @override
  State<_LargePosterCard> createState() => _LargePosterCardState();
}

class _LargePosterCardState extends State<_LargePosterCard> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final dw = context.dw;
    final entry = widget.entry;
    final isRemux = entry.category == _DiyCategory.remux;
    final rawPoster = entry.item.posterUrl ?? entry.item.backdropUrl;
    final poster = (rawPoster != null && rawPoster.isNotEmpty)
        ? MediaItem.upgradeImageUrlResolution(
            rawPoster,
            minMaxWidth: 960,
            quality: 95,
          )
        : null;

    final subtitleSpec = isRemux && !entry.specLine.toUpperCase().contains('REMUX')
        ? 'REMUX · ${entry.specLine}'
        : entry.specLine;

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: CinemaPressScale(
        pressedScale: 0.965,
        onTap: widget.onTap,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 240),
                curve: Curves.easeOutCubic,
                transform:
                    Matrix4.translationValues(0, _hovered ? -4.0 : 0.0, 0),
                width: double.infinity,
                decoration: BoxDecoration(
                  color: dw.surface,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(
                    color: _hovered
                        ? (isRemux
                            ? DongwenColors.remuxGold.withValues(alpha: 0.72)
                            : Colors.white.withValues(alpha: 0.44))
                        : Colors.white.withValues(alpha: 0.11),
                    width: _hovered ? 1.0 : 0.65,
                  ),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black
                          .withValues(alpha: _hovered ? 0.62 : 0.38),
                      blurRadius: _hovered ? 24 : 14,
                      offset: Offset(0, _hovered ? 12 : 6),
                    ),
                  ],
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(13.2),
                  child: (poster != null && poster.isNotEmpty)
                      ? AnimatedScale(
                          scale: _hovered ? 1.03 : 1.0,
                          duration: const Duration(milliseconds: 360),
                          curve: Curves.easeOutCubic,
                          child: CachedNetworkImage(
                            imageUrl: poster,
                            httpHeaders: widget.imageHeaders,
                            fit: BoxFit.cover,
                            width: double.infinity,
                            height: double.infinity,
                            filterQuality: FilterQuality.medium,
                            memCacheWidth: (widget.width *
                                    MediaQuery.devicePixelRatioOf(context)
                                        .clamp(1.0, 4.0) *
                                    1.2)
                                .round()
                                .clamp(420, 960),
                            fadeInDuration: const Duration(milliseconds: 180),
                            errorWidget: (_, __, ___) => Center(
                              child: Icon(
                                CupertinoIcons.film,
                                color: dw.textFaint,
                                size: 28,
                              ),
                            ),
                          ),
                        )
                      : Center(
                          child: Icon(
                            CupertinoIcons.film,
                            color: dw.textFaint,
                            size: 28,
                          ),
                        ),
                ),
              ),
            ),
            const SizedBox(height: 9),
            Text(
              entry.item.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 14.5,
                fontWeight: FontWeight.w600,
                color: dw.textPrimary,
                height: 1.24,
              ),
            ),
            const SizedBox(height: 3.5),
            Text(
              subtitleSpec,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w500,
                color: isRemux ? dw.gold.withValues(alpha: 0.86) : dw.textMuted,
                height: 1.24,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 原生 Apple 风格磨砂升级引导卡（与客户端午夜蓝曜石 × 香槟流金 × 纯白主按钮完全统一）
class _DiyUpgradeSheetCard extends StatelessWidget {
  const _DiyUpgradeSheetCard({
    required this.dw,
    required this.onUpgrade,
    required this.onCancel,
  });

  final DongwenPalette dw;
  final VoidCallback onUpgrade;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    return GlassSurface(
      borderRadius: BorderRadius.circular(24),
      blur: 32,
      tint: const Color(0xE611182B),
      borderColor: DongwenColors.remuxGold.withValues(alpha: 0.30),
      shadow: [
        BoxShadow(
          color: Colors.black.withValues(alpha: 0.56),
          blurRadius: 42,
          offset: const Offset(0, 18),
        ),
      ],
      padding: const EdgeInsets.fromLTRB(22, 26, 22, 18),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 6),
            decoration: BoxDecoration(
              color: DongwenColors.remuxGold.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(999),
              border: Border.all(
                color: DongwenColors.remuxGold.withValues(alpha: 0.34),
                width: 0.8,
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const AtelierApertureEmblem(
                  size: 13,
                  color: DongwenColors.remuxGold,
                ),
                const SizedBox(width: 7),
                const Text(
                  'DIY 专区',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.8,
                    color: DongwenColors.remuxGold,
                  ),
                ),
                Container(
                  width: 1,
                  height: 10,
                  margin: const EdgeInsets.symmetric(horizontal: 9),
                  color: DongwenColors.remuxGold.withValues(alpha: 0.35),
                ),
                Text(
                  '4K · 杜比视界',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    color: dw.textSecondary,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),
          Text(
            '升级三网优化，解锁典藏片库',
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 19.5,
              fontWeight: FontWeight.w800,
              letterSpacing: -0.2,
              color: dw.textPrimary,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            'DIY 专区汇集精校中字、高码 4K 杜比视界与蓝光 REMUX 精品。普通套餐支持自由预览，点播与离线需开通「三网优化套餐」。',
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 13,
              height: 1.55,
              color: dw.textMuted,
            ),
          ),
          const SizedBox(height: 18),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 13),
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: 0.05),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                color: Colors.white.withValues(alpha: 0.08),
                width: 0.6,
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _perk('全库 4K 杜比视界 / 高码 WEB-DL / 蓝光 REMUX 畅享', dw),
                const SizedBox(height: 9),
                _perk('CN2 + 智能双线边缘网关，晚高峰稳定拉流', dw),
                const SizedBox(height: 9),
                _perk('官网 Web 与冬温播放器多端权益实时同步', dw),
              ],
            ),
          ),
          const SizedBox(height: 20),
          CinemaPressScale(
            pressedScale: 0.97,
            onTap: onUpgrade,
            child: Container(
              width: double.infinity,
              height: 46,
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(13),
              ),
              alignment: Alignment.center,
              child: const Text(
                '前往官网升级三网优化',
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                  color: Colors.black,
                ),
              ),
            ),
          ),
          const SizedBox(height: 6),
          SizedBox(
            width: double.infinity,
            height: 40,
            child: CupertinoButton(
              padding: EdgeInsets.zero,
              onPressed: onCancel,
              child: Text(
                '继续预览片单',
                style: TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w500,
                  color: dw.textMuted,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _perk(String text, DongwenPalette dw) {
    return Row(
      children: [
        const Icon(
          CupertinoIcons.checkmark_alt,
          size: 14,
          color: DongwenColors.remuxGold,
        ),
        const SizedBox(width: 9),
        Expanded(
          child: Text(
            text,
            style: TextStyle(
              fontSize: 12.5,
              color: dw.textPrimary,
              height: 1.35,
            ),
          ),
        ),
      ],
    );
  }
}
