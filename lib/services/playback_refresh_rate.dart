import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// 一个可用的显示模式（同一分辨率下）
class DisplayModeOption {
  const DisplayModeOption({required this.modeId, required this.refreshRate});

  final int modeId;
  final double refreshRate;
}

/// 播放页刷新率策略：
/// 浏览界面保持最高刷新率；进入播放页后降到与视频帧率匹配的模式，退出播放页恢复最高刷新率。
class PlaybackRefreshRate {
  PlaybackRefreshRate._();

  static const MethodChannel _channel = MethodChannel('dongwen/display');

  /// 播放页持有计数（切集 / 页面替换时新旧页面可能短暂共存）
  static int _holders = 0;
  static double? _videoFps;
  static int _appliedModeId = 0;

  static bool get _supported => !kIsWeb && Platform.isAndroid;

  /// 播放时的目标刷新率：视频帧率已知时取帧率，否则 60Hz
  static const double fallbackFps = 60.0;

  /// 选出播放时应使用的显示模式。
  ///
  /// 规则：在不低于目标帧率（容差 0.5Hz，兼容 59.94）的模式中取刷新率最低的一个，
  /// 因此 24fps 会优先选 24Hz（若有），否则 48Hz，再否则 60Hz，不会选 90/120Hz；
  /// 若没有任何不低于目标的模式，则取可用的最高刷新率。
  static DisplayModeOption? choosePlaybackMode(
    List<DisplayModeOption> modes, {
    double? videoFps,
  }) {
    if (modes.isEmpty) return null;
    final target =
        (videoFps != null &&
            videoFps.isFinite &&
            videoFps >= 10 &&
            videoFps <= 240)
        ? videoFps
        : fallbackFps;
    final eligible = modes.where((m) => m.refreshRate >= target - 0.5).toList();
    if (eligible.isEmpty) {
      return modes.reduce((a, b) => b.refreshRate > a.refreshRate ? b : a);
    }
    return eligible.reduce((a, b) => b.refreshRate < a.refreshRate ? b : a);
  }

  /// 进入播放页
  static Future<void> enterPlayback() async {
    if (!_supported) return;
    _holders++;
    if (_holders > 1) return;
    _videoFps = null;
    _appliedModeId = 0;
    try {
      // 原生侧先回落到 60Hz，避免在拿到模式列表前继续停留在 120Hz
      await _channel.invokeMethod<dynamic>('enterPlayback');
      await _applyChoice();
    } catch (_) {}
  }

  /// 更新当前视频帧率（拿不到时传 null，按 60Hz 处理）
  static Future<void> updateVideoFps(double? fps) async {
    if (!_supported || _holders == 0) return;
    final normalized = (fps != null && fps.isFinite && fps > 0) ? fps : null;
    if (normalized == _videoFps) return;
    _videoFps = normalized;
    await _applyChoice();
  }

  /// 退出播放页
  static Future<void> exitPlayback() async {
    if (!_supported) return;
    if (_holders > 0) _holders--;
    if (_holders > 0) return;
    _videoFps = null;
    _appliedModeId = 0;
    try {
      await _channel.invokeMethod<dynamic>('exitPlayback');
    } catch (_) {}
  }

  static Future<void> _applyChoice() async {
    try {
      final info = await _channel.invokeMethod<dynamic>('getDisplayModes');
      if (info is! Map) return;
      final rawModes = info['modes'];
      if (rawModes is! List) return;
      final modes = <DisplayModeOption>[];
      for (final m in rawModes) {
        if (m is! Map) continue;
        final id = (m['modeId'] as num?)?.toInt();
        final rate = (m['refreshRate'] as num?)?.toDouble();
        if (id == null || rate == null) continue;
        modes.add(DisplayModeOption(modeId: id, refreshRate: rate));
      }
      final chosen = choosePlaybackMode(modes, videoFps: _videoFps);
      if (chosen == null || _holders == 0) return;
      if (chosen.modeId == _appliedModeId) return;
      _appliedModeId = chosen.modeId;
      await _channel.invokeMethod<dynamic>('setPlaybackMode', {
        'modeId': chosen.modeId,
      });
    } catch (_) {}
  }
}
