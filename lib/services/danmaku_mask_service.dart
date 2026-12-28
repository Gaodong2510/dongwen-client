import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../player/player_engine.dart';

/// 单帧端侧 AI 人物轮廓遮罩：
/// - [image]: 128×72 RGBA 图像（人物处 alpha=255，背景处 alpha=0）
/// - [matchesViewport]: 为 true 表示遮罩基于整屏视口截图生成；为 false 表示仅覆盖原始视频画幅
class DanmakuMaskFrame {
  const DanmakuMaskFrame({
    required this.image,
    required this.matchesViewport,
  });

  final ui.Image image;
  final bool matchesViewport;
}

/// 端侧 AI 弹幕防挡脸调度器（Android 离线 LiteRT + DeepLabV3）：
/// - 单飞节拍（~6.25 FPS / 160ms）：绝不堆积帧队列，关闭开关、暂停、缓冲或画中画时零额外开销
/// - 全三引擎自适应取帧：
///   - EXO：原生 Media3 `SurfaceView` + `PixelCopy`（零 Dart 拷贝）
///   - MDK：优先 `mdk.Player.snapshot(256, 144)`，若个别机型返回空自动无缝回退 Flutter 纹理截图
///   - MPV：Android Flutter `Texture` 低倍率 `RepaintBoundary.toImage`
/// - 双槽延迟释放旧 `ui.Image`，杜绝 Impeller/Skia 渲染线程读到已释放纹理
class DanmakuMaskService {
  static const MethodChannel _channel = MethodChannel('dongwen/danmaku_mask');
  static const Duration _interval = Duration(milliseconds: 160);

  final ValueNotifier<DanmakuMaskFrame?> maskFrame =
      ValueNotifier<DanmakuMaskFrame?>(null);

  bool _aiAvailable = !kIsWeb && Platform.isAndroid;
  bool _checkedSupport = false;
  bool _active = false;
  bool _inFlight = false;
  bool _disposed = false;
  int _generation = 0;
  int _mdkSnapshotConsecutiveFails = 0;

  DongwenPlayerEngine? _engine;
  GlobalKey? _videoBoundaryKey;
  Timer? _timer;
  ui.Image? _retiredImage;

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
      return false;
    }
    try {
      final ok = await _channel.invokeMethod<bool>('isAiSupported');
      _aiAvailable = ok == true;
    } catch (_) {
      _aiAvailable = false;
    }
    return _aiAvailable;
  }

  void sync({
    required bool active,
    required DongwenPlayerEngine? engine,
    required GlobalKey videoBoundaryKey,
  }) {
    if (_disposed) return;
    final engineChanged = _engine != engine;
    _engine = engine;
    _videoBoundaryKey = videoBoundaryKey;
    if (engineChanged) {
      _mdkSnapshotConsecutiveFails = 0;
    }

    final shouldRun =
        active && !kIsWeb && Platform.isAndroid && _aiAvailable && engine != null;

    if (!shouldRun) {
      _stopLoop(clearMask: !active);
      return;
    }

    if (!_active) {
      _active = true;
      _timer?.cancel();
      _timer = Timer.periodic(_interval, (_) => unawaited(_tick()));
      // 立即抢跑首帧，开启后 150ms 内即刻生效
      unawaited(_tick());
    }
  }

  void reset() {
    if (_disposed) return;
    _generation++;
    _mdkSnapshotConsecutiveFails = 0;
    _swapMask(null);
    if (!kIsWeb && Platform.isAndroid) {
      unawaited(_channel.invokeMethod<void>('reset').catchError((_) {}));
    }
  }

  void _stopLoop({required bool clearMask}) {
    _active = false;
    _timer?.cancel();
    _timer = null;
    if (clearMask) {
      _generation++;
      _swapMask(null);
    }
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

      if (eng.kind == EngineKind.exo) {
        final viewId = eng.exoPlatformViewId;
        if (viewId != null) {
          res = await _channel.invokeMapMethod<dynamic, dynamic>(
            'captureExoAndSegment',
            {'viewId': viewId, 'width': 256, 'height': 144},
          );
          matchesViewport = false;
        }
      } else {
        ({Uint8List rgba, int width, int height})? frame;
        if (eng.kind == EngineKind.mdk && _mdkSnapshotConsecutiveFails < 2) {
          frame = await eng.captureLowResFrame(width: 256, height: 144);
          if (frame != null) {
            _mdkSnapshotConsecutiveFails = 0;
            matchesViewport = false;
          } else {
            _mdkSnapshotConsecutiveFails++;
          }
        }
        if (frame == null) {
          frame = await _captureBoundaryRgba();
          matchesViewport = true;
        }
        if (frame != null && !_disposed && _active && gen == _generation) {
          res = await _channel.invokeMapMethod<dynamic, dynamic>(
            'segmentRgba',
            {
              'bytes': frame.rgba,
              'width': frame.width,
              'height': frame.height,
            },
          );
        }
      }

      if (_disposed || !_active || gen != _generation) return;
      if (res == null || res['hasPerson'] != true) {
        if (maskFrame.value != null) {
          _swapMask(null);
        }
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
    } catch (_) {
      // 忽略单帧抓取/解码瞬态异常，下一节拍自动重试
    } finally {
      _inFlight = false;
    }
  }

  Future<({Uint8List rgba, int width, int height})?> _captureBoundaryRgba() async {
    final key = _videoBoundaryKey;
    if (key == null) return null;
    final ctx = key.currentContext;
    if (ctx == null) return null;
    final ro = ctx.findRenderObject();
    if (ro is! RenderRepaintBoundary || !ro.attached || !ro.hasSize) {
      return null;
    }
    final w = ro.size.width;
    if (w <= 10 || ro.size.height <= 10) return null;
    final pixelRatio = (256.0 / w).clamp(0.05, 0.5);
    ui.Image? snapshot;
    try {
      snapshot = await ro.toImage(pixelRatio: pixelRatio);
      final byteData =
          await snapshot.toByteData(format: ui.ImageByteFormat.rawRgba);
      if (byteData == null) return null;
      return (
        rgba: byteData.buffer.asUint8List(),
        width: snapshot.width,
        height: snapshot.height,
      );
    } catch (_) {
      return null;
    } finally {
      snapshot?.dispose();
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
    // 延迟一个周期释放旧纹理，确保正在提交的合成帧绝不会引用已销毁的 ui.Image
    _retiredImage?.dispose();
    _retiredImage = prev?.image;
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _active = false;
    _generation++;
    _timer?.cancel();
    _timer = null;
    final cur = maskFrame.value?.image;
    final retired = _retiredImage;
    _retiredImage = null;
    maskFrame.value = null;
    maskFrame.dispose();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      cur?.dispose();
      retired?.dispose();
    });
    if (!kIsWeb && Platform.isAndroid) {
      unawaited(_channel.invokeMethod<void>('release').catchError((_) {}));
    }
  }
}
