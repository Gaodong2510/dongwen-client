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
/// 浏览界面保持最高刷新率；进入播放页后切到与视频帧率匹配的模式（优先帧率整数倍，如 24/48，
/// 否则在 60/90/120 中选 120），退出播放页恢复最高刷新率。
class PlaybackRefreshRate {
  PlaybackRefreshRate._();

  static const MethodChannel _channel = MethodChannel('dongwen/display');

  /// 播放页持有计数（切集 / 页面替换时新旧页面可能短暂共存）
  static int _holders = 0;
  static double? _videoFps;
  static int _appliedModeId = 0;

  @visibleForTesting
  static bool? debugForceSupported;

  static bool get _supported =>
      debugForceSupported ?? (!kIsWeb && Platform.isAndroid);

  static bool get _displaySupported =>
      debugForceSupported ??
      (!kIsWeb && (Platform.isAndroid || Platform.isIOS));

  /// 计算竖向滑动手势调节后的归一化值（上滑增加、下滑减小，自动钳制在 [min, max]）
  static double computeGestureAdjustedValue({
    required double startValue,
    required double totalDragDy,
    required double activeHeight,
    double min = 0.0,
    double max = 1.0,
  }) {
    final safeHeight = activeHeight > 40.0 ? activeHeight : 200.0;
    final delta = -totalDragDy / safeHeight;
    return (startValue + delta).clamp(min, max);
  }

  /// 视频帧率未知时按 23.976fps（电影 / 原盘最常见帧率）处理，不按 60fps
  static const double fallbackFps = 23.976;

  /// 判定「刷新率是帧率整数倍」的相对误差：兼容 23.976↔24、47.95↔48、119.88↔120
  static const double multipleTolerance = 0.01;

  /// 选出播放时应使用的显示模式。
  ///
  /// 规则：
  /// 1. 优先选刷新率是视频帧率整数倍的模式（相对误差 1% 以内），有多个时取刷新率最低的，
  ///    例如 23.976fps：有 23.976/24 选它，否则 47.95/48，否则 119.88/120；
  /// 2. 没有整数倍模式时，选「刷新率 ÷ 帧率」最接近整数的模式，同样接近时取刷新率更高的；
  /// 3. 刷新率低于帧率的模式只在没有其它模式时才考虑。
  /// 因此在只有 60/90/120Hz 的屏幕上，23.976fps 选 120Hz（5 次刷新/帧），不选 60Hz（2.5 次）。
  static DisplayModeOption? choosePlaybackMode(
    List<DisplayModeOption> modes, {
    double? videoFps,
  }) {
    if (modes.isEmpty) return null;
    final fps =
        (videoFps != null &&
            videoFps.isFinite &&
            videoFps >= 10 &&
            videoFps <= 240)
        ? videoFps
        : fallbackFps;
    final usable = modes.where((m) => m.refreshRate >= fps * 0.99).toList();
    final pool = usable.isNotEmpty ? usable : modes;

    double ratioOf(DisplayModeOption m) => m.refreshRate / fps;
    bool isMultiple(DisplayModeOption m) {
      final ratio = ratioOf(m);
      final k = ratio.round();
      if (k < 1) return false;
      return (ratio - k).abs() <= k * multipleTolerance;
    }

    final multiples = pool.where(isMultiple).toList();
    if (multiples.isNotEmpty) {
      return multiples.reduce((a, b) => b.refreshRate < a.refreshRate ? b : a);
    }

    double distance(DisplayModeOption m) {
      final ratio = ratioOf(m);
      final k = ratio.round() < 1 ? 1 : ratio.round();
      return (ratio - k).abs();
    }

    DisplayModeOption best = pool.first;
    double bestDist = distance(best);
    for (final m in pool.skip(1)) {
      final d = distance(m);
      if (d < bestDist - 1e-6 ||
          ((d - bestDist).abs() <= 1e-6 && m.refreshRate > best.refreshRate)) {
        best = m;
        bestDist = d;
      }
    }
    return best;
  }

  /// 进入播放页
  static Future<void> enterPlayback() async {
    if (!_displaySupported) return;
    _holders++;
    if (_holders > 1) return;
    _videoFps = null;
    _appliedModeId = 0;
    try {
      // 原生侧开启屏幕常亮锁（Android 同时先回落 60Hz，iOS 同时激活 AVAudioSession.playback）
      await _channel.invokeMethod<dynamic>('enterPlayback');
      if (_supported) {
        await _applyChoice();
      }
    } catch (_) {}
  }

  /// 更新当前视频帧率（拿不到时传 null，按 23.976fps 处理）
  static Future<void> updateVideoFps(double? fps) async {
    if (!_supported || _holders == 0) return;
    final normalized = (fps != null && fps.isFinite && fps > 0) ? fps : null;
    if (normalized == _videoFps) return;
    _videoFps = normalized;
    await _applyChoice();
  }

  /// 从后台回到前台：仍在播放页时按当前帧率重新应用播放模式
  static Future<void> reapply() async {
    if (!_supported || _holders == 0) return;
    await _applyChoice();
  }

  /// 退出播放页（恢复最高刷新率、关闭 HDR 窗口模式与常亮锁、还原系统屏幕亮度）
  static Future<void> exitPlayback() async {
    if (!_displaySupported) return;
    if (_holders > 0) _holders--;
    if (_holders > 0) return;
    _videoFps = null;
    _appliedModeId = 0;
    try {
      await _channel.invokeMethod<dynamic>('exitPlayback');
    } catch (_) {}
  }

  /// 动态切换 Android 窗口 HDR 色彩模式（ActivityInfo.COLOR_MODE_HDR），
  /// 仅在 EXO 原生 SurfaceView 播放 HDR10 / HLG / 杜比视界时开启以解锁屏幕 HBM 峰值高亮，
  /// 播放 SDR 或切回 MDK / MPV 时关闭以避免压暗 SDR 图层。
  static Future<void> setHdrColorMode(bool enabled) async {
    if (!_supported) return;
    try {
      await _channel.invokeMethod<dynamic>('setHdrColorMode', {
        'enabled': enabled,
      });
    } catch (_) {}
  }

  /// 读取当前播放窗口或系统的归一化屏幕亮度（0.02 ~ 1.0）
  static Future<double?> getScreenBrightness() async {
    if (!_displaySupported) return null;
    try {
      final raw = await _channel.invokeMethod<dynamic>('getScreenBrightness');
      if (raw is num && raw.isFinite) {
        return raw.toDouble().clamp(0.01, 1.0);
      }
    } catch (_) {}
    return null;
  }

  /// 设置当前播放窗口亮度（0.01 ~ 1.0）；传 null 恢复跟随系统亮度
  static Future<void> setScreenBrightness(double? brightness) async {
    if (!_displaySupported) return;
    try {
      await _channel.invokeMethod<dynamic>('setScreenBrightness', {
        'brightness': brightness != null ? brightness.clamp(0.01, 1.0) : -1.0,
      });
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
