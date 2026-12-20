import 'package:flutter/material.dart';

import '../models/media_models.dart';
import '../providers/app_state.dart';
import '../theme/dongwen_theme.dart';
import '../widgets/line_switcher_sheet.dart';
import 'account_screen.dart';
import 'home_screen.dart';
import 'library_screen.dart';
import 'search_screen.dart';

/// 商业级无边界影院主壳（Apple TV+ / Infuse 风格）：
/// - 桌面 / 平板（>= 760px）：全出血无侧边栏切割 + 顶部液态磨砂悬浮药丸导航
/// - 手机（< 760px）：底部悬浮毛玻璃胶囊浮岛
class MainShell extends StatefulWidget {
  const MainShell({super.key, required this.appState});

  final AppState appState;

  @override
  State<MainShell> createState() => _MainShellState();
}

class _MainShellState extends State<MainShell> {
  int _index = 0;
  MediaLibrary? _jumpLibrary;

  static const _tabs = [
    (icon: Icons.explore_rounded, label: '发现'),
    (icon: Icons.grid_view_rounded, label: '片库'),
    (icon: Icons.search_rounded, label: '搜索'),
    (icon: Icons.person_outline_rounded, label: '我的'),
  ];

  void _openLibrary(MediaLibrary lib) {
    setState(() {
      _jumpLibrary = lib;
      _index = 1;
    });
  }

  @override
  Widget build(BuildContext context) {
    final isWide = MediaQuery.sizeOf(context).width >= 760;

    final pages = [
      HomeScreen(appState: widget.appState, onOpenLibrary: _openLibrary),
      LibraryScreen(
        appState: widget.appState,
        initialLibrary: _jumpLibrary,
      ),
      SearchScreen(appState: widget.appState),
      AccountScreen(appState: widget.appState),
    ];

    return Scaffold(
      extendBody: true,
      body: Stack(
        children: [
          IndexedStack(
            index: _index,
            children: pages,
          ),

          // 桌面 / 平板：顶部 Apple TV+ 悬浮液态导航栏
          if (isWide) _buildDesktopTopBar(),

          // 手机端：底部悬浮毛玻璃胶囊浮岛
          if (!isWide) _buildMobileBottomDock(),
        ],
      ),
    );
  }

  Widget _buildDesktopTopBar() {
    final profile = widget.appState.activeProfile;
    final initial = (profile?.username.isNotEmpty == true)
        ? profile!.username.substring(0, 1).toUpperCase()
        : 'D';

    return Positioned(
      top: 0,
      left: 0,
      right: 0,
      child: IgnorePointer(
        ignoring: false,
        child: Container(
          decoration: const BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [
                Color(0xC806070A),
                Color(0x5506070A),
                Colors.transparent,
              ],
              stops: [0.0, 0.55, 1.0],
            ),
          ),
          child: SafeArea(
            bottom: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(36, 14, 36, 18),
              child: Row(
                children: [
                  // 左侧品牌标
                  InkWell(
                    borderRadius: BorderRadius.circular(12),
                    onTap: () => setState(() => _index = 0),
                    child: const Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        DongwenLogoMark(size: 30),
                        SizedBox(width: 11),
                        Text(
                          'DONGWEN',
                          style: TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w800,
                            letterSpacing: 4,
                            color: Colors.white,
                          ),
                        ),
                      ],
                    ),
                  ),

                  const Spacer(),

                  // 中央悬浮磨砂胶囊导航（发现 / 片库 / 搜索）
                  GlassSurface(
                    borderRadius: BorderRadius.circular(999),
                    blur: 28,
                    tint: const Color(0xA611141E),
                    borderColor: DongwenColors.hairlineStrong,
                    padding: const EdgeInsets.all(4),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        for (int i = 0; i < 3; i++)
                          _desktopNavPill(_tabs[i].label, i),
                      ],
                    ),
                  ),

                  const Spacer(),

                  // 右侧线路测速药丸 + 用户头像
                  AnimatedBuilder(
                    animation: widget.appState,
                    builder: (_, __) => Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        LinePillButton(appState: widget.appState),
                        const SizedBox(width: 10),
                        Tooltip(
                          message: '我的与设置',
                          child: InkWell(
                            borderRadius: BorderRadius.circular(999),
                            onTap: () => setState(() => _index = 3),
                            child: AnimatedContainer(
                              duration: const Duration(milliseconds: 180),
                              width: 36,
                              height: 36,
                              alignment: Alignment.center,
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                color: _index == 3
                                    ? Colors.white
                                    : const Color(0xB8141824),
                                border: Border.all(
                                  color: _index == 3
                                      ? Colors.white
                                      : DongwenColors.hairlineStrong,
                                ),
                              ),
                              child: Text(
                                initial,
                                style: TextStyle(
                                  fontSize: 13.5,
                                  fontWeight: FontWeight.w800,
                                  color: _index == 3
                                      ? DongwenColors.bgDark
                                      : Colors.white,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _desktopNavPill(String label, int idx) {
    final active = _index == idx;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: () => setState(() => _index = idx),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 190),
          curve: Curves.easeOutCubic,
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(999),
            color: active ? Colors.white : Colors.transparent,
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 13.5,
              fontWeight: active ? FontWeight.w700 : FontWeight.w500,
              color: active ? DongwenColors.bgDark : const Color(0xFFD0D7E5),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildMobileBottomDock() {
    return Positioned(
      left: 22,
      right: 22,
      bottom: 14,
      child: SafeArea(
        top: false,
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 360),
            child: GlassSurface(
              borderRadius: BorderRadius.circular(999),
              blur: 30,
              tint: const Color(0xCC0D1018),
              borderColor: DongwenColors.hairlineStrong,
              shadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.55),
                  blurRadius: 28,
                  offset: const Offset(0, 12),
                ),
              ],
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
              child: Row(
                children: List.generate(_tabs.length, (i) {
                  final item = _tabs[i];
                  final active = _index == i;
                  return Expanded(
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () => setState(() => _index = i),
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 180),
                        padding: const EdgeInsets.symmetric(vertical: 7),
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(999),
                          color: active
                              ? Colors.white.withValues(alpha: 0.14)
                              : Colors.transparent,
                        ),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              item.icon,
                              size: 20,
                              color: active
                                  ? Colors.white
                                  : DongwenColors.textMutedDark,
                            ),
                            const SizedBox(height: 2),
                            Text(
                              item.label,
                              style: TextStyle(
                                fontSize: 10.5,
                                fontWeight:
                                    active ? FontWeight.w700 : FontWeight.w500,
                                color: active
                                    ? Colors.white
                                    : DongwenColors.textMutedDark,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  );
                }),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
