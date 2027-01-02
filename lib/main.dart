import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'app.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  if (!kIsWeb && (Platform.isAndroid || Platform.isIOS)) {
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    SystemChrome.setSystemUIOverlayStyle(
      const SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        statusBarIconBrightness: Brightness.light,
        statusBarBrightness: Brightness.dark,
        systemNavigationBarColor: Colors.transparent,
        systemNavigationBarIconBrightness: Brightness.light,
      ),
    );
    final view = WidgetsBinding.instance.platformDispatcher.views.firstOrNull;
    final shortestDp = view != null
        ? (view.physicalSize.shortestSide / view.devicePixelRatio)
        : 0.0;
    // 手机端日常浏览固定竖屏，仅播放器内自动横屏，避免退出播放器后界面歪斜/旋转抖动
    if (shortestDp > 0 && shortestDp < 600) {
      SystemChrome.setPreferredOrientations(const [
        DeviceOrientation.portraitUp,
      ]);
    }
  }
  runApp(const DongwenApp());
}
