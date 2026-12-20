import 'package:flutter/cupertino.dart';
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
    return AnimatedBuilder(
      animation: _appState,
      builder: (context, _) {
        final isDark = _appState.settings.darkTheme;
        final overlayStyle = isDark
            ? const SystemUiOverlayStyle(
                statusBarColor: Colors.transparent,
                statusBarIconBrightness: Brightness.light,
                statusBarBrightness: Brightness.dark,
                systemNavigationBarColor: Colors.transparent,
                systemNavigationBarIconBrightness: Brightness.light,
              )
            : const SystemUiOverlayStyle(
                statusBarColor: Colors.transparent,
                statusBarIconBrightness: Brightness.dark,
                statusBarBrightness: Brightness.light,
                systemNavigationBarColor: Colors.transparent,
                systemNavigationBarIconBrightness: Brightness.dark,
              );

        return AnnotatedRegion<SystemUiOverlayStyle>(
          value: overlayStyle,
          child: MaterialApp(
            title: 'Dongwen Player',
            debugShowCheckedModeBanner: false,
            theme: DongwenTheme.light(),
            darkTheme: DongwenTheme.dark(),
            themeMode: isDark ? ThemeMode.dark : ThemeMode.light,
            home: AnimatedSwitcher(
              duration: const Duration(milliseconds: 360),
              switchInCurve: Curves.easeOutCubic,
              child: !_appState.initialized
                  ? Scaffold(
                      key: const ValueKey('splash'),
                      backgroundColor: isDark
                          ? DongwenColors.bgDark
                          : DongwenColors.bgLight,
                      body: const Center(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            DongwenLogoMark(size: 76),
                            SizedBox(height: 22),
                            CupertinoActivityIndicator(radius: 12),
                          ],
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
