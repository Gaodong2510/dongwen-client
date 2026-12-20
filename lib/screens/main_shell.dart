import 'dart:ui';

import 'package:flutter/cupertino.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../models/media_models.dart';
import '../models/server_profile.dart';
import '../providers/app_state.dart';
import '../theme/dongwen_theme.dart';
import '../widgets/line_switcher_sheet.dart';
import 'account_screen.dart';
import 'home_screen.dart';
import 'library_screen.dart';
import 'search_screen.dart';

/// Apple TV / Infuse 8 原生级多端主壳：
/// - 桌面 / 平板（>= 800px）：左侧 224px macOS/iPadOS 原生细图标半透明侧栏（含直达各片库入口 + 底部线路与设置），
///   右侧内容区彻底去除网页顶栏药丸，100% 纯粹留给电影画面。
/// - 手机（< 800px）：贴底原生 iOS 磨砂 TabBar（0.33px 顶细线 + CupertinoIcons），彻底摆脱网页套壳感。
class MainShell extends StatefulWidget {
  const MainShell({super.key, required this.appState});

  final AppState appState;

  @override
  State<MainShell> createState() => _MainShellState();
}

class _MainShellState extends State<MainShell> {
  int _index = 0;
  MediaLibrary? _jumpLibrary;
  bool _jumpFavoritesOnly = false;
  List<MediaLibrary> _sidebarLibraries = [];
  int _loadedEpoch = -1;

  @override
  void initState() {
    super.initState();
    widget.appState.addListener(_onStateChanged);
    _loadSidebarLibraries();
  }

  @override
  void dispose() {
    widget.appState.removeListener(_onStateChanged);
    super.dispose();
  }

  void _onStateChanged() {
    if (widget.appState.sessionEpoch != _loadedEpoch) {
      _loadSidebarLibraries();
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
    setState(() {
      _jumpLibrary = lib;
      _jumpFavoritesOnly = favoritesOnly;
      _index = 1;
    });
  }

  @override
  Widget build(BuildContext context) {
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
      ),
      SearchScreen(appState: widget.appState),
      AccountScreen(appState: widget.appState),
    ];

    if (isWide) {
      return Scaffold(
        backgroundColor: DongwenColors.bgDark,
        body: Row(
          children: [
            _buildAppleSidebar(),
            const VerticalDivider(
              width: 0.5,
              thickness: 0.5,
              color: DongwenColors.separator,
            ),
            Expanded(
              child: IndexedStack(
                index: _index,
                children: pages,
              ),
            ),
          ],
        ),
      );
    }

    return Scaffold(
      backgroundColor: DongwenColors.bgDark,
      extendBody: true,
      body: IndexedStack(
        index: _index,
        children: pages,
      ),
      bottomNavigationBar: _buildNativeIosTabBar(),
    );
  }

  /// macOS / iPadOS Apple TV & Infuse 8 风格原生侧边栏
  Widget _buildAppleSidebar() {
    return Container(
      width: 224,
      color: const Color(0xFF101012),
      child: SafeArea(
        right: false,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // 顶部极简应用标
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 14),
              child: Row(
                children: [
                  const DongwenLogoMark(size: 26),
                  const SizedBox(width: 10),
                  const Text(
                    'Dongwen',
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                      letterSpacing: -0.2,
                      color: Colors.white,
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
                child: GestureDetector(
                  onTap: () => setState(() => _index = 2),
                  child: Container(
                    height: 34,
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    decoration: BoxDecoration(
                      color: _index == 2
                          ? DongwenColors.bgTertiaryDark
                          : const Color(0xFF1C1C1F),
                      borderRadius: BorderRadius.circular(9),
                    ),
                    child: const Row(
                      children: [
                        Icon(
                          CupertinoIcons.search,
                          size: 15,
                          color: DongwenColors.textMutedDark,
                        ),
                        SizedBox(width: 8),
                        Text(
                          '搜索影片...',
                          style: TextStyle(
                            fontSize: 13,
                            color: DongwenColors.textMutedDark,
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
                    icon: CupertinoIcons.house_fill,
                    label: '首页',
                    active: _index == 0,
                    onTap: () => setState(() => _index = 0),
                  ),
                  _sidebarItem(
                    icon: CupertinoIcons.rectangle_stack_fill,
                    label: '全部片库',
                    active: _index == 1 &&
                        _jumpLibrary == null &&
                        !_jumpFavoritesOnly,
                    onTap: () => _openLibrary(null, favoritesOnly: false),
                  ),
                  _sidebarItem(
                    icon: CupertinoIcons.heart_fill,
                    label: '我的收藏',
                    active: _index == 1 && _jumpFavoritesOnly,
                    onTap: () => _openLibrary(null, favoritesOnly: true),
                  ),
                  if (_sidebarLibraries.isNotEmpty) ...[
                    const Padding(
                      padding: EdgeInsets.fromLTRB(10, 20, 10, 8),
                      child: Text(
                        '我的媒体库',
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                          color: DongwenColors.textFaintDark,
                          letterSpacing: 0.3,
                        ),
                      ),
                    ),
                    for (final lib in _sidebarLibraries)
                      _sidebarItem(
                        icon: _iconForLibrary(lib),
                        iconColor: lib.isRemuxLibrary
                            ? DongwenColors.remuxGold
                            : null,
                        label: lib.name,
                        active: _index == 1 &&
                            !_jumpFavoritesOnly &&
                            _jumpLibrary?.id == lib.id,
                        onTap: () => _openLibrary(lib),
                      ),
                  ],
                ],
              ),
            ),

            // 底部线路状态与设置入口
            const Divider(
              height: 0.5,
              thickness: 0.5,
              color: DongwenColors.separator,
            ),
            AnimatedBuilder(
              animation: widget.appState,
              builder: (_, __) => Padding(
                padding: const EdgeInsets.fromLTRB(10, 8, 10, 10),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _buildSidebarLineTile(),
                    const SizedBox(height: 2),
                    _sidebarItem(
                      icon: CupertinoIcons.settings,
                      label: '设置与账号',
                      active: _index == 3,
                      onTap: () => setState(() => _index = 3),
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

  IconData _iconForLibrary(MediaLibrary lib) {
    if (lib.isRemuxLibrary) return CupertinoIcons.sparkles;
    final n = lib.name;
    if (n.contains('剧') || n.contains('番')) return CupertinoIcons.tv;
    if (n.contains('综艺')) return CupertinoIcons.mic;
    if (n.contains('纪录')) return CupertinoIcons.globe;
    if (n.contains('儿童')) return CupertinoIcons.smiley;
    return CupertinoIcons.film;
  }

  Widget _sidebarItem({
    required IconData icon,
    required String label,
    required bool active,
    required VoidCallback onTap,
    Color? iconColor,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 2),
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          onTap: onTap,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 140),
            height: 36,
            padding: const EdgeInsets.symmetric(horizontal: 10),
            decoration: BoxDecoration(
              color: active ? const Color(0xFF262629) : Colors.transparent,
              borderRadius: BorderRadius.circular(9),
            ),
            child: Row(
              children: [
                Icon(
                  icon,
                  size: 17,
                  color: iconColor ??
                      (active
                          ? DongwenColors.accent
                          : DongwenColors.textMutedDark),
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
                      color: active
                          ? Colors.white
                          : DongwenColors.textSecondaryDark,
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

  Widget _buildSidebarLineTile() {
    final profile = widget.appState.activeProfile;
    if (profile == null) return const SizedBox.shrink();
    final isDongwen = profile.type == ServerType.dongwen;
    final activeLine = profile.dongwen?.activeLine;
    final ms =
        activeLine != null ? widget.appState.lineLatencies[activeLine.key] : null;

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
        dotColor = DongwenColors.accentSoft;
        msText = '${ms}ms';
      } else {
        dotColor = DongwenColors.warning;
        msText = '${ms}ms';
      }
    }

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: () => showLineSwitcherSheet(
          context,
          appState: widget.appState,
        ),
        child: Container(
          height: 36,
          padding: const EdgeInsets.symmetric(horizontal: 10),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(9),
            color: Colors.white.withValues(alpha: 0.04),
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
                  style: const TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w500,
                    color: Colors.white,
                  ),
                ),
              ),
              if (msText != null)
                Text(
                  msText,
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    color: dotColor,
                  ),
                ),
              const SizedBox(width: 2),
              const Icon(
                CupertinoIcons.chevron_up_chevron_down,
                size: 12,
                color: DongwenColors.textMutedDark,
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// 手机端：贴底原生 iOS / Infuse 8 磨砂 TabBar
  Widget _buildNativeIosTabBar() {
    const items = [
      (icon: CupertinoIcons.house, activeIcon: CupertinoIcons.house_fill, label: '首页'),
      (icon: CupertinoIcons.rectangle_stack, activeIcon: CupertinoIcons.rectangle_stack_fill, label: '片库'),
      (icon: CupertinoIcons.search, activeIcon: CupertinoIcons.search, label: '搜索'),
      (icon: CupertinoIcons.person_crop_circle, activeIcon: CupertinoIcons.person_crop_circle_fill, label: '我的'),
    ];

    final useBlur = !kIsWeb && defaultTargetPlatform != TargetPlatform.linux;

    final barContent = Container(
      decoration: const BoxDecoration(
        color: Color(0xD80D0D10),
        border: Border(
          top: BorderSide(color: Color(0x22FFFFFF), width: 0.5),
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
                  onTap: () => setState(() => _index = i),
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(
                        active ? it.activeIcon : it.icon,
                        size: 22,
                        color: active ? Colors.white : DongwenColors.textMutedDark,
                      ),
                      const SizedBox(height: 3),
                      Text(
                        it.label,
                        style: TextStyle(
                          fontSize: 10,
                          fontWeight: active ? FontWeight.w600 : FontWeight.w500,
                          color: active
                              ? Colors.white
                              : DongwenColors.textMutedDark,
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
