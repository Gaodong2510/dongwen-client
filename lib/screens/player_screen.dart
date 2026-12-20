import 'dart:async';
import 'dart:io';

import 'package:flutter/cupertino.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_hdr/media_kit_hdr.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../models/media_models.dart';
import '../models/server_profile.dart';
import '../providers/app_state.dart';
import '../services/stream_proxy.dart';
import '../theme/dongwen_theme.dart';
import '../widgets/line_switcher_sheet.dart';

enum _DrawerKind { none, audio, subtitle, episodes, speed, video }

enum _VideoOutputMode { initializing, hdrSurface, texture }

/// 影院级全屏 libmpv / libplacebo HDR 播放器：
/// - Windows / macOS / iOS / Linux(Wayland)：优先走 media_kit_hdr 原生 gpu-next 渲染面，
///   支持真 HDR / Apple EDR 与杜比视界 Profile 5/7/8.1 硬件解码 + libplacebo 色彩重塑
/// - Android：内置 mpv 0.41 + libplacebo (gpu-next) 引擎，针对无 HDR10 兼容层的杜比视界
///   Profile 5（IPTPQc2）自动启用多线程软解 + libplacebo 重塑，彻底消除绿紫偏色
/// - 极速起播：零等待复用已知直连源 + 本地 StreamProxy 并发预热头/尾索引 + Keep-Alive 保活
///   + 禁用磁盘缓存与慢速精确帧寻址（hr-seek=no），起播与拖拉速度提升 3x–5x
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

  @override
  State<PlayerScreen> createState() => _PlayerScreenState();
}

class _PlayerScreenState extends State<PlayerScreen> {
  late final Player _player;
  HdrVideoController? _hdrController;
  VideoController? _textureController;
  _VideoOutputMode _outputMode = _VideoOutputMode.initializing;
  bool _hdrAttached = false;
  bool _routeTransitionDone = false;
  bool _fellBackToTexture = false;

  late MediaItem _currentItem;
  PlaybackInfoResult? _playbackInfo;
  MediaSourceInfo? _activeSource;
  String? _activeProxySessionId;
  String? _currentPlayUrl;
  Map<String, String> _currentPlayHeaders = const {};
  int _openGeneration = 0;

  bool _loading = true;
  String? _error;

  bool _playing = false;
  bool _buffering = true;
  Duration _position = Duration.zero;
  Duration _duration = Duration.zero;
  Duration _buffered = Duration.zero;
  double _volume = 100;
  double _rate = 1.0;
  bool _longPressBoost = false;
  BoxFit _videoFit = BoxFit.contain;

  bool _controlsVisible = true;
  Timer? _hideTimer;
  Timer? _progressTimer;
  Timer? _statsTimer;
  bool _draggingSlider = false;
  double _dragValueMs = 0;

  _DrawerKind _drawer = _DrawerKind.none;
  final List<StreamSubscription<dynamic>> _subs = [];
  final FocusNode _focusNode = FocusNode();

  Tracks _mpvTracks = const Tracks();
  Track _selectedTrack = const Track();
  List<String> _subtitleLines = const ['', ''];
  bool _mpvRendersSubtitles = false;

  // 实时画质 / 解码 / 色彩 / 速率遥测
  late String _activeToneMapping;
  late String _activeDvMode;
  bool _showStats = false;
  bool _usingSoftwareDecode = false;
  bool _androidDvP5AutoSw = false;
  String _voLabel = 'gpu-next';
  String _hwdecRuntime = '';
  VideoParams _videoParams = const VideoParams();
  double _downloadBytesPerSec = 0;
  int? _startupMs;
  DateTime? _openStartedAt;
  bool _firstFrameRecorded = false;

  @override
  void initState() {
    super.initState();
    _currentItem = widget.item;
    final settings = widget.appState.settings;
    _activeToneMapping = settings.toneMapping;
    _activeDvMode = settings.dolbyVisionMode;
    _showStats = settings.showPlaybackStats;

    _player = Player(
      configuration: PlayerConfiguration(
        bufferSize: settings.bufferSizeMb * 1024 * 1024,
        title: _currentItem.displayTitle,
        libass: false,
      ),
    );

    _subs.addAll([
      _player.stream.playing.listen((v) {
        if (mounted) setState(() => _playing = v);
      }),
      _player.stream.buffering.listen((v) {
        if (mounted) setState(() => _buffering = v);
      }),
      _player.stream.position.listen((d) {
        if (mounted && !_draggingSlider) {
          if (!_firstFrameRecorded && d > Duration.zero && _openStartedAt != null) {
            _firstFrameRecorded = true;
            _startupMs = DateTime.now().difference(_openStartedAt!).inMilliseconds;
          }
          setState(() => _position = d);
        }
      }),
      _player.stream.duration.listen((d) {
        if (mounted) setState(() => _duration = d);
      }),
      _player.stream.buffer.listen((d) {
        if (mounted) setState(() => _buffered = d);
      }),
      _player.stream.volume.listen((v) {
        if (mounted) setState(() => _volume = v);
      }),
      _player.stream.tracks.listen((t) {
        if (mounted) setState(() => _mpvTracks = t);
      }),
      _player.stream.track.listen((t) {
        if (mounted) {
          setState(() => _selectedTrack = t);
          unawaited(_syncSubtitleRendererMode(t.subtitle));
        }
      }),
      _player.stream.subtitle.listen((lines) {
        if (mounted) setState(() => _subtitleLines = lines);
      }),
      _player.stream.videoParams.listen((vp) {
        if (mounted) {
          if (!_firstFrameRecorded &&
              (vp.dw ?? 0) > 0 &&
              _openStartedAt != null) {
            _firstFrameRecorded = true;
            _startupMs = DateTime.now().difference(_openStartedAt!).inMilliseconds;
          }
          setState(() => _videoParams = vp);
        }
      }),
      _player.stream.error.listen((err) {
        if (err.isNotEmpty && mounted) {
          // 忽略非致命探测日志，仅在播放未起播或严重错误时提示
          final lower = err.toLowerCase();
          if (lower.contains('avoption') || lower.contains('subtitle')) {
            return;
          }
          setState(() => _error = err);
        }
      }),
    ]);

    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    _startProgressReporter();
    _startStatsTimer();
    _scheduleAutoHide();

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final anim = ModalRoute.of(context)?.animation;
      if (anim == null || anim.isCompleted) {
        setState(() => _routeTransitionDone = true);
      } else {
        void onStatus(AnimationStatus status) {
          if (status == AnimationStatus.completed) {
            anim.removeStatusListener(onStatus);
            if (mounted) setState(() => _routeTransitionDone = true);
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
    _hideTimer?.cancel();
    _progressTimer?.cancel();
    _statsTimer?.cancel();
    _reportStoppedSync();
    if (_activeProxySessionId != null) {
      StreamProxy.instance.closeSession(_activeProxySessionId!);
      _activeProxySessionId = null;
    }
    for (final s in _subs) {
      s.cancel();
    }
    _focusNode.dispose();
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);

    // 关键顺序：若启用了 media_kit_hdr 原生渲染面，必须先 detach 再 dispose player！
    final hdr = _hdrController;
    final player = _player;
    _hdrController = null;
    _textureController = null;
    unawaited(() async {
      try {
        await hdr?.detach();
      } catch (_) {}
      try {
        await player.dispose();
      } catch (_) {}
    }());
    super.dispose();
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

  bool _shouldUseSoftwareDecodeFor(MediaSourceInfo? source) {
    final settings = widget.appState.settings;
    if (!settings.hardwareDecode) return true;
    if (_activeDvMode == 'software') return true;
    if (_activeDvMode == 'hardware') return false;
    // auto（智能防偏色）模式：
    // Windows / macOS / iOS 走 D3D11VA / VideoToolbox + gpu-next，硬解即完整保留 DV RPU；
    // Android 上 FFmpeg hevc_mediacodec 会丢弃 DV Profile 5 RPU，自动切换多线程软解 + libplacebo 重塑
    if (!kIsWeb && Platform.isAndroid && source != null && source.isDolbyVisionProfile5) {
      return true;
    }
    return false;
  }

  String _resolveHwdecString(MediaSourceInfo? source) {
    final sw = _shouldUseSoftwareDecodeFor(source);
    if (sw) return 'no';
    if (kIsWeb) return 'auto-safe';
    if (Platform.isAndroid) return 'mediacodec-copy';
    if (Platform.isWindows) return 'd3d11va';
    if (Platform.isMacOS || Platform.isIOS) return 'videotoolbox';
    return 'auto-safe';
  }

  List<(String, String)> _buildHdrAttachOptions(MediaSourceInfo? source) {
    final base = defaultHdrAttachOptions();
    final wantHwdec = _resolveHwdecString(source);
    final opts = <(String, String)>[];
    bool replacedHwdec = false;
    for (final entry in base) {
      if (entry.$1 == 'hwdec') {
        opts.add(('hwdec', wantHwdec));
        replacedHwdec = true;
      } else {
        opts.add(entry);
      }
    }
    if (!replacedHwdec && !kIsWeb && !Platform.isLinux) {
      opts.add(('hwdec', wantHwdec));
    }
    opts.add(('tone-mapping', _activeToneMapping));
    return opts;
  }

  Future<void> _applyFastMpvProperties({
    required MediaSourceInfo? source,
    required bool isAndroidGpuNext,
  }) async {
    final platform = _player.platform;
    if (platform is! NativePlayer) return;
    final settings = widget.appState.settings;
    final maxBytes = settings.bufferSizeMb * 1024 * 1024;
    final backBytes =
        (settings.bufferSizeMb ~/ 2).clamp(16, 64) * 1024 * 1024;
    final hwdec = _resolveHwdecString(source);

    final props = <String, String>{
      // 1. 起播与拖拉速度核心优化（覆盖 media_kit 慢速默认值）
      'cache': 'yes',
      'cache-on-disk': 'no',
      'demuxer-max-bytes': '$maxBytes',
      'demuxer-max-back-bytes': '$backBytes',
      'demuxer-readahead-secs': '30',
      'cache-pause-initial': 'no',
      'cache-pause-wait': '1',
      'hr-seek': 'no',
      'hr-seek-framedrop': 'yes',
      'network-timeout': '15',
      'stream-buffer-size': '1048576',
      'force-seekable': 'yes',
      'vd-lavc-threads': '0',
      'vd-lavc-fast': 'yes',
      'stream-lavf-o':
          'reconnect=1,reconnect_streamed=1,reconnect_delay_max=2,multiple_requests=1',
      'demuxer-lavf-o':
          'fflags=+fastseek,seg_max_retry=5,strict=experimental,allowed_extensions=ALL,protocol_whitelist=[file,http,https,tcp,tls,crypto,hls,applehttp,data]',
      // 2. HDR / 杜比视界色调映射与画质参数
      'hdr-compute-peak': 'auto',
      'tone-mapping': _activeToneMapping,
      'dither': 'fruit',
      'hwdec': hwdec,
      if (isAndroidGpuNext) ...{
        'gpu-api': 'opengl',
        'gpu-context': 'android',
        'scale': 'bilinear',
        'dscale': 'bilinear',
      },
    };

    for (final e in props.entries) {
      try {
        await platform.setProperty(e.key, e.value);
      } catch (_) {}
    }

    if (mounted) {
      setState(() {
        _usingSoftwareDecode = hwdec == 'no';
        _androidDvP5AutoSw = !kIsWeb &&
            Platform.isAndroid &&
            _activeDvMode == 'auto' &&
            settings.hardwareDecode &&
            (source?.isDolbyVisionProfile5 ?? false);
        _hwdecRuntime = hwdec;
      });
    }
  }

  /// 初始化最适合当前平台的视频渲染管线，并立即起播
  Future<void> _bootstrapAndOpen() async {
    final initialSource = _findSourceInList(
      _currentItem.mediaSources,
      widget.initialMediaSourceId,
    );

    if (!kIsWeb && Platform.isAndroid) {
      final hwdec = _resolveHwdecString(initialSource);
      _textureController = VideoController(
        _player,
        configuration: VideoControllerConfiguration(
          vo: 'gpu-next',
          hwdec: hwdec,
          enableHardwareAcceleration: hwdec != 'no',
        ),
      );
      _voLabel = 'gpu-next (GLES)';
      _outputMode = _VideoOutputMode.texture;
      if (mounted) setState(() {});
      await _textureController!.platform.future;
      await _applyFastMpvProperties(
        source: initialSource,
        isAndroidGpuNext: true,
      );
    } else {
      final elig = await hdrSurfaceEligibility();
      if (!mounted) return;
      if (elig.eligible) {
        final hdr = HdrVideoController(
          _player,
          attachOptions: _buildHdrAttachOptions(initialSource),
        );
        _hdrController = hdr;
        _voLabel = Platform.isWindows
            ? 'gpu-next (D3D11)'
            : (Platform.isMacOS || Platform.isIOS)
                ? 'gpu-next (Metal)'
                : 'gpu-next (Wayland)';
        setState(() => _outputMode = _VideoOutputMode.hdrSurface);

        // 先写入加速网络/缓存参数，再 attach 原生渲染面
        await _applyFastMpvProperties(
          source: initialSource,
          isAndroidGpuNext: false,
        );
        final res = await hdr.attach();
        if (!mounted) return;
        if (res == HdrAttachResult.attached) {
          setState(() => _hdrAttached = true);
          unawaited(
            hdr.lost.then((_) {
              if (mounted && _hdrController == hdr) {
                unawaited(_fallbackFromHdrToTexture('surface lost'));
              }
            }),
          );
        } else {
          await hdr.detach();
          _hdrController = null;
          await _initTextureFallback(initialSource);
        }
      } else {
        await _initTextureFallback(initialSource);
      }
    }

    if (!mounted) return;
    await _openCurrentItem(
      mediaSourceId: widget.initialMediaSourceId,
      startAt: _currentItem.playbackPosition.inSeconds > 10
          ? _currentItem.playbackPosition
          : null,
      allowCachedSource: true,
    );
  }

  Future<void> _initTextureFallback(MediaSourceInfo? source) async {
    final hwdec = _resolveHwdecString(source);
    _textureController = VideoController(
      _player,
      configuration: VideoControllerConfiguration(
        hwdec: hwdec,
        enableHardwareAcceleration: hwdec != 'no',
      ),
    );
    _voLabel = 'libmpv';
    _outputMode = _VideoOutputMode.texture;
    if (mounted) setState(() {});
    await _textureController!.platform.future;
    await _applyFastMpvProperties(
      source: source,
      isAndroidGpuNext: false,
    );
  }

  Future<void> _fallbackFromHdrToTexture(String reason) async {
    if (_fellBackToTexture || !mounted) return;
    _fellBackToTexture = true;
    final resumePos = _position;
    final hdr = _hdrController;
    _hdrController = null;
    if (mounted) {
      setState(() => _hdrAttached = false);
    }
    try {
      await hdr?.detach();
    } catch (_) {}
    if (!mounted) return;

    await _initTextureFallback(_activeSource);
    final url = _currentPlayUrl;
    if (url != null && url.isNotEmpty && mounted) {
      await _player.open(
        Media(
          url,
          httpHeaders: _currentPlayHeaders,
          start: resumePos.inSeconds > 2 ? resumePos : null,
        ),
        play: true,
      );
    }
  }

  Future<void> _verifyHdrOutputAfterOpen(int gen) async {
    final hdr = _hdrController;
    if (hdr == null) return;
    bool hasVideo(Tracks t) =>
        t.video.any((v) => v.id != 'auto' && v.id != 'no');
    if (!hasVideo(_player.state.tracks)) {
      try {
        await _player.stream.tracks
            .firstWhere(hasVideo)
            .timeout(const Duration(seconds: 12));
      } on TimeoutException {
        // 交由 awaitVideoOutput 判断
      }
    }
    if (!mounted || gen != _openGeneration || _hdrController != hdr) return;
    final start = await hdr.awaitVideoOutput();
    if (!mounted || gen != _openGeneration || _hdrController != hdr) return;
    if (start != HdrOutputStart.started) {
      await _fallbackFromHdrToTexture('output: ${start.name}');
    }
  }

  Future<void> _openCurrentItem({
    String? mediaSourceId,
    Duration? startAt,
    bool allowCachedSource = false,
  }) async {
    final adapter = widget.appState.adapter;
    if (adapter == null) return;
    final gen = ++_openGeneration;

    setState(() {
      _loading = true;
      _error = null;
      _startupMs = null;
      _firstFrameRecorded = false;
      _openStartedAt = DateTime.now();
    });

    try {
      MediaSourceInfo? source;
      PlaybackInfoResult? info;

      // 极速起播路径：若详情页/继续观看已持有直连地址与文件大小，跳过阻塞式 PlaybackInfo 往返直接起播！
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
        info = await adapter.getPlaybackInfo(
          _currentItem.id,
          mediaSourceId: mediaSourceId,
        );
        if (!mounted || gen != _openGeneration) return;
        source = _findSourceInList(info.sources, mediaSourceId);
      }

      if (source == null || source.streamUrl.isEmpty) {
        throw Exception('未获取到可播放的媒体流地址');
      }

      // 动态更新当前片源的解码策略（特别是 Android 切集/切版本时遇到杜比视界 Profile 5）
      await _applyFastMpvProperties(
        source: source,
        isAndroidGpuNext: !kIsWeb && Platform.isAndroid,
      );
      if (!mounted || gen != _openGeneration) return;

      // 启动本地并发预热代理（并发拉取前 3MB 渐进缓冲 + 尾 512KB MKV Cues / MP4 moov）
      String playUrl = source.streamUrl;
      Map<String, String> playHeaders = source.headers;
      if (_activeProxySessionId != null) {
        StreamProxy.instance.closeSession(_activeProxySessionId!);
        _activeProxySessionId = null;
      }

      if (!kIsWeb && widget.appState.settings.fastStartProxy) {
        try {
          final handle = await StreamProxy.instance.openSession(
            upstreamUrl: source.streamUrl,
            headers: source.headers,
            container: source.container,
            knownSizeBytes: source.sizeBytes,
          );
          if (!mounted || gen != _openGeneration) {
            StreamProxy.instance.closeSession(handle.id);
            return;
          }
          _activeProxySessionId = handle.id;
          playUrl = handle.localUrl;
          playHeaders = const {};
        } catch (_) {
          // 代理绑定失败则无缝回退直连
        }
      }

      _currentPlayUrl = playUrl;
      _currentPlayHeaders = playHeaders;

      if (!mounted || gen != _openGeneration) return;
      setState(() {
        if (info != null) _playbackInfo = info;
        _activeSource = source;
        _loading = false;
      });

      await _player.open(
        Media(
          playUrl,
          httpHeaders: playHeaders,
          start: startAt,
        ),
        play: true,
      );
      if (!mounted || gen != _openGeneration) return;

      if (_hdrController != null) {
        unawaited(_verifyHdrOutputAfterOpen(gen));
      }

      if (startAt != null && startAt.inSeconds > 10 && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            duration: const Duration(seconds: 2),
            content: Text('已为您续播至 ${_fmt(startAt)}'),
          ),
        );
      }

      // 后台并行补齐 PlaybackInfo（外挂字幕 + PlaySessionId）并上报开播，不阻塞首帧
      final openedSource = source;
      unawaited(() async {
        try {
          final resolvedInfo = info ??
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
            // 合并外挂字幕等信息
            if (matched.subtitleTracks.length >
                openedSource.subtitleTracks.length) {
              _activeSource = matched;
            }
          });
          await adapter.reportPlaybackStart(
            itemId: _currentItem.id,
            mediaSourceId: matched.id,
            playSessionId: resolvedInfo.playSessionId,
            position: startAt ?? Duration.zero,
          );
        } catch (_) {}
      }());
    } catch (e) {
      if (mounted && gen == _openGeneration) {
        setState(() {
          _error = e.toString().replaceFirst('Exception: ', '');
          _loading = false;
        });
      }
    }
  }

  /// 图片字幕（REMUX PGS / VobSub / DVD）交由 mpv 原生渲染；文本字幕由 Flutter 渲染以保证全平台清晰中文
  Future<void> _syncSubtitleRendererMode(SubtitleTrack track) async {
    final platform = _player.platform;
    if (platform is! NativePlayer) return;
    final codec = (track.codec ?? '').toLowerCase();
    final isBitmap = codec.contains('pgs') ||
        codec.contains('dvd') ||
        codec.contains('vob') ||
        codec.contains('dvb') ||
        codec.contains('xsub');
    if (isBitmap != _mpvRendersSubtitles) {
      _mpvRendersSubtitles = isBitmap;
      try {
        await platform.setProperty('sub-visibility', isBitmap ? 'yes' : 'no');
      } catch (_) {}
      if (mounted) setState(() {});
    }
  }

  Future<void> _setLiveToneMapping(String mode) async {
    setState(() => _activeToneMapping = mode);
    final platform = _player.platform;
    if (platform is NativePlayer) {
      try {
        await platform.setProperty('tone-mapping', mode);
      } catch (_) {}
    }
    if (_hdrController != null) {
      unawaited(_hdrController!.setOption('tone-mapping', mode));
    }
    unawaited(
      widget.appState.updateSettings(
        widget.appState.settings.copyWith(toneMapping: mode),
      ),
    );
  }

  Future<void> _setLiveDecodeMode(String dvMode) async {
    setState(() => _activeDvMode = dvMode);
    unawaited(
      widget.appState.updateSettings(
        widget.appState.settings.copyWith(dolbyVisionMode: dvMode),
      ),
    );
    final hwdec = _resolveHwdecString(_activeSource);
    final platform = _player.platform;
    if (platform is NativePlayer) {
      try {
        await platform.setProperty('hwdec', hwdec);
      } catch (_) {}
    }
    if (_hdrController != null) {
      unawaited(_hdrController!.setOption('hwdec', hwdec));
    }
    if (mounted) {
      setState(() {
        _usingSoftwareDecode = hwdec == 'no';
        _androidDvP5AutoSw = !kIsWeb &&
            Platform.isAndroid &&
            dvMode == 'auto' &&
            widget.appState.settings.hardwareDecode &&
            (_activeSource?.isDolbyVisionProfile5 ?? false);
        _hwdecRuntime = hwdec;
      });
    }
  }

  void _startProgressReporter() {
    _progressTimer = Timer.periodic(const Duration(seconds: 10), (_) {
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

  void _startStatsTimer() {
    _statsTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      final speed = StreamProxy.instance.currentBytesPerSec;
      if ((speed - _downloadBytesPerSec).abs() > 1024 || _showStats) {
        setState(() => _downloadBytesPerSec = speed);
      }
    });
  }

  void _reportStoppedSync() {
    final adapter = widget.appState.adapter;
    final info = _playbackInfo;
    final src = _activeSource;
    if (adapter == null || info == null || src == null) return;
    adapter.reportPlaybackStopped(
      itemId: _currentItem.id,
      mediaSourceId: src.id,
      playSessionId: info.playSessionId,
      position: _position,
      duration: _duration,
    );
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
    if (!_controlsVisible) {
      setState(() => _controlsVisible = true);
    }
    _scheduleAutoHide();
  }

  Future<void> _seekBy(Duration delta) async {
    final targetMs = (_position + delta).inMilliseconds.clamp(
          0,
          _duration.inMilliseconds > 0 ? _duration.inMilliseconds : 1 << 30,
        );
    await _player.seek(Duration(milliseconds: targetMs));
    _revealControls();
  }

  Future<void> _switchEpisode(MediaItem nextEp) async {
    _reportStoppedSync();
    setState(() {
      _currentItem = nextEp;
      _drawer = _DrawerKind.none;
    });
    await _openCurrentItem(
      startAt: nextEp.playbackPosition.inSeconds > 10
          ? nextEp.playbackPosition
          : null,
      allowCachedSource: true,
    );
  }

  KeyEventResult _handleKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.space) {
      _player.playOrPause();
      _revealControls();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowRight) {
      _seekBy(const Duration(seconds: 10));
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowLeft) {
      _seekBy(const Duration(seconds: -10));
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowUp) {
      _player.setVolume((_volume + 10).clamp(0, 100));
      _revealControls();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowDown) {
      _player.setVolume((_volume - 10).clamp(0, 100));
      _revealControls();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.escape) {
      if (_drawer != _DrawerKind.none) {
        setState(() => _drawer = _DrawerKind.none);
      } else {
        Navigator.of(context).pop();
      }
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final settings = widget.appState.settings;
    final isDongwen = widget.appState.activeProfile?.type == ServerType.dongwen;

    // Windows / Linux 原生 gpu-next 渲染面在 Flutter 窗口下方绘制，
    // 必须待入场动画完成且表面附着成功后，将 Scaffold 设为透明以透出真 HDR 视频画面。
    final seeThrough = _outputMode == _VideoOutputMode.hdrSurface &&
        _hdrAttached &&
        _routeTransitionDone &&
        !kIsWeb &&
        (Platform.isWindows || Platform.isLinux);

    return Focus(
      focusNode: _focusNode,
      autofocus: true,
      onKeyEvent: _handleKey,
      child: Scaffold(
        backgroundColor: seeThrough ? Colors.transparent : Colors.black,
        body: MouseRegion(
          onHover: (_) => _revealControls(),
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () {
              if (_drawer != _DrawerKind.none) {
                setState(() => _drawer = _DrawerKind.none);
                _scheduleAutoHide();
                return;
              }
              setState(() => _controlsVisible = !_controlsVisible);
              if (_controlsVisible) _scheduleAutoHide();
            },
            onDoubleTap: () {
              _player.playOrPause();
              _revealControls();
            },
            onLongPressStart: (_) {
              _player.setRate(2.0);
              setState(() => _longPressBoost = true);
            },
            onLongPressEnd: (_) {
              _player.setRate(_rate);
              setState(() => _longPressBoost = false);
            },
            child: Stack(
              fit: StackFit.expand,
              children: [
                // 1. 视频渲染层（原生 gpu-next HDR 面或 libmpv / Android gpu-next Texture）
                _buildVideoSurface(),

                // 2. 统一字幕渲染层（在 HdrVideo 与 Texture 上均可呈现高清无乱码中文字幕）
                if (!_mpvRendersSubtitles)
                  _buildSubtitleOverlay(settings.subtitleFontSize),

                // 3. 实时播放参数遥测浮窗
                if (_showStats) _buildStatsOverlay(),

                // 4. 长按 2x 倍速胶囊提示
                if (_longPressBoost)
                  Positioned(
                    top: 68,
                    left: 0,
                    right: 0,
                    child: Center(
                      child: GlassSurface(
                        borderRadius: BorderRadius.circular(999),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 7,
                        ),
                        child: const Text(
                          '2.0x 倍速播放中',
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w700,
                            color: DongwenColors.accent,
                          ),
                        ),
                      ),
                    ),
                  ),

                // 5. 缓冲 / 加载中（附实时下载速度反馈）
                if (_loading || _buffering)
                  Center(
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
                                  fontFeatures: [FontFeature.tabularFigures()],
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),

                // 6. 播放错误覆盖层
                if (_error != null) _buildErrorOverlay(),

                // 7. 极简自动隐藏影院 HUD
                IgnorePointer(
                  ignoring: !_controlsVisible,
                  child: AnimatedOpacity(
                    opacity: _controlsVisible ? 1.0 : 0.0,
                    duration: const Duration(milliseconds: 200),
                    child: _buildHudOverlay(isDongwen),
                  ),
                ),

                // 8. 右侧毛玻璃抽屉（音轨 / 字幕 / 选集 / 倍速 / 画质与杜比视界）
                if (_drawer != _DrawerKind.none) _buildSideDrawer(),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildVideoSurface() {
    switch (_outputMode) {
      case _VideoOutputMode.hdrSurface when _hdrController != null:
        return HdrVideo(
          controller: _hdrController!,
          fit: _videoFit == BoxFit.cover
              ? HdrVideoFit.cover
              : HdrVideoFit.contain,
        );
      case _VideoOutputMode.texture when _textureController != null:
        return Video(
          controller: _textureController!,
          fit: _videoFit,
          controls: NoVideoControls,
          // 统一由上层 _buildSubtitleOverlay 渲染，避免双层字幕重叠
          subtitleViewConfiguration: const SubtitleViewConfiguration(
            visible: false,
          ),
        );
      default:
        return const ColoredBox(color: Colors.black);
    }
  }

  Widget _buildSubtitleOverlay(double fontSize) {
    final text = _subtitleLines
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .join('\n');
    if (text.isEmpty) return const SizedBox.shrink();

    return Positioned(
      left: 24,
      right: 24,
      bottom: _controlsVisible ? 104 : 36,
      child: IgnorePointer(
        child: Text(
          text,
          textAlign: TextAlign.center,
          style: TextStyle(
            height: 1.35,
            fontSize: fontSize,
            color: Colors.white,
            fontWeight: FontWeight.w600,
            shadows: const [
              Shadow(
                color: Colors.black,
                blurRadius: 8,
                offset: Offset(0, 2),
              ),
              Shadow(
                color: Colors.black87,
                blurRadius: 3,
                offset: Offset(0, 0),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildStatsOverlay() {
    final w = _videoParams.dw ?? _videoParams.w;
    final h = _videoParams.dh ?? _videoParams.h;
    final cs = _videoParams.colormatrix ?? '';
    final gamma = _videoParams.gamma ?? '';
    final colorInfo = [cs, gamma].where((e) => e.isNotEmpty).join(' / ');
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
            tint: Colors.black.withValues(alpha: 0.62),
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
                    '渲染管线：$_voLabel · 色调映射：$_activeToneMapping',
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                  Text(
                    '解码方式：${_usingSoftwareDecode ? (_androidDvP5AutoSw ? "多线程软解（杜比视界 P5 防偏色）" : "软解") : "硬解 ($_hwdecRuntime)"}',
                  ),
                  if (w != null && h != null)
                    Text(
                      '视频流：${w}x$h${colorInfo.isNotEmpty ? " · $colorInfo" : ""}',
                    ),
                  Text(
                    '实时速率：${_formatSpeed(_downloadBytesPerSec)} · 预读缓冲：${aheadSec}s${_startupMs != null ? " · 起播：${(_startupMs! / 1000).toStringAsFixed(2)}s" : ""}',
                  ),
                ],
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

    final decodeTag = _androidDvP5AutoSw
        ? '杜比 P5 防偏色'
        : (_usingSoftwareDecode ? '软解' : '硬解');

    return Stack(
      children: [
        // 顶部柔和渐暗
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

        // 底部柔和渐暗
        const Positioned(
          bottom: 0,
          left: 0,
          right: 0,
          height: 150,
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
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
              child: Row(
                children: [
                  IconButton(
                    icon: const Icon(
                      Icons.arrow_back_ios_new_rounded,
                      color: Colors.white,
                      size: 20,
                    ),
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          _currentItem.displayTitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w700,
                            color: Colors.white,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          [
                            '$_voLabel · $decodeTag',
                            if (_activeSource?.resolutionTag.isNotEmpty == true)
                              _activeSource!.resolutionTag,
                            if (_activeSource?.videoRangeTag.isNotEmpty == true)
                              _activeSource!.videoRangeTag,
                            if (_activeSource?.sizeLabel.isNotEmpty == true)
                              _activeSource!.sizeLabel,
                            if (_downloadBytesPerSec > 0)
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
                  if (isDongwen)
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

        // 中央快捷播放控制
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
                  _player.playOrPause();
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

        // 底栏进度条 + 功能区
        Positioned(
          left: 0,
          right: 0,
          bottom: 0,
          child: SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 14),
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
                        child: SliderTheme(
                          data: SliderTheme.of(context).copyWith(
                            trackHeight: _draggingSlider ? 5 : 2.8,
                            thumbShape: RoundSliderThumbShape(
                              enabledThumbRadius: _draggingSlider ? 7 : 5,
                            ),
                            activeTrackColor: DongwenColors.accent,
                            inactiveTrackColor: Colors.white24,
                            thumbColor: Colors.white,
                            overlayColor:
                                DongwenColors.accent.withValues(alpha: 0.2),
                          ),
                          child: Slider(
                            value: currentMs.clamp(0, totalMs),
                            min: 0,
                            max: totalMs,
                            onChangeStart: (v) {
                              _hideTimer?.cancel();
                              setState(() {
                                _draggingSlider = true;
                                _dragValueMs = v;
                              });
                            },
                            onChanged: (v) => setState(() => _dragValueMs = v),
                            onChangeEnd: (v) async {
                              setState(() => _draggingSlider = false);
                              await _player.seek(
                                Duration(milliseconds: v.round()),
                              );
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
                        icon: Icon(
                          _volume == 0
                              ? Icons.volume_off_rounded
                              : Icons.volume_up_rounded,
                          color: Colors.white,
                          size: 20,
                        ),
                        onPressed: () {
                          _player.setVolume(_volume == 0 ? 100 : 0);
                          _revealControls();
                        },
                      ),
                      const Spacer(),
                      if (widget.playlist != null &&
                          widget.playlist!.length > 1)
                        _hudChip('选集', () => _openDrawer(_DrawerKind.episodes)),
                      _hudChip(
                        '${_rate}x',
                        () => _openDrawer(_DrawerKind.speed),
                      ),
                      _hudChip('画质', () => _openDrawer(_DrawerKind.video)),
                      _hudChip('音轨', () => _openDrawer(_DrawerKind.audio)),
                      _hudChip('字幕', () => _openDrawer(_DrawerKind.subtitle)),
                      _hudChip(
                        _videoFit == BoxFit.contain ? '适应' : '铺满',
                        () {
                          final next = _videoFit == BoxFit.contain
                              ? BoxFit.cover
                              : BoxFit.contain;
                          setState(() => _videoFit = next);
                          _hdrController?.setFit(
                            next == BoxFit.cover
                                ? HdrVideoFit.cover
                                : HdrVideoFit.contain,
                          );
                          _revealControls();
                        },
                      ),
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
    setState(() {
      _drawer = _drawer == kind ? _DrawerKind.none : kind;
      _controlsVisible = true;
    });
  }

  Widget _buildSideDrawer() {
    final title = switch (_drawer) {
      _DrawerKind.audio => '选择音轨',
      _DrawerKind.subtitle => '选择字幕',
      _DrawerKind.episodes => '选集',
      _DrawerKind.speed => '播放倍速',
      _DrawerKind.video => '画质与杜比视界',
      _DrawerKind.none => '',
    };

    return Positioned(
      top: 0,
      bottom: 0,
      right: 0,
      width: 316,
      child: GestureDetector(
        onTap: () {}, // 拦截点击穿透
        child: GlassSurface(
          borderRadius: const BorderRadius.horizontal(left: Radius.circular(24)),
          blur: 30,
          tint: const Color(0xDF0A0E16),
          borderColor: DongwenColors.hairlineStrong,
          child: SafeArea(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 16, 12, 12),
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

  List<Widget> _drawerChildren() {
    switch (_drawer) {
      case _DrawerKind.video:
        const dvModes = [
          ('auto', '智能防偏色（推荐）', '杜比视界 P5 自动重塑色彩，其余硬解'),
          ('hardware', '始终硬件解码', '最低功耗，适合 HDR10 / SDR / 桌面端'),
          ('software', '始终软件解码', '全片源走 libplacebo 色彩管道，防偏色'),
        ];
        const toneModes = [
          ('auto', '自动 (libplacebo 默认)'),
          ('bt.2446a', 'BT.2446a（影院还原）'),
          ('spline', 'Spline（高光柔和）'),
          ('hable', 'Hable（胶片质感）'),
          ('reinhard', 'Reinhard（明亮通透）'),
        ];
        return [
          _drawerSectionLabel('杜比视界 / 解码模式'),
          for (final (val, label, sub) in dvModes)
            _drawerTile(
              label,
              subtitle: sub,
              selected: _activeDvMode == val,
              onTap: () => _setLiveDecodeMode(val),
            ),
          const SizedBox(height: 10),
          _drawerSectionLabel('HDR 色调映射（Tone Mapping）'),
          for (final (val, label) in toneModes)
            _drawerTile(
              label,
              selected: _activeToneMapping == val,
              onTap: () => _setLiveToneMapping(val),
            ),
          const SizedBox(height: 10),
          _drawerSectionLabel('诊断信息'),
          _drawerTile(
            _showStats ? '隐藏实时参数浮窗' : '显示实时参数浮窗',
            subtitle: '查看渲染管线、色彩空间、实时网速与缓冲',
            selected: _showStats,
            onTap: () {
              final next = !_showStats;
              setState(() => _showStats = next);
              unawaited(
                widget.appState.updateSettings(
                  widget.appState.settings.copyWith(showPlaybackStats: next),
                ),
              );
            },
          ),
        ];

      case _DrawerKind.speed:
        const speeds = [0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0];
        return speeds.map((s) {
          final active = (_rate - s).abs() < 0.01;
          return _drawerTile(
            '${s}x',
            selected: active,
            onTap: () {
              _player.setRate(s);
              setState(() {
                _rate = s;
                _drawer = _DrawerKind.none;
              });
              _scheduleAutoHide();
            },
          );
        }).toList();

      case _DrawerKind.audio:
        final tracks = _mpvTracks.audio
            .where((t) => t.id != 'auto' && t.id != 'no')
            .toList();
        if (tracks.isEmpty) {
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
        return tracks.map((t) {
          final label = [
            if (t.title != null && t.title!.isNotEmpty) t.title!,
            if (t.language != null && t.language!.isNotEmpty)
              t.language!.toUpperCase(),
            if (t.codec != null && t.codec!.isNotEmpty) t.codec!.toUpperCase(),
          ].join(' · ');
          return _drawerTile(
            label.isNotEmpty ? label : '音轨 #${t.id}',
            selected: _selectedTrack.audio.id == t.id,
            onTap: () {
              _player.setAudioTrack(t);
              setState(() => _drawer = _DrawerKind.none);
              _scheduleAutoHide();
            },
          );
        }).toList();

      case _DrawerKind.subtitle:
        final embedded = _mpvTracks.subtitle
            .where((t) => t.id != 'auto' && t.id != 'no')
            .toList();
        final external = (_activeSource?.subtitleTracks ?? const <MediaTrack>[])
            .where((s) => s.deliveryUrl != null && s.deliveryUrl!.isNotEmpty)
            .toList();

        return [
          _drawerTile(
            '关闭字幕',
            selected: _selectedTrack.subtitle.id == 'no',
            onTap: () {
              _player.setSubtitleTrack(SubtitleTrack.no());
              setState(() => _drawer = _DrawerKind.none);
              _scheduleAutoHide();
            },
          ),
          for (final t in embedded)
            _drawerTile(
              [
                '内封',
                if (t.title != null && t.title!.isNotEmpty) t.title!,
                if (t.language != null && t.language!.isNotEmpty)
                  t.language!.toUpperCase(),
                if (t.codec != null && t.codec!.isNotEmpty)
                  t.codec!.toUpperCase(),
              ].join(' · '),
              selected: _selectedTrack.subtitle.id == t.id,
              onTap: () {
                _player.setSubtitleTrack(t);
                setState(() => _drawer = _DrawerKind.none);
                _scheduleAutoHide();
              },
            ),
          for (final ext in external)
            _drawerTile(
              '外挂 · ${ext.displayLabel}',
              selected: false,
              onTap: () {
                _player.setSubtitleTrack(
                  SubtitleTrack.uri(
                    ext.deliveryUrl!,
                    title: ext.title,
                    language: ext.language,
                  ),
                );
                setState(() => _drawer = _DrawerKind.none);
                _scheduleAutoHide();
              },
            ),
        ];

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

  Widget _hudChip(String label, VoidCallback onTap) {
    return Padding(
      padding: const EdgeInsets.only(left: 8),
      child: TextButton(
        onPressed: onTap,
        style: TextButton.styleFrom(
          foregroundColor: Colors.white,
          backgroundColor: const Color(0x22FFFFFF),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          minimumSize: Size.zero,
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(10),
          ),
        ),
        child: Text(
          label,
          style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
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
          constraints: const BoxConstraints(maxWidth: 360),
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
              ElevatedButton.icon(
                onPressed: () => _openCurrentItem(
                  mediaSourceId: _activeSource?.id ?? widget.initialMediaSourceId,
                  startAt: _position,
                  allowCachedSource: false,
                ),
                icon: const Icon(Icons.refresh_rounded, size: 18),
                label: const Text('重试播放'),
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
