import 'dart:async';
import 'dart:io';
import 'dart:ui';

import 'package:flutter/cupertino.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../models/media_models.dart';
import '../models/qp_models.dart';
import '../models/server_profile.dart';
import '../providers/app_state.dart';
import '../services/download_service.dart';
import '../services/update_service.dart';
import '../theme/dongwen_theme.dart';
import '../widgets/cinema_motion.dart';
import '../widgets/editorial_wordmark.dart';
import '../widgets/line_switcher_sheet.dart';
import '../widgets/update_dialog.dart';
import 'account_screen.dart';
import 'diy_zone_screen.dart';
import 'downloads_screen.dart';
import 'home_screen.dart';
import 'library_screen.dart';
import 'request_hub_screen.dart';
import 'search_screen.dart';

/// Apple TV / Infuse 8 原生级多端主壳（完整深浅双模式 + Tab 丝滑切换动画）
class MainShell extends StatefulWidget {
  const MainShell({super.key, required this.appState});

  final AppState appState;

  @override
  State<MainShell> createState() => _MainShellState();
}

class _MainShellState extends State<MainShell> {
  final GlobalKey<RequestHubScreenState> _requestHubKey = GlobalKey();
  int _index = 0;
  MediaLibrary? _jumpLibrary;
  bool _jumpFavoritesOnly = false;
  int _libraryEntryToken = 0;
  List<MediaLibrary> _sidebarLibraries = [];
  int _loadedEpoch = -1;
  Timer? _updateCheckTimer;

  bool get _hasDongwenPortal {
    final p = widget.appState.activeProfile;
    return p != null &&
        p.type == ServerType.dongwen &&
        (p.dongwen?.portalToken.isNotEmpty ?? false);
  }

  bool get _isDongwenAdmin =>
      _hasDongwenPortal && (widget.appState.activeProfile?.dongwen?.isAdmin == true);

  int get _searchTabIndex => _hasDongwenPortal ? 3 : 2;
  int get _accountTabIndex => _hasDongwenPortal ? 4 : 3;

  @override
  void initState() {
    super.initState();
    widget.appState.addListener(_onStateChanged);
    UpdateService.instance.addListener(_onUpdateChanged);
    _loadSidebarLibraries();
    if (UpdateService.instance.isSupportedPlatform) {
      _updateCheckTimer = Timer(const Duration(seconds: 2), () {
        if (mounted) {
          UpdateService.instance.checkForUpdates(silent: true);
        }
      });
    }
  }

  @override
  void dispose() {
    _updateCheckTimer?.cancel();
    UpdateService.instance.removeListener(_onUpdateChanged);
    widget.appState.removeListener(_onStateChanged);
    super.dispose();
  }

  void _onUpdateChanged() {
    if (!mounted) return;
    final svc = UpdateService.instance;
    if (svc.hasAutoPrompted) return;
    final shouldPrompt =
        (Platform.isAndroid && svc.status == UpdateStatus.available) ||
        ((Platform.isWindows || Platform.isLinux) &&
            svc.status == UpdateStatus.readyToRestart);
    if (!shouldPrompt) return;
    svc.markAutoPrompted();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        showUpdateDialog(context);
      }
    });
  }

  void _onStateChanged() {
    if (widget.appState.sessionEpoch != _loadedEpoch) {
      _loadSidebarLibraries();
    }
    final maxIdx = _accountTabIndex;
    if (_index > maxIdx && mounted) {
      setState(() => _index = 0);
    }
  }

  Future<void> _loadSidebarLibraries() async {
    final adapter = widget.appState.adapter;
    if (adapter == null) return;
    _loadedEpoch = widget.appState.sessionEpoch;
    try {
      final libs = await adapter.getLibraries();
      if (mounted) setState(() => _sidebarLibraries = libs);
    } catch (_) {}
  }

  void _openLibrary(MediaLibrary? lib, {bool favoritesOnly = false}) {
    if (!favoritesOnly && lib != null && lib.isDiyLibrary) {
      Navigator.of(context).push(
        CinemaPageRoute<void>(
          builder: (_) => DiyZoneScreen(
            appState: widget.appState,
            library: lib,
          ),
        ),
      );
      return;
    }
    setState(() {
      _jumpLibrary = lib;
      _jumpFavoritesOnly = favoritesOnly;
      _libraryEntryToken++;
      _index = 1;
    });
  }

  void _openRequestWithQuery(String query) {
    if (!_hasDongwenPortal) return;
    setState(() => _index = 2);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _requestHubKey.currentState?.openSearchQuery(query);
    });
  }

  void _openAdminTorrentSearch([AdminTorrentSearchContext? ctx]) {
    if (!_isDongwenAdmin) return;
    setState(() => _index = 2);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _requestHubKey.currentState?.openAdminTorrentSearch(ctx);
    });
  }

  Widget _buildAnimatedStack(List<Widget> pages) {
    return Stack(
      fit: StackFit.expand,
      children: List.generate(pages.length, (i) {
        final active = i == _index;
        return IgnorePointer(
          ignoring: !active,
          child: AnimatedOpacity(
            duration: const Duration(milliseconds: 220),
            curve: Curves.easeOutCubic,
            opacity: active ? 1.0 : 0.0,
            child: AnimatedScale(
              duration: const Duration(milliseconds: 240),
              curve: Curves.easeOutCubic,
              scale: active ? 1.0 : 0.988,
              child: Offstage(
                offstage: !active,
                child: pages[i],
              ),
            ),
          ),
        );
      }),
    );
  }

  @override
  Widget build(BuildContext context) {
    final dw = context.dw;
    final isWide = MediaQuery.sizeOf(context).width >= 800;

    final pages = [
      HomeScreen(
        appState: widget.appState,
        onOpenLibrary: (lib) => _openLibrary(lib),
      ),
      LibraryScreen(
        appState: widget.appState,
        initialLibrary: _jumpLibrary,
        initialFavoritesOnly: _jumpFavoritesOnly,
        isActive: _index == 1,
        entryToken: _libraryEntryToken,
      ),
      if (_hasDongwenPortal)
        RequestHubScreen(
          key: _requestHubKey,
          appState: widget.appState,
        ),
      SearchScreen(
        appState: widget.appState,
        onRequestMovie: _hasDongwenPortal ? _openRequestWithQuery : null,
        onAdminSearchTorrents: _isDongwenAdmin
            ? (q) => _openAdminTorrentSearch(
                  AdminTorrentSearchContext(keyword: q),
                )
            : null,
      ),
      AccountScreen(appState: widget.appState),
    ];

    if (isWide) {
      return DongwenAtmosphericCanvas(
        child: Scaffold(
          backgroundColor: Colors.transparent,
          body: Row(
            children: [
              _buildAppleSidebar(dw),
              VerticalDivider(
                width: 0.5,
                thickness: 0.5,
                color: dw.separator,
              ),
              Expanded(child: _buildAnimatedStack(pages)),
            ],
          ),
        ),
      );
    }

    return DongwenAtmosphericCanvas(
      child: Scaffold(
        backgroundColor: Colors.transparent,
        extendBody: true,
        body: _buildAnimatedStack(pages),
        bottomNavigationBar: _buildNativeIosTabBar(dw),
      ),
    );
  }

  /// macOS / iPadOS Apple TV & Infuse 8 风格原生侧边栏
  Widget _buildAppleSidebar(DongwenPalette dw) {
    return Container(
      width: 224,
      color: dw.sidebar,
      child: SafeArea(
        right: false,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 14),
              child: Row(
                children: [
                  const DongwenLogoMark(size: 28),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      'Dongwen Player',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 15.5,
                        fontWeight: FontWeight.w800,
                        letterSpacing: -0.2,
                        color: dw.textPrimary,
                      ),
                    ),
                  ),
                ],
              ),
            ),

            // macOS 风格内嵌快捷搜索栏
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: MouseRegion(
                cursor: SystemMouseCursors.click,
                child: CinemaPressScale(
                  pressedScale: 0.97,
                  onTap: () => setState(() => _index = _searchTabIndex),
                  child: Container(
                    height: 34,
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    decoration: BoxDecoration(
                      color: _index == _searchTabIndex
                          ? dw.surfaceElevated
                          : (dw.isDark
                              ? const Color(0xFF1C1C1F)
                              : const Color(0xFFEAEAF0)),
                      borderRadius: BorderRadius.circular(9),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          CupertinoIcons.search,
                          size: 15,
                          color: dw.textMuted,
                        ),
                        const SizedBox(width: 8),
                        Text(
                          '搜索影片...',
                          style: TextStyle(
                            fontSize: 13,
                            color: dw.textMuted,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),

            const SizedBox(height: 16),

            // 主导航列表
            Expanded(
              child: ListView(
                padding: const EdgeInsets.symmetric(horizontal: 10),
                children: [
                  _sidebarItem(
                    dw: dw,
                    icon: CupertinoIcons.house_fill,
                    label: '首页',
                    active: _index == 0,
                    onTap: () => setState(() => _index = 0),
                  ),
                  _sidebarItem(
                    dw: dw,
                    icon: CupertinoIcons.rectangle_stack_fill,
                    label: '全部片库',
                    active: _index == 1 &&
                        _jumpLibrary == null &&
                        !_jumpFavoritesOnly,
                    onTap: () => _openLibrary(null, favoritesOnly: false),
                  ),
                  _sidebarItem(
                    dw: dw,
                    icon: CupertinoIcons.heart_fill,
                    iconColor: _index == 1 && _jumpFavoritesOnly
                        ? DongwenColors.danger
                        : null,
                    label: '我的收藏',
                    active: _index == 1 && _jumpFavoritesOnly,
                    onTap: () => _openLibrary(null, favoritesOnly: true),
                  ),
                  if (!kIsWeb)
                    AnimatedBuilder(
                      animation: DownloadService.instance,
                      builder: (_, __) {
                        final svc = DownloadService.instance;
                        final count = svc.activeCount > 0
                            ? svc.activeCount
                            : svc.completedCount;
                        return _sidebarItem(
                          dw: dw,
                          icon: CupertinoIcons.arrow_down_circle_fill,
                          iconColor: svc.activeCount > 0 ? dw.accent : null,
                          label: count > 0 ? '离线下载 ($count)' : '离线下载',
                          active: false,
                          onTap: () {
                            Navigator.of(context).push(
                              CinemaPageRoute<void>(
                                builder: (_) =>
                                    DownloadsScreen(appState: widget.appState),
                              ),
                            );
                          },
                        );
                      },
                    ),
                  if (_hasDongwenPortal)
                    _sidebarItem(
                      dw: dw,
                      icon: CupertinoIcons.sparkles,
                      iconColor: _index == 2 ? dw.gold : null,
                      label: '求片中心',
                      active: _index == 2,
                      onTap: () {
                        setState(() => _index = 2);
                        WidgetsBinding.instance.addPostFrameCallback((_) {
                          _requestHubKey.currentState?.ensureLoaded();
                        });
                      },
                    ),
                  if (_hasDongwenPortal ||
                      _sidebarLibraries.any((l) => l.isDiyLibrary))
                    _buildSidebarDiyItem(dw),
                  if (_isDongwenAdmin)
                    _sidebarItem(
                      dw: dw,
                      icon: CupertinoIcons.cloud_download_fill,
                      iconColor: dw.gold,
                      label: '搜片下载 (管理)',
                      active: false,
                      onTap: () => _openAdminTorrentSearch(),
                    ),
                  if (_sidebarLibraries.isNotEmpty) ...[
                    Padding(
                      padding: const EdgeInsets.fromLTRB(10, 20, 10, 8),
                      child: Text(
                        '我的媒体库',
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                          color: dw.textFaint,
                          letterSpacing: 0.3,
                        ),
                      ),
                    ),
                    for (final lib in _sidebarLibraries)
                      _sidebarLibraryItem(dw, lib),
                  ],
                ],
              ),
            ),

            // 底部线路状态与设置入口
            Divider(
              height: 0.5,
              thickness: 0.5,
              color: dw.separator,
            ),
            AnimatedBuilder(
              animation: widget.appState,
              builder: (_, __) => Padding(
                padding: const EdgeInsets.fromLTRB(10, 8, 10, 10),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _buildSidebarLineTile(dw),
                    const SizedBox(height: 2),
                    _sidebarItem(
                      dw: dw,
                      icon: CupertinoIcons.settings,
                      label: '设置与账号',
                      active: _index == _accountTabIndex,
                      onTap: () => setState(() => _index = _accountTabIndex),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildSidebarDiyItem(DongwenPalette dw) {
    final diyLib = _sidebarLibraries.cast<MediaLibrary?>().firstWhere(
          (l) => l != null && l.isDiyLibrary,
          orElse: () => const MediaLibrary(
            id: 'diy',
            name: 'DIY专区',
            collectionType: 'mixed',
          ),
        )!;
    return Padding(
      padding: const EdgeInsets.only(bottom: 2),
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: CinemaPressScale(
          pressedScale: 0.975,
          onTap: () => _openLibrary(diyLib),
          child: Container(
            height: 36,
            padding: const EdgeInsets.symmetric(horizontal: 10),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(9),
            ),
            child: Row(
              children: [
                Expanded(
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: EditorialLibraryWordmark(
                      name: 'DIY 专区',
                      active: true,
                      fontSize: 13.5,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// 桌面侧边栏片库直达行：告别花哨彩色图标堆砌，采用干净纯排印 + 特色频道原创艺术字
  Widget _sidebarLibraryItem(DongwenPalette dw, MediaLibrary lib) {
    final active = _index == 1 &&
        !_jumpFavoritesOnly &&
        _jumpLibrary?.id == lib.id;
    final activeBg =
        dw.isDark ? const Color(0xFF242428) : const Color(0xFFE6E6ED);

    return Padding(
      padding: const EdgeInsets.only(bottom: 2),
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: CinemaPressScale(
          pressedScale: 0.98,
          onTap: () => _openLibrary(lib),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 150),
            height: 34,
            padding: const EdgeInsets.symmetric(horizontal: 12),
            alignment: Alignment.centerLeft,
            decoration: BoxDecoration(
              color: active ? activeBg : Colors.transparent,
              borderRadius: BorderRadius.circular(8),
            ),
            child: EditorialLibraryWordmark(
              name: lib.name,
              isRemux: lib.isRemuxLibrary,
              active: active,
              fontSize: 13.5,
            ),
          ),
        ),
      ),
    );
  }

  Widget _sidebarItem({
    required DongwenPalette dw,
    required IconData icon,
    required String label,
    required bool active,
    required VoidCallback onTap,
    Color? iconColor,
  }) {
    final activeBg =
        dw.isDark ? const Color(0xFF262629) : const Color(0xFFE5E5EC);
    return Padding(
      padding: const EdgeInsets.only(bottom: 2),
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: CinemaPressScale(
          pressedScale: 0.975,
          onTap: onTap,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 140),
            height: 36,
            padding: const EdgeInsets.symmetric(horizontal: 10),
            decoration: BoxDecoration(
              color: active ? activeBg : Colors.transparent,
              borderRadius: BorderRadius.circular(9),
            ),
            child: Row(
              children: [
                Icon(
                  icon,
                  size: 17,
                  color: iconColor ?? (active ? dw.accent : dw.textMuted),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: active ? FontWeight.w600 : FontWeight.w400,
                      color: active ? dw.textPrimary : dw.textSecondary,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildSidebarLineTile(DongwenPalette dw) {
    final profile = widget.appState.activeProfile;
    if (profile == null) return const SizedBox.shrink();
    final isDongwen = profile.type == ServerType.dongwen;
    final activeLine = profile.dongwen?.activeLine;
    final ms = activeLine != null
        ? widget.appState.lineLatencies[activeLine.key]
        : null;

    Color dotColor = DongwenColors.success;
    String? msText;
    if (ms != null) {
      if (ms < 0) {
        dotColor = DongwenColors.danger;
        msText = '超时';
      } else if (ms <= 260) {
        dotColor = DongwenColors.success;
        msText = '${ms}ms';
      } else if (ms <= 550) {
        dotColor = dw.isDark ? DongwenColors.accentSoft : dw.accent;
        msText = '${ms}ms';
      } else {
        dotColor = DongwenColors.warning;
        msText = '${ms}ms';
      }
    }

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: CinemaPressScale(
        pressedScale: 0.97,
        onTap: () => showLineSwitcherSheet(
          context,
          appState: widget.appState,
        ),
        child: Container(
          height: 36,
          padding: const EdgeInsets.symmetric(horizontal: 10),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(9),
            color: dw.isDark
                ? Colors.white.withValues(alpha: 0.05)
                : Colors.black.withValues(alpha: 0.045),
          ),
          child: Row(
            children: [
              Container(
                width: 7,
                height: 7,
                decoration: BoxDecoration(
                  color: dotColor,
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 9),
              Expanded(
                child: Text(
                  isDongwen ? (activeLine?.name ?? '冬温线路') : profile.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w500,
                    color: dw.textPrimary,
                  ),
                ),
              ),
              if (msText != null)
                Text(
                  msText,
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    color: dotColor,
                  ),
                ),
              const SizedBox(width: 2),
              Icon(
                CupertinoIcons.chevron_up_chevron_down,
                size: 12,
                color: dw.textMuted,
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// 手机端：贴底原生 iOS 磨砂 TabBar（冬温账号自动集成「求片」原生入口 + 图标弹跳反馈）
  Widget _buildNativeIosTabBar(DongwenPalette dw) {
    final items = [
      (
        icon: CupertinoIcons.house,
        activeIcon: CupertinoIcons.house_fill,
        label: '首页',
      ),
      (
        icon: CupertinoIcons.rectangle_stack,
        activeIcon: CupertinoIcons.rectangle_stack_fill,
        label: '片库',
      ),
      if (_hasDongwenPortal)
        (
          icon: CupertinoIcons.sparkles,
          activeIcon: CupertinoIcons.sparkles,
          label: '求片',
        ),
      (
        icon: CupertinoIcons.search,
        activeIcon: CupertinoIcons.search,
        label: '搜索',
      ),
      (
        icon: CupertinoIcons.person_crop_circle,
        activeIcon: CupertinoIcons.person_crop_circle_fill,
        label: '我的',
      ),
    ];

    final useBlur = !kIsWeb && defaultTargetPlatform != TargetPlatform.linux;
    final activeColor = dw.isDark ? Colors.white : dw.accent;

    final barContent = Container(
      decoration: BoxDecoration(
        color: dw.tabBarBg,
        border: Border(
          top: BorderSide(color: dw.separator, width: 0.5),
        ),
      ),
      child: SafeArea(
        top: false,
        child: SizedBox(
          height: 54,
          child: Row(
            children: List.generate(items.length, (i) {
              final it = items[i];
              final active = _index == i;
              return Expanded(
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () {
                    setState(() => _index = i);
                    if (_hasDongwenPortal && i == 2) {
                      WidgetsBinding.instance.addPostFrameCallback((_) {
                        _requestHubKey.currentState?.ensureLoaded();
                      });
                    }
                  },
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      AnimatedScale(
                        scale: active ? 1.08 : 1.0,
                        duration: const Duration(milliseconds: 200),
                        curve: Curves.easeOutBack,
                        child: Icon(
                          active ? it.activeIcon : it.icon,
                          size: 22,
                          color: active ? activeColor : dw.textMuted,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        it.label,
                        style: TextStyle(
                          fontSize: 10,
                          fontWeight: active ? FontWeight.w600 : FontWeight.w500,
                          color: active ? activeColor : dw.textMuted,
                        ),
                      ),
                    ],
                  ),
                ),
              );
            }),
          ),
        ),
      ),
    );

    if (!useBlur) return barContent;
    return ClipRect(
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 28, sigmaY: 28),
        child: barContent,
      ),
    );
  }
}
