import 'dart:async';
import 'dart:io';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:dio/dio.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import '../models/media_models.dart';
import '../models/server_profile.dart';
import '../player/auto_next_watchdog.dart';
import '../player/player_engine.dart';
import '../providers/app_state.dart';
import '../services/danmaku_mask_service.dart';
import '../services/danmaku_service.dart';
import '../services/desktop_window_service.dart';
import '../services/pip_service.dart';
import '../services/playback_refresh_rate.dart';
import '../services/stream_proxy.dart';
import '../services/subtitle_helper.dart';
import '../theme/dongwen_theme.dart';
import '../widgets/danmaku_overlay.dart';
import '../widgets/line_switcher_sheet.dart';

enum _DrawerKind {
  none,
  audio,
  subtitle,
  episodes,
  titles,
  chapters,
  speed,
  video,
  danmaku,
}

enum _VerticalAdjustKind { none, brightness, volume }

class _PreparedPlayable {
  const _PreparedPlayable({
    required this.source,
    required this.playUrl,
    required this.playHeaders,
    required this.isLocal,
    this.info,
    this.proxySessionId,
  });

  final MediaSourceInfo source;
  final String playUrl;
  final Map<String, String> playHeaders;
  final bool isLocal;
  final PlaybackInfoResult? info;
  final String? proxySessionId;
}

/// 冬温影院级自研全屏播放器（Dongwen Core 3.0）：
/// - 100% 自研单内核架构：10-bit ST.2084 PQ / 16-bit scRGB 原片亮度直通 + 杜比视界 P5 (`IPTPQc2`) / P8 RPU 动态重塑
/// - 原生支持 Blu-ray / 4K UHD `.iso` 蓝光原盘（UDF 2.50 / ISO9660 + `BDMV/PLAYLIST/*.mpls` 标题与章节无缝播放）
/// - 完整支持：原生后台画中画（PiP）、切后台返回自动恢复零报错、默认简体中文字幕优先、
///   冬温 DeepSeek AI 双语字幕一键翻译、冬温官方/自定义弹幕渲染与手动搜源
class PlayerScreen extends StatefulWidget {
  const PlayerScreen({
    super.key,
    required this.appState,
    required this.item,
    this.initialMediaSourceId,
    this.playlist,
  });

  final AppState appState;
  final MediaItem item;
  final String? initialMediaSourceId;
  final List<MediaItem>? playlist;

  /// 判断长按触点是否落在中央安全播放区，避开手机窄边框握持误触、顶部状态栏/灵动岛、
  /// 底部 Home Indicator 手势条及展开态上下控制栏，避免 iOS / Android 误触发 2.0x 倍速。
  @visibleForTesting
  static bool isWithinLongPressSafeZone({
    required Offset localPosition,
    required Size viewportSize,
    required bool controlsVisible,
  }) {
    if (viewportSize.width <= 160 || viewportSize.height <= 200) {
      return true;
    }
    const sideMargin = 36.0;
    final topMargin = controlsVisible ? 88.0 : 56.0;
    final bottomMargin = controlsVisible ? 116.0 : 64.0;
    return localPosition.dx >= sideMargin &&
        localPosition.dx <= viewportSize.width - sideMargin &&
        localPosition.dy >= topMargin &&
        localPosition.dy <= viewportSize.height - bottomMargin;
  }

  @override
  State<PlayerScreen> createState() => _PlayerScreenState();
}

class _PlayerScreenState extends State<PlayerScreen> with WidgetsBindingObserver {
  DongwenPlayerEngine? _engine;
  late EngineKind _engineKind;
  bool _engineReady = false;
  bool _routeTransitionDone = false;

  late MediaItem _currentItem;
  PlaybackInfoResult? _playbackInfo;
  MediaSourceInfo? _activeSource;
  String? _activeProxySessionId;
  String? _prewarmedEpId;
  _PreparedPlayable? _prewarmedPlayable;
  bool _prewarmingNext = false;
  int _openGeneration = 0;
  int _completedGen = -1;
  final GlobalKey _videoViewKey = GlobalKey();

  bool _loading = true;
  String? _error;
  String? _toastMsg;
  Timer? _toastTimer;

  bool _playing = false;
  bool _buffering = true;
  Duration _position = Duration.zero;
  Duration _duration = Duration.zero;
  Duration _buffered = Duration.zero;
  double _volume = 60;
  bool _muted = false;
  Timer? _volumeSaveDebounce;
  bool _isFullscreen = false;
  double _rate = 1.0;
  bool _longPressBoost = false;
  final Set<int> _activePointers = <int>{};
  int? _longPressBoostPointer;
  DateTime _longPressGuardUntil = DateTime.now().add(
    const Duration(milliseconds: 900),
  );
  BoxFit _videoFit = BoxFit.contain;

  // 播放窗口亮度（Android 左半屏上下滑动 / 画质抽屉调节，退出自动恢复系统亮度）与音量手势（右半屏）
  double? _windowBrightness;
  bool _brightnessOverridden = false;
  bool _brightnessSendInFlight = false;
  double? _queuedBrightnessValue;
  bool _hasQueuedBrightnessReset = false;
  _VerticalAdjustKind _adjustKind = _VerticalAdjustKind.none;
  double _adjustStartValue = 0.5;
  double _adjustTotalDy = 0.0;
  bool _showAdjustHud = false;
  _VerticalAdjustKind _hudAdjustKind = _VerticalAdjustKind.none;
  Timer? _adjustHudTimer;

  bool _controlsVisible = true;
  Timer? _hideTimer;
  bool _screenLocked = false;
  bool _unlockBtnVisible = false;
  Timer? _unlockHideTimer;
  final FocusNode _unlockFocusNode = FocusNode();
  Timer? _progressTimer;
  Timer? _statsTimer;
  bool _draggingSlider = false;
  double _dragValueMs = 0;
  Duration? _pendingSeekTarget;
  DateTime? _seekLockUntil;
  bool _seekInFlight = false;
  Duration? _queuedSeekTarget;

  _DrawerKind _drawer = _DrawerKind.none;
  final List<StreamSubscription<dynamic>> _engineSubs = [];
  final FocusNode _focusNode = FocusNode();

  // 音轨 / 字幕 / 蓝光 ISO 原盘标题与章节
  List<EngineTrack> _audioTracks = const [];
  List<EngineTrack> _subtitleTracks = const [];
  List<EngineTitle> _discTitles = const [];
  List<EngineChapter> _chapters = const [];
  int _activeTitleIndex = 0;
  String _activeAudioId = '';
  String _activeSubtitleId = 'no';
  List<String> _subtitleLines = const [];
  EngineSubtitleBitmap? _subtitleBitmap;
  bool _userPickedSubtitle = false;
  int _autoSubAppliedGen = -1;

  // 冬温 AI 翻译字幕状态
  bool _aiSubTranslating = false;
  CancelToken? _aiSubCancel;
  String? _cachedAiSubPath;
  String? _activeExternalSubUrl;
  double _subtitleDelaySec = 0.0;

  // 遥测状态（高级解码 / 色调映射等极客配置统一归口至「我的 → 播放设置」）
  bool _showStats = false;
  EngineVideoInfo _videoInfo = const EngineVideoInfo();
  double _downloadBytesPerSec = 0;
  int? _startupMs;
  DateTime? _openStartedAt;
  bool _firstFrameRecorded = false;

  // 后台生命周期、横屏全屏、平滑退场与原生画中画（PiP）
  bool _isForeground = true;
  bool _wasPlayingBeforeBg = false;
  bool _pipSupported = false;
  bool _inPip = false;
  bool _isLandscape = true;
  bool _exiting = false;
  DateTime _lastPosUiAt = DateTime.fromMillisecondsSinceEpoch(0);
  DateTime _lastBufUiAt = DateTime.fromMillisecondsSinceEpoch(0);

  // 弹幕系统
  final DanmakuService _danmakuService = DanmakuService();
  final DanmakuMaskService _danmakuMaskService = DanmakuMaskService();
  List<DanmakuComment> _danmakuComments = const [];
  bool _danmakuLoading = false;
  String _danmakuMatchLabel = '';
  String _danmakuSourceName = '';
  late bool _danmakuEnabled;
  late bool _danmakuAntiFace;
  late double _danmakuOpacity;
  late double _danmakuFontSize;
  late double _danmakuArea;
  late double _danmakuSpeed;
  final TextEditingController _danmakuSearchCtrl = TextEditingController();
  bool _danmakuSearching = false;
  List<DanmakuSearchAnime> _danmakuSearchResults = const [];
  DanmakuSearchAnime? _selectedDanmakuAnime;
  List<DanmakuSearchEpisode> _danmakuSearchEpisodes = const [];

  @override
  void initState() {
    super.initState();
    _armLongPressGuard();
    WidgetsBinding.instance.addObserver(this);
    HardwareKeyboard.instance.addHandler(_onHardwareKeyEvent);
    PipService.instance.isInPip.addListener(_onPipChanged);

    _currentItem = widget.item;
    final settings = widget.appState.settings;
    _engineKind = EngineKind.resolve(settings.playerEngine);
    _volume = settings.resolveInitialVolume(
      isDesktop: DesktopWindowService.isDesktopPlatform,
    );
    _muted = settings.playerMuted;
    _showStats = settings.showPlaybackStats;
    _danmakuEnabled = settings.danmakuEnabled;
    _danmakuAntiFace = settings.danmakuAntiFace;
    _danmakuOpacity = settings.danmakuOpacity;
    _danmakuFontSize = settings.danmakuFontSize;
    _danmakuArea = settings.danmakuArea;
    _danmakuSpeed = settings.danmakuSpeed;
    _danmakuSearchCtrl.text =
        (_currentItem.seriesName != null && _currentItem.seriesName!.isNotEmpty)
            ? _currentItem.seriesName!
            : _currentItem.name;

    if (DesktopWindowService.supportsFullscreen) {
      unawaited(
        DesktopWindowService.isFullscreen().then((fs) {
          if (mounted) setState(() => _isFullscreen = fs);
        }),
      );
    }

    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    // 播放页降刷新率：三引擎共用，先回落 60Hz，拿到视频帧率后再匹配
    unawaited(PlaybackRefreshRate.enterPlayback());
    if (!kIsWeb && (Platform.isAndroid || Platform.isIOS)) {
      unawaited(
        PlaybackRefreshRate.getScreenBrightness().then((b) {
          if (mounted && b != null && !_brightnessOverridden) {
            setState(() => _windowBrightness = b);
          }
        }),
      );
    }
    _startProgressReporter();
    _startStatsTimer();
    _scheduleAutoHide();

    unawaited(
      PipService.instance.isSupported().then((ok) {
        if (mounted) setState(() => _pipSupported = ok);
      }),
    );
    unawaited(
      _danmakuMaskService.checkAiSupported().then((_) {
        if (mounted) _syncDanmakuMask();
      }),
    );

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final anim = ModalRoute.of(context)?.animation;
      if (anim == null || anim.isCompleted) {
        setState(() => _routeTransitionDone = true);
        _applyOrientation(landscape: true);
      } else {
        void onStatus(AnimationStatus status) {
          if (status == AnimationStatus.completed) {
            anim.removeStatusListener(onStatus);
            if (mounted) {
              setState(() => _routeTransitionDone = true);
              // 待 130ms 纯黑入场幕布完全盖住竖屏详情页后再切横屏，避免进场半屏旋转残影
              _applyOrientation(landscape: true);
            }
          }
        }

        anim.addStatusListener(onStatus);
      }
    });

    unawaited(_bootstrapAndOpen());
  }

  @override
  void dispose() {
    _openGeneration++;
    WidgetsBinding.instance.removeObserver(this);
    HardwareKeyboard.instance.removeHandler(_onHardwareKeyEvent);
    if (_volumeSaveDebounce?.isActive ?? false) {
      _volumeSaveDebounce?.cancel();
      _persistVolumeNow();
    } else {
      _volumeSaveDebounce?.cancel();
    }
    if (_isFullscreen) {
      _isFullscreen = false;
      unawaited(DesktopWindowService.setFullscreen(false));
    }
    // 退出播放页恢复界面最高刷新率
    unawaited(PlaybackRefreshRate.exitPlayback());
    PipService.instance.isInPip.removeListener(_onPipChanged);
    unawaited(PipService.instance.setAutoEnter(enabled: false));

    _aiSubCancel?.cancel();
    _hideTimer?.cancel();
    _progressTimer?.cancel();
    _statsTimer?.cancel();
    _toastTimer?.cancel();
    _adjustHudTimer?.cancel();
    _autoNextWatchTimer?.cancel();
    _reportStoppedSync();

    if (_activeProxySessionId != null) {
      StreamProxy.instance.closeSession(_activeProxySessionId!);
      _activeProxySessionId = null;
    }
    _clearPrewarmedNextEpisode();

    for (final s in _engineSubs) {
      s.cancel();
    }
    _engineSubs.clear();
    _unlockHideTimer?.cancel();
    _unlockFocusNode.dispose();
    _focusNode.dispose();
    _danmakuSearchCtrl.dispose();
    _danmakuMaskService.dispose();
    if (!kIsWeb && (Platform.isAndroid || Platform.isIOS)) {
      final view = WidgetsBinding.instance.platformDispatcher.views.firstOrNull;
      final shortestDp = view != null
          ? (view.physicalSize.shortestSide / view.devicePixelRatio)
          : 0.0;
      SystemChrome.setPreferredOrientations(
        (shortestDp > 0 && shortestDp < 600)
            ? const [DeviceOrientation.portraitUp]
            : DeviceOrientation.values,
      );
    }
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);

    final eng = _engine;
    _engine = null;
    if (eng != null) {
      unawaited(eng.dispose());
    }
    super.dispose();
  }

  void _armLongPressGuard([
    Duration duration = const Duration(milliseconds: 900),
  ]) {
    _longPressGuardUntil = DateTime.now().add(duration);
  }

  void _startLongPressBoost(LongPressStartDetails details, Size viewportSize) {
    if (_inPip ||
        _screenLocked ||
        _exiting ||
        !_engineReady ||
        _loading ||
        !_playing ||
        _error != null ||
        _drawer != _DrawerKind.none ||
        _draggingSlider ||
        _adjustKind != _VerticalAdjustKind.none ||
        _rate >= 2.0) {
      return;
    }
    if (DateTime.now().isBefore(_longPressGuardUntil)) return;
    // 必须存在且仅有 1 根真实按下的指针，彻底免疫 iOS 旋转/悬空事件误触发
    if (_activePointers.length != 1) return;
    if (!PlayerScreen.isWithinLongPressSafeZone(
      localPosition: details.localPosition,
      viewportSize: viewportSize,
      controlsVisible: _controlsVisible,
    )) {
      return;
    }
    _longPressBoostPointer = _activePointers.single;
    unawaited(_engine?.setRate(2.0));
    setState(() => _longPressBoost = true);
  }

  void _endLongPressBoost({bool restoreRate = true}) {
    _longPressBoostPointer = null;
    if (!_longPressBoost) return;
    if (restoreRate) {
      unawaited(_engine?.setRate(_rate));
    }
    if (mounted) {
      setState(() => _longPressBoost = false);
    } else {
      _longPressBoost = false;
    }
  }

  @override
  void didChangeMetrics() {
    super.didChangeMetrics();
    // 屏幕旋转 / 分屏尺寸变化时短暂冷却并清除悬空长按，杜绝 iOS 横竖屏过渡期卡死 2.0x
    _armLongPressGuard();
    if (_longPressBoost) {
      _activePointers.clear();
      _endLongPressBoost();
    }
  }

  void _applyOrientation({required bool landscape}) {
    if (kIsWeb || (!Platform.isAndroid && !Platform.isIOS)) return;
    _armLongPressGuard();
    _endLongPressBoost();
    _isLandscape = landscape;
    if (landscape) {
      SystemChrome.setPreferredOrientations(const [
        DeviceOrientation.landscapeLeft,
        DeviceOrientation.landscapeRight,
      ]);
    } else {
      SystemChrome.setPreferredOrientations(const [
        DeviceOrientation.portraitUp,
      ]);
    }
  }

  /// 优雅退场：
  /// 1. 先切纯黑全屏遮幕并等待 2 个完整 GPU 帧落盘，确保系统旋转快照绝不拍到视频画面与控件（根治半屏 HBO 残影）；
  /// 2. 触发横转竖，并在全屏纯黑态下等待系统 ~320ms 窗口旋转动画完全结束（黑叠黑 100% 无缝隐形，根治半屏斜黑块）；
  /// 3. 最后 pop 路由，由 PlayerPageRoute 在竖屏稳态下平滑淡出揭开详情页。
  Future<void> _exitPlayer() async {
    if (_exiting) return;
    _unlockHideTimer?.cancel();
    _activePointers.clear();
    _endLongPressBoost(restoreRate: false);
    setState(() {
      _exiting = true;
      _screenLocked = false;
      _unlockBtnVisible = false;
      _controlsVisible = false;
      _drawer = _DrawerKind.none;
    });
    _syncDanmakuMask();
    unawaited(_engine?.pause());
    if (_isFullscreen) {
      _isFullscreen = false;
      await DesktopWindowService.setFullscreen(false);
    }
    if (_activeProxySessionId != null) {
      StreamProxy.instance.closeSession(_activeProxySessionId!);
      _activeProxySessionId = null;
    }

    if (!kIsWeb && (Platform.isAndroid || Platform.isIOS)) {
      // 关键：等待两帧让纯黑遮幕真正提交到 GPU 合成器，避免 WindowManager 截到旧的播放帧
      await WidgetsBinding.instance.endOfFrame;
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted) return;

      final size = MediaQuery.sizeOf(context);
      final isPhone = size.shortestSide < 600;
      final wasLandscape = size.width > size.height;
      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
      if (isPhone) {
        await SystemChrome.setPreferredOrientations(const [
          DeviceOrientation.portraitUp,
        ]);
        if (wasLandscape) {
          final deadline =
              DateTime.now().add(const Duration(milliseconds: 420));
          while (mounted && DateTime.now().isBefore(deadline)) {
            await Future<void>.delayed(const Duration(milliseconds: 16));
            if (!mounted) return;
            final cur = MediaQuery.sizeOf(context);
            if (cur.height > cur.width) {
              break;
            }
          }
          // MagicOS / HyperOS / ColorOS 在尺寸翻转后仍有约 260ms 系统旋转叠加动画；
          // 保持全屏纯黑直至系统旋转层彻底消散（黑叠黑零接缝），随后再平滑淡出到竖屏详情页
          if (mounted) {
            await Future<void>.delayed(const Duration(milliseconds: 260));
          }
        }
      } else {
        await SystemChrome.setPreferredOrientations(DeviceOrientation.values);
      }
    }

    if (mounted) {
      Navigator.of(context).pop();
    }
  }

  /// 引擎读到的视频帧率（优先于服务端元数据）
  double? _engineVideoFps;

  /// 按视频帧率匹配播放刷新率：优先引擎读到的帧率，其次服务端元数据；
  /// 两边都拿不到时由策略按 23.976fps 处理
  void _syncPlaybackRefreshRate() {
    double? fps = _engineVideoFps;
    fps ??= _activeSource?.videoTracks
        .map((t) => t.frameRate)
        .whereType<double>()
        .firstOrNull;
    fps ??= _currentItem.mediaSources
        .expand((s) => s.videoTracks)
        .map((t) => t.frameRate)
        .whereType<double>()
        .firstOrNull;
    unawaited(PlaybackRefreshRate.updateVideoFps(fps));
  }

  void _onPipChanged() {
    final active = PipService.instance.isInPip.value;
    if (!mounted || active == _inPip) return;
    if (active) {
      _activePointers.clear();
      _endLongPressBoost();
    }
    setState(() {
      _inPip = active;
      if (active) {
        _controlsVisible = false;
        _drawer = _DrawerKind.none;
      }
    });
    if (active) {
      if (!kIsWeb && (Platform.isAndroid || Platform.isIOS)) {
        SystemChrome.setPreferredOrientations(DeviceOrientation.values);
      }
    } else {
      _applyOrientation(landscape: _isLandscape);
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    }
    _syncDanmakuMask();
  }

  void _syncPipAutoEnter() {
    if (!_pipSupported || kIsWeb || !Platform.isAndroid) return;
    final want = widget.appState.settings.autoPipOnBackground && _playing;
    unawaited(
      PipService.instance.setAutoEnter(
        enabled: want,
        width: _videoInfo.width > 0 ? _videoInfo.width : 16,
        height: _videoInfo.height > 0 ? _videoInfo.height : 9,
      ),
    );
  }

  void _syncDanmakuMask() {
    final active = _engineReady &&
        !_exiting &&
        _isForeground &&
        !_inPip &&
        _playing &&
        !_buffering &&
        _danmakuEnabled &&
        _danmakuAntiFace &&
        _danmakuComments.isNotEmpty;
    _danmakuMaskService.sync(
      active: active,
      engine: _engine,
    );
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached) {
      // iOS 控制中心 / 通知中心 / 切换应用 / 锁屏会中断触控，立即清空指针并结束 2.0x 倍速
      _activePointers.clear();
      _endLongPressBoost();
    }
    final eng = _engine;
    if (eng == null) return;
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      if (_isForeground) {
        _isForeground = false;
        _wasPlayingBeforeBg = _playing;
        _syncDanmakuMask();
        final pipActive = _inPip || PipService.instance.isInPip.value;
        unawaited(eng.onAppBackground(inPip: pipActive));
      }
    } else if (state == AppLifecycleState.resumed) {
      if (!_isForeground) {
        _isForeground = true;
        if (_error != null) {
          setState(() => _error = null);
        }
        unawaited(
          eng.onAppResume(
            resumePosition: _position,
            wasPlaying: _wasPlayingBeforeBg,
          ),
        );
        // 回到前台仍在播放页：重新应用播放刷新率策略
        unawaited(PlaybackRefreshRate.reapply());
        _syncPipAutoEnter();
        _syncDanmakuMask();
      }
    }
  }

  void _showToast(String msg, {Duration duration = const Duration(seconds: 3)}) {
    if (!mounted) return;
    _toastTimer?.cancel();
    setState(() => _toastMsg = msg);
    _toastTimer = Timer(duration, () {
      if (mounted) setState(() => _toastMsg = null);
    });
  }

  MediaSourceInfo? _findSourceInList(
    List<MediaSourceInfo> sources,
    String? preferredId,
  ) {
    if (sources.isEmpty) return null;
    if (preferredId != null && preferredId.isNotEmpty) {
      for (final s in sources) {
        if (s.id == preferredId) return s;
      }
    }
    return sources.first;
  }

  Future<void> _mountEngine(
    EngineKind kind, {
    required MediaSourceInfo? initialSource,
  }) async {
    for (final s in _engineSubs) {
      await s.cancel();
    }
    _engineSubs.clear();
    final old = _engine;
    _engine = null;
    if (mounted) {
      _longPressBoostPointer = null;
      setState(() {
        _engineReady = false;
        _longPressBoost = false;
        _engineKind = kind;
        _engineVideoFps = null;
        _audioTracks = const [];
        _subtitleTracks = const [];
        _discTitles = const [];
        _chapters = const [];
        _activeTitleIndex = 0;
        _subtitleLines = const [];
        _subtitleBitmap = null;
        _activeAudioId = '';
        _activeSubtitleId = 'no';
      });
    }
    if (old != null) {
      await old.dispose();
    }
    if (!mounted) return;

    final eng = DongwenPlayerEngine.create(kind);
    _engine = eng;

    _engineSubs.addAll([
      eng.playingStream.listen((v) {
        if (mounted) {
          if (!v && _longPressBoost) {
            _endLongPressBoost();
          }
          setState(() => _playing = v);
          _syncPipAutoEnter();
          _syncDanmakuMask();
        }
      }),
      eng.bufferingStream.listen((v) {
        if (mounted) {
          setState(() => _buffering = v);
          _syncDanmakuMask();
        }
      }),
      eng.positionStream.listen((d) {
        if (mounted && !_draggingSlider) {
          if (_pendingSeekTarget != null && _seekLockUntil != null) {
            final diffMs = (d - _pendingSeekTarget!).inMilliseconds.abs();
            // 仅当引擎跳离旧位置靠近目标（允许 8s 关键帧 GOP 误差）或锁超时才释放；
            // 注意 MDK 寻址中会提前吐出精确 targetMs，此时继续等待直到 _seekInFlight 结束再解除防回弹锁
            if (DateTime.now().isBefore(_seekLockUntil!) &&
                (diffMs > 8000 || _seekInFlight)) {
              if (diffMs > 8000) return;
              // 寻址中且引擎已回报目标位置：保留显示目标位但不提前解锁
              _position = d;
              return;
            }
            _pendingSeekTarget = null;
            _seekLockUntil = null;
          }
          if (!_firstFrameRecorded &&
              d > Duration.zero &&
              _openStartedAt != null) {
            _firstFrameRecorded = true;
            _startupMs =
                DateTime.now().difference(_openStartedAt!).inMilliseconds;
          }
          _position = d;
          _maybePrewarmNextEpisode(d);
          // 隐藏 HUD、参数浮窗且无活跃弹幕时零 setState 重建，彻底释放 120Hz 主线程
          final needUi = _controlsVisible ||
              _showStats ||
              (_danmakuEnabled && _danmakuComments.isNotEmpty);
          if (needUi) {
            final now = DateTime.now();
            if (now.difference(_lastPosUiAt).inMilliseconds >= 250) {
              _lastPosUiAt = now;
              setState(() {});
            }
          }
        }
      }),
      eng.durationStream.listen((d) {
        if (mounted && d > Duration.zero) setState(() => _duration = d);
      }),
      eng.bufferedStream.listen((d) {
        if (mounted) {
          final merged = _mergeProxyBuffered(d);
          _buffered = merged;
          final now = DateTime.now();
          if (_controlsVisible &&
              now.difference(_lastBufUiAt).inMilliseconds >= 400) {
            _lastBufUiAt = now;
            setState(() {});
          }
        }
      }),
      eng.audioTracksStream.listen((list) {
        if (mounted) setState(() => _audioTracks = list);
      }),
      eng.subtitleTracksStream.listen((list) {
        if (mounted) {
          setState(() => _subtitleTracks = list);
          unawaited(_tryAutoSelectSubtitle(_openGeneration));
        }
      }),
      eng.titlesStream.listen((list) {
        if (mounted) setState(() => _discTitles = list);
      }),
      eng.chaptersStream.listen((list) {
        if (mounted) setState(() => _chapters = list);
      }),
      eng.activeTitleIndexStream.listen((idx) {
        if (mounted) setState(() => _activeTitleIndex = idx);
      }),
      eng.activeAudioIdStream.listen((id) {
        if (mounted) setState(() => _activeAudioId = id);
      }),
      eng.activeSubtitleIdStream.listen((id) {
        if (mounted) setState(() => _activeSubtitleId = id);
      }),
      eng.subtitleLinesStream.listen((lines) {
        if (mounted) setState(() => _subtitleLines = lines);
      }),
      eng.subtitleBitmapStream.listen((bmp) {
        if (mounted) setState(() => _subtitleBitmap = bmp);
      }),
      eng.videoInfoStream.listen((vi) {
        if (mounted) {
          if (!_firstFrameRecorded && vi.width > 0 && _openStartedAt != null) {
            _firstFrameRecorded = true;
            _startupMs =
                DateTime.now().difference(_openStartedAt!).inMilliseconds;
          }
          setState(() => _videoInfo = vi);
          final fr = vi.frameRate;
          if (fr != null && fr.isFinite && fr > 0 && fr != _engineVideoFps) {
            _engineVideoFps = fr;
            _syncPlaybackRefreshRate();
          }
          _syncPipAutoEnter();
        }
      }),
      eng.warningStream.listen((msg) {
        if (mounted && _isForeground && !_inPip) {
          _showToast('提示：$msg');
        }
      }),
      eng.fatalErrorStream.listen((err) {
        if (mounted && _isForeground && err.isNotEmpty) {
          setState(() => _error = err);
        }
      }),
      eng.completedStream.listen((_) {
        if (mounted) _onPlaybackCompleted();
      }),
      eng.surfaceChangedStream.listen((_) {
        if (mounted) {
          setState(() {
            // iOS / macOS 的 media_kit_hdr (UiKitView / AppKitView) 需在 initialize 期间
            // 先把 HdrVideo 挂上树才能触发 onViewCreated 完成 attach，避免 5 秒超时回退非 HDR。
            _engineReady = true;
          });
        }
      }),
    ]);

    await eng.initialize(
      settings: widget.appState.settings,
      initialSource: initialSource,
      title: _currentItem.displayTitle,
    );
    if (!mounted) return;
    setState(() => _engineReady = true);
    _danmakuMaskService.reset();
    _syncDanmakuMask();
  }

  static String? _cachedTempDirPath;

  Future<String?> _resolveTempCacheDir() async {
    if (_cachedTempDirPath != null) return _cachedTempDirPath;
    if (kIsWeb) return null;
    try {
      final dir = await getTemporaryDirectory();
      _cachedTempDirPath = dir.path;
      return _cachedTempDirPath;
    } catch (_) {
      return null;
    }
  }

  int get _proxyDiskCacheMb {
    if (!kIsWeb && Platform.isIOS) {
      // iOS 4GB 内存机型采用轻量 128MB 临时盘缓存，兼顾 4K 流畅与 Jetsam 内存安全
      return (widget.appState.settings.bufferSizeMb * 2).clamp(96, 128);
    }
    return (widget.appState.settings.bufferSizeMb * 2).clamp(256, 512);
  }

  bool _isLocalFileUrl(String url) {
    final s = url.trim();
    return s.startsWith('/') ||
        s.startsWith('file://') ||
        RegExp(r'^[a-zA-Z]:[\\/]').hasMatch(s);
  }

  bool get _isOfflinePlayback =>
      _activeSource != null && _isLocalFileUrl(_activeSource!.streamUrl);

  int? _estimateByteForPosition(
    Duration? pos, {
    MediaSourceInfo? source,
    bool allowZero = false,
  }) {
    if (pos == null) return null;
    if (pos.inSeconds <= 10) return allowZero ? 0 : null;
    final src = source ?? _activeSource;
    final sizeBytes = src?.sizeBytes;
    if (sizeBytes == null || sizeBytes <= 4 * 1024 * 1024) return null;
    final totalDurMs = _duration.inMilliseconds > 0
        ? _duration.inMilliseconds
        : (_currentItem.runtime.inMilliseconds > 0
            ? _currentItem.runtime.inMilliseconds
            : ((src?.runtimeTicks ?? 0) ~/ 10000));
    if (totalDurMs <= 0) return null;
    final ratio = (pos.inMilliseconds / totalDurMs).clamp(0.0, 0.98);
    return (sizeBytes * ratio).round();
  }

  void _clearPrewarmedNextEpisode({String? exceptSessionId}) {
    final prev = _prewarmedPlayable;
    _prewarmedPlayable = null;
    _prewarmedEpId = null;
    if (prev?.proxySessionId != null &&
        prev!.proxySessionId != exceptSessionId) {
      StreamProxy.instance.closeSession(prev.proxySessionId!);
    }
  }

  MediaItem? _findNextEpisode() {
    final eps = widget.playlist;
    if (eps == null || eps.length <= 1) return null;
    final next = resolveNextEpisodeIndex(
      currentId: _currentItem.id,
      episodes: [
        for (final e in eps)
          (id: e.id, season: e.seasonNumber, episode: e.episodeNumber),
      ],
    );
    if (next == null || next < 0 || next >= eps.length) return null;
    return eps[next];
  }

  /// 当前集接近片尾（剩余 <= 45s 或已播 >= 90%）时，提前预热下一集的 PlaybackInfo 与 StreamProxy 首块/尾索引，
  /// 让自动连播切集直接命中本地 127.0.0.1 缓存，彻底消除冷启动缓冲。
  void _maybePrewarmNextEpisode(Duration pos) {
    if (_exiting || _prewarmingNext || _duration <= Duration.zero) return;
    final nextEp = _findNextEpisode();
    if (nextEp == null || _prewarmedEpId == nextEp.id) return;
    final remainingSec = (_duration - pos).inSeconds;
    final durSec = _duration.inSeconds;
    final nearEnd =
        remainingSec <= 45 || (durSec >= 60 && pos.inSeconds * 10 >= durSec * 9);
    if (!nearEnd) return;

    _prewarmingNext = true;
    final gen = _openGeneration;
    unawaited(() async {
      try {
        MediaSourceInfo? source = _findSourceInList(nextEp.mediaSources, null);
        PlaybackInfoResult? info;
        if (source == null || source.streamUrl.isEmpty) {
          final adapter = widget.appState.adapter;
          if (adapter == null) return;
          info = await adapter.getPlaybackInfo(nextEp.id);
          if (!mounted || _exiting || gen != _openGeneration) return;
          source = _findSourceInList(info.sources, null);
        }
        if (source == null || source.streamUrl.isEmpty) return;
        final isLocal = _isLocalFileUrl(source.streamUrl);
        final isIso = DongwenPlayerEngine.isIsoSource(
          container: source.container,
          urlOrPath: source.streamUrl,
        );
        String playUrl = source.streamUrl;
        Map<String, String> playHeaders = isLocal ? const {} : source.headers;
        String? proxySessionId;
        final nextStartAt = nextEp.playbackPosition.inSeconds > 10
            ? nextEp.playbackPosition
            : null;
        if (!isLocal &&
            !isIso &&
            !kIsWeb &&
            widget.appState.settings.fastStartProxy) {
          final estStartByte = _estimateByteForPosition(
            nextStartAt,
            source: source,
          );
          final cacheRoot = await _resolveTempCacheDir();
          final handle = await StreamProxy.instance.openSession(
            upstreamUrl: source.streamUrl,
            headers: source.headers,
            container: source.container,
            knownSizeBytes: source.sizeBytes,
            estimatedStartByte: estStartByte,
            cacheDirPath: cacheRoot,
            diskCacheMb: _proxyDiskCacheMb,
          );
          if (!mounted || _exiting || gen != _openGeneration) {
            StreamProxy.instance.closeSession(handle.id);
            return;
          }
          proxySessionId = handle.id;
          playUrl = handle.localUrl;
          playHeaders = const {};
        }
        _clearPrewarmedNextEpisode(exceptSessionId: proxySessionId);
        _prewarmedEpId = nextEp.id;
        _prewarmedPlayable = _PreparedPlayable(
          source: source,
          playUrl: playUrl,
          playHeaders: playHeaders,
          isLocal: isLocal,
          info: info,
          proxySessionId: proxySessionId,
        );
      } catch (_) {
        // 预热失败静默回退到切集时常规加载
      } finally {
        _prewarmingNext = false;
      }
    }());
  }

  Future<_PreparedPlayable?> _prepareSourceAndProxy({
    required int gen,
    String? mediaSourceId,
    Duration? startAt,
    required bool allowCachedSource,
  }) async {
    MediaSourceInfo? source;
    PlaybackInfoResult? info;

    if (allowCachedSource) {
      final cached = _findSourceInList(
        _currentItem.mediaSources,
        mediaSourceId,
      );
      if (cached != null && cached.streamUrl.isNotEmpty) {
        source = cached;
      }
    }

    if (source == null) {
      final adapter = widget.appState.adapter;
      if (adapter == null) {
        throw Exception('未连接到媒体服务器');
      }
      info = await adapter.getPlaybackInfo(
        _currentItem.id,
        mediaSourceId: mediaSourceId,
      );
      if (!mounted || gen != _openGeneration) return null;
      source = _findSourceInList(info.sources, mediaSourceId);
    }

    if (source == null || source.streamUrl.isEmpty) {
      throw Exception('未获取到可播放的媒体流地址');
    }
    // 蓝光 / 4K UHD ISO 原盘镜像由 Dongwen Core 自研 UDF 2.50 / MPLS 引擎通过 64KB 随机块缓存直读，
    // 自动绕过顺序长流 StreamProxy，实现 80GB 远端原盘秒级定位起播！
    final isIso = DongwenPlayerEngine.isIsoSource(
      container: source.container,
      urlOrPath: source.streamUrl,
    );

    final isLocal = _isLocalFileUrl(source.streamUrl);
    String playUrl = source.streamUrl;
    Map<String, String> playHeaders = isLocal ? const {} : source.headers;
    String? proxySessionId;

    if (!isLocal &&
        !isIso &&
        !kIsWeb &&
        widget.appState.settings.fastStartProxy) {
      try {
        final estStartByte = _estimateByteForPosition(startAt, source: source);
        final cacheRoot = await _resolveTempCacheDir();
        final handle = await StreamProxy.instance.openSession(
          upstreamUrl: source.streamUrl,
          headers: source.headers,
          container: source.container,
          knownSizeBytes: source.sizeBytes,
          estimatedStartByte: estStartByte,
          cacheDirPath: cacheRoot,
          diskCacheMb: _proxyDiskCacheMb,
        );
        if (!mounted || gen != _openGeneration) {
          StreamProxy.instance.closeSession(handle.id);
          return null;
        }
        proxySessionId = handle.id;
        playUrl = handle.localUrl;
        playHeaders = const {};
      } catch (_) {}
    }

    return _PreparedPlayable(
      source: source,
      playUrl: playUrl,
      playHeaders: playHeaders,
      isLocal: isLocal,
      info: info,
      proxySessionId: proxySessionId,
    );
  }

  Future<void> _finishOpenPrepared(
    _PreparedPlayable prepared, {
    required int gen,
    Duration? startAt,
  }) async {
    final eng = _engine;
    if (eng == null || !mounted || gen != _openGeneration) {
      if (prepared.proxySessionId != null) {
        StreamProxy.instance.closeSession(prepared.proxySessionId!);
      }
      return;
    }

    if (_activeProxySessionId != null &&
        _activeProxySessionId != prepared.proxySessionId) {
      StreamProxy.instance.closeSession(_activeProxySessionId!);
    }
    _activeProxySessionId = prepared.proxySessionId;

    setState(() {
      if (prepared.info != null) _playbackInfo = prepared.info;
      _activeSource = prepared.source;
      _loading = false;
    });
    _syncPlaybackRefreshRate();

    // 起播前先预置记忆音量（含静音态），杜绝 Windows/Linux 启动瞬间 100% 爆音
    await eng.setVolume(_effectiveVolume);
    await eng.open(
      url: prepared.playUrl,
      headers: prepared.playHeaders,
      source: prepared.source,
      startAt: startAt,
      play: true,
    );
    if (!mounted || gen != _openGeneration) return;
    if ((_rate - 1.0).abs() > 0.001) {
      unawaited(eng.setRate(_rate));
    }
    unawaited(eng.setVolume(_effectiveVolume));

    if (prepared.isLocal) {
      _showToast('离线缓存播放中');
    } else if (startAt != null && startAt.inSeconds > 10) {
      _showToast('已为您续播至 ${_fmt(startAt)}');
    }

    if (prepared.isLocal) return;
    final adapter = widget.appState.adapter;
    if (adapter == null) return;

    final openedSource = prepared.source;
    unawaited(() async {
      try {
        final resolvedInfo = prepared.info ??
            await adapter.getPlaybackInfo(
              _currentItem.id,
              mediaSourceId: openedSource.id,
            );
        if (!mounted || gen != _openGeneration) return;
        final matched =
            _findSourceInList(resolvedInfo.sources, openedSource.id) ??
                openedSource;
        setState(() {
          _playbackInfo = resolvedInfo;
          if (matched.subtitleTracks.length >=
              openedSource.subtitleTracks.length) {
            _activeSource = matched;
          }
        });
        _syncPlaybackRefreshRate();
        unawaited(_tryAutoSelectSubtitle(gen));
        await adapter.reportPlaybackStart(
          itemId: _currentItem.id,
          mediaSourceId: matched.id,
          playSessionId: resolvedInfo.playSessionId,
          position: startAt ?? Duration.zero,
        );
      } catch (_) {}
    }());
  }

  /// 首屏起播并行化：引擎初始化 与 PlaybackInfo/StreamProxy 预热并发执行，消除串行等待
  Future<void> _bootstrapAndOpen() async {
    final initialSource = _findSourceInList(
      _currentItem.mediaSources,
      widget.initialMediaSourceId,
    );
    final startAt = _currentItem.playbackPosition.inSeconds > 10
        ? _currentItem.playbackPosition
        : null;
    final gen = ++_openGeneration;

    _aiSubCancel?.cancel();
    setState(() {
      _loading = true;
      _error = null;
      _startupMs = null;
      _firstFrameRecorded = false;
      _openStartedAt = DateTime.now();
      _userPickedSubtitle = false;
      _autoSubAppliedGen = -1;
      _aiSubTranslating = false;
      _cachedAiSubPath = null;
      _activeExternalSubUrl = null;
      _subtitleDelaySec = 0.0;
      _subtitleLines = const [];
      _subtitleBitmap = null;
      _pendingSeekTarget = null;
      _seekLockUntil = null;
      _queuedSeekTarget = null;
    });
    unawaited(_engine?.setSubtitleDelay(0.0));

    unawaited(_loadDanmakuForCurrentItem(gen));

    try {
      final mountFut = _mountEngine(_engineKind, initialSource: initialSource);
      final prepFut = _prepareSourceAndProxy(
        gen: gen,
        mediaSourceId: widget.initialMediaSourceId,
        startAt: startAt,
        allowCachedSource: true,
      );
      final results = await Future.wait<dynamic>([mountFut, prepFut]);
      if (!mounted || gen != _openGeneration) {
        final p = results[1] as _PreparedPlayable?;
        if (p?.proxySessionId != null) {
          StreamProxy.instance.closeSession(p!.proxySessionId!);
        }
        return;
      }
      final prepared = results[1] as _PreparedPlayable?;
      if (prepared == null) return;
      await _finishOpenPrepared(prepared, gen: gen, startAt: startAt);
    } catch (e) {
      if (mounted && gen == _openGeneration) {
        setState(() {
          _error = e.toString().replaceFirst('Exception: ', '');
          _loading = false;
        });
      }
    }
  }

  Future<void> _selectIsoTitle(EngineTitle targetTitle) async {
    if (targetTitle.index == _activeTitleIndex) {
      setState(() => _drawer = _DrawerKind.none);
      _scheduleAutoHide();
      return;
    }
    setState(() {
      _drawer = _DrawerKind.none;
      _activeTitleIndex = targetTitle.index;
      _position = Duration.zero;
      _buffered = Duration.zero;
      _pendingSeekTarget = null;
      _seekLockUntil = null;
      _queuedSeekTarget = null;
      _userPickedSubtitle = false;
      _autoSubAppliedGen = -1;
    });
    _scheduleAutoHide();
    await _engine?.selectTitle(targetTitle.index);
    _showToast('已切换至 ${targetTitle.displayLabel}');
  }

  int _resolveCurrentChapterIndex() {
    if (_chapters.isEmpty) return -1;
    final posUs = _position.inMicroseconds;
    int active = 0;
    for (var i = 0; i < _chapters.length; i++) {
      if (posUs + 250000 >= _chapters[i].start.inMicroseconds) {
        active = i;
      } else {
        break;
      }
    }
    return active;
  }

  Future<void> _openCurrentItem({
    String? mediaSourceId,
    Duration? startAt,
    bool allowCachedSource = false,
  }) async {
    final eng = _engine;
    if (eng == null) return;
    // 新片源：清掉上一片源的引擎帧率，等引擎重新回报
    _engineVideoFps = null;
    final gen = ++_openGeneration;

    _aiSubCancel?.cancel();
    setState(() {
      _loading = true;
      _error = null;
      _startupMs = null;
      _firstFrameRecorded = false;
      _openStartedAt = DateTime.now();
      _userPickedSubtitle = false;
      _autoSubAppliedGen = -1;
      _aiSubTranslating = false;
      _cachedAiSubPath = null;
      _activeExternalSubUrl = null;
      _subtitleDelaySec = 0.0;
      _subtitleLines = const [];
      _subtitleBitmap = null;
      _pendingSeekTarget = null;
      _seekLockUntil = null;
      _queuedSeekTarget = null;
    });
    unawaited(_engine?.setSubtitleDelay(0.0));

    // 并行拉取弹幕，完全不阻塞起播
    unawaited(_loadDanmakuForCurrentItem(gen));

    try {
      _PreparedPlayable? prepared;
      if (mediaSourceId == null &&
          _prewarmedEpId == _currentItem.id &&
          _prewarmedPlayable != null) {
        prepared = _prewarmedPlayable;
        _prewarmedPlayable = null;
        _prewarmedEpId = null;
      } else {
        _clearPrewarmedNextEpisode();
        prepared = await _prepareSourceAndProxy(
          gen: gen,
          mediaSourceId: mediaSourceId,
          startAt: startAt,
          allowCachedSource: allowCachedSource,
        );
      }
      if (prepared == null) return;
      await _finishOpenPrepared(prepared, gen: gen, startAt: startAt);
    } catch (e) {
      if (mounted && gen == _openGeneration) {
        setState(() {
          _error = e.toString().replaceFirst('Exception: ', '');
          _loading = false;
        });
      }
    }
  }

  /// 默认简体中文字幕智能优选（优先内封 0ms 直出；仅真实外置文件才后台先下到本地再加载，彻底杜绝服务端 503 拖死播放！）
  Future<void> _tryAutoSelectSubtitle(int gen) async {
    if (!mounted ||
        gen != _openGeneration ||
        _userPickedSubtitle ||
        _autoSubAppliedGen == gen) {
      return;
    }
    final pref = widget.appState.settings.subtitlePref;
    if (pref == 'off') {
      _autoSubAppliedGen = gen;
      await _engine?.selectSubtitle(null);
      return;
    }

    // 1. 优先从播放器已解析出的 MKV 内封字幕中选择（0ms 零网络请求，永不卡顿、永不 503）
    final embeddedCandidates = <SubtitleCandidate>[];
    for (final t in _subtitleTracks) {
      embeddedCandidates.add(
        SubtitleCandidate(
          id: 'emb:${t.id}',
          title: t.title,
          language: t.language,
          codec: t.codec,
          isExternal: false,
        ),
      );
    }
    final bestEmbedded =
        SubtitleHelper.pickPreferredSubtitle(embeddedCandidates, pref: pref);
    if (bestEmbedded != null) {
      _autoSubAppliedGen = gen;
      final rawId = bestEmbedded.id.substring(4);
      final match = _subtitleTracks.where((t) => t.id == rawId).firstOrNull;
      if (match != null && _activeSubtitleId != match.id) {
        await _engine?.selectSubtitle(match);
      }
      return;
    }

    // 如果片源本身带有内封字幕但内核尚未回报轨道列表，先等待内核轨道事件，绝不提前误拉外挂接口
    final hasEmbeddedInSource = (_activeSource?.subtitleTracks ?? const [])
        .any((s) => !s.isExternal && !SubtitleHelper.isAiTrack(s));
    if (hasEmbeddedInSource && _subtitleTracks.isEmpty) {
      return;
    }

    // 2. 仅当存在「真实外置字幕文件」（isExternal == true 且非 AI）时，先由 Dart 异步落盘本地再交给引擎
    final realExternal = (_activeSource?.subtitleTracks ?? const <MediaTrack>[])
        .where((s) =>
            s.isExternal &&
            s.deliveryUrl != null &&
            s.deliveryUrl!.isNotEmpty &&
            !SubtitleHelper.isAiTrack(s))
        .toList();
    if (realExternal.isEmpty) return;

    final extCandidates = realExternal
        .map(
          (ext) => SubtitleCandidate(
            id: 'ext:${ext.index}',
            title: ext.title,
            language: ext.language,
            codec: ext.codec,
            isExternal: true,
            deliveryUrl: ext.deliveryUrl,
          ),
        )
        .toList();
    final bestExt =
        SubtitleHelper.pickPreferredSubtitle(extCandidates, pref: pref);
    if (bestExt == null || bestExt.deliveryUrl == null) return;

    _autoSubAppliedGen = gen;
    final headers = _activeSource?.headers ??
        widget.appState.adapter?.imageHeaders ??
        const <String, String>{};
    final localFile = await AiSubtitleService.instance.fetchExternalSubtitleSafe(
      deliveryUrl: bestExt.deliveryUrl!,
      headers: headers,
    );
    if (!mounted || gen != _openGeneration || _userPickedSubtitle || localFile == null) {
      return;
    }
    await _engine?.loadExternalSubtitle(
      uriOrPath: localFile.path,
      title: bestExt.title.isNotEmpty ? bestExt.title : '简体中文',
      language: bestExt.language.isNotEmpty ? bestExt.language : 'zh',
    );
    if (mounted) {
      setState(() => _activeExternalSubUrl = bestExt.deliveryUrl);
    }
  }

  Future<void> _loadManualExternalSubtitle(MediaTrack ext) async {
    final url = ext.deliveryUrl;
    if (url == null || url.isEmpty) return;
    _showToast('正在加载外挂字幕…', duration: const Duration(seconds: 2));
    final headers = _activeSource?.headers ??
        widget.appState.adapter?.imageHeaders ??
        const <String, String>{};
    final localFile = await AiSubtitleService.instance.fetchExternalSubtitleSafe(
      deliveryUrl: url,
      headers: headers,
    );
    if (!mounted) return;
    if (localFile == null) {
      _showToast('外挂字幕暂不可用，已保持当前播放');
      return;
    }
    await _engine?.loadExternalSubtitle(
      uriOrPath: localFile.path,
      title: ext.title,
      language: ext.language,
    );
    if (mounted) {
      setState(() => _activeExternalSubUrl = ext.deliveryUrl);
    }
    _showToast('已切换外挂字幕');
  }

  /// 一键触发冬温服务端 DeepSeek AI 双语字幕翻译并缓存加载到当前内核
  Future<void> _triggerAiSubtitle(MediaTrack aiTrack) async {
    final url = aiTrack.deliveryUrl;
    if (url == null || url.isEmpty) return;
    _aiSubCancel?.cancel();
    final cancel = CancelToken();
    _aiSubCancel = cancel;

    setState(() {
      _drawer = _DrawerKind.none;
      _aiSubTranslating = true;
      _userPickedSubtitle = true;
    });
    _scheduleAutoHide();

    try {
      final headers = _activeSource?.headers ??
          widget.appState.adapter?.imageHeaders ??
          const <String, String>{};
      final file = await AiSubtitleService.instance.fetchAndCache(
        deliveryUrl: url,
        headers: headers,
        cancelToken: cancel,
      );
      if (!mounted || cancel.isCancelled) return;
      _cachedAiSubPath = file.path;
      await _engine?.loadExternalSubtitle(
        uriOrPath: file.path,
        title: 'AI 双语字幕',
        language: 'zh',
      );
      if (mounted) {
        setState(() {
          _aiSubTranslating = false;
          _activeExternalSubUrl = null;
        });
        _showToast('✨ AI 双语字幕已就绪');
      }
    } catch (e) {
      if (!mounted || cancel.isCancelled) return;
      setState(() => _aiSubTranslating = false);
      final msg = e.toString().replaceFirst('Exception: ', '');
      _showToast('AI 字幕翻译失败：$msg', duration: const Duration(seconds: 4));
    }
  }

  Future<void> _loadDanmakuForCurrentItem(
    int gen, {
    int? manualEpisodeId,
    String? manualLabel,
  }) async {
    if (!mounted) return;
    setState(() {
      _danmakuLoading = true;
      if (manualEpisodeId == null) {
        _danmakuComments = const [];
        _danmakuMatchLabel = '';
      }
    });
    try {
      final res = await _danmakuService.loadForItem(
        profile: widget.appState.activeProfile,
        item: _currentItem,
        customApiBase: widget.appState.settings.danmakuCustomApi,
        manualEpisodeId: manualEpisodeId,
      );
      if (!mounted || gen != _openGeneration) return;
      setState(() {
        _danmakuComments = res.comments;
        _danmakuMatchLabel = manualLabel ?? res.matchLabel;
        _danmakuSourceName = res.sourceName;
        _danmakuLoading = false;
      });
      _syncDanmakuMask();
      if (manualEpisodeId != null) {
        _showToast('已切换弹幕（${res.comments.length} 条）');
      }
    } catch (_) {
      if (!mounted || gen != _openGeneration) return;
      setState(() => _danmakuLoading = false);
    }
  }

  Future<void> _searchDanmaku() async {
    final kw = _danmakuSearchCtrl.text.trim();
    if (kw.isEmpty) return;
    setState(() {
      _danmakuSearching = true;
      _selectedDanmakuAnime = null;
      _danmakuSearchEpisodes = const [];
    });
    try {
      final res = await _danmakuService.search(
        profile: widget.appState.activeProfile,
        keyword: kw,
        customApiBase: widget.appState.settings.danmakuCustomApi,
      );
      if (!mounted) return;
      setState(() {
        _danmakuSearchResults = res;
        _danmakuSearching = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _danmakuSearching = false);
    }
  }

  Future<void> _pickDanmakuAnime(DanmakuSearchAnime anime) async {
    setState(() {
      _selectedDanmakuAnime = anime;
      _danmakuSearchEpisodes = anime.episodes;
    });
    if (anime.episodes.isEmpty) {
      setState(() => _danmakuSearching = true);
      try {
        final eps = await _danmakuService.getEpisodes(
          profile: widget.appState.activeProfile,
          animeId: anime.animeId,
          customApiBase: widget.appState.settings.danmakuCustomApi,
        );
        if (!mounted) return;
        setState(() {
          _danmakuSearchEpisodes = eps;
          _danmakuSearching = false;
        });
      } catch (_) {
        if (!mounted) return;
        setState(() => _danmakuSearching = false);
      }
    }
  }

  void _startProgressReporter() {
    _progressTimer = Timer.periodic(const Duration(seconds: 10), (_) {
      if (_isOfflinePlayback) return;
      final adapter = widget.appState.adapter;
      final info = _playbackInfo;
      final src = _activeSource;
      if (adapter == null || info == null || src == null) return;
      if (_position <= Duration.zero) return;
      adapter.reportPlaybackProgress(
        itemId: _currentItem.id,
        mediaSourceId: src.id,
        playSessionId: info.playSessionId,
        position: _position,
        duration: _duration,
        isPaused: !_playing,
      );
    });
  }

  Duration _mergeProxyBuffered(Duration engineBuffered) {
    if (_isOfflinePlayback) return engineBuffered;
    final sid = _activeProxySessionId;
    final totalDurMs = _duration.inMilliseconds;
    final fileSize = _activeSource?.sizeBytes ?? 0;
    if (sid == null || sid.isEmpty || totalDurMs <= 0 || fileSize <= 0) {
      return engineBuffered;
    }
    final aheadBytes = StreamProxy.instance.cachedAheadBytesForSession(sid);
    if (aheadBytes <= 0) return engineBuffered;
    final avgBytesPerMs = fileSize / totalDurMs;
    if (avgBytesPerMs <= 0) return engineBuffered;
    final aheadMs = (aheadBytes / avgBytesPerMs).round();
    final basePosMs = _position.inMilliseconds;
    final proxyEndMs = (basePosMs + aheadMs).clamp(0, totalDurMs);
    return proxyEndMs > engineBuffered.inMilliseconds
        ? Duration(milliseconds: proxyEndMs)
        : engineBuffered;
  }

  void _startStatsTimer() {
    _statsTimer = Timer.periodic(const Duration(milliseconds: 500), (_) {
      if (!mounted) return;
      final speed =
          _isOfflinePlayback ? 0.0 : StreamProxy.instance.currentBytesPerSec;
      final mergedBuf = _mergeProxyBuffered(_buffered);
      final bufChanged =
          (mergedBuf.inMilliseconds - _buffered.inMilliseconds).abs() >= 1000;
      final visible =
          _controlsVisible || _showStats || _loading || _buffering;
      if (visible &&
          ((speed - _downloadBytesPerSec).abs() > 1024 ||
              bufChanged ||
              _showStats)) {
        setState(() {
          _downloadBytesPerSec = speed;
          _buffered = mergedBuf;
        });
      } else {
        _downloadBytesPerSec = speed;
        _buffered = mergedBuf;
      }
    });
  }

  void _reportStoppedSync({bool completed = false}) {
    if (_isOfflinePlayback) return;
    final adapter = widget.appState.adapter;
    final info = _playbackInfo;
    final src = _activeSource;
    if (adapter == null || info == null || src == null) return;
    adapter.reportPlaybackStopped(
      itemId: _currentItem.id,
      mediaSourceId: src.id,
      playSessionId: info.playSessionId,
      position: completed && _duration > Duration.zero ? _duration : _position,
      duration: _duration,
    );
  }

  void _onPlaybackCompleted() {
    if (!mounted || _exiting || _completedGen == _openGeneration) return;
    _completedGen = _openGeneration;
    _reportStoppedSync(completed: true);
    final eps = widget.playlist;
    if (eps != null && eps.length > 1) {
      final nextEp = _findNextEpisode();
      if (nextEp != null && nextEp.id != _currentItem.id) {
        _showToast('播放结束，正在连播下一集：${nextEp.displayTitle}');
        unawaited(_switchEpisode(nextEp, fromAutoNext: true));
        return;
      }
    }
    setState(() {
      _playing = false;
      _buffering = false;
      if (!_inPip) _controlsVisible = true;
    });
    _showToast('播放已完成');
  }

  void _scheduleAutoHide() {
    _hideTimer?.cancel();
    if (_drawer != _DrawerKind.none) return;
    _hideTimer = Timer(const Duration(seconds: 4), () {
      if (mounted && _playing && _drawer == _DrawerKind.none) {
        setState(() => _controlsVisible = false);
      }
    });
  }

  void _revealControls() {
    if (_inPip || _screenLocked) return;
    if (!_controlsVisible) {
      setState(() => _controlsVisible = true);
    }
    _scheduleAutoHide();
  }

  void _lockScreen() {
    _hideTimer?.cancel();
    _activePointers.clear();
    _endLongPressBoost();
    setState(() {
      _screenLocked = true;
      _controlsVisible = false;
      _drawer = _DrawerKind.none;
      _draggingSlider = false;
      _longPressBoost = false;
      _unlockBtnVisible = true;
    });
    _scheduleUnlockBtnHide();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _screenLocked) {
        _unlockFocusNode.requestFocus();
      }
    });
  }

  void _unlockScreen() {
    _unlockHideTimer?.cancel();
    setState(() {
      _screenLocked = false;
      _unlockBtnVisible = false;
      _controlsVisible = true;
    });
    _scheduleAutoHide();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !_screenLocked) {
        _focusNode.requestFocus();
      }
    });
  }

  void _revealUnlockButton() {
    if (_inPip || !_screenLocked) return;
    if (!_unlockBtnVisible) {
      setState(() => _unlockBtnVisible = true);
    }
    _scheduleUnlockBtnHide();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _screenLocked && _unlockBtnVisible) {
        _unlockFocusNode.requestFocus();
      }
    });
  }

  void _scheduleUnlockBtnHide() {
    _unlockHideTimer?.cancel();
    _unlockHideTimer = Timer(const Duration(seconds: 4), () {
      if (mounted && _screenLocked) {
        setState(() => _unlockBtnVisible = false);
      }
    });
  }

  /// 零回弹乐观跳转 + 单飞最新覆盖队列 + 代理主动切流预热：
  /// 连续点按 ±10s 自动叠加（如连点 3 次精准进 30s），拖拽松手后滑块绝不倒退跳回旧位置
  void _requestSeek(Duration target) {
    final maxMs =
        _duration.inMilliseconds > 0 ? _duration.inMilliseconds : (1 << 30);
    final clamped = Duration(
      milliseconds: target.inMilliseconds.clamp(0, maxMs),
    );
    setState(() {
      _draggingSlider = false;
      _position = clamped;
      _buffered = clamped;
      _pendingSeekTarget = clamped;
      _seekLockUntil = DateTime.now().add(const Duration(milliseconds: 5000));
    });
    _danmakuMaskService.reset();
    final sid = _activeProxySessionId;
    if (sid != null && sid.isNotEmpty) {
      StreamProxy.instance.prepareForSeek(
        sid,
        estimatedTargetByte: _estimateByteForPosition(clamped, allowZero: true),
      );
    }
    _queuedSeekTarget = clamped;
    unawaited(_pumpSeekQueue());
  }

  Future<void> _pumpSeekQueue() async {
    if (_seekInFlight) return;
    _seekInFlight = true;
    try {
      while (mounted && _queuedSeekTarget != null) {
        final next = _queuedSeekTarget!;
        _queuedSeekTarget = null;
        try {
          await _engine?.seek(next).timeout(const Duration(seconds: 15));
        } catch (_) {}
      }
    } finally {
      _seekInFlight = false;
    }
  }

  void _seekBy(Duration delta) {
    final base = _queuedSeekTarget ?? _pendingSeekTarget ?? _position;
    _requestSeek(base + delta);
    _revealControls();
  }

  Future<void> _switchEpisode(
    MediaItem nextEp, {
    bool fromAutoNext = false,
  }) async {
    _autoNextWatchTimer?.cancel();
    if (!fromAutoNext) {
      _reportStoppedSync();
    }
    if (fromAutoNext) {
      _autoNextWatchdog.resetForNewAutoNext();
    }
    // 切集时先把显示进度归零（或归到续播点），避免新一集尚未回报进度时
    // 仍沿用上一集的进度，导致起播看门狗误判为“已推进”。
    _position = nextEp.playbackPosition.inSeconds > 10
        ? nextEp.playbackPosition
        : Duration.zero;
    setState(() {
      _currentItem = nextEp;
      _drawer = _DrawerKind.none;
      _danmakuSearchCtrl.text =
          (nextEp.seriesName != null && nextEp.seriesName!.isNotEmpty)
              ? nextEp.seriesName!
              : nextEp.name;
    });
    _danmakuMaskService.reset();
    final startAt = nextEp.playbackPosition.inSeconds > 10
        ? nextEp.playbackPosition
        : null;
    await _openCurrentItem(
      startAt: startAt,
      allowCachedSource: true,
    );
    if (fromAutoNext && mounted && !_exiting) {
      _armAutoNextWatchdog(nextEp.id, startAt ?? Duration.zero);
    }
  }

  final AutoNextStartWatchdog _autoNextWatchdog = AutoNextStartWatchdog();
  Timer? _autoNextWatchTimer;

  /// 自动连播打开下一集后，观察进度是否真正推进；若在窗口内几乎不动且界面认为在播放，
  /// 重建 MDK 播放器并从原起点重新打开该集。每次自动连播最多恢复一次，避免循环重载。
  void _armAutoNextWatchdog(String epId, Duration startPos) {
    _autoNextWatchTimer?.cancel();
    final gen = _openGeneration;
    final startedAt = DateTime.now();
    var maxPos = _position > startPos ? _position : startPos;
    _autoNextWatchTimer =
        Timer.periodic(const Duration(milliseconds: 500), (timer) {
      if (!mounted || _exiting || gen != _openGeneration || _currentItem.id != epId) {
        timer.cancel();
        return;
      }
      if (_position > maxPos) maxPos = _position;
      final advanced = maxPos - startPos;
      if (advanced >= _autoNextWatchdog.minAdvance) {
        timer.cancel();
        return;
      }
      if (DateTime.now().difference(startedAt) < _autoNextWatchdog.window) {
        return;
      }
      timer.cancel();
      final stalled = _autoNextWatchdog.isStalled(
        startPos: startPos,
        maxPos: maxPos,
        playing: _playing,
        userPaused: !_playing,
      );
      if (!stalled || !_autoNextWatchdog.canRecover || _loading) return;
      _autoNextWatchdog.markRecovery();
      unawaited(_recoverAutoNextStall(epId, gen, startPos));
    });
  }

  Future<void> _recoverAutoNextStall(
    String epId,
    int gen,
    Duration startPos,
  ) async {
    if (!mounted || _exiting || gen != _openGeneration || _currentItem.id != epId) {
      return;
    }
    debugPrint('[auto-next] 下一集起播后进度未推进，重建 Dongwen Core 会话恢复');
    await _mountEngine(EngineKind.core, initialSource: _activeSource);
    if (!mounted || _exiting || _currentItem.id != epId) return;
    await _openCurrentItem(
      startAt: startPos > Duration.zero ? startPos : null,
      allowCachedSource: true,
    );
    // 恢复后不再重新布防：maxRecoveries=1，防止反复重载
  }

  double get _effectiveVolume => _muted ? 0.0 : _volume.clamp(0.0, 100.0);

  void _persistVolumeNow() {
    unawaited(
      widget.appState.updateSettings(
        widget.appState.settings.copyWith(
          playerVolume: _volume.clamp(0.0, 100.0),
          playerMuted: _muted,
        ),
      ),
    );
  }

  void _scheduleVolumePersist({bool immediate = false}) {
    _volumeSaveDebounce?.cancel();
    if (immediate) {
      _persistVolumeNow();
      return;
    }
    _volumeSaveDebounce = Timer(const Duration(milliseconds: 250), () {
      _persistVolumeNow();
    });
  }

  void _setVolumeAndPersist(
    double nextVol, {
    bool? muted,
    bool showHud = true,
    bool immediateSave = false,
  }) {
    final clamped = nextVol.clamp(0.0, 100.0);
    final nextMuted = muted ?? (clamped > 0.0 ? false : _muted);
    setState(() {
      _volume = clamped;
      _muted = nextMuted;
    });
    unawaited(_engine?.setVolume(_effectiveVolume));
    if (showHud) {
      _triggerAdjustHud(_VerticalAdjustKind.volume);
    }
    _scheduleVolumePersist(immediate: immediateSave);
  }

  void _toggleMute() {
    final nextMuted = !_muted;
    double nextVol = _volume;
    if (!nextMuted && nextVol < 1.0) {
      nextVol = 60.0;
    }
    _setVolumeAndPersist(
      nextVol,
      muted: nextMuted,
      showHud: true,
      immediateSave: true,
    );
  }

  Future<void> _setFullscreen(bool enabled) async {
    if (!DesktopWindowService.supportsFullscreen) return;
    final actual = await DesktopWindowService.setFullscreen(enabled);
    if (!mounted) return;
    if (_isFullscreen != actual) {
      setState(() => _isFullscreen = actual);
    }
    _showToast(
      actual ? '已进入全屏（按 Esc 或 F 退出）' : '已退出全屏',
      duration: const Duration(milliseconds: 1800),
    );
    _revealControls();
  }

  Future<void> _toggleFullscreen() => _setFullscreen(!_isFullscreen);

  void _stepPlaybackRate(int direction) {
    const speeds = [0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0];
    int idx = speeds.indexWhere((s) => (s - _rate).abs() < 0.01);
    if (idx < 0) idx = 2;
    final nextIdx = (idx + direction).clamp(0, speeds.length - 1);
    final next = speeds[nextIdx];
    if ((next - _rate).abs() < 0.01) return;
    _longPressBoostPointer = null;
    setState(() {
      _rate = next;
      _longPressBoost = false;
    });
    unawaited(_engine?.setRate(next));
    _showToast('播放倍速 ${next}x', duration: const Duration(milliseconds: 1400));
  }

  MediaItem? _findAdjacentEpisode(int delta) {
    final eps = widget.playlist;
    if (eps == null || eps.length <= 1) return null;
    final idx = eps.indexWhere((e) => e.id == _currentItem.id);
    if (idx < 0) return null;
    final target = idx + delta;
    if (target < 0 || target >= eps.length) return null;
    return eps[target];
  }

  bool _isTextInputFocused() {
    final focusWidget = FocusManager.instance.primaryFocus?.context?.widget;
    return focusWidget is EditableText;
  }

  /// 全局硬件键盘监听：即使点击 HUD 按钮或开关抽屉导致 FocusNode 失焦，
  /// Windows / Linux / macOS 快捷键（空格、左右快进退、上下音量、M 静音、F/F11 全屏、Esc、[] 倍速）依然 100% 灵敏生效。
  bool _onHardwareKeyEvent(KeyEvent event) {
    if (!mounted || _exiting || _inPip) return false;
    final route = ModalRoute.of(context);
    if (route != null && !route.isCurrent) return false;

    final isDown = event is KeyDownEvent;
    final isRepeat = event is KeyRepeatEvent;
    if (!isDown && !isRepeat) return false;

    final key = event.logicalKey;

    // 锁屏态：仅允许唤出与触发解锁按钮
    if (_screenLocked) {
      if (!isDown) return true;
      if ((key == LogicalKeyboardKey.select ||
              key == LogicalKeyboardKey.enter ||
              key == LogicalKeyboardKey.numpadEnter) &&
          _unlockBtnVisible) {
        _unlockScreen();
        return true;
      }
      _revealUnlockButton();
      return true;
    }

    // 弹幕搜索框等文本输入框正在输入时放行所有常规字符，仅保留 Esc 退出输入/关闭抽屉
    if (_isTextInputFocused()) {
      if (isDown && key == LogicalKeyboardKey.escape) {
        FocusManager.instance.primaryFocus?.unfocus();
        if (_drawer != _DrawerKind.none) {
          setState(() => _drawer = _DrawerKind.none);
          _scheduleAutoHide();
        }
        return true;
      }
      return false;
    }

    // 抽屉打开时，仅拦截 Esc 关闭抽屉，其余方向键交由抽屉列表导航
    if (_drawer != _DrawerKind.none) {
      if (isDown && key == LogicalKeyboardKey.escape) {
        setState(() => _drawer = _DrawerKind.none);
        _scheduleAutoHide();
        return true;
      }
      return false;
    }

    if (isDown && key == LogicalKeyboardKey.space) {
      _engine?.playOrPause();
      _revealControls();
      return true;
    }

    if (key == LogicalKeyboardKey.arrowRight) {
      final step = HardwareKeyboard.instance.isShiftPressed ? 30 : 10;
      _seekBy(Duration(seconds: step));
      return true;
    }
    if (key == LogicalKeyboardKey.arrowLeft) {
      final step = HardwareKeyboard.instance.isShiftPressed ? -30 : -10;
      _seekBy(Duration(seconds: step));
      return true;
    }
    if (key == LogicalKeyboardKey.arrowUp) {
      _setVolumeAndPersist(_volume + 5, muted: false);
      return true;
    }
    if (key == LogicalKeyboardKey.arrowDown) {
      _setVolumeAndPersist(_volume - 5, muted: false);
      return true;
    }
    if (isDown && key == LogicalKeyboardKey.keyM) {
      _toggleMute();
      return true;
    }
    if (isDown &&
        (key == LogicalKeyboardKey.keyF ||
            key == LogicalKeyboardKey.f11 ||
            ((key == LogicalKeyboardKey.enter ||
                    key == LogicalKeyboardKey.numpadEnter) &&
                HardwareKeyboard.instance.isAltPressed))) {
      if (DesktopWindowService.supportsFullscreen) {
        unawaited(_toggleFullscreen());
        return true;
      }
    }
    if (isDown && key == LogicalKeyboardKey.bracketLeft) {
      _stepPlaybackRate(-1);
      return true;
    }
    if (isDown && key == LogicalKeyboardKey.bracketRight) {
      _stepPlaybackRate(1);
      return true;
    }
    if (isDown &&
        (key == LogicalKeyboardKey.pageDown || key == LogicalKeyboardKey.keyN)) {
      final nextEp = _findAdjacentEpisode(1);
      if (nextEp != null) {
        unawaited(_switchEpisode(nextEp));
        return true;
      }
    }
    if (isDown &&
        (key == LogicalKeyboardKey.pageUp || key == LogicalKeyboardKey.keyP)) {
      final prevEp = _findAdjacentEpisode(-1);
      if (prevEp != null) {
        unawaited(_switchEpisode(prevEp));
        return true;
      }
    }
    if (isDown && key == LogicalKeyboardKey.escape) {
      if (_isFullscreen) {
        unawaited(_setFullscreen(false));
      } else {
        unawaited(_exitPlayer());
      }
      return true;
    }
    return false;
  }

  void _applyWindowBrightness(double? value) {
    if (value == null) {
      _hasQueuedBrightnessReset = true;
      _queuedBrightnessValue = null;
    } else {
      _hasQueuedBrightnessReset = false;
      _queuedBrightnessValue = value.clamp(0.01, 1.0);
    }
    if (_brightnessSendInFlight) return;
    _brightnessSendInFlight = true;
    unawaited(() async {
      try {
        while (mounted &&
            (_queuedBrightnessValue != null || _hasQueuedBrightnessReset)) {
          final isReset = _hasQueuedBrightnessReset;
          final v = _queuedBrightnessValue;
          _hasQueuedBrightnessReset = false;
          _queuedBrightnessValue = null;
          await PlaybackRefreshRate.setScreenBrightness(isReset ? null : v);
        }
      } finally {
        _brightnessSendInFlight = false;
      }
    }());
  }

  void _triggerAdjustHud(
    _VerticalAdjustKind kind, {
    Duration hold = const Duration(milliseconds: 900),
  }) {
    _adjustHudTimer?.cancel();
    setState(() {
      _hudAdjustKind = kind;
      _showAdjustHud = true;
    });
    _adjustHudTimer = Timer(hold, () {
      if (mounted && _adjustKind == _VerticalAdjustKind.none) {
        setState(() => _showAdjustHud = false);
      }
    });
  }

  void _handleVerticalDragStart(DragStartDetails details, Size viewSize) {
    if (_longPressBoost) _endLongPressBoost();
    if (_inPip ||
        _screenLocked ||
        _drawer != _DrawerKind.none ||
        _error != null ||
        _draggingSlider) {
      _adjustKind = _VerticalAdjustKind.none;
      return;
    }
    final local = details.localPosition;
    // 避开顶部通知栏下拉区、底部手势导航条与进度条操控区、以及左右系统返回边缘
    if (local.dy < 42 ||
        local.dy > viewSize.height - 64 ||
        local.dx < 24 ||
        local.dx > viewSize.width - 24) {
      _adjustKind = _VerticalAdjustKind.none;
      return;
    }
    final isLeftHalf = local.dx < viewSize.width * 0.5;
    if (isLeftHalf) {
      if (kIsWeb || (!Platform.isAndroid && !Platform.isIOS)) {
        _adjustKind = _VerticalAdjustKind.none;
        return;
      }
      _adjustKind = _VerticalAdjustKind.brightness;
      _adjustStartValue = (_windowBrightness ?? 0.5).clamp(0.01, 1.0);
    } else {
      _adjustKind = _VerticalAdjustKind.volume;
      _adjustStartValue = (_volume / 100.0).clamp(0.0, 1.0);
    }
    _adjustTotalDy = 0.0;
    _adjustHudTimer?.cancel();
  }

  void _handleVerticalDragUpdate(DragUpdateDetails details, Size viewSize) {
    if (_adjustKind == _VerticalAdjustKind.none) return;
    _adjustTotalDy += details.delta.dy;
    final activeHeight = (viewSize.height * 0.68).clamp(160.0, 520.0);
    if (_adjustKind == _VerticalAdjustKind.brightness) {
      final next = PlaybackRefreshRate.computeGestureAdjustedValue(
        startValue: _adjustStartValue,
        totalDragDy: _adjustTotalDy,
        activeHeight: activeHeight,
        min: 0.01,
        max: 1.0,
      );
      setState(() {
        _windowBrightness = next;
        _brightnessOverridden = true;
        _hudAdjustKind = _VerticalAdjustKind.brightness;
        _showAdjustHud = true;
      });
      _applyWindowBrightness(next);
    } else if (_adjustKind == _VerticalAdjustKind.volume) {
      final nextNorm = PlaybackRefreshRate.computeGestureAdjustedValue(
        startValue: _adjustStartValue,
        totalDragDy: _adjustTotalDy,
        activeHeight: activeHeight,
        min: 0.0,
        max: 1.0,
      );
      final nextVol = nextNorm * 100.0;
      setState(() {
        _volume = nextVol;
        if (nextVol > 0) _muted = false;
        _hudAdjustKind = _VerticalAdjustKind.volume;
        _showAdjustHud = true;
      });
      _engine?.setVolume(_effectiveVolume);
      _scheduleVolumePersist();
    }
  }

  void _handleVerticalDragEnd() {
    if (_adjustKind == _VerticalAdjustKind.none) return;
    final kind = _adjustKind;
    _adjustKind = _VerticalAdjustKind.none;
    if (kind == _VerticalAdjustKind.volume) {
      _scheduleVolumePersist(immediate: true);
    }
    if (_showAdjustHud) {
      _triggerAdjustHud(kind);
    }
  }

  @override
  Widget build(BuildContext context) {
    final settings = widget.appState.settings;
    final isDongwen = widget.appState.activeProfile?.type == ServerType.dongwen;
    final eng = _engine;
    final seeThrough =
        (eng?.requiresSeeThroughScaffold ?? false) && _routeTransitionDone;
    final engineDrawsSubs = eng?.engineDrawsSubtitles ?? false;

    if (_exiting) {
      return const PopScope(
        canPop: true,
        child: Scaffold(
          backgroundColor: Colors.black,
          body: ColoredBox(color: Colors.black, child: SizedBox.expand()),
        ),
      );
    }

    final viewportSize = MediaQuery.sizeOf(context);
    final canVerticalGesture =
        !_inPip && !_screenLocked && _drawer == _DrawerKind.none && _error == null;

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (_screenLocked) {
          _revealUnlockButton();
          return;
        }
        if (_drawer != _DrawerKind.none) {
          setState(() => _drawer = _DrawerKind.none);
          return;
        }
        unawaited(_exitPlayer());
      },
      child: Focus(
      focusNode: _focusNode,
      autofocus: true,
      child: Scaffold(
        backgroundColor:
            (!_inPip && seeThrough) ? Colors.transparent : Colors.black,
        body: Listener(
          onPointerDown: (event) {
            _activePointers.add(event.pointer);
            if (_longPressBoost && _activePointers.length > 1) {
              _endLongPressBoost();
            }
          },
          onPointerUp: (event) {
            _activePointers.remove(event.pointer);
            if (_longPressBoost &&
                (_longPressBoostPointer == null ||
                    _longPressBoostPointer == event.pointer ||
                    _activePointers.isEmpty)) {
              _endLongPressBoost();
            }
          },
          onPointerCancel: (event) {
            _activePointers.remove(event.pointer);
            if (_longPressBoost &&
                (_longPressBoostPointer == null ||
                    _longPressBoostPointer == event.pointer ||
                    _activePointers.isEmpty)) {
              _endLongPressBoost();
            }
          },
          onPointerSignal: (event) {
            if (!DesktopWindowService.isDesktopPlatform) return;
            if (event is PointerScrollEvent &&
                !_inPip &&
                !_screenLocked &&
                _drawer == _DrawerKind.none &&
                _error == null) {
              if (event.scrollDelta.dy.abs() > 0.5) {
                final delta = event.scrollDelta.dy < 0 ? 5.0 : -5.0;
                _setVolumeAndPersist(_volume + delta, muted: false);
              }
            }
          },
          child: MouseRegion(
          onHover: (_) {
            if (_screenLocked) {
              _revealUnlockButton();
            } else {
              _revealControls();
            }
          },
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: _inPip
                ? null
                : () {
                    if (_longPressBoost) _endLongPressBoost();
                    if (_screenLocked) {
                      if (_unlockBtnVisible) {
                        _unlockHideTimer?.cancel();
                        setState(() => _unlockBtnVisible = false);
                      } else {
                        _revealUnlockButton();
                      }
                      return;
                    }
                    if (_drawer != _DrawerKind.none) {
                      setState(() => _drawer = _DrawerKind.none);
                      _scheduleAutoHide();
                      return;
                    }
                    setState(() => _controlsVisible = !_controlsVisible);
                    if (_controlsVisible) _scheduleAutoHide();
                  },
            onDoubleTap: (_inPip || _screenLocked)
                ? null
                : () {
                    if (_longPressBoost) _endLongPressBoost();
                    if (DesktopWindowService.supportsFullscreen) {
                      unawaited(_toggleFullscreen());
                    } else {
                      _engine?.playOrPause();
                      _revealControls();
                    }
                  },
            onLongPressStart: (_inPip || _screenLocked)
                ? null
                : (d) => _startLongPressBoost(d, viewportSize),
            onLongPressEnd: (_) => _endLongPressBoost(),
            onLongPressUp: _endLongPressBoost,
            onLongPressCancel: _endLongPressBoost,
            onVerticalDragStart: canVerticalGesture
                ? (d) => _handleVerticalDragStart(d, viewportSize)
                : null,
            onVerticalDragUpdate: canVerticalGesture
                ? (d) => _handleVerticalDragUpdate(d, viewportSize)
                : null,
            onVerticalDragEnd:
                canVerticalGesture ? (_) => _handleVerticalDragEnd() : null,
            onVerticalDragCancel:
                canVerticalGesture ? _handleVerticalDragEnd : null,
            onPanStart: _screenLocked ? (_) {} : null,
            onPanUpdate: _screenLocked ? (_) {} : null,
            onPanEnd: _screenLocked ? (_) {} : null,
            child: Stack(
              fit: StackFit.expand,
              children: [
                // 1. 视频渲染层（固定 GlobalKey + RepaintBoundary，进出画中画共用同一子树，彻底根治 EXO 黑屏停播）
                if (_engineReady && eng != null)
                  RepaintBoundary(
                    key: _videoViewKey,
                    child: eng.buildVideoView(
                      fit: _inPip ? BoxFit.contain : _videoFit,
                      routeTransitionDone: _inPip ? true : _routeTransitionDone,
                    ),
                  )
                else
                  const ColoredBox(color: Colors.black),

                // 2. 120Hz 高帧率弹幕渲染层（独立 RepaintBoundary，支持端侧 AI 人像防挡脸遮罩与桌面智能避让，画中画自动隐藏）
                if (!_inPip && _danmakuEnabled && _danmakuComments.isNotEmpty)
                  Positioned.fill(
                    child: RepaintBoundary(
                      child: ListenableBuilder(
                        listenable: Listenable.merge([
                          _danmakuMaskService.maskFrame,
                          _danmakuMaskService.status,
                        ]),
                        builder: (_, __) {
                          final maskFrame = _danmakuMaskService.maskFrame.value;
                          final useDesktopBandAvoid = _danmakuAntiFace &&
                              (kIsWeb ||
                                  !Platform.isAndroid ||
                                  !_danmakuMaskService.aiAvailable);
                          return DanmakuOverlay(
                            comments: _danmakuComments,
                            positionSec: _position.inMilliseconds / 1000.0,
                            playing: _playing && !_buffering,
                            enabled: _danmakuEnabled,
                            playbackRate: _longPressBoost ? 2.0 : _rate,
                            opacity: _danmakuOpacity,
                            fontSize: _danmakuFontSize,
                            displayArea: _danmakuArea,
                            speedMultiplier: _danmakuSpeed,
                            faceMask: _danmakuAntiFace ? maskFrame?.image : null,
                            faceMaskMatchesViewport:
                                maskFrame?.matchesViewport ?? false,
                            videoWidth: _videoInfo.width,
                            videoHeight: _videoInfo.height,
                            videoFit: _videoFit,
                            avoidCenterBand: useDesktopBandAvoid,
                          );
                        },
                      ),
                    ),
                  ),

                // 3. 统一高清文本字幕渲染层（所有三引擎共用，画中画自动切紧凑字号）
                if (!engineDrawsSubs)
                  _buildSubtitleOverlay(
                    _inPip ? 14 : settings.subtitleFontSize,
                    pipCompact: _inPip,
                  ),

                // 4. 实时播放参数遥测浮窗
                if (!_inPip && _showStats) _buildStatsOverlay(),

                // 5. 长按 2x 倍速胶囊提示
                if (!_inPip && _longPressBoost)
                  _buildTopPill(
                    '2.0x 倍速播放中',
                    color: DongwenColors.accent,
                  ),

                // 5b. 屏幕亮度 / 音量手势调节浮窗
                if (!_inPip && !_screenLocked)
                  IgnorePointer(
                    child: AnimatedOpacity(
                      opacity: _showAdjustHud ? 1.0 : 0.0,
                      duration: const Duration(milliseconds: 160),
                      child: _buildAdjustHudOverlay(),
                    ),
                  ),

                // 6. AI 翻译字幕后台生成进度提示胶囊
                if (!_inPip && _aiSubTranslating)
                  Positioned(
                    top: 66,
                    left: 0,
                    right: 0,
                    child: Center(
                      child: GlassSurface(
                        borderRadius: BorderRadius.circular(999),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 8,
                        ),
                        tint: const Color(0xCC141822),
                        borderColor:
                            DongwenColors.remuxGold.withValues(alpha: 0.5),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const SizedBox(
                              width: 14,
                              height: 14,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: DongwenColors.remuxGold,
                              ),
                            ),
                            const SizedBox(width: 10),
                            const Text(
                              '✨ AI 正在翻译双语字幕，预计 10–40 秒…',
                              style: TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w600,
                                color: DongwenColors.remuxGold,
                              ),
                            ),
                            const SizedBox(width: 8),
                            GestureDetector(
                              onTap: () {
                                _aiSubCancel?.cancel();
                                setState(() => _aiSubTranslating = false);
                              },
                              child: const Icon(
                                Icons.close_rounded,
                                size: 16,
                                color: Colors.white70,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),

                // 7. 顶部轻提示（非致命告警 / 内核切换 / AI 字幕就绪）
                if (!_inPip && _toastMsg != null && !_longPressBoost && !_aiSubTranslating)
                  _buildTopPill(_toastMsg!),

                // 8. 缓冲 / 加载中（HUD 展开且非初次加载时，将缓冲胶囊下移避开中央暂停键防重叠）
                if (!_inPip && (_loading || _buffering))
                  IgnorePointer(
                    child: (!_loading && _controlsVisible && !_screenLocked)
                        ? Center(
                            child: Padding(
                              padding: const EdgeInsets.only(top: 112),
                              child: GlassSurface(
                                borderRadius: BorderRadius.circular(999),
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 12,
                                  vertical: 5,
                                ),
                                tint: Colors.black.withValues(alpha: 0.62),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    const SizedBox(
                                      width: 12,
                                      height: 12,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                        color: Colors.white,
                                      ),
                                    ),
                                    const SizedBox(width: 7),
                                    Text(
                                      _downloadBytesPerSec > 0
                                          ? '缓冲中 · ${_formatSpeed(_downloadBytesPerSec)}'
                                          : '缓冲中',
                                      style: const TextStyle(
                                        fontSize: 11.5,
                                        fontWeight: FontWeight.w600,
                                        color: Colors.white,
                                        fontFeatures: [
                                          FontFeature.tabularFigures(),
                                        ],
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          )
                        : Center(
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const CircularProgressIndicator(
                                  strokeWidth: 2.5,
                                  color: Colors.white,
                                ),
                                if (_downloadBytesPerSec > 0)
                                  Padding(
                                    padding: const EdgeInsets.only(top: 12),
                                    child: GlassSurface(
                                      borderRadius: BorderRadius.circular(999),
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 12,
                                        vertical: 5,
                                      ),
                                      tint: Colors.black.withValues(alpha: 0.55),
                                      child: Text(
                                        _formatSpeed(_downloadBytesPerSec),
                                        style: const TextStyle(
                                          fontSize: 12,
                                          fontWeight: FontWeight.w600,
                                          color: Colors.white,
                                          fontFeatures: [
                                            FontFeature.tabularFigures(),
                                          ],
                                        ),
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                  ),

                // 9. 致命错误覆盖层（支持一键热切其他播放内核重试）
                if (!_inPip && _error != null) _buildErrorOverlay(),

                // 10. 极简自动隐藏影院 HUD（锁屏时彻底屏蔽点击与显示）
                if (!_inPip)
                  IgnorePointer(
                    ignoring: !_controlsVisible || _screenLocked,
                    child: AnimatedOpacity(
                      opacity: (_controlsVisible && !_screenLocked) ? 1.0 : 0.0,
                      duration: const Duration(milliseconds: 200),
                      child: _buildHudOverlay(isDongwen),
                    ),
                  ),

                // 11. 右侧毛玻璃抽屉
                if (!_inPip && !_screenLocked && _drawer != _DrawerKind.none)
                  _buildSideDrawer(),

                // 12. 锁屏状态仅保留紧凑解锁按钮（自动淡出，轻触或按键重新唤出）
                if (!_inPip && _screenLocked)
                  _buildUnlockOverlay(),
              ],
            ),
          ),
        ),
        ),
      ),
      ),
    );
  }

  Widget _buildPlayerTitleOrLogo() {
    final fallback = Text(
      _currentItem.displayTitle,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: const TextStyle(
        fontSize: 16,
        fontWeight: FontWeight.w700,
        color: Colors.white,
      ),
    );

    final logoUrl = _currentItem.logoUrl;
    if (logoUrl == null || logoUrl.isEmpty) {
      return fallback;
    }

    final headers = widget.appState.adapter?.imageHeaders ?? const <String, String>{};
    final epCode = _currentItem.type == MediaItemType.episode
        ? _currentItem.episodeCode
        : '';

    return CachedNetworkImage(
      imageUrl: logoUrl,
      httpHeaders: headers,
      imageBuilder: (context, imageProvider) => Row(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 34, maxWidth: 190),
            child: Image(
              image: imageProvider,
              fit: BoxFit.contain,
              alignment: Alignment.centerLeft,
              filterQuality: FilterQuality.medium,
            ),
          ),
          if (epCode.isNotEmpty) ...[
            const SizedBox(width: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(6),
                border: Border.all(
                  color: Colors.white.withValues(alpha: 0.18),
                  width: 0.5,
                ),
              ),
              child: Text(
                epCode,
                style: const TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  color: Colors.white,
                ),
              ),
            ),
          ],
        ],
      ),
      placeholder: (_, __) => fallback,
      errorWidget: (_, __, ___) => fallback,
    );
  }

  Widget _buildTopPill(String text, {Color color = Colors.white}) {
    return Positioned(
      top: 66,
      left: 24,
      right: 24,
      child: Center(
        child: IgnorePointer(
          child: GlassSurface(
            borderRadius: BorderRadius.circular(999),
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 7),
            tint: Colors.black.withValues(alpha: 0.65),
            child: Text(
              text,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w700,
                color: color,
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildAdjustHudOverlay() {
    final isBrightness = _hudAdjustKind == _VerticalAdjustKind.brightness;
    final ratio = isBrightness
        ? (_windowBrightness ?? 0.5).clamp(0.0, 1.0)
        : (_effectiveVolume / 100.0).clamp(0.0, 1.0);
    final pct = (ratio * 100).round();
    final icon = isBrightness
        ? (ratio > 0.55
            ? Icons.wb_sunny_rounded
            : Icons.brightness_medium_rounded)
        : (_muted || pct == 0
            ? Icons.volume_off_rounded
            : (pct < 50
                ? Icons.volume_down_rounded
                : Icons.volume_up_rounded));
    final accentColor =
        isBrightness ? DongwenColors.remuxGold : DongwenColors.accent;
    final label = isBrightness ? '亮度' : (_muted ? '静音' : '音量');

    return Align(
      alignment: const Alignment(0, -0.45),
      child: GlassSurface(
        key: const ValueKey('player_adjust_hud'),
        borderRadius: BorderRadius.circular(999),
        blur: 18,
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        tint: Colors.black.withValues(alpha: 0.70),
        borderColor: Colors.white.withValues(alpha: 0.16),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 19, color: accentColor),
            const SizedBox(width: 9),
            Text(
              label,
              style: const TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                color: Colors.white,
              ),
            ),
            const SizedBox(width: 10),
            SizedBox(
              width: 104,
              height: 4.5,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(99),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    ColoredBox(color: Colors.white.withValues(alpha: 0.18)),
                    FractionallySizedBox(
                      alignment: Alignment.centerLeft,
                      widthFactor: ratio,
                      child: ColoredBox(color: accentColor),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(width: 10),
            SizedBox(
              width: 36,
              child: Text(
                '$pct%',
                textAlign: TextAlign.right,
                style: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: Colors.white,
                  fontFeatures: [FontFeature.tabularFigures()],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildSubtitleOverlay(double fontSize, {bool pipCompact = false}) {
    final bmp = _subtitleBitmap;
    final cleaned = SubtitleHelper.cleanCueLines(_subtitleLines);
    final text = cleaned.join('\n');
    if (bmp == null && text.isEmpty) return const SizedBox.shrink();

    final screenSize = MediaQuery.sizeOf(context);
    final isPhone = screenSize.shortestSide < 600;
    final resolvedSize = pipCompact
        ? 12.0
        : (isPhone
            ? fontSize.clamp(14.0, 32.0)
            : (fontSize * 1.25).clamp(18.0, 44.0));

    Widget? bitmapLayer;
    if (bmp != null &&
        bmp.width > 0 &&
        bmp.height > 0 &&
        bmp.canvasWidth > 0 &&
        bmp.canvasHeight > 0) {
      final videoRect = DanmakuOverlay.computeMaskTargetRect(
        canvasSize: screenSize,
        videoWidth: _videoInfo.width > 0 ? _videoInfo.width : bmp.canvasWidth,
        videoHeight:
            _videoInfo.height > 0 ? _videoInfo.height : bmp.canvasHeight,
        videoFit: pipCompact ? BoxFit.contain : _videoFit,
        maskMatchesViewport: false,
      );
      final sx = videoRect.width / bmp.canvasWidth;
      final sy = videoRect.height / bmp.canvasHeight;
      final drawW = (bmp.width * sx).clamp(1.0, screenSize.width);
      final drawH = (bmp.height * sy).clamp(1.0, screenSize.height);
      final drawLeft = videoRect.left + bmp.x * sx;
      var drawTop = videoRect.top + bmp.y * sy;
      if (!pipCompact && _controlsVisible) {
        final maxBottom = screenSize.height - 96.0;
        if (drawTop + drawH > maxBottom && drawH < maxBottom) {
          drawTop = maxBottom - drawH;
        }
      }
      bitmapLayer = Positioned(
        left: drawLeft,
        top: drawTop,
        width: drawW,
        height: drawH,
        child: IgnorePointer(
          child: RawImage(
            key: const ValueKey('pgs_bitmap_subtitle'),
            image: bmp.image,
            fit: BoxFit.fill,
            filterQuality: FilterQuality.medium,
          ),
        ),
      );
    }

    if (text.isEmpty) {
      return bitmapLayer ?? const SizedBox.shrink();
    }

    final textLayer = Positioned(
      left: pipCompact ? 8 : 36,
      right: pipCompact ? 8 : 36,
      bottom: pipCompact ? 10 : (_controlsVisible ? 102 : 28),
      child: IgnorePointer(
        child: Center(
          child: Container(
            padding: EdgeInsets.symmetric(
              horizontal: pipCompact ? 6 : 12,
              vertical: pipCompact ? 2 : 4,
            ),
            decoration: BoxDecoration(
              color: Colors.black.withValues(alpha: 0.36),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Text(
              text,
              textAlign: TextAlign.center,
              style: TextStyle(
                height: 1.32,
                fontSize: resolvedSize,
                color: Colors.white,
                fontWeight: FontWeight.w600,
                letterSpacing: 0.2,
                shadows: const [
                  Shadow(
                    color: Colors.black,
                    blurRadius: 6,
                    offset: Offset(0, 1.5),
                  ),
                  Shadow(color: Colors.black87, blurRadius: 2),
                ],
              ),
            ),
          ),
        ),
      ),
    );

    if (bitmapLayer == null) return textLayer;
    return Stack(
      fit: StackFit.expand,
      children: [bitmapLayer, textLayer],
    );
  }

  Widget _buildStatsOverlay() {
    final aheadSec = (_buffered - _position).inSeconds.clamp(0, 9999);
    return Positioned(
      top: 76,
      left: 18,
      child: SafeArea(
        bottom: false,
        child: IgnorePointer(
          child: GlassSurface(
            borderRadius: BorderRadius.circular(14),
            blur: 16,
            tint: Colors.black.withValues(alpha: 0.65),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            child: DefaultTextStyle(
              style: const TextStyle(
                fontSize: 11.5,
                height: 1.45,
                color: Colors.white,
                fontFeatures: [FontFeature.tabularFigures()],
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    '播放内核：${_videoInfo.pipelineLabel.isNotEmpty ? _videoInfo.pipelineLabel : "Dongwen Core 3.0"}',
                    style: const TextStyle(fontWeight: FontWeight.w700),
                  ),
                  if (_videoInfo.decoderLabel.isNotEmpty)
                    Text(
                      '解码管线：${_videoInfo.decoderLabel.toUpperCase()} (${_videoInfo.isSoftwareDecode ? "软解" : "硬解"})'
                      '${_videoInfo.bitDepth > 0 ? " · ${_videoInfo.bitDepth}-bit" : ""}'
                      '${_videoInfo.isIsoDisc ? " · Blu-ray ISO 原盘" : ""}',
                    ),
                  if (_videoInfo.width > 0 && _videoInfo.height > 0)
                    Text(
                      '视频信号：${_videoInfo.width}x${_videoInfo.height}'
                      '${_videoInfo.frameRate != null ? " @ ${_videoInfo.frameRate!.toStringAsFixed(3)}fps" : ""}'
                      '${_videoInfo.colorInfo.isNotEmpty ? " · ${_videoInfo.colorInfo}" : ""}',
                    ),
                  if (_videoInfo.isHdrSource ||
                      _videoInfo.maxCllNits > 0 ||
                      _videoInfo.masteringMaxNits > 0)
                    Text(
                      [
                        _videoInfo.hdrPassthroughActive
                            ? '输出：10-bit/16-bit HDR 原片直通'
                            : '输出：动态色调映射',
                        if (_videoInfo.maxCllNits > 0)
                          '峰值 ${_videoInfo.maxCllNits.round()} nits',
                        if (_videoInfo.masteringMaxNits > 0 &&
                            (_videoInfo.masteringMaxNits - _videoInfo.maxCllNits)
                                    .abs() >
                                10)
                          '母带 ${_videoInfo.masteringMaxNits.round()} nits',
                        if (_videoInfo.displayMaxNits > 0)
                          '屏幕 ${_videoInfo.displayMaxNits.round()} nits',
                      ].join(' · '),
                      style: TextStyle(
                        color: _videoInfo.hdrPassthroughActive
                            ? DongwenColors.remuxGold
                            : Colors.white,
                      ),
                    ),
                  Text(
                    '实时速率：${_formatSpeed(_downloadBytesPerSec)} · 缓冲：${aheadSec}s${_startupMs != null ? " · 起播：${(_startupMs! / 1000).toStringAsFixed(2)}s" : ""}',
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildUnlockOverlay() {
    return Positioned.fill(
      child: SafeArea(
        child: Align(
          alignment: Alignment.centerLeft,
          child: Padding(
            padding: const EdgeInsets.only(left: 16),
            child: IgnorePointer(
              ignoring: !_unlockBtnVisible,
              child: AnimatedOpacity(
                opacity: _unlockBtnVisible ? 1.0 : 0.0,
                duration: const Duration(milliseconds: 200),
                child: GlassSurface(
                  borderRadius: BorderRadius.circular(999),
                  padding: EdgeInsets.zero,
                  tint: Colors.black.withValues(alpha: 0.56),
                  borderColor: Colors.white.withValues(alpha: 0.24),
                  child: SizedBox(
                    width: 42,
                    height: 42,
                    child: IconButton(
                      key: const ValueKey('player_unlock_btn'),
                      focusNode: _unlockFocusNode,
                      tooltip: '解锁屏幕',
                      padding: EdgeInsets.zero,
                      icon: const Icon(
                        Icons.lock_rounded,
                        color: Colors.white,
                        size: 20,
                      ),
                      onPressed: _unlockScreen,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildHudOverlay(bool isDongwen) {
    final totalMs =
        _duration.inMilliseconds > 0 ? _duration.inMilliseconds.toDouble() : 1.0;
    final currentMs = _draggingSlider
        ? _dragValueMs
        : _position.inMilliseconds.toDouble().clamp(0.0, totalMs);

    final engineTag = _videoInfo.pipelineLabel.isNotEmpty
        ? _videoInfo.pipelineLabel
        : _engineKind.shortTag;

    return Stack(
      children: [
        const Positioned(
          top: 0,
          left: 0,
          right: 0,
          height: 110,
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [Color(0xCC000000), Colors.transparent],
              ),
            ),
          ),
        ),
        const Positioned(
          bottom: 0,
          left: 0,
          right: 0,
          height: 156,
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.bottomCenter,
                end: Alignment.topCenter,
                colors: [Color(0xDD000000), Colors.transparent],
              ),
            ),
          ),
        ),

        // 顶栏
        Positioned(
          top: 0,
          left: 0,
          right: 0,
          child: SafeArea(
            bottom: false,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              child: Row(
                children: [
                  IconButton(
                    icon: const Icon(
                      Icons.arrow_back_ios_new_rounded,
                      color: Colors.white,
                      size: 20,
                    ),
                    onPressed: () => unawaited(_exitPlayer()),
                  ),
                  const SizedBox(width: 4),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        _buildPlayerTitleOrLogo(),
                        const SizedBox(height: 2),
                        Text(
                          [
                            if (_isOfflinePlayback) '离线缓存',
                            if (_videoInfo.isIsoDisc) 'ISO 蓝光原盘',
                            engineTag,
                            if (_videoInfo.colorInfo.isNotEmpty)
                              _videoInfo.colorInfo
                            else if (_activeSource?.videoRangeTag.isNotEmpty ==
                                true)
                              _activeSource!.videoRangeTag,
                            if (_activeSource?.resolutionTag.isNotEmpty == true)
                              _activeSource!.resolutionTag,
                            if (_activeSource?.sizeLabel.isNotEmpty == true)
                              _activeSource!.sizeLabel,
                            if (!_isOfflinePlayback && _downloadBytesPerSec > 0)
                              _formatSpeed(_downloadBytesPerSec),
                          ].join(' · '),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 11.5,
                            color: DongwenColors.textSecondaryDark,
                          ),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    key: const ValueKey('player_lock_btn'),
                    tooltip: '锁定屏幕',
                    icon: const Icon(
                      Icons.lock_open_rounded,
                      color: Colors.white,
                      size: 20,
                    ),
                    onPressed: _lockScreen,
                  ),
                  if (!kIsWeb && (Platform.isAndroid || Platform.isIOS))
                    IconButton(
                      tooltip: _isLandscape ? '切换竖屏' : '切换横屏',
                      icon: const Icon(
                        Icons.screen_rotation_rounded,
                        color: Colors.white,
                        size: 20,
                      ),
                      onPressed: () {
                        setState(() => _applyOrientation(landscape: !_isLandscape));
                        _revealControls();
                      },
                    ),
                  if (_pipSupported)
                    IconButton(
                      tooltip: '画中画',
                      icon: const Icon(
                        Icons.picture_in_picture_alt_rounded,
                        color: Colors.white,
                        size: 21,
                      ),
                      onPressed: () {
                        unawaited(
                          PipService.instance.enterPip(
                            width: _videoInfo.width > 0 ? _videoInfo.width : 16,
                            height:
                                _videoInfo.height > 0 ? _videoInfo.height : 9,
                          ),
                        );
                      },
                    ),
                  if (isDongwen && !_isOfflinePlayback)
                    TextButton.icon(
                      onPressed: () async {
                        final resumePos = _position;
                        await showLineSwitcherSheet(
                          context,
                          appState: widget.appState,
                          onSwitched: () {
                            _openCurrentItem(
                              mediaSourceId: _activeSource?.id,
                              startAt: resumePos,
                              allowCachedSource: false,
                            );
                          },
                        );
                      },
                      icon: const Icon(
                        Icons.swap_horiz_rounded,
                        size: 17,
                        color: DongwenColors.accent,
                      ),
                      label: Text(
                        widget.appState.activeProfile?.dongwen?.activeLine
                                ?.name ??
                            '切线路',
                        style: const TextStyle(
                          fontSize: 12.5,
                          color: Colors.white,
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),

        // 中央播放控制
        Center(
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              _circleBtn(
                Icons.replay_10_rounded,
                () => _seekBy(const Duration(seconds: -10)),
              ),
              const SizedBox(width: 26),
              _circleBtn(
                _playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
                () {
                  _engine?.playOrPause();
                  _revealControls();
                },
                size: 38,
                padding: 16,
              ),
              const SizedBox(width: 26),
              _circleBtn(
                Icons.forward_10_rounded,
                () => _seekBy(const Duration(seconds: 10)),
              ),
            ],
          ),
        ),

        // 底栏进度条 + 芯片功能区
        Positioned(
          left: 0,
          right: 0,
          bottom: 0,
          child: SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(18, 0, 18, 12),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      Text(
                        _fmt(Duration(milliseconds: currentMs.round())),
                        style: const TextStyle(
                          fontSize: 12,
                          fontFeatures: [FontFeature.tabularFigures()],
                          color: Colors.white,
                        ),
                      ),
                      Expanded(
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 12),
                          child: _CinemaSeekBar(
                            currentMs: currentMs.clamp(0, totalMs),
                            bufferedMs: _buffered.inMilliseconds
                                .toDouble()
                                .clamp(0, totalMs),
                            totalMs: totalMs,
                            dragging: _draggingSlider,
                            onChangeStart: (v) {
                              _hideTimer?.cancel();
                              setState(() {
                                _draggingSlider = true;
                                _dragValueMs = v;
                              });
                            },
                            onChanged: (v) => setState(() => _dragValueMs = v),
                            onChangeEnd: (v) {
                              _requestSeek(Duration(milliseconds: v.round()));
                              _scheduleAutoHide();
                            },
                          ),
                        ),
                      ),
                      Text(
                        _fmt(_duration),
                        style: const TextStyle(
                          fontSize: 12,
                          fontFeatures: [FontFeature.tabularFigures()],
                          color: DongwenColors.textSecondaryDark,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 2),
                  Row(
                    children: [
                      IconButton(
                        key: const ValueKey('player_mute_btn'),
                        tooltip: _muted ? '取消静音 (M)' : '静音 (M)',
                        icon: Icon(
                          _muted || _volume <= 0.5
                              ? Icons.volume_off_rounded
                              : (_volume < 50
                                  ? Icons.volume_down_rounded
                                  : Icons.volume_up_rounded),
                          color: Colors.white,
                          size: 20,
                        ),
                        onPressed: () {
                          _toggleMute();
                          _revealControls();
                        },
                      ),
                      if (DesktopWindowService.isDesktopPlatform ||
                          MediaQuery.sizeOf(context).width >= 760) ...[
                        SizedBox(
                          width: 88,
                          child: SliderTheme(
                            data: SliderTheme.of(context).copyWith(
                              trackHeight: 3,
                              activeTrackColor: DongwenColors.accent,
                              inactiveTrackColor:
                                  Colors.white.withValues(alpha: 0.22),
                              thumbColor: Colors.white,
                              thumbShape: const RoundSliderThumbShape(
                                enabledThumbRadius: 5.5,
                              ),
                              overlayShape: const RoundSliderOverlayShape(
                                overlayRadius: 12,
                              ),
                            ),
                            child: Slider(
                              key: const ValueKey('player_volume_slider'),
                              value: _effectiveVolume,
                              min: 0,
                              max: 100,
                              onChangeStart: (_) => _hideTimer?.cancel(),
                              onChanged: (v) {
                                _setVolumeAndPersist(
                                  v,
                                  muted: v <= 0.5,
                                  showHud: false,
                                );
                              },
                              onChangeEnd: (_) {
                                _scheduleVolumePersist(immediate: true);
                                _scheduleAutoHide();
                              },
                            ),
                          ),
                        ),
                        SizedBox(
                          width: 34,
                          child: Text(
                            '${_effectiveVolume.round()}%',
                            style: const TextStyle(
                              fontSize: 11.5,
                              color: Colors.white70,
                              fontFeatures: [FontFeature.tabularFigures()],
                            ),
                          ),
                        ),
                      ],
                      const SizedBox(width: 4),
                      Expanded(
                        child: SingleChildScrollView(
                          scrollDirection: Axis.horizontal,
                          reverse: true,
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              if (widget.playlist != null &&
                                  widget.playlist!.length > 1)
                                _hudChip(
                                  '选集',
                                  () => _openDrawer(_DrawerKind.episodes),
                                ),
                              if (_discTitles.length > 1 ||
                                  (_videoInfo.isIsoDisc &&
                                      _discTitles.isNotEmpty))
                                _hudChip(
                                  '原盘 #${_activeTitleIndex + 1}',
                                  () => _openDrawer(_DrawerKind.titles),
                                  highlighted: true,
                                ),
                              if (_chapters.isNotEmpty)
                                _hudChip(
                                  '章节 ${_resolveCurrentChapterIndex() + 1}/${_chapters.length}',
                                  () => _openDrawer(_DrawerKind.chapters),
                                ),
                              _hudChip(
                                _danmakuComments.isNotEmpty
                                    ? '弹幕 ${_danmakuEnabled ? "开" : "关"}'
                                    : '弹幕',
                                () => _openDrawer(_DrawerKind.danmaku),
                                highlighted:
                                    _danmakuEnabled && _danmakuComments.isNotEmpty,
                              ),
                              _hudChip(
                                '${_rate}x',
                                () => _openDrawer(_DrawerKind.speed),
                              ),
                              _hudChip(
                                _videoInfo.hdrPassthroughActive
                                    ? 'HDR 直通'
                                    : (_videoInfo.isDolbyVision
                                        ? '杜比视界'
                                        : (_videoInfo.isHdrSource
                                            ? 'HDR 画质'
                                            : '画质')),
                                () => _openDrawer(_DrawerKind.video),
                                highlighted: _videoInfo.hdrPassthroughActive ||
                                    _videoInfo.isHdrSource,
                              ),
                              _hudChip(
                                '音轨',
                                () => _openDrawer(_DrawerKind.audio),
                              ),
                              _hudChip(
                                '字幕',
                                () => _openDrawer(_DrawerKind.subtitle),
                              ),
                              _hudChip(
                                _videoFit == BoxFit.contain ? '适应' : '铺满',
                                () {
                                  final next = _videoFit == BoxFit.contain
                                      ? BoxFit.cover
                                      : BoxFit.contain;
                                  setState(() => _videoFit = next);
                                  _engine?.setFit(next);
                                  _revealControls();
                                },
                              ),
                            ],
                          ),
                        ),
                      ),
                      if (DesktopWindowService.supportsFullscreen) ...[
                        const SizedBox(width: 4),
                        IconButton(
                          key: const ValueKey('player_fullscreen_btn'),
                          tooltip: _isFullscreen ? '退出全屏 (F / Esc)' : '全屏播放 (F / F11)',
                          icon: Icon(
                            _isFullscreen
                                ? Icons.fullscreen_exit_rounded
                                : Icons.fullscreen_rounded,
                            color: Colors.white,
                            size: 22,
                          ),
                          onPressed: () => unawaited(_toggleFullscreen()),
                        ),
                      ],
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }

  void _openDrawer(_DrawerKind kind) {
    _hideTimer?.cancel();
    if (_longPressBoost) _endLongPressBoost();
    setState(() {
      _drawer = _drawer == kind ? _DrawerKind.none : kind;
      _controlsVisible = true;
    });
  }

  Widget _buildSideDrawer() {
    final title = switch (_drawer) {
      _DrawerKind.audio => '选择音轨',
      _DrawerKind.subtitle => '字幕与 AI 翻译',
      _DrawerKind.episodes => '选集',
      _DrawerKind.titles => '蓝光 ISO 原盘标题',
      _DrawerKind.chapters => '章节跳转',
      _DrawerKind.speed => '播放倍速',
      _DrawerKind.video => '画质与 HDR 直通',
      _DrawerKind.danmaku => '弹幕设置与搜源',
      _DrawerKind.none => '',
    };

    return Positioned(
      top: 0,
      bottom: 0,
      right: 0,
      width: 332,
      child: GestureDetector(
        onTap: () {},
        child: GlassSurface(
          borderRadius:
              const BorderRadius.horizontal(left: Radius.circular(24)),
          blur: 30,
          tint: const Color(0xE60A0E16),
          borderColor: DongwenColors.hairlineStrong,
          child: SafeArea(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 14, 10, 10),
                  child: Row(
                    children: [
                      Text(
                        title,
                        style: const TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                          color: Colors.white,
                        ),
                      ),
                      if (_drawer == _DrawerKind.video) ...[
                        const SizedBox(width: 8),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 2.5,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.white.withValues(alpha: 0.10),
                            borderRadius: BorderRadius.circular(999),
                            border: Border.all(
                              color: Colors.white.withValues(alpha: 0.16),
                              width: 0.6,
                            ),
                          ),
                          child: Text(
                            _engineKind.shortTag,
                            style: const TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w700,
                              letterSpacing: 0.4,
                              color: DongwenColors.remuxGold,
                            ),
                          ),
                        ),
                      ],
                      const Spacer(),
                      IconButton(
                        icon: const Icon(
                          Icons.close_rounded,
                          size: 20,
                          color: Colors.white70,
                        ),
                        onPressed: () {
                          setState(() => _drawer = _DrawerKind.none);
                          _scheduleAutoHide();
                        },
                      ),
                    ],
                  ),
                ),
                const Divider(height: 1),
                Expanded(
                  child: ListView(
                    padding: const EdgeInsets.all(14),
                    children: _drawerChildren(),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _drawerSegmentedBar<T>({
    required List<(T, String)> items,
    required T selected,
    required ValueChanged<T> onSelect,
  }) {
    return Container(
      padding: const EdgeInsets.all(3.5),
      decoration: BoxDecoration(
        color: const Color(0x14FFFFFF),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: Colors.white.withValues(alpha: 0.12),
          width: 0.7,
        ),
      ),
      child: Row(
        children: [
          for (final (val, label) in items)
            Expanded(
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => onSelect(val),
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 180),
                  curve: Curves.easeOutCubic,
                  padding: const EdgeInsets.symmetric(vertical: 8.5),
                  decoration: BoxDecoration(
                    color: selected == val
                        ? Colors.white.withValues(alpha: 0.94)
                        : Colors.transparent,
                    borderRadius: BorderRadius.circular(9),
                    boxShadow: selected == val
                        ? [
                            BoxShadow(
                              color: Colors.black.withValues(alpha: 0.28),
                              blurRadius: 8,
                              offset: const Offset(0, 2),
                            ),
                          ]
                        : null,
                  ),
                  alignment: Alignment.center,
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight:
                          selected == val ? FontWeight.w700 : FontWeight.w500,
                      color: selected == val
                          ? const Color(0xFF10131A)
                          : Colors.white70,
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  List<Widget> _drawerChildren() {
    switch (_drawer) {
      case _DrawerKind.video:
        final settings = widget.appState.settings;
        final signalText = _videoInfo.colorInfo.isNotEmpty
            ? _videoInfo.colorInfo
            : (_activeSource?.videoRangeTag.isNotEmpty == true
                ? _activeSource!.videoRangeTag
                : 'SDR 8-bit');
        final resText = (_videoInfo.width > 0 && _videoInfo.height > 0)
            ? '${_videoInfo.width}×${_videoInfo.height}${_videoInfo.frameRate != null ? " · ${_videoInfo.frameRate!.toStringAsFixed(3)} fps" : ""}'
            : (_activeSource?.resolutionTag ?? '探测中…');

        return [
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(14),
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [
                  DongwenColors.remuxGold.withValues(alpha: 0.16),
                  const Color(0x18101828),
                ],
              ),
              border: Border.all(
                color: _videoInfo.hdrPassthroughActive
                    ? DongwenColors.remuxGold.withValues(alpha: 0.55)
                    : DongwenColors.hairline,
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Icon(
                      CupertinoIcons.sparkles,
                      size: 17,
                      color: DongwenColors.remuxGold,
                    ),
                    const SizedBox(width: 7),
                    Expanded(
                      child: Text(
                        _videoInfo.pipelineLabel.isNotEmpty
                            ? _videoInfo.pipelineLabel
                            : 'Dongwen Core 3.0 · 自研商业影院内核',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                          color: Colors.white,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Text(
                  '片源信号：$resText · $signalText',
                  style: const TextStyle(
                    fontSize: 11.5,
                    color: DongwenColors.textSecondaryDark,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  _videoInfo.hdrPassthroughActive
                      ? '色彩链路：10-bit PQ / 16-bit scRGB 原片亮度直通（1:1 零裁切）'
                      : (_videoInfo.isHdrSource
                          ? '色彩链路：动态峰值色调映射${_videoInfo.doviRpuActive ? " + 杜比 RPU 逐帧重塑" : ""}'
                          : '色彩链路：BT.709 原生色彩直出'),
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                    color: _videoInfo.hdrPassthroughActive
                        ? DongwenColors.remuxGold
                        : Colors.white70,
                  ),
                ),
                if (_videoInfo.maxCllNits > 0 ||
                    _videoInfo.masteringMaxNits > 0 ||
                    _videoInfo.displayMaxNits > 0) ...[
                  const SizedBox(height: 4),
                  Text(
                    [
                      if (_videoInfo.maxCllNits > 0)
                        'MaxCLL ${_videoInfo.maxCllNits.round()} nits',
                      if (_videoInfo.maxFallNits > 0)
                        'MaxFALL ${_videoInfo.maxFallNits.round()} nits',
                      if (_videoInfo.masteringMaxNits > 0)
                        '母带 ${_videoInfo.masteringMaxNits.round()} nits',
                      if (_videoInfo.displayMaxNits > 0)
                        '显示器 ${_videoInfo.displayMaxNits.round()} nits',
                    ].join(' · '),
                    style: const TextStyle(
                      fontSize: 11,
                      color: DongwenColors.textMutedDark,
                      fontFeatures: [FontFeature.tabularFigures()],
                    ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(12),
              color: const Color(0x0EFFFFFF),
              border: Border.all(color: DongwenColors.hairline),
            ),
            child: Row(
              children: [
                const Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'HDR 原片亮度直通',
                        style: TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w600,
                          color: Colors.white,
                        ),
                      ),
                      SizedBox(height: 2),
                      Text(
                        '开启后在 HDR 屏幕上 1:1 还原母带峰值亮度与杜比动态范围',
                        style: TextStyle(
                          fontSize: 11,
                          color: DongwenColors.textMutedDark,
                        ),
                      ),
                    ],
                  ),
                ),
                CupertinoSwitch(
                  key: const ValueKey('player_hdr_passthrough_switch'),
                  value: settings.hdrPassthrough,
                  activeTrackColor: DongwenColors.accent,
                  onChanged: (v) {
                    unawaited(_engine?.setHdrPassthrough(v));
                    unawaited(
                      widget.appState.updateSettings(
                        settings.copyWith(hdrPassthrough: v),
                      ),
                    );
                    setState(() {});
                  },
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          _drawerSectionLabel('HDR 色调映射曲线（SDR 屏或超峰高光滚降）'),
          _drawerSegmentedBar<String>(
            items: const [
              ('auto', '自动'),
              ('bt.2446a', '2446a'),
              ('spline', 'Spline'),
              ('hable', 'Hable'),
            ],
            selected: const ['auto', 'bt.2446a', 'spline', 'hable']
                    .contains(settings.toneMapping)
                ? settings.toneMapping
                : 'auto',
            onSelect: (curve) {
              unawaited(_engine?.setToneMapping(curve));
              unawaited(
                widget.appState.updateSettings(
                  settings.copyWith(toneMapping: curve),
                ),
              );
              setState(() {});
            },
          ),
          const SizedBox(height: 12),
          _drawerSectionLabel('画面比例'),
          _drawerSegmentedBar<BoxFit>(
            items: const [
              (BoxFit.contain, '适应原画'),
              (BoxFit.cover, '裁切铺满'),
              (BoxFit.fill, '拉伸满屏'),
            ],
            selected: _videoFit,
            onSelect: (fit) {
              setState(() => _videoFit = fit);
              unawaited(_engine?.setFit(fit));
            },
          ),
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(12),
              color: const Color(0x0EFFFFFF),
              border: Border.all(color: DongwenColors.hairline),
            ),
            child: Row(
              children: [
                const Expanded(
                  child: Text(
                    '左上角实时画质 / 亮度遥测浮窗',
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w500,
                      color: Colors.white,
                    ),
                  ),
                ),
                CupertinoSwitch(
                  value: _showStats,
                  activeTrackColor: DongwenColors.accent,
                  onChanged: (v) {
                    setState(() => _showStats = v);
                    unawaited(
                      widget.appState.updateSettings(
                        settings.copyWith(showPlaybackStats: v),
                      ),
                    );
                  },
                ),
              ],
            ),
          ),
        ];

      case _DrawerKind.titles:
        if (_discTitles.isEmpty) {
          return const [
            Padding(
              padding: EdgeInsets.all(12),
              child: Text(
                '当前片源无多标题播放列表',
                style: TextStyle(color: DongwenColors.textMutedDark),
              ),
            ),
          ];
        }
        return _discTitles.map((t) {
          final subParts = <String>[
            if (t.duration > Duration.zero) '时长 ${_fmt(t.duration)}',
            if (t.chapterCount > 0) '${t.chapterCount} 个章节',
            if (t.clipCount > 1) '${t.clipCount} 段 M2TS 无缝拼接',
          ];
          return _drawerTile(
            t.displayLabel,
            subtitle: subParts.isNotEmpty ? subParts.join(' · ') : null,
            selected: t.index == _activeTitleIndex,
            onTap: () => unawaited(_selectIsoTitle(t)),
          );
        }).toList();

      case _DrawerKind.chapters:
        if (_chapters.isEmpty) {
          return const [
            Padding(
              padding: EdgeInsets.all(12),
              child: Text(
                '当前片源未内封章节标记',
                style: TextStyle(color: DongwenColors.textMutedDark),
              ),
            ),
          ];
        }
        final activeCh = _resolveCurrentChapterIndex();
        return _chapters.map((ch) {
          final dur = ch.end > ch.start ? (ch.end - ch.start) : Duration.zero;
          final sub = dur > Duration.zero
              ? '${_fmt(ch.start)} – ${_fmt(ch.end)}（${_fmt(dur)}）'
              : '起点 ${_fmt(ch.start)}';
          return _drawerTile(
            ch.displayLabel,
            subtitle: sub,
            selected: ch.index == activeCh,
            onTap: () {
              setState(() => _drawer = _DrawerKind.none);
              _requestSeek(ch.start);
              _scheduleAutoHide();
            },
          );
        }).toList();

      case _DrawerKind.speed:
        const speeds = [0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0];
        return speeds.map((s) {
          final active = (_rate - s).abs() < 0.01;
          return _drawerTile(
            '${s}x',
            selected: active,
            onTap: () {
              _longPressBoostPointer = null;
              _engine?.setRate(s);
              setState(() {
                _rate = s;
                _longPressBoost = false;
                _drawer = _DrawerKind.none;
              });
              _scheduleAutoHide();
            },
          );
        }).toList();

      case _DrawerKind.audio:
        if (_audioTracks.isEmpty) {
          return const [
            Padding(
              padding: EdgeInsets.all(12),
              child: Text(
                '暂无可切换音轨',
                style: TextStyle(color: DongwenColors.textMutedDark),
              ),
            ),
          ];
        }
        return _audioTracks.map((t) {
          return _drawerTile(
            t.displayLabel,
            selected: _activeAudioId == t.id,
            onTap: () {
              _engine?.selectAudio(t);
              setState(() => _drawer = _DrawerKind.none);
              _scheduleAutoHide();
            },
          );
        }).toList();

      case _DrawerKind.subtitle:
        final profile = widget.appState.activeProfile;
        final aiTrack = SubtitleHelper.findServerAiTrack(_activeSource) ??
            SubtitleHelper.buildClientFallbackAiTrack(
              isDongwen: profile?.type == ServerType.dongwen,
              isOffline: _isOfflinePlayback,
              serverBaseUrl: profile?.normalizedUrl ?? '',
              accessToken: profile?.accessToken ?? '',
              itemId: _currentItem.id,
              source: _activeSource,
              engineSubtitles: _subtitleTracks
                  .map(
                    (t) => SubtitleCandidate(
                      id: t.id,
                      title: t.title,
                      language: t.language,
                      codec: t.codec,
                      isExternal: t.id.startsWith('ext:'),
                      isBitmap: t.isBitmap,
                    ),
                  )
                  .toList(),
            );
        // 仅列出真实外置字幕文件（内封 MKV 字幕已由上方「内封字幕」零延迟直出，不再重复列出）
        final external = (_activeSource?.subtitleTracks ?? const <MediaTrack>[])
            .where((s) =>
                s.isExternal &&
                s.deliveryUrl != null &&
                s.deliveryUrl!.isNotEmpty &&
                !SubtitleHelper.isAiTrack(s))
            .toList();

        return [
          if (aiTrack != null) ...[
            _buildAiSubtitleCard(aiTrack),
            const SizedBox(height: 10),
          ],
          _buildSubtitleDelayControl(),
          const SizedBox(height: 10),
          _drawerTile(
            '关闭字幕',
            selected: _activeSubtitleId == 'no',
            onTap: () {
              _userPickedSubtitle = true;
              _engine?.selectSubtitle(null);
              setState(() {
                _activeExternalSubUrl = null;
                _drawer = _DrawerKind.none;
              });
              _scheduleAutoHide();
            },
          ),
          if (_subtitleTracks.isNotEmpty) _drawerSectionLabel('内封字幕'),
          for (final t in _subtitleTracks)
            _drawerTile(
              '内封 · ${t.displayLabel}',
              selected: _activeExternalSubUrl == null && _activeSubtitleId == t.id,
              onTap: () {
                _userPickedSubtitle = true;
                _engine?.selectSubtitle(t);
                setState(() {
                  _activeExternalSubUrl = null;
                  _drawer = _DrawerKind.none;
                });
                _scheduleAutoHide();
              },
            ),
          if (external.isNotEmpty) ...[
            const SizedBox(height: 6),
            _drawerSectionLabel('服务器外挂字幕'),
            for (final ext in external)
              _drawerTile(
                '外挂 · ${ext.displayLabel}',
                selected: _activeExternalSubUrl != null &&
                    _activeExternalSubUrl == ext.deliveryUrl &&
                    _activeSubtitleId.startsWith('ext:'),
                onTap: () {
                  _userPickedSubtitle = true;
                  setState(() => _drawer = _DrawerKind.none);
                  _scheduleAutoHide();
                  unawaited(_loadManualExternalSubtitle(ext));
                },
              ),
          ],
        ];

      case _DrawerKind.danmaku:
        return _buildDanmakuDrawerItems();

      case _DrawerKind.episodes:
        final eps = widget.playlist ?? const <MediaItem>[];
        return eps.map((ep) {
          final active = ep.id == _currentItem.id;
          return _drawerTile(
            ep.episodeCode.isNotEmpty
                ? '${ep.episodeCode} · ${ep.name}'
                : ep.name,
            selected: active,
            onTap: () => _switchEpisode(ep),
          );
        }).toList();

      case _DrawerKind.none:
        return const [];
    }
  }

  void _adjustSubtitleDelay(double nextSec) {
    final clamped = (nextSec.clamp(-10.0, 10.0) * 10).round() / 10.0;
    setState(() => _subtitleDelaySec = clamped);
    unawaited(_engine?.setSubtitleDelay(clamped));
  }

  Widget _buildSubtitleDelayControl() {
    final sign = _subtitleDelaySec > 0 ? '+' : '';
    final label = _subtitleDelaySec.abs() < 0.05
        ? '同步 0.0s'
        : '$sign${_subtitleDelaySec.toStringAsFixed(1)}s';
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.05),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: Colors.white.withValues(alpha: 0.1)),
      ),
      child: Row(
        children: [
          const Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '字幕同步微调',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: Colors.white,
                  ),
                ),
                SizedBox(height: 2),
                Text(
                  '负值提前 · 正值延后',
                  style: TextStyle(
                    fontSize: 11,
                    color: DongwenColors.textMutedDark,
                  ),
                ),
              ],
            ),
          ),
          _delayStepBtn('-0.5s', () => _adjustSubtitleDelay(_subtitleDelaySec - 0.5)),
          const SizedBox(width: 6),
          InkWell(
            onTap: () => _adjustSubtitleDelay(0.0),
            borderRadius: BorderRadius.circular(8),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
              decoration: BoxDecoration(
                color: _subtitleDelaySec.abs() < 0.05
                    ? Colors.white.withValues(alpha: 0.07)
                    : DongwenColors.accent.withValues(alpha: 0.2),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(
                label,
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                  fontFeatures: const [FontFeature.tabularFigures()],
                  color: _subtitleDelaySec.abs() < 0.05
                      ? Colors.white70
                      : DongwenColors.accent,
                ),
              ),
            ),
          ),
          const SizedBox(width: 6),
          _delayStepBtn('+0.5s', () => _adjustSubtitleDelay(_subtitleDelaySec + 0.5)),
        ],
      ),
    );
  }

  Widget _delayStepBtn(String text, VoidCallback onTap) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
        decoration: BoxDecoration(
          color: Colors.white.withValues(alpha: 0.1),
          borderRadius: BorderRadius.circular(8),
        ),
        child: Text(
          text,
          style: const TextStyle(
            fontSize: 11.5,
            fontWeight: FontWeight.w600,
            color: Colors.white,
          ),
        ),
      ),
    );
  }

  Widget _buildAiSubtitleCard(MediaTrack aiTrack) {
    final ready = _cachedAiSubPath != null;
    return InkWell(
      borderRadius: BorderRadius.circular(14),
      onTap: _aiSubTranslating ? null : () => _triggerAiSubtitle(aiTrack),
      child: Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(14),
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [
              DongwenColors.remuxGold.withValues(alpha: 0.22),
              const Color(0x22101828),
            ],
          ),
          border: Border.all(
            color: DongwenColors.remuxGold.withValues(alpha: 0.55),
          ),
        ),
        child: Row(
          children: [
            const Icon(
              CupertinoIcons.sparkles,
              color: DongwenColors.remuxGold,
              size: 22,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    _aiSubTranslating
                        ? 'AI 正在翻译双语字幕…'
                        : (ready ? '✨ AI 双语字幕（已生成，点击启用）' : '✨ AI 双语字幕翻译'),
                    style: const TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w700,
                      color: DongwenColors.remuxGold,
                    ),
                  ),
                  const SizedBox(height: 3),
                  const Text(
                    '由冬温 DeepSeek 翻译引擎实时生成中英双语字幕',
                    style: TextStyle(
                      fontSize: 11,
                      color: DongwenColors.textSecondaryDark,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  List<Widget> _buildDanmakuDrawerItems() {
    final canSearch = _danmakuService.canUseDongwenOfficial(
          widget.appState.activeProfile,
        ) ||
        widget.appState.settings.danmakuCustomApi.trim().isNotEmpty;

    return [
      // 弹幕总开关与当前匹配状态
      Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(12),
          color: const Color(0x0EFFFFFF),
          border: Border.all(color: DongwenColors.hairline),
        ),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    '显示弹幕',
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                      color: Colors.white,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    _danmakuLoading
                        ? '正在匹配弹幕池…'
                        : _danmakuComments.isNotEmpty
                            ? '${_danmakuSourceName.isNotEmpty ? "$_danmakuSourceName · " : ""}${_danmakuComments.length} 条${_danmakuMatchLabel.isNotEmpty ? " · $_danmakuMatchLabel" : ""}'
                            : (canSearch
                                ? '暂未自动匹配到弹幕，可下方手动搜索'
                                : '第三方服务器可在「设置」配置弹弹play API'),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 11,
                      color: DongwenColors.textMutedDark,
                    ),
                  ),
                ],
              ),
            ),
            CupertinoSwitch(
              value: _danmakuEnabled,
              activeTrackColor: DongwenColors.accent,
              onChanged: (v) {
                setState(() => _danmakuEnabled = v);
                _syncDanmakuMask();
                unawaited(
                  widget.appState.updateSettings(
                    widget.appState.settings.copyWith(danmakuEnabled: v),
                  ),
                );
              },
            ),
          ],
        ),
      ),
      const SizedBox(height: 10),
      // 智能防挡脸（Android 离线 AI 人物轮廓实时遮罩，桌面端自动避让画面中心人像区）
      Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(12),
          color: _danmakuAntiFace
              ? DongwenColors.accent.withValues(alpha: 0.12)
              : const Color(0x0EFFFFFF),
          border: Border.all(
            color: _danmakuAntiFace
                ? DongwenColors.accent.withValues(alpha: 0.45)
                : DongwenColors.hairline,
          ),
        ),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      const Text(
                        '智能防挡脸',
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                          color: Colors.white,
                        ),
                      ),
                      if (!kIsWeb && Platform.isAndroid) ...[
                        const SizedBox(width: 6),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 5.5,
                            vertical: 1.5,
                          ),
                          decoration: BoxDecoration(
                            gradient: DongwenColors.remuxGradient,
                            borderRadius: BorderRadius.circular(5),
                          ),
                          child: const Text(
                            'AI 抠图',
                            style: TextStyle(
                              fontSize: 9.5,
                              fontWeight: FontWeight.w800,
                              color: Color(0xFF1A1205),
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                  const SizedBox(height: 2),
                  ValueListenableBuilder<DanmakuMaskStatus>(
                    valueListenable: _danmakuMaskService.status,
                    builder: (_, maskSt, __) => Text(
                      maskSt.describeForDrawer(
                        enabled: _danmakuAntiFace,
                        isAndroid: !kIsWeb && Platform.isAndroid,
                      ),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11,
                        color: (_danmakuAntiFace && maskSt.personDetected)
                            ? DongwenColors.accentSoft
                            : DongwenColors.textMutedDark,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            CupertinoSwitch(
              key: const ValueKey('danmaku_anti_face_switch'),
              value: _danmakuAntiFace,
              activeTrackColor: DongwenColors.accent,
              onChanged: (v) {
                setState(() => _danmakuAntiFace = v);
                if (!v) _danmakuMaskService.reset();
                _syncDanmakuMask();
                unawaited(
                  widget.appState.updateSettings(
                    widget.appState.settings.copyWith(danmakuAntiFace: v),
                  ),
                );
                if (v) {
                  _showToast(
                    (!kIsWeb && Platform.isAndroid)
                        ? '已开启 AI 智能防挡脸弹幕'
                        : '已开启智能防挡脸轨道避让',
                  );
                }
              },
            ),
          ],
        ),
      ),
      const SizedBox(height: 12),
      _drawerSlider(
        label: '不透明度',
        valueText: '${(_danmakuOpacity * 100).round()}%',
        value: _danmakuOpacity.clamp(0.1, 1.0),
        min: 0.1,
        max: 1.0,
        onChanged: (v) {
          setState(() => _danmakuOpacity = v);
          unawaited(
            widget.appState.updateSettings(
              widget.appState.settings.copyWith(danmakuOpacity: v),
            ),
          );
        },
      ),
      _drawerSlider(
        label: '弹幕字号',
        valueText: '${_danmakuFontSize.round()}',
        value: _danmakuFontSize,
        min: 13,
        max: 28,
        onChanged: (v) {
          setState(() => _danmakuFontSize = v);
          unawaited(
            widget.appState.updateSettings(
              widget.appState.settings.copyWith(danmakuFontSize: v),
            ),
          );
        },
      ),
      _drawerSlider(
        label: '显示区域',
        valueText: '${(_danmakuArea * 100).round()}%',
        value: _danmakuArea,
        min: 0.25,
        max: 1.0,
        divisions: 3,
        onChanged: (v) {
          setState(() => _danmakuArea = v);
          unawaited(
            widget.appState.updateSettings(
              widget.appState.settings.copyWith(danmakuArea: v),
            ),
          );
        },
      ),
      _drawerSlider(
        label: '滚动速度',
        valueText: '${_danmakuSpeed.toStringAsFixed(1)}x',
        value: _danmakuSpeed,
        min: 0.6,
        max: 1.6,
        divisions: 5,
        onChanged: (v) {
          setState(() => _danmakuSpeed = v);
          unawaited(
            widget.appState.updateSettings(
              widget.appState.settings.copyWith(danmakuSpeed: v),
            ),
          );
        },
      ),
      if (canSearch) ...[
        const SizedBox(height: 12),
        _drawerSectionLabel('手动匹配弹幕源'),
        Row(
          children: [
            Expanded(
              child: TextField(
                controller: _danmakuSearchCtrl,
                style: const TextStyle(color: Colors.white, fontSize: 13),
                textInputAction: TextInputAction.search,
                onSubmitted: (_) => _searchDanmaku(),
                decoration: InputDecoration(
                  isDense: true,
                  hintText: '输入片名搜索弹幕…',
                  hintStyle: const TextStyle(
                    color: DongwenColors.textMutedDark,
                    fontSize: 12.5,
                  ),
                  filled: true,
                  fillColor: const Color(0x16FFFFFF),
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 10,
                  ),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(10),
                    borderSide: BorderSide.none,
                  ),
                ),
              ),
            ),
            const SizedBox(width: 8),
            ElevatedButton(
              onPressed: _danmakuSearching ? null : _searchDanmaku,
              style: ElevatedButton.styleFrom(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 10,
                ),
                minimumSize: Size.zero,
              ),
              child: const Text('搜索', style: TextStyle(fontSize: 12.5)),
            ),
          ],
        ),
        const SizedBox(height: 10),
        if (_danmakuSearching)
          const Center(
            child: Padding(
              padding: EdgeInsets.all(14),
              child: CupertinoActivityIndicator(),
            ),
          )
        else if (_selectedDanmakuAnime != null) ...[
          Row(
            children: [
              GestureDetector(
                onTap: () => setState(() => _selectedDanmakuAnime = null),
                child: const Padding(
                  padding: EdgeInsets.only(right: 6, bottom: 6),
                  child: Icon(
                    Icons.arrow_back_ios_new_rounded,
                    size: 14,
                    color: DongwenColors.accent,
                  ),
                ),
              ),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: Text(
                    _selectedDanmakuAnime!.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w700,
                      color: DongwenColors.accent,
                    ),
                  ),
                ),
              ),
            ],
          ),
          for (final ep in _danmakuSearchEpisodes)
            _drawerTile(
              ep.title,
              selected: false,
              onTap: () {
                final label = '${_selectedDanmakuAnime!.title} · ${ep.title}';
                setState(() => _drawer = _DrawerKind.none);
                unawaited(
                  _loadDanmakuForCurrentItem(
                    _openGeneration,
                    manualEpisodeId: ep.episodeId,
                    manualLabel: label,
                  ),
                );
              },
            ),
        ] else
          for (final a in _danmakuSearchResults)
            _drawerTile(
              a.title,
              subtitle: a.typeDescription,
              selected: false,
              onTap: () => _pickDanmakuAnime(a),
            ),
      ],
    ];
  }

  Widget _drawerSlider({
    required String label,
    required String valueText,
    required double value,
    required double min,
    required double max,
    int? divisions,
    required ValueChanged<double> onChanged,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Row(
        children: [
          SizedBox(
            width: 58,
            child: Text(
              label,
              style: const TextStyle(fontSize: 12, color: Colors.white70),
            ),
          ),
          Expanded(
            child: CupertinoSlider(
              value: value.clamp(min, max),
              min: min,
              max: max,
              divisions: divisions,
              activeColor: DongwenColors.accent,
              onChanged: onChanged,
            ),
          ),
          SizedBox(
            width: 38,
            child: Text(
              valueText,
              textAlign: TextAlign.right,
              style: const TextStyle(
                fontSize: 11.5,
                color: Colors.white,
                fontFeatures: [FontFeature.tabularFigures()],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _drawerSectionLabel(String text) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 2, 4, 8),
      child: Text(
        text,
        style: const TextStyle(
          fontSize: 11.5,
          fontWeight: FontWeight.w600,
          color: DongwenColors.textMutedDark,
        ),
      ),
    );
  }

  Widget _drawerTile(
    String label, {
    String? subtitle,
    required bool selected,
    required VoidCallback onTap,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            color: selected
                ? DongwenColors.accent.withValues(alpha: 0.16)
                : const Color(0x0EFFFFFF),
            border: Border.all(
              color: selected
                  ? DongwenColors.accent.withValues(alpha: 0.6)
                  : DongwenColors.hairline,
            ),
          ),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      label,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight:
                            selected ? FontWeight.w700 : FontWeight.w500,
                        color: selected ? DongwenColors.accent : Colors.white,
                      ),
                    ),
                    if (subtitle != null && subtitle.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 3),
                        child: Text(
                          subtitle,
                          style: const TextStyle(
                            fontSize: 11,
                            color: DongwenColors.textMutedDark,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              if (selected)
                const Icon(
                  CupertinoIcons.checkmark_alt,
                  size: 17,
                  color: DongwenColors.accent,
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _circleBtn(
    IconData icon,
    VoidCallback onTap, {
    double size = 28,
    double padding = 12,
  }) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(999),
        onTap: onTap,
        child: GlassSurface(
          borderRadius: BorderRadius.circular(999),
          blur: 14,
          padding: EdgeInsets.all(padding),
          tint: Colors.black.withValues(alpha: 0.45),
          child: Icon(icon, color: Colors.white, size: size),
        ),
      ),
    );
  }

  Widget _hudChip(
    String label,
    VoidCallback onTap, {
    bool highlighted = false,
  }) {
    return Padding(
      padding: const EdgeInsets.only(left: 7),
      child: TextButton(
        onPressed: onTap,
        style: TextButton.styleFrom(
          foregroundColor: highlighted ? DongwenColors.accent : Colors.white,
          backgroundColor: highlighted
              ? DongwenColors.accent.withValues(alpha: 0.22)
              : const Color(0x22FFFFFF),
          padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
          minimumSize: Size.zero,
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(10),
          ),
        ),
        child: Text(
          label,
          style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
        ),
      ),
    );
  }

  Widget _buildErrorOverlay() {
    return Center(
      child: GlassSurface(
        borderRadius: BorderRadius.circular(20),
        padding: const EdgeInsets.all(24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 380),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(
                Icons.error_outline_rounded,
                color: DongwenColors.danger,
                size: 40,
              ),
              const SizedBox(height: 12),
              const Text(
                '播放加载失败',
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                  color: Colors.white,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                _error ?? '',
                textAlign: TextAlign.center,
                style: const TextStyle(
                  fontSize: 12.5,
                  color: DongwenColors.textMutedDark,
                ),
              ),
              const SizedBox(height: 16),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                alignment: WrapAlignment.center,
                children: [
                  ElevatedButton.icon(
                    onPressed: () => _openCurrentItem(
                      mediaSourceId:
                          _activeSource?.id ?? widget.initialMediaSourceId,
                      startAt: _position,
                      allowCachedSource: false,
                    ),
                    icon: const Icon(Icons.refresh_rounded, size: 17),
                    label: const Text('重试播放'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  String _fmt(Duration d) {
    final h = d.inHours;
    final m = d.inMinutes.remainder(60).toString().padLeft(2, '0');
    final s = d.inSeconds.remainder(60).toString().padLeft(2, '0');
    return h > 0 ? '$h:$m:$s' : '$m:$s';
  }

  String _formatSpeed(double bytesPerSec) {
    if (bytesPerSec <= 0) return '0 KB/s';
    final mb = bytesPerSec / (1024 * 1024);
    if (mb >= 1.0) return '${mb.toStringAsFixed(mb >= 10 ? 1 : 2)} MB/s';
    return '${(bytesPerSec / 1024).round()} KB/s';
  }
}

/// 影院级三色区分播放与缓冲进度条：
/// - 深半透明灰：未缓冲区域
/// - 明亮浅冰青：已预读缓冲区域（一眼看清前方缓冲进度）
/// - 蓝青流光渐变 + 发光圆点：当前播放进度（支持点击跳转与丝滑拖拽）
class _CinemaSeekBar extends StatelessWidget {
  const _CinemaSeekBar({
    required this.currentMs,
    required this.bufferedMs,
    required this.totalMs,
    required this.dragging,
    required this.onChangeStart,
    required this.onChanged,
    required this.onChangeEnd,
  });

  final double currentMs;
  final double bufferedMs;
  final double totalMs;
  final bool dragging;
  final ValueChanged<double> onChangeStart;
  final ValueChanged<double> onChanged;
  final ValueChanged<double> onChangeEnd;

  double _posFromLocal(double dx, double width) {
    if (width <= 0 || totalMs <= 0) return 0;
    return ((dx / width).clamp(0.0, 1.0)) * totalMs;
  }

  @override
  Widget build(BuildContext context) {
    final safeTotal = totalMs > 0 ? totalMs : 1.0;
    final playedFrac = (currentMs / safeTotal).clamp(0.0, 1.0);
    final bufferedFrac = (bufferedMs / safeTotal).clamp(playedFrac, 1.0);

    return LayoutBuilder(
      builder: (context, constraints) {
        final w = constraints.maxWidth;
        final trackH = dragging ? 6.0 : 3.8;
        final thumbR = dragging ? 8.0 : 5.8;
        final thumbX = (playedFrac * w).clamp(thumbR, (w - thumbR).clamp(thumbR, w));

        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          // 必须用 onTapUp 而非 onTapDown！onTapDown 会在手指刚按住滑块准备拖拽时就误发一次旧位置 seek，
          // 导致松手拖拽的第二次 seek 与其并发冲突被 MDK 丢弃、进度条回弹卡死！
          onTapUp: (d) {
            final target = _posFromLocal(d.localPosition.dx, w);
            onChangeStart(target);
            onChangeEnd(target);
          },
          onHorizontalDragStart: (d) =>
              onChangeStart(_posFromLocal(d.localPosition.dx, w)),
          onHorizontalDragUpdate: (d) =>
              onChanged(_posFromLocal(d.localPosition.dx, w)),
          onHorizontalDragEnd: (_) => onChangeEnd(currentMs),
          onHorizontalDragCancel: () => onChangeEnd(currentMs),
          child: SizedBox(
            height: 30,
            child: Stack(
              alignment: Alignment.centerLeft,
              clipBehavior: Clip.none,
              children: [
                // 1. 未缓冲底轨（深灰）
                Container(
                  height: trackH,
                  width: w,
                  decoration: BoxDecoration(
                    color: Colors.white.withValues(alpha: 0.16),
                    borderRadius: BorderRadius.circular(99),
                  ),
                ),
                // 2. 已缓冲进度条（高对比浅冰青，清晰区分内存+磁盘预读缓冲进度）
                if (bufferedFrac > 0.002)
                  Container(
                    height: trackH,
                    width: (bufferedFrac * w).clamp(0.0, w),
                    decoration: BoxDecoration(
                      color: const Color(0xD97DD3FC),
                      borderRadius: BorderRadius.circular(99),
                    ),
                  ),
                // 3. 已播放进度条（冬温亮蓝渐变）
                if (playedFrac > 0.001)
                  Container(
                    height: trackH,
                    width: (playedFrac * w).clamp(0.0, w),
                    decoration: BoxDecoration(
                      gradient: const LinearGradient(
                        colors: [Color(0xFF0A84FF), Color(0xFF38BDF8)],
                      ),
                      borderRadius: BorderRadius.circular(99),
                    ),
                  ),
                // 4. 发光圆点滑块
                Positioned(
                  left: thumbX - thumbR,
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 120),
                    width: thumbR * 2,
                    height: thumbR * 2,
                    decoration: BoxDecoration(
                      color: Colors.white,
                      shape: BoxShape.circle,
                      boxShadow: [
                        BoxShadow(
                          color: DongwenColors.accent.withValues(
                            alpha: dragging ? 0.85 : 0.5,
                          ),
                          blurRadius: dragging ? 12 : 6,
                          spreadRadius: dragging ? 1.5 : 0,
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
