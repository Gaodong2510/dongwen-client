import 'package:flutter/material.dart';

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
        return MaterialApp(
          title: 'Dongwen',
          debugShowCheckedModeBanner: false,
          theme: DongwenTheme.light(),
          darkTheme: DongwenTheme.dark(),
          themeMode: _appState.settings.darkTheme
              ? ThemeMode.dark
              : ThemeMode.light,
          home: !_appState.initialized
              ? const Scaffold(
                  backgroundColor: DongwenColors.bgDark,
                  body: Center(
                    child: CircularProgressIndicator(
                      strokeWidth: 2.2,
                      color: DongwenColors.accent,
                    ),
                  ),
                )
              : (_appState.activeProfile == null
                  ? LoginScreen(appState: _appState)
                  : MainShell(appState: _appState)),
        );
      },
    );
  }
}
