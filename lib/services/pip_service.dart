import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// 原生后台画中画（PiP）服务：
/// - Android 8+ 原生 Picture-in-Picture，Android 12+ 支持划回桌面自动无感缩入画中画
class PipService {
  PipService._() {
    _channel.setMethodCallHandler(_handleCall);
  }

  static final PipService instance = PipService._();

  static const _channel = MethodChannel('dongwen/pip');

  final ValueNotifier<bool> isInPip = ValueNotifier<bool>(false);
  bool? _supported;

  Future<dynamic> _handleCall(MethodCall call) async {
    if (call.method == 'onPipChanged') {
      final active = call.arguments == true;
      isInPip.value = active;
    }
  }

  Future<bool> isSupported() async {
    if (_supported != null) return _supported!;
    if (kIsWeb || !Platform.isAndroid) {
      _supported = false;
      return false;
    }
    try {
      final res = await _channel.invokeMethod<bool>('isSupported');
      _supported = res == true;
    } catch (_) {
      _supported = false;
    }
    return _supported!;
  }

  Future<void> setAutoEnter({
    required bool enabled,
    int width = 16,
    int height = 9,
  }) async {
    if (kIsWeb || !Platform.isAndroid) return;
    try {
      await _channel.invokeMethod<bool>('setAutoEnter', {
        'enabled': enabled,
        'width': width > 0 ? width : 16,
        'height': height > 0 ? height : 9,
      });
    } catch (_) {}
  }

  Future<bool> enterPip({int width = 16, int height = 9}) async {
    if (kIsWeb || !Platform.isAndroid) return false;
    try {
      final ok = await _channel.invokeMethod<bool>('enterPip', {
        'width': width > 0 ? width : 16,
        'height': height > 0 ? height : 9,
      });
      return ok == true;
    } catch (_) {
      return false;
    }
  }
}
