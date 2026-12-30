import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// 桌面端（Windows / Linux）原生全屏窗口控制器，走 Runner 内置 `dongwen/window` 通道，
/// 零额外插件依赖，且与 Windows `media_kit_hdr` 原生 HDR 渲染面 100% 兼容。
class DesktopWindowService {
  DesktopWindowService._();

  static const MethodChannel _channel = MethodChannel('dongwen/window');

  @visibleForTesting
  static bool? debugForceSupported;

  static bool get isDesktopPlatform =>
      !kIsWeb && (Platform.isWindows || Platform.isLinux || Platform.isMacOS);

  static bool get supportsFullscreen =>
      debugForceSupported ??
      (!kIsWeb && (Platform.isWindows || Platform.isLinux || Platform.isMacOS));

  static Future<bool> isFullscreen() async {
    if (!supportsFullscreen) return false;
    try {
      return (await _channel.invokeMethod<bool>('isFullscreen')) == true;
    } catch (_) {
      return false;
    }
  }

  static Future<bool> setFullscreen(bool enabled) async {
    if (!supportsFullscreen) return false;
    try {
      final res = await _channel.invokeMethod<bool>('setFullscreen', {
        'enabled': enabled,
      });
      return res ?? enabled;
    } catch (_) {
      return false;
    }
  }

  static Future<bool> toggleFullscreen() async {
    if (!supportsFullscreen) return false;
    try {
      final res = await _channel.invokeMethod<bool>('toggleFullscreen');
      return res ?? false;
    } catch (_) {
      return false;
    }
  }
}
