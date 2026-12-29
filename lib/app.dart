import 'package:flutter/cupertino.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'providers/app_state.dart';
import 'screens/login_screen.dart';
import 'screens/main_shell.dart';
import 'theme/dongwen_theme.dart';

class DongwenApp extends StatefulWidget {
  const DongwenApp({super.key, this.appState});

  final AppState? appState;

  @override
  State<DongwenApp> createState() => _DongwenAppState();
}

class _DongwenAppState extends State<DongwenApp> {
  late final AppState _appState;
  late final bool _ownsState;

  @override
  void initState() {
    super.initState();
    if (widget.appState != null) {
      _appState = widget.appState!;
      _ownsState = false;
    } else {
      _appState = AppState()..init();
      _ownsState = true;
    }
  }

  @override
  void dispose() {
    if (_ownsState) _appState.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    const overlayStyle = SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      statusBarIconBrightness: Brightness.light,
      statusBarBrightness: Brightness.dark,
      systemNavigationBarColor: Colors.transparent,
      systemNavigationBarIconBrightness: Brightness.light,
    );

    return AnimatedBuilder(
      animation: _appState,
      builder: (context, _) {
        return AnnotatedRegion<SystemUiOverlayStyle>(
          value: overlayStyle,
          child: MaterialApp(
            title: 'Dongwen Player',
            debugShowCheckedModeBanner: false,
            scrollBehavior: const _DongwenScrollBehavior(),
            theme: DongwenTheme.dark(),
            darkTheme: DongwenTheme.dark(),
            themeMode: ThemeMode.dark,
            home: AnimatedSwitcher(
              duration: const Duration(milliseconds: 360),
              switchInCurve: Curves.easeOutCubic,
              child: !_appState.initialized
                  ? const DongwenAtmosphericCanvas(
                      key: ValueKey('splash'),
                      child: Scaffold(
                        backgroundColor: Colors.transparent,
                        body: Center(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              DongwenLogoMark(size: 76),
                              SizedBox(height: 22),
                              CupertinoActivityIndicator(radius: 12),
                            ],
                          ),
                        ),
                      ),
                    )
                  : (_appState.activeProfile == null
                      ? LoginScreen(
                          key: const ValueKey('login'),
                          appState: _appState,
                        )
                      : MainShell(
                          key: const ValueKey('shell'),
                          appState: _appState,
                        )),
            ),
          ),
        );
      },
    );
  }
}

/// 桌面端全局允许鼠标拖拽 / 触控板滑动横向列表（如多季选择器、海报货架、HUD 芯片栏）
class _DongwenScrollBehavior extends MaterialScrollBehavior {
  const _DongwenScrollBehavior();

  @override
  Set<PointerDeviceKind> get dragDevices => const {
        PointerDeviceKind.touch,
        PointerDeviceKind.mouse,
        PointerDeviceKind.trackpad,
        PointerDeviceKind.stylus,
        PointerDeviceKind.unknown,
      };
}
