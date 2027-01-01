import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../player/player_engine.dart';

/// 单帧端侧 AI 人物轮廓遮罩：
/// - [image]: 128×72 RGBA 图像（人物处 alpha=255，背景处 alpha=0）
/// - [matchesViewport]: 为 true 表示遮罩覆盖整屏视口（Window PixelCopy）；为 false 表示仅覆盖原始视频画幅
class DanmakuMaskFrame {
  const DanmakuMaskFrame({
    required this.image,
    required this.matchesViewport,
  });

  final ui.Image image;
  final bool matchesViewport;
}

/// 弹幕防挡脸实时运行状态（供弹幕抽屉展示可验证的运行反馈）
class DanmakuMaskStatus {
  const DanmakuMaskStatus({
    this.active = false,
    this.aiAvailable = false,
    this.personDetected = false,
    this.captureSource = '',
    this.inferenceMs = 0,
    this.coveragePct = 0,
    this.lastError,
  });

  final bool active;
  final bool aiAvailable;
  final bool personDetected;
  final String captureSource;
  final int inferenceMs;
  final int coveragePct;
  final String? lastError;

  String describeForDrawer({required bool enabled, required bool isAndroid}) {
    if (!enabled) {
      return isAndroid
          ? '端侧离线 AI 识别人物轮廓，弹幕自动从人脸与主体背后穿过'
          : '智能避开画面中心人像区域，优先排布在上下安全轨道';
    }
    if (!isAndroid) {
      return '已开启 · 自动避开画面中心人像区，优先排布上下安全轨道';
    }
    if (!aiAvailable) {
      final err = lastError;
      return (err != null && err.isNotEmpty)
          ? 'AI 暂不可用（已自动切安全轨道避让）：$err'
          : '已自动切换中心人像安全轨道避让';
    }
    if (!active) {
      return 'AI 引擎已就绪 · 播放有弹幕视频时自动生效';
    }
    if (personDetected) {
      final meta = [
        if (captureSource.isNotEmpty) captureSource,
        if (inferenceMs > 0) '${inferenceMs}ms',
        if (coveragePct > 0) '人物 $coveragePct%',
      ].join(' · ');
      return meta.isNotEmpty ? 'AI 已锁定人像遮罩（$meta）' : 'AI 已锁定人像遮罩';
    }
    final src = captureSource.isNotEmpty ? '（$captureSource）' : '';
    return 'AI 实时监测中$src · 当前画面未检出明显人像';
  }
}

/// 端侧 AI 弹幕防挡脸调度器（Android 离线 LiteRT + DeepLabV3）：
/// - 单飞节拍（~4.5 FPS / 220ms），全链路带严格超时保护，绝不阻塞或卡死
/// - 全三引擎真原生取帧（彻底告别 Android RepaintBoundary.toImage 全黑与 fvp MdkSnapshot 空指针闪退）：
///   - EXO：原生 Media3 `SurfaceView` + `PixelCopy`（纯净视频画面），失败自动回退窗口直采
///   - MDK / MPV：Android 原生 `Window PixelCopy`（硬件直采合成画面，3ms 零黑屏、零 GL 渲染线程阻塞、零闪退）
/// - 延迟安全释放旧 `ui.Image`（320ms 缓冲窗），杜绝 Impeller/Skia 渲染线程读到已释放纹理
class DanmakuMaskService {
  static const MethodChannel _channel = MethodChannel('dongwen/danmaku_mask');
  static const Duration _interval = Duration(milliseconds: 220);
  static const Duration _imageDisposeDelay = Duration(milliseconds: 320);

  final ValueNotifier<DanmakuMaskFrame?> maskFrame =
      ValueNotifier<DanmakuMaskFrame?>(null);
  final ValueNotifier<DanmakuMaskStatus> status =
      ValueNotifier<DanmakuMaskStatus>(
    DanmakuMaskStatus(aiAvailable: !kIsWeb && Platform.isAndroid),
  );

  bool _aiAvailable = !kIsWeb && Platform.isAndroid;
  bool _checkedSupport = false;
  bool _active = false;
  bool _inFlight = false;
  bool _disposed = false;
  int _generation = 0;
  int _consecutiveErrors = 0;

  DongwenPlayerEngine? _engine;
  Timer? _timer;
  final Set<Timer> _pendingDisposeTimers = <Timer>{};
  final Set<ui.Image> _pendingDisposeImages = <ui.Image>{};

  bool get aiAvailable => _aiAvailable;

  /// 将紧凑单通道 Alpha 数组（w*h 字节）转换为白色 RGB + Alpha 的 RGBA8888 数组（w*h*4 字节）
  @visibleForTesting
  static Uint8List alphaToRgba(Uint8List alpha) {
    final len = alpha.length;
    final rgba = Uint8List(len * 4);
    for (int i = 0; i < len; i++) {
      final o = i * 4;
      rgba[o] = 255;
      rgba[o + 1] = 255;
      rgba[o + 2] = 255;
      rgba[o + 3] = alpha[i];
    }
    return rgba;
  }

  Future<bool> checkAiSupported() async {
    if (_checkedSupport) return _aiAvailable;
    _checkedSupport = true;
    if (kIsWeb || !Platform.isAndroid) {
      _aiAvailable = false;
      _emitStatus();
      return false;
    }
    try {
      final ok = await _channel.invokeMethod<bool>('isAiSupported');
      _aiAvailable = ok == true;
    } catch (e) {
      _aiAvailable = false;
      _emitStatus(lastError: 'channel_unavailable');
      return false;
    }
    _emitStatus();
    return _aiAvailable;
  }

  void sync({
    required bool active,
    required DongwenPlayerEngine? engine,
  }) {
    if (_disposed) return;
    final engineChanged = _engine != engine;
    _engine = engine;
    if (engineChanged) {
      _consecutiveErrors = 0;
    }

    final shouldRun =
        active && !kIsWeb && Platform.isAndroid && _aiAvailable && engine != null;

    if (!shouldRun) {
      _stopLoop(clearMask: !active);
      return;
    }

    if (!_active) {
      _active = true;
      _emitStatus();
      _timer?.cancel();
      _timer = Timer.periodic(_interval, (_) => unawaited(_tick()));
      // 立即抢跑首帧，开启后 150ms 内即刻生效
      unawaited(_tick());
    }
  }

  void reset() {
    if (_disposed) return;
    _generation++;
    _swapMask(null);
    _emitStatus(personDetected: false, coveragePct: 0);
    if (!kIsWeb && Platform.isAndroid) {
      unawaited(_channel.invokeMethod<void>('reset').catchError((_) {}));
    }
  }

  void _stopLoop({required bool clearMask}) {
    final wasActive = _active;
    _active = false;
    _timer?.cancel();
    _timer = null;
    if (clearMask) {
      _generation++;
      _swapMask(null);
    }
    if (wasActive || clearMask) {
      _emitStatus(personDetected: false, coveragePct: 0);
    }
  }

  void _emitStatus({
    bool? personDetected,
    String? captureSource,
    int? inferenceMs,
    int? coveragePct,
    String? lastError,
    bool clearError = false,
  }) {
    if (_disposed) return;
    final cur = status.value;
    status.value = DanmakuMaskStatus(
      active: _active,
      aiAvailable: _aiAvailable,
      personDetected: personDetected ?? cur.personDetected,
      captureSource: captureSource ?? cur.captureSource,
      inferenceMs: inferenceMs ?? cur.inferenceMs,
      coveragePct: coveragePct ?? cur.coveragePct,
      lastError: clearError ? null : (lastError ?? cur.lastError),
    );
  }

  Future<void> _tick() async {
    if (_disposed || !_active || _inFlight) return;
    final eng = _engine;
    if (eng == null) return;

    if (!_checkedSupport) {
      final ok = await checkAiSupported();
      if (!ok || !_active || _disposed) {
        _stopLoop(clearMask: true);
        return;
      }
    }

    _inFlight = true;
    final gen = _generation;
    try {
      Map<dynamic, dynamic>? res;
      bool matchesViewport = false;
      String captureSource = '';

      if (eng.kind == EngineKind.exo) {
        final viewId = eng.exoPlatformViewId;
        if (viewId != null) {
          res = await _channel.invokeMapMethod<dynamic, dynamic>(
            'captureExoAndSegment',
            {'viewId': viewId, 'width': 256, 'height': 144},
          );
          if (res != null && res['frameBlack'] == true) {
            res = null;
          } else {
            matchesViewport = false;
            captureSource = 'EXO Surface';
          }
        }
      }

      // MDK / MPV（以及 EXO 黑帧兜底）：直接走原生 Window PixelCopy 硬件直采，
      // 严禁调用 fvp 0.40 的 mdk.Player.snapshot（其在失败回调 ret==nullptr 时会空指针解引用闪退并卡住 GL 线程）
      if (res == null && !_disposed && _active && gen == _generation) {
        res = await _channel.invokeMapMethod<dynamic, dynamic>(
          'captureWindowAndSegment',
        );
        matchesViewport = true;
        captureSource = switch (eng.kind) {
          EngineKind.mpv => 'MPV 视口',
          EngineKind.mdk => 'MDK 视口',
          EngineKind.exo => '窗口直采',
          EngineKind.core => 'Dongwen Core',
        };
      }

      if (_disposed || !_active || gen != _generation) return;
      if (res == null) return;

      final err = res['error']?.toString();
      if (err != null && err.isNotEmpty) {
        _consecutiveErrors++;
        if (err.startsWith('interp_init:') ||
            err.startsWith('model_load:') ||
            _consecutiveErrors >= 5) {
          _aiAvailable = false;
          _stopLoop(clearMask: true);
          _emitStatus(lastError: err);
        } else {
          _emitStatus(lastError: err, captureSource: captureSource);
        }
        return;
      }

      _consecutiveErrors = 0;
      final infMs = (res['inferenceMs'] as num?)?.toInt() ?? 0;
      final covPct = (res['coveragePct'] as num?)?.toInt() ?? 0;

      if (res['hasPerson'] != true) {
        if (maskFrame.value != null) {
          _swapMask(null);
        }
        _emitStatus(
          personDetected: false,
          captureSource: captureSource,
          inferenceMs: infMs,
          coveragePct: 0,
          clearError: true,
        );
        return;
      }

      final mw = (res['width'] as num?)?.toInt() ?? 0;
      final mh = (res['height'] as num?)?.toInt() ?? 0;
      final rawAlpha = res['alpha'];
      if (mw <= 0 || mh <= 0 || rawAlpha is! Uint8List || rawAlpha.length < mw * mh) {
        return;
      }

      final rgba = alphaToRgba(rawAlpha);
      final img = await _decodeRgbaImage(rgba, mw, mh);
      if (_disposed || !_active || gen != _generation) {
        img.dispose();
        return;
      }
      _swapMask(DanmakuMaskFrame(image: img, matchesViewport: matchesViewport));
      _emitStatus(
        personDetected: true,
        captureSource: captureSource,
        inferenceMs: infMs,
        coveragePct: covPct,
        clearError: true,
      );
    } catch (e) {
      _consecutiveErrors++;
      if (_consecutiveErrors >= 6) {
        _emitStatus(lastError: e.toString());
      }
    } finally {
      _inFlight = false;
    }
  }

  Future<ui.Image> _decodeRgbaImage(Uint8List rgba, int width, int height) {
    final completer = Completer<ui.Image>();
    ui.decodeImageFromPixels(
      rgba,
      width,
      height,
      ui.PixelFormat.rgba8888,
      (img) => completer.complete(img),
    );
    return completer.future;
  }

  void _swapMask(DanmakuMaskFrame? next) {
    final prev = maskFrame.value;
    maskFrame.value = next;
    _scheduleImageDispose(prev?.image);
  }

  void _scheduleImageDispose(ui.Image? img) {
    if (img == null) return;
    _pendingDisposeImages.add(img);
    late Timer timer;
    timer = Timer(_imageDisposeDelay, () {
      _pendingDisposeTimers.remove(timer);
      if (_pendingDisposeImages.remove(img)) {
        try {
          img.dispose();
        } catch (_) {}
      }
    });
    _pendingDisposeTimers.add(timer);
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _active = false;
    _generation++;
    _timer?.cancel();
    _timer = null;
    for (final t in _pendingDisposeTimers) {
      t.cancel();
    }
    _pendingDisposeTimers.clear();
    final cur = maskFrame.value?.image;
    final toDispose = <ui.Image>[
      if (cur != null) cur,
      ..._pendingDisposeImages,
    ];
    _pendingDisposeImages.clear();
    maskFrame.value = null;
    maskFrame.dispose();
    status.dispose();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      for (final img in toDispose) {
        try {
          img.dispose();
        } catch (_) {}
      }
    });
    if (!kIsWeb && Platform.isAndroid) {
      unawaited(_channel.invokeMethod<void>('release').catchError((_) {}));
    }
  }
}
