import 'dart:async';
import 'dart:io';

import 'package:dongwen_core/dongwen_core.dart' as dwc;
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show PlatformViewHitTestBehavior;
import 'package:flutter/services.dart';
import 'package:fvp/mdk.dart' as mdk;
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_hdr/media_kit_hdr.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../models/media_models.dart';
import '../services/playback_refresh_rate.dart';
import '../services/storage_service.dart';
import '../services/subtitle_helper.dart';

/// 播放引擎类型：
/// - [mdk]: libmdk (fvp) — Android 硬件杜比视界 P5/P7 + 全格式音频（DTS/TrueHD/AC3/EAC3）零掉帧默认内核
/// - [exo]: AndroidX Media3 ExoPlayer + Jellyfin FFmpeg 扩展 + SurfaceView 原生杜比视界直通（仅 Android）
/// - [mpv]: libmpv 0.41 + libplacebo (gpu-next) — Windows / Linux 默认旗舰内核，Android 内置完整 mpv-android 库
enum EngineKind {
  mdk,
  exo,
  mpv,
  core;

  String get shortTag => switch (this) {
        EngineKind.mdk => 'MDK',
        EngineKind.exo => 'EXO',
        EngineKind.mpv => 'MPV',
        EngineKind.core => 'CORE',
      };

  String get displayName => switch (this) {
        EngineKind.mdk => 'MDK（推荐 · 杜比硬解）',
        EngineKind.exo => 'EXO（安卓原生直通）',
        EngineKind.mpv => 'MPV（libplacebo 渲染）',
        EngineKind.core => 'Dongwen Core（自研内核）',
      };

  String get prefValue => name;

  static bool get _isMdkRegisteredOnCurrentPlatform =>
      !kIsWeb && (Platform.isAndroid || Platform.isWindows || Platform.isLinux);

  static bool get _isCoreAvailableOnCurrentPlatform =>
      !kIsWeb && Platform.isWindows;

  static List<EngineKind> availableOnCurrentPlatform() {
    if (!kIsWeb && Platform.isAndroid) {
      return const [EngineKind.mdk, EngineKind.exo, EngineKind.mpv];
    }
    if (!kIsWeb && Platform.isWindows) {
      return const [EngineKind.core, EngineKind.mpv, EngineKind.mdk];
    }
    if (_isMdkRegisteredOnCurrentPlatform) {
      return const [EngineKind.mpv, EngineKind.mdk];
    }
    // iOS / macOS 未注册 fvp，避免暴露 MDK 导致实际退化为系统 AVFoundation 误导用户
    return const [EngineKind.mpv];
  }

  static EngineKind resolve(String pref) {
    final p = pref.toLowerCase().trim();
    if (p == 'core' && _isCoreAvailableOnCurrentPlatform) return EngineKind.core;
    if (p == 'mdk' && _isMdkRegisteredOnCurrentPlatform) return EngineKind.mdk;
    if (p == 'mpv') return EngineKind.mpv;
    if (p == 'exo' && !kIsWeb && Platform.isAndroid) return EngineKind.exo;
    // auto：Windows 默认优先体验 Dongwen Core，Android 默认 MDK，其他端默认 MPV
    if (!kIsWeb && Platform.isWindows) return EngineKind.core;
    if (!kIsWeb && Platform.isAndroid) return EngineKind.mdk;
    return EngineKind.mpv;
  }
}

class EngineTrack {
  const EngineTrack({
    required this.id,
    required this.title,
    this.language = '',
    this.codec = '',
    this.channels,
    this.isBitmap = false,
  });

  final String id;
  final String title;
  final String language;
  final String codec;
  final int? channels;
  final bool isBitmap;

  String get displayLabel {
    final parts = <String>[
      if (title.isNotEmpty) title,
      if (language.isNotEmpty) language.toUpperCase(),
      if (codec.isNotEmpty) codec.toUpperCase(),
      if (channels != null && channels! > 0)
        channels == 6
            ? '5.1'
            : channels == 8
                ? '7.1'
                : channels == 2
                    ? '2.0'
                    : '${channels}ch',
    ];
    return parts.isNotEmpty ? parts.join(' · ') : '轨道 #$id';
  }
}

class EngineVideoInfo {
  const EngineVideoInfo({
    this.width = 0,
    this.height = 0,
    this.colorInfo = '',
    this.decoderLabel = '',
    this.pipelineLabel = '',
    this.isSoftwareDecode = false,
    this.dvP5AutoSw = false,
    this.frameRate,
  });

  final int width;
  final int height;

  /// 引擎读到的视频帧率（如 23.976），未知时为 null
  final double? frameRate;
  final String colorInfo;
  final String decoderLabel;
  final String pipelineLabel;
  final bool isSoftwareDecode;
  final bool dvP5AutoSw;
}

/// 统一三引擎播放抽象层（MDK / EXO / MPV 共用同一套 HUD、弹幕、AI 字幕与画中画逻辑）
abstract class DongwenPlayerEngine {
  EngineKind get kind;

  /// Windows / Linux 使用 media_kit_hdr 原生渲染面时需将 Scaffold 置为透明
  bool get requiresSeeThroughScaffold => false;

  /// 为 true 时由引擎本身绘制图形字幕（PGS/VobSub），关闭 Flutter 文本字幕叠层防止重影
  bool get engineDrawsSubtitles => false;

  /// Android EXO 原生 PlatformView 视图 ID（用于端侧 AI 防挡脸原生 PixelCopy 零拷贝抓帧）
  int? get exoPlatformViewId => null;

  /// 截取低分辨率当前播放帧（RGBA 字节）供端侧 AI 弹幕防挡脸推理；不支持的引擎返回 null
  Future<({Uint8List rgba, int width, int height})?> captureLowResFrame({
    int width = 256,
    int height = 144,
  }) async =>
      null;

  Stream<bool> get playingStream;
  Stream<bool> get bufferingStream;
  Stream<Duration> get positionStream;
  Stream<Duration> get durationStream;
  Stream<Duration> get bufferedStream;
  Stream<List<EngineTrack>> get audioTracksStream;
  Stream<List<EngineTrack>> get subtitleTracksStream;
  Stream<String> get activeAudioIdStream;
  Stream<String> get activeSubtitleIdStream;
  Stream<List<String>> get subtitleLinesStream;
  Stream<EngineVideoInfo> get videoInfoStream;
  Stream<String> get fatalErrorStream;
  Stream<String> get warningStream;
  Stream<void> get completedStream;
  Stream<void> get surfaceChangedStream;

  Future<void> initialize({
    required PlayerSettings settings,
    required MediaSourceInfo? initialSource,
    required String title,
  });

  Future<void> open({
    required String url,
    required Map<String, String> headers,
    required MediaSourceInfo? source,
    Duration? startAt,
    bool play = true,
  });

  Future<void> play();
  Future<void> pause();
  Future<void> playOrPause();
  Future<void> seek(Duration position);
  Future<void> setRate(double rate);
  Future<void> setVolume(double volume0To100);
  Future<void> setFit(BoxFit fit);
  Future<void> selectAudio(EngineTrack track);
  Future<void> selectSubtitle(EngineTrack? track);
  Future<void> loadExternalSubtitle({
    required String uriOrPath,
    required String title,
    required String language,
  });

  Future<void> setToneMapping(String mode) async {}
  Future<void> setDecodeMode(String dvMode, MediaSourceInfo? source) async {}
  Future<void> setSubtitleDelay(double delaySec) async {}

  Future<void> onAppBackground({required bool inPip});
  Future<void> onAppResume({
    required Duration resumePosition,
    required bool wasPlaying,
  });

  Widget buildVideoView({
    required BoxFit fit,
    required bool routeTransitionDone,
  });

  Future<void> dispose();

  static DongwenPlayerEngine create(EngineKind kind) => switch (kind) {
        EngineKind.mdk => MdkPlayerEngine(),
        EngineKind.exo => ExoPlayerEngine(),
        EngineKind.mpv => MpvPlayerEngine(),
        EngineKind.core => DongwenCorePlayerEngine(),
      };
}

bool _isBitmapSubtitleCodec(String codec) {
  final c = codec.toLowerCase();
  return c.contains('pgs') ||
      c.contains('dvd') ||
      c.contains('vob') ||
      c.contains('dvb') ||
      c.contains('xsub');
}

// =============================================================================
// 1. MDK 播放引擎（fvp / libmdk）
// =============================================================================
bool _isLocalLoopbackUrl(String url) {
  final uri = Uri.tryParse(url);
  if (uri == null) return false;
  final h = uri.host.toLowerCase();
  return h == '127.0.0.1' || h == 'localhost' || h == '::1';
}

class MdkPlayerEngine extends DongwenPlayerEngine {
  @override
  EngineKind get kind => EngineKind.mdk;

  final _playingCtrl = StreamController<bool>.broadcast();
  final _bufferingCtrl = StreamController<bool>.broadcast();
  final _positionCtrl = StreamController<Duration>.broadcast();
  final _durationCtrl = StreamController<Duration>.broadcast();
  final _bufferedCtrl = StreamController<Duration>.broadcast();
  final _audioTracksCtrl = StreamController<List<EngineTrack>>.broadcast();
  final _subtitleTracksCtrl = StreamController<List<EngineTrack>>.broadcast();
  final _activeAudioCtrl = StreamController<String>.broadcast();
  final _activeSubCtrl = StreamController<String>.broadcast();
  final _subtitleLinesCtrl = StreamController<List<String>>.broadcast();
  final _videoInfoCtrl = StreamController<EngineVideoInfo>.broadcast();
  final _fatalErrCtrl = StreamController<String>.broadcast();
  final _warnCtrl = StreamController<String>.broadcast();
  final _completedCtrl = StreamController<void>.broadcast();
  final _surfaceCtrl = StreamController<void>.broadcast();

  @override
  Stream<bool> get playingStream => _playingCtrl.stream;
  @override
  Stream<bool> get bufferingStream => _bufferingCtrl.stream;
  @override
  Stream<Duration> get positionStream => _positionCtrl.stream;
  @override
  Stream<Duration> get durationStream => _durationCtrl.stream;
  @override
  Stream<Duration> get bufferedStream => _bufferedCtrl.stream;
  @override
  Stream<List<EngineTrack>> get audioTracksStream => _audioTracksCtrl.stream;
  @override
  Stream<List<EngineTrack>> get subtitleTracksStream =>
      _subtitleTracksCtrl.stream;
  @override
  Stream<String> get activeAudioIdStream => _activeAudioCtrl.stream;
  @override
  Stream<String> get activeSubtitleIdStream => _activeSubCtrl.stream;
  @override
  Stream<List<String>> get subtitleLinesStream => _subtitleLinesCtrl.stream;
  @override
  Stream<EngineVideoInfo> get videoInfoStream => _videoInfoCtrl.stream;
  @override
  Stream<String> get fatalErrorStream => _fatalErrCtrl.stream;
  @override
  Stream<String> get warningStream => _warnCtrl.stream;
  @override
  Stream<void> get completedStream => _completedCtrl.stream;
  @override
  Stream<void> get surfaceChangedStream => _surfaceCtrl.stream;

  static const MethodChannel _fvpChannel = MethodChannel('fvp');

  mdk.Player? _player;
  PlayerSettings _settings = const PlayerSettings();
  String _activeDvMode = 'auto';
  final List<StreamSubscription<dynamic>> _subs = [];
  Timer? _pollTimer;
  Timer? _subSyncTimer;
  bool _disposed = false;
  bool _playing = false;
  bool _userPausedAfterOpen = false;
  bool _hasLoadedVideo = false;
  bool _suppressErrors = false;
  bool _drawsSubtitles = false;
  double _videoWidth = 1920;
  double _videoHeight = 1080;
  int _activeTexWidth = 0;
  int _activeTexHeight = 0;
  bool _textureResizeInFlight = false;
  bool _textureUpgradedOnce = false;
  String _lastUrl = '';
  Map<String, String> _lastHeaders = const {};
  MediaSourceInfo? _lastSource;
  String _decoderName = 'AMediaCodec';
  final TimedSubtitleScheduler _subScheduler = TimedSubtitleScheduler();
  List<String> _lastEmittedSubLines = const [];
  double _subtitleDelaySec = 0.0;
  bool _usingExternalSubtitle = false;
  int _seekSerial = 0;
  bool _isBuffering = false;
  int _lastPolledPosMs = -1;
  int _posAdvanceTicks = 0;
  double _playbackRate = 1.0;

  /// 判断目标寻址时间是否真实落在 MDK 已缓存的时间段内（留 1.5s 安全余量），
  /// 仅当命中缓存段时才启用 SeekFlag.inCache，避免跨段/未缓存短跳命中残缺缓存导致卡顿。
  @visibleForTesting
  static mdk.SeekFlag resolveSeekFlags({
    required int targetMs,
    required List<({int startMs, int endMs})> bufferedRanges,
  }) {
    for (final r in bufferedRanges) {
      if (targetMs >= r.startMs && targetMs <= r.endMs - 1500) {
        return const mdk.SeekFlag(mdk.SeekFlag.defaultFlags);
      }
    }
    return const mdk.SeekFlag(mdk.SeekFlag.fromStart | mdk.SeekFlag.keyFrame);
  }

  /// 判断是否需要补发二次关键帧寻址：
  /// 若首次寻址已成功（ret >= 0）且已离开旧位置，即使因长 GOP 关键帧间隔与目标差 15–25s 也不重复冲刷解码器。
  @visibleForTesting
  static bool shouldRetrySeek({
    required int ret,
    required int targetMs,
    required int prevPosMs,
    required int currentPosMs,
  }) {
    if (ret < 0) {
      return currentPosMs < 0 || (currentPosMs - targetMs).abs() > 15000;
    }
    if ((ret - targetMs).abs() > 25000) {
      final stuckAtPrev = prevPosMs >= 0 && (ret - prevPosMs).abs() < 3000;
      return stuckAtPrev;
    }
    return false;
  }

  void _emitBuffering(bool v) {
    if (_disposed || _bufferingCtrl.isClosed) return;
    if (_isBuffering == v) return;
    _isBuffering = v;
    _bufferingCtrl.add(v);
  }

  @override
  bool get engineDrawsSubtitles => _drawsSubtitles;

  List<String> _resolveVideoDecoders(
    PlayerSettings settings, {
    String? dvModeOverride,
  }) {
    final dvMode = dvModeOverride ?? _activeDvMode;
    if (!settings.hardwareDecode || dvMode == 'software') {
      return const ['FFmpeg', 'dav1d'];
    }
    if (Platform.isAndroid) {
      return const ['AMediaCodec', 'FFmpeg', 'dav1d'];
    }
    if (Platform.isWindows) {
      return const ['MFT:d3d=11', 'D3D11', 'DXVA', 'CUDA', 'FFmpeg', 'dav1d'];
    }
    return const ['VAAPI', 'CUDA', 'VDPAU', 'FFmpeg', 'dav1d'];
  }

  @override
  Future<void> initialize({
    required PlayerSettings settings,
    required MediaSourceInfo? initialSource,
    required String title,
  }) async {
    _settings = settings;
    _activeDvMode = settings.dolbyVisionMode;
    final p = mdk.Player();
    _player = p;

    p.setProperty('video.decoder', 'shader_resource=0');
    p.setProperty('avformat.strict', 'experimental');
    p.setProperty('avformat.safe', '0');
    // 不强制 avformat.fflags=+fastseek：部分 VBR MKV/TS 在 fastseek 下会跳到非对齐字节偏移，引起寻址后音画失步与一帧一帧卡顿
    // 4MB 探测窗与 StreamProxy 首块完美对齐（0ms 命中），彻底杜绝多音轨/30+ 字幕 4K MKV 探测失败
    p.setProperty('avformat.probesize', '4194304');
    p.setProperty('avformat.analyzeduration', '2000000');
    p.setProperty('avformat.extension_picky', '0');
    p.setProperty('avformat.allowed_segment_extensions', 'ALL');
    // 1. libmdk 默认 I/O 超时仅 10s（超时会直接卸载媒体），大尾置 moov / 冷寻址极易误报超时，统一提至 30s
    p.setProperty('timeout', '30000');
    p.setProperty('avio.rw_timeout', '30000000');
    // 2. 禁用 libmdk 默认 error=1 静默会话重启（否则瞬态 I/O 断流会把播放静默弹回片头 00:00！）
    p.setProperty('error', '0');
    // 3. 保留 avio.reconnect=1 兜底瞬态断流恢复，同时禁用 reconnect_streamed/reconnect_at_eof/multiple_requests 杜绝重连风暴
    p.setProperty('avio.reconnect', '1');
    p.setProperty('avio.reconnect_at_eof', '0');
    p.setProperty('avio.reconnect_streamed', '0');
    p.setProperty('avio.reconnect_delay_max', '2');
    p.setProperty('avio.multiple_requests', '0');
    // 后台 StreamProxy 已提供 256–512MB 磁盘+内存超深缓冲，MDK 自身保持轻量 2 段 + 15s 内存包缓冲，
    // 彻底避免 16 段/90s 在安卓 4K REMUX 下 OOM 或拖拽合并包缓存锁死！
    p.setProperty('demux.buffer.ranges', '2');
    p.setProperty('subtitle.seek_on_switch', '0');
    p.setProperty(
      'avio.protocol_whitelist',
      'file,ftp,rtmp,http,https,tls,rtp,tcp,udp,crypto,httpproxy,data,concatf,concat,subfile',
    );
    // 默认文本字幕通过 onSubtitleText 回调给 Flutter 统一渲染高清中文；图形字幕时切为 '1'
    p.setProperty('subtitle', '0');
    // 起播/寻址最小缓冲保持 1000ms（libmdk 默认值），确保 4K REMUX 至少攒够关键帧与 B 帧重排窗口再恢复解码，避免 500ms 反复欠载一帧一帧卡顿
    p.setBufferRange(min: 1000, max: 15000);

    final decoders = _resolveVideoDecoders(settings);
    p.videoDecoders = decoders;
    _decoderName = decoders.first;

    p.onSubtitleText((double start, double end, List<String> lines) {
      if (_disposed || _drawsSubtitles) return;
      final curPosSec = p.position >= 0 ? (p.position / 1000.0) : 0.0;
      _subScheduler.addCue(
        startSec: start,
        endSec: end,
        rawLines: lines,
        currentPosSec: curPosSec,
      );
      _syncSubtitles(p);
    });

    _subs.add(
      p.onStateChanged.listen((ev) {
        if (_disposed) return;
        _playing = ev.newValue == mdk.PlaybackState.playing;
        _playingCtrl.add(_playing);
        if (ev.newValue == mdk.PlaybackState.stopped &&
            p.mediaStatus.test(mdk.MediaStatus.end)) {
          _completedCtrl.add(null);
        }
      }),
    );

    _subs.add(
      p.onMediaStatus.listen((ev) {
        if (_disposed) return;
        final st = ev.newValue;
        final isBuf = st.test(mdk.MediaStatus.buffering) ||
            st.test(mdk.MediaStatus.loading) ||
            st.test(mdk.MediaStatus.stalled);
        _emitBuffering(isBuf && !st.test(mdk.MediaStatus.buffered));

        if (!ev.oldValue.test(mdk.MediaStatus.loaded) &&
            st.test(mdk.MediaStatus.loaded)) {
          _hasLoadedVideo = true;
          _emitMediaInfo(p);
        }
        // 已成功加载过视频后，外挂字幕/瞬态 seek 引起的 MediaStatus.invalid 绝不再弹全屏致命错误框遮挡播放！
        if (st.test(mdk.MediaStatus.invalid) &&
            !_suppressErrors &&
            !_hasLoadedVideo) {
          _fatalErrCtrl.add('MDK 引擎无法加载当前媒体流，可点击切换 EXO 或 MPV 引擎重试');
        }
      }),
    );

    _subs.add(
      p.onEvent.listen((ev) {
        if (_disposed) return;
        if (ev.category == 'decoder.video' && ev.detail.isNotEmpty) {
          _decoderName = ev.detail;
          _emitVideoInfo(p);
        } else if (ev.category == 'reader.buffering') {
          _emitBuffering(ev.error < 100);
        }
      }),
    );

    p.textureId.addListener(_onTextureChanged);

    _pollTimer = Timer.periodic(const Duration(milliseconds: 350), (_) {
      if (_disposed) return;
      final posMs = p.position;
      if (posMs >= 0) {
        if (_playing && _lastPolledPosMs >= 0 && posMs - _lastPolledPosMs >= 120) {
          _posAdvanceTicks++;
          if (_isBuffering && _posAdvanceTicks >= 2) {
            _emitBuffering(false);
          }
        } else if (posMs != _lastPolledPosMs) {
          _posAdvanceTicks = 0;
        }
        _lastPolledPosMs = posMs;
        _positionCtrl.add(Duration(milliseconds: posMs));
        int bufEndMs = posMs;
        final bufMs = p.buffered();
        if (bufMs > 0) {
          bufEndMs = posMs + bufMs;
        }
        try {
          for (final r in p.bufferedTimeRanges()) {
            final rs = r.start.inMilliseconds;
            final re = r.end.inMilliseconds;
            if (rs <= posMs + 2000 && re > bufEndMs) {
              bufEndMs = re;
            }
          }
        } catch (_) {}
        _bufferedCtrl.add(Duration(milliseconds: bufEndMs));
        _syncSubtitles(p);
      }
    });

    // 60ms 轻量级字幕时间轴同步节拍（仅在队列非空且有文本字幕时触发，精度 ±30ms，零多余重建）
    _subSyncTimer = Timer.periodic(const Duration(milliseconds: 60), (_) {
      if (_disposed || _drawsSubtitles) return;
      if (!_subScheduler.isNotEmpty && _lastEmittedSubLines.isEmpty) return;
      _syncSubtitles(p);
    });

    _emitVideoInfo(p);
  }

  void _syncSubtitles(mdk.Player p) {
    if (_disposed || _drawsSubtitles || _subtitleLinesCtrl.isClosed) return;
    final posMs = p.position;
    if (posMs < 0) return;
    final active = _subScheduler.activeLinesAt(
      posMs / 1000.0,
      delaySec: _subtitleDelaySec,
    );
    if (!listEquals(active, _lastEmittedSubLines)) {
      _lastEmittedSubLines = active;
      _subtitleLinesCtrl.add(active);
    }
  }

  void _clearSubtitles() {
    _subScheduler.clear();
    if (_lastEmittedSubLines.isNotEmpty) {
      _lastEmittedSubLines = const [];
    }
    if (!_subtitleLinesCtrl.isClosed) {
      _subtitleLinesCtrl.add(const []);
    }
  }

  void _onTextureChanged() {
    if (!_disposed && !_surfaceCtrl.isClosed) {
      _surfaceCtrl.add(null);
    }
  }

  void _emitMediaInfo(mdk.Player p) {
    try {
      final info = p.mediaInfo;
      if (info.duration > 0) {
        _durationCtrl.add(Duration(milliseconds: info.duration));
      }
      final videos = info.video;
      if (videos != null && videos.isNotEmpty) {
        final v = videos.first.codec;
        if (v.width > 0 && v.height > 0) {
          _videoWidth = v.width.toDouble();
          _videoHeight = (v.height / (v.par > 0 ? v.par : 1.0));
          final (wantW, wantH) = _resolveSafeTextureSize();
          if (_hasLoadedVideo &&
              !_textureUpgradedOnce &&
              !_textureResizeInFlight &&
              _activeTexWidth > 0 &&
              (p.textureId.value ?? -1) >= 0 &&
              (wantW > _activeTexWidth + 64 || wantH > _activeTexHeight + 64)) {
            unawaited(_upgradeTextureResolutionIfNeeded(p, wantW, wantH));
          }
        }
      }

      final audios = <EngineTrack>[];
      final rawAudios = info.audio ?? const <mdk.AudioStreamInfo>[];
      for (int i = 0; i < rawAudios.length; i++) {
        final a = rawAudios[i];
        audios.add(
          EngineTrack(
            id: '$i',
            title: a.metadata['title'] ?? '',
            language: a.metadata['language'] ?? '',
            codec: a.codec.codec,
            channels: a.codec.channels > 0 ? a.codec.channels : null,
          ),
        );
      }
      _audioTracksCtrl.add(audios);
      if (audios.isNotEmpty) {
        final activeIdx = p.activeAudioTracks.isNotEmpty
            ? p.activeAudioTracks.first
            : 0;
        _activeAudioCtrl.add('$activeIdx');
      }

      final subs = <EngineTrack>[];
      final rawSubs = info.subtitle ?? const <mdk.SubtitleStreamInfo>[];
      for (int i = 0; i < rawSubs.length; i++) {
        final s = rawSubs[i];
        final codec = s.codec.codec;
        subs.add(
          EngineTrack(
            id: '$i',
            title: s.metadata['title'] ?? '',
            language: s.metadata['language'] ?? '',
            codec: codec,
            isBitmap: _isBitmapSubtitleCodec(codec),
          ),
        );
      }
      _subtitleTracksCtrl.add(subs);
      if (subs.isNotEmpty && p.activeSubtitleTracks.isNotEmpty) {
        final activeIdx = p.activeSubtitleTracks.first;
        _activeSubCtrl.add('$activeIdx');
        if (activeIdx >= 0 && activeIdx < subs.length) {
          _syncSubtitleDrawMode(subs[activeIdx].isBitmap);
        }
      }
      _emitVideoInfo(p);
    } catch (_) {}
  }

  void _syncSubtitleDrawMode(bool bitmap) {
    final p = _player;
    if (p == null || _disposed) return;
    if (_drawsSubtitles != bitmap) {
      _drawsSubtitles = bitmap;
      p.setProperty('subtitle', bitmap ? '1' : '0');
      p.setProperty(
        'subtitle.delay',
        bitmap ? _subtitleDelaySec.toStringAsFixed(2) : '0',
      );
      if (bitmap) {
        _clearSubtitles();
      }
      _surfaceCtrl.add(null);
    }
  }

  void _emitVideoInfo(mdk.Player p) {
    String color = '';
    try {
      final v = p.mediaInfo.video;
      if (v != null && v.isNotEmpty) {
        final vc = v.first.codec;
        final parts = <String>[
          if (vc.doviProfile > 0) 'DV P${vc.doviProfile}',
          if (vc.colorSpace != mdk.ColorSpace.unknown) vc.colorSpace.name,
        ];
        color = parts.join(' / ');
      }
    } catch (_) {}
    final isSw = _decoderName.toLowerCase().contains('ffmpeg') ||
        _decoderName.toLowerCase().contains('dav1d');
    double? fps;
    try {
      final v = p.mediaInfo.video;
      if (v != null && v.isNotEmpty && v.first.codec.frameRate > 0) {
        fps = v.first.codec.frameRate;
      }
    } catch (_) {}
    if (!_videoInfoCtrl.isClosed) {
      _videoInfoCtrl.add(
        EngineVideoInfo(
          width: _videoWidth.round(),
          height: _videoHeight.round(),
          colorInfo: color,
          decoderLabel: _decoderName,
          pipelineLabel: 'MDK ($_decoderName)',
          isSoftwareDecode: isSw,
          frameRate: fps,
        ),
      );
    }
  }

  @override
  Future<void> open({
    required String url,
    required Map<String, String> headers,
    required MediaSourceInfo? source,
    Duration? startAt,
    bool play = true,
  }) async {
    final p = _player;
    if (p == null || _disposed) return;
    _lastUrl = url;
    _lastHeaders = headers;
    _lastSource = source;
    // 复用同一 mdk.Player 切集（尤其上一集 MediaStatus.end 结束连播）前先显式停稳旧解复用/解码管线，
    // 避免 prepare() 竞态返回 -1 或 updateTexture() 等旧状态超时 1.2s
    if (_hasLoadedVideo || p.state != mdk.PlaybackState.stopped) {
      try {
        p.state = mdk.PlaybackState.stopped;
        p.waitFor(mdk.PlaybackState.stopped, timeout: 1000);
      } catch (_) {}
    }
    _hasLoadedVideo = false;
    final hintVideo = (source != null && source.videoTracks.isNotEmpty)
        ? source.videoTracks.first
        : null;
    _videoWidth =
        (hintVideo?.width ?? 0) > 16 ? hintVideo!.width!.toDouble() : 1920;
    _videoHeight =
        (hintVideo?.height ?? 0) > 16 ? hintVideo!.height!.toDouble() : 1080;
    _activeTexWidth = 0;
    _activeTexHeight = 0;
    _textureUpgradedOnce = false;
    _lastPolledPosMs = -1;
    _posAdvanceTicks = 0;
    _userPausedAfterOpen = !play;
    _subtitleDelaySec = 0.0;
    p.setProperty('subtitle.delay', '0');
    if (_usingExternalSubtitle) {
      _usingExternalSubtitle = false;
      p.setMedia('', mdk.MediaType.subtitle);
    }
    _clearSubtitles();
    _emitBuffering(true);

    if (headers.isNotEmpty) {
      final buf = StringBuffer();
      headers.forEach((k, v) => buf.write('$k: $v\r\n'));
      p.setProperty('avio.headers', buf.toString());
    } else {
      p.setProperty('avio.headers', '');
    }

    final isLocalProxy = _isLocalLoopbackUrl(url);
    p.setProperty('avio.reconnect', '1');
    p.setProperty('avio.reconnect_at_eof', '0');
    p.setProperty('avio.reconnect_streamed', '0');
    p.setProperty('avio.reconnect_delay_max', isLocalProxy ? '2' : '3');
    p.setProperty('avio.multiple_requests', '0');

    p.media = url;
    final startMs = (startAt?.inMilliseconds ?? 0).clamp(0, 1 << 30);

    // v2.2.4 极速直达续播 + 100% 防黑屏双保险：
    // 1. 直接 prepare(position: startMs, fast | keyFrame)，彻底消除过去 prepare(0) 额外拉 10–14MB 片头
    //    再 seek 的双重耗时（中间续播由 9–12s 降至 1.5–3s）。
    // 2. 若个别非标准封装直跳失败，自动回退 prepare(0) + 纹理就绪后 seek(startMs)。
    // 3. 绑定纹理时手机端对 4K RGBA 纹理限制最长边 2560px 降低 SurfaceFlinger GPU 压力，
    //    且若 fvp 内部 _videoSize 被毒化导致 updateTexture 返回 -1，立刻通过 CreateRT 兜底建纹理，
    //    100% 免疫「有声有字幕但黑屏」。
    bool needsFallbackSeek = false;
    var prepRes = await p
        .prepare(
          position: startMs,
          flags: const mdk.SeekFlag(mdk.SeekFlag.defaultFlags),
        )
        .timeout(const Duration(seconds: 30), onTimeout: () => -1);
    if (_disposed) return;

    if (prepRes < 0 && startMs > 0) {
      needsFallbackSeek = true;
      prepRes = await p
          .prepare(
            position: 0,
            flags: const mdk.SeekFlag(mdk.SeekFlag.defaultFlags),
          )
          .timeout(const Duration(seconds: 30), onTimeout: () => -1);
      if (_disposed) return;
    }

    if (prepRes < 0) {
      if (!_suppressErrors) {
        _fatalErrCtrl.add('MDK 加载流失败（代码 $prepRes），可切换 EXO 或 MPV 引擎');
      }
      return;
    }

    _hasLoadedVideo = true;
    // 先在发射轨道列表前选好首选内封字幕（设置 activeSubtitleTracks 仅触发一次），避免 player_screen 重复切换触发二次 seek
    _preselectEmbeddedSubtitle(p);
    _emitMediaInfo(p);

    final (texW, texH) = _resolveSafeTextureSize();
    int texId = -1;
    try {
      texId = await p
          .updateTexture(width: texW, height: texH)
          .timeout(const Duration(milliseconds: 1200), onTimeout: () => -1);
    } catch (_) {
      texId = -1;
    }
    if (_disposed) return;

    if (texId < 0) {
      try {
        final prevTex = p.textureId.value ?? -1;
        if (prevTex >= 0) {
          try {
            await _fvpChannel.invokeMethod<void>('ReleaseRT', {
              'player': p.nativeHandle,
              'texture': prevTex,
            });
          } catch (_) {}
        }
        final fallbackTex = await _fvpChannel.invokeMethod<int>('CreateRT', {
          'player': p.nativeHandle,
          'width': texW,
          'height': texH,
          'tunnel': false,
        });
        if (fallbackTex != null && fallbackTex >= 0 && !_disposed) {
          texId = fallbackTex;
          p.textureId.value = fallbackTex;
        }
      } catch (_) {}
    }
    if (_disposed) return;

    if (texId >= 0) {
      _activeTexWidth = texW;
      _activeTexHeight = texH;
    }
    _surfaceCtrl.add(null);

    if (needsFallbackSeek && startMs > 0) {
      _emitBuffering(true);
      try {
        await p
            .seek(
              position: startMs,
              flags: const mdk.SeekFlag(
                mdk.SeekFlag.fromStart | mdk.SeekFlag.keyFrame,
              ),
            )
            .timeout(const Duration(seconds: 15), onTimeout: () => -1);
      } catch (_) {}
      if (_disposed) return;
    }

    if ((_playbackRate - 1.0).abs() > 0.001) {
      p.playbackRate = _playbackRate;
    }
    p.state = play ? mdk.PlaybackState.playing : mdk.PlaybackState.paused;
    _playing = play;
    _playingCtrl.add(play);
    _emitBuffering(false);
    _surfaceCtrl.add(null);

    if (play) {
      Future<void>.delayed(const Duration(milliseconds: 220), () {
        if (!_disposed &&
            !_userPausedAfterOpen &&
            _player == p &&
            p.state != mdk.PlaybackState.playing) {
          p.state = mdk.PlaybackState.playing;
        }
      });
    }
  }

  /// 保留视频完整原生分辨率（最高 4096×4096，偶数对齐），彻底告别手机端将 4K 强压到 2560px 再二次缩放发糊
  @visibleForTesting
  static (int, int) computeNativeTextureSize(
    double videoWidth,
    double videoHeight,
  ) {
    final w = videoWidth > 16 ? videoWidth : 1920.0;
    final h = videoHeight > 16 ? videoHeight : 1080.0;
    final evenW = ((w.round() ~/ 2) * 2).clamp(16, 4096);
    final evenH = ((h.round() ~/ 2) * 2).clamp(16, 4096);
    return (evenW, evenH);
  }

  (int, int) _resolveSafeTextureSize() =>
      computeNativeTextureSize(_videoWidth, _videoHeight);

  Future<void> _upgradeTextureResolutionIfNeeded(
    mdk.Player p,
    int wantW,
    int wantH,
  ) async {
    if (_disposed || _textureResizeInFlight || _textureUpgradedOnce || _player != p) return;
    _textureUpgradedOnce = true;
    _textureResizeInFlight = true;
    try {
      final tid = await p
          .updateTexture(width: wantW, height: wantH)
          .timeout(const Duration(milliseconds: 1200), onTimeout: () => -1);
      if (!_disposed && _player == p && tid >= 0) {
        _activeTexWidth = wantW;
        _activeTexHeight = wantH;
        _surfaceCtrl.add(null);
      }
    } catch (_) {
    } finally {
      _textureResizeInFlight = false;
    }
  }

  void _preselectEmbeddedSubtitle(mdk.Player p) {
    try {
      final pref = _settings.subtitlePref;
      if (pref == 'off') {
        p.activeSubtitleTracks = const [-1];
        _syncSubtitleDrawMode(false);
        _activeSubCtrl.add('no');
        return;
      }
      final rawSubs = p.mediaInfo.subtitle ?? const <mdk.SubtitleStreamInfo>[];
      if (rawSubs.isEmpty) return;
      final candidates = <SubtitleCandidate>[];
      for (int i = 0; i < rawSubs.length; i++) {
        final s = rawSubs[i];
        candidates.add(
          SubtitleCandidate(
            id: '$i',
            title: s.metadata['title'] ?? '',
            language: s.metadata['language'] ?? '',
            codec: s.codec.codec,
            isExternal: false,
          ),
        );
      }
      final best = SubtitleHelper.pickPreferredSubtitle(candidates, pref: pref);
      if (best != null) {
        final idx = int.tryParse(best.id);
        if (idx != null && idx >= 0 && idx < rawSubs.length) {
          final isBitmap = _isBitmapSubtitleCodec(rawSubs[idx].codec.codec);
          _syncSubtitleDrawMode(isBitmap);
          p.activeSubtitleTracks = [idx];
          _activeSubCtrl.add('$idx');
        }
      }
    } catch (_) {}
  }

  @override
  Future<void> play() async {
    final p = _player;
    if (p == null || _disposed) return;
    _userPausedAfterOpen = false;
    // 暂停恢复播放前显式重申正常倍速，防止 AMediaCodec 暂停再播时停留在异常步进/卡帧状态
    if ((p.playbackRate - _playbackRate).abs() > 0.01) {
      p.playbackRate = _playbackRate;
    }
    p.state = mdk.PlaybackState.playing;
  }

  @override
  Future<void> pause() async {
    final p = _player;
    if (p == null || _disposed) return;
    _userPausedAfterOpen = true;
    p.state = mdk.PlaybackState.paused;
  }

  @override
  Future<void> playOrPause() async {
    if (_playing) {
      await pause();
    } else {
      await play();
    }
  }

  @override
  Future<void> seek(Duration position) async {
    final p = _player;
    if (p == null || _disposed) return;
    final serial = ++_seekSerial;
    final targetMs = position.inMilliseconds.clamp(0, 1 << 30);
    // 拖拽瞬间先清空屏幕旧台词，但完整保留 _subScheduler 缓存队列，
    // 确保外挂/AI 字幕（pos=0 已 EOF）与回退 inCache 寻址永不丢字幕！
    _lastEmittedSubLines = const [];
    if (!_subtitleLinesCtrl.isClosed) {
      _subtitleLinesCtrl.add(const []);
    }

    // 若 libmdk 上一次寻址仍在执行中，先短暂等待其脱离 seeking 状态，防止 libmdk 直接丢弃本次寻址！
    final preDeadline = DateTime.now().add(const Duration(milliseconds: 1200));
    while (!_disposed &&
        serial == _seekSerial &&
        p.mediaStatus.test(mdk.MediaStatus.seeking) &&
        DateTime.now().isBefore(preDeadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    if (_disposed || serial != _seekSerial) return;

    final prevPosMs = p.position;
    final bufferedRanges = <({int startMs, int endMs})>[];
    try {
      for (final r in p.bufferedTimeRanges()) {
        bufferedRanges.add((
          startMs: r.start.inMilliseconds,
          endMs: r.end.inMilliseconds,
        ));
      }
    } catch (_) {}
    final seekFlags = resolveSeekFlags(
      targetMs: targetMs,
      bufferedRanges: bufferedRanges,
    );

    final ret = await p
        .seek(
          position: targetMs,
          flags: seekFlags,
        )
        .timeout(const Duration(seconds: 15), onTimeout: () => -1);
    if (_disposed || serial != _seekSerial) return;

    final needsRetry = shouldRetrySeek(
      ret: ret,
      targetMs: targetMs,
      prevPosMs: prevPosMs,
      currentPosMs: p.position,
    );
    if (needsRetry) {
      final settleDeadline =
          DateTime.now().add(const Duration(milliseconds: 2000));
      while (!_disposed &&
          serial == _seekSerial &&
          p.mediaStatus.test(mdk.MediaStatus.seeking) &&
          DateTime.now().isBefore(settleDeadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 60));
      }
      if (_disposed || serial != _seekSerial) return;
      if (p.position < 0 || (p.position - targetMs).abs() > 15000) {
        await p
            .seek(
              position: targetMs,
              flags: const mdk.SeekFlag(
                mdk.SeekFlag.fromStart | mdk.SeekFlag.keyFrame,
              ),
            )
            .timeout(const Duration(seconds: 15), onTimeout: () => -1);
      }
    }
    if (_disposed || serial != _seekSerial) return;
    // 寻址后恢复倍速与播放态，防止解码器冲刷后停留在慢放/单帧步进态
    if ((p.playbackRate - _playbackRate).abs() > 0.01) {
      p.playbackRate = _playbackRate;
    }
    if (!_userPausedAfterOpen &&
        _playing &&
        p.state != mdk.PlaybackState.playing) {
      p.state = mdk.PlaybackState.playing;
    }
  }

  @override
  Future<void> setRate(double rate) async {
    final clamped = rate.clamp(0.25, 4.0);
    _playbackRate = clamped;
    final p = _player;
    if (p == null || _disposed) return;
    p.playbackRate = clamped;
  }

  @override
  Future<void> setVolume(double volume0To100) async {
    final p = _player;
    if (p == null || _disposed) return;
    p.volume = (volume0To100 / 100.0).clamp(0.0, 2.0);
  }

  @override
  Future<void> setFit(BoxFit fit) async {
    _surfaceCtrl.add(null);
  }

  @override
  Future<void> selectAudio(EngineTrack track) async {
    final p = _player;
    if (p == null || _disposed) return;
    final idx = int.tryParse(track.id);
    if (idx != null) {
      p.activeAudioTracks = [idx];
      _activeAudioCtrl.add(track.id);
    }
  }

  @override
  Future<void> selectSubtitle(EngineTrack? track) async {
    final p = _player;
    if (p == null || _disposed) return;
    _clearSubtitles();
    final detachedExternal = _usingExternalSubtitle;
    if (detachedExternal) {
      _usingExternalSubtitle = false;
      // 必须传入空字符串解绑外挂字幕源，libmdk 才会切回主视频内封字幕轨
      p.setMedia('', mdk.MediaType.subtitle);
    }
    if (track == null) {
      p.activeSubtitleTracks = const [-1];
      _syncSubtitleDrawMode(false);
      _activeSubCtrl.add('no');
      return;
    }
    final idx = int.tryParse(track.id);
    if (idx != null) {
      _syncSubtitleDrawMode(track.isBitmap);
      if (detachedExternal ||
          p.activeSubtitleTracks.length != 1 ||
          p.activeSubtitleTracks.first != idx) {
        p.activeSubtitleTracks = [idx];
      }
      _activeSubCtrl.add(track.id);
    }
  }

  @override
  Future<void> loadExternalSubtitle({
    required String uriOrPath,
    required String title,
    required String language,
  }) async {
    final p = _player;
    if (p == null || _disposed) return;
    _clearSubtitles();
    _syncSubtitleDrawMode(false);
    p.setProperty('subtitle.delay', '0');
    _usingExternalSubtitle = true;
    p.setMedia(uriOrPath, mdk.MediaType.subtitle);
    // 选中外挂字幕第 0 轨立即生效
    p.activeSubtitleTracks = const [0];
    _activeSubCtrl.add('ext:$uriOrPath');
  }

  @override
  Future<void> setSubtitleDelay(double delaySec) async {
    _subtitleDelaySec = delaySec.clamp(-10.0, 10.0);
    final p = _player;
    if (p == null || _disposed) return;
    if (_drawsSubtitles) {
      // 蓝光 PGS/VobSub 图形字幕由 libmdk 原生渲染，直接走 subtitle.delay
      p.setProperty('subtitle.delay', _subtitleDelaySec.toStringAsFixed(2));
    } else {
      // 文本字幕由 TimedSubtitleScheduler 精确偏移，禁止与 libmdk 重复叠加
      p.setProperty('subtitle.delay', '0');
      _syncSubtitles(p);
    }
  }

  @override
  Future<void> setDecodeMode(String dvMode, MediaSourceInfo? source) async {
    final p = _player;
    if (p == null || _disposed) return;
    if (_activeDvMode == dvMode) return;
    _activeDvMode = dvMode;
    final decoders = _resolveVideoDecoders(_settings, dvModeOverride: dvMode);
    p.videoDecoders = decoders;
    _decoderName = decoders.first;
    // libmdk 更新 videoDecoders 需重新准备当前流才会真正热切解码器，避免只改 HUD 文字而实际解码器未变
    if (_hasLoadedVideo && _lastUrl.isNotEmpty) {
      final curMs = p.position;
      final resumeAt = curMs > 1000 ? Duration(milliseconds: curMs) : null;
      final wasPlaying = _playing;
      await open(
        url: _lastUrl,
        headers: _lastHeaders,
        source: source ?? _lastSource,
        startAt: resumeAt,
        play: wasPlaying,
      );
    } else {
      _emitVideoInfo(p);
    }
  }

  @override
  Future<void> onAppBackground({required bool inPip}) async {
    _suppressErrors = true;
    if (!inPip) {
      await pause();
    }
  }

  @override
  Future<void> onAppResume({
    required Duration resumePosition,
    required bool wasPlaying,
  }) async {
    final p = _player;
    if (p == null || _disposed) return;
    // 给系统 Surface 重建留 1.5s 静默期，绝不弹红框错误
    Future<void>.delayed(const Duration(milliseconds: 1500), () {
      _suppressErrors = false;
    });
    try {
      if ((p.textureId.value ?? -1) < 0 && _lastUrl.isNotEmpty) {
        await open(
          url: _lastUrl,
          headers: _lastHeaders,
          source: _lastSource,
          startAt: resumePosition,
          play: wasPlaying,
        );
        return;
      }
      if (wasPlaying) {
        await play();
      }
    } catch (_) {
      if (_lastUrl.isNotEmpty) {
        await open(
          url: _lastUrl,
          headers: _lastHeaders,
          source: _lastSource,
          startAt: resumePosition,
          play: wasPlaying,
        );
      }
    }
  }

  @override
  Widget buildVideoView({
    required BoxFit fit,
    required bool routeTransitionDone,
  }) {
    final p = _player;
    if (p == null) return const ColoredBox(color: Colors.black);
    return ValueListenableBuilder<int?>(
      valueListenable: p.textureId,
      builder: (_, tid, __) {
        if (tid == null || tid < 0) {
          return const ColoredBox(color: Colors.black);
        }
        final w = _videoWidth > 0 ? _videoWidth : 1920.0;
        final h = _videoHeight > 0 ? _videoHeight : 1080.0;
        return ColoredBox(
          color: Colors.black,
          child: SizedBox.expand(
            child: FittedBox(
              fit: fit,
              clipBehavior: Clip.hardEdge,
              child: SizedBox(
                width: w,
                height: h,
                child: Texture(
                  textureId: tid,
                  filterQuality: FilterQuality.medium,
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  @override
  Future<({Uint8List rgba, int width, int height})?> captureLowResFrame({
    int width = 256,
    int height = 144,
  }) async {
    // fvp 0.40 的原生 MdkSnapshot 在失败回调 ret==nullptr 时直接解引用 ret->stride 导致 SIGSEGV 闪退，
    // 且高频 snapshot 会阻塞 MDK GL 渲染线程；Android 端统一走安全零闪退的原生 Window PixelCopy。
    if (!kIsWeb && Platform.isAndroid) return null;
    final p = _player;
    if (p == null || _disposed || !_hasLoadedVideo || !_playing) return null;
    try {
      final bytes = await p.snapshot(width: width, height: height);
      if (bytes == null || bytes.length < width * height * 4) return null;
      return (rgba: bytes, width: width, height: height);
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _pollTimer?.cancel();
    _subSyncTimer?.cancel();
    _subScheduler.clear();
    for (final s in _subs) {
      await s.cancel();
    }
    _subs.clear();
    final p = _player;
    _player = null;
    if (p != null) {
      p.textureId.removeListener(_onTextureChanged);
      p.onSubtitleText(null);
      try {
        await p.disposeAsync();
      } catch (_) {}
    }
    for (final c in <StreamController<dynamic>>[
      _playingCtrl,
      _bufferingCtrl,
      _positionCtrl,
      _durationCtrl,
      _bufferedCtrl,
      _audioTracksCtrl,
      _subtitleTracksCtrl,
      _activeAudioCtrl,
      _activeSubCtrl,
      _subtitleLinesCtrl,
      _videoInfoCtrl,
      _fatalErrCtrl,
      _warnCtrl,
      _completedCtrl,
      _surfaceCtrl,
    ]) {
      if (!c.isClosed) await c.close();
    }
  }
}

// =============================================================================
// 2. EXO 播放引擎（Android 原生 Media3 ExoPlayer + Jellyfin FFmpeg + SurfaceView）
// =============================================================================
class ExoPlayerEngine extends DongwenPlayerEngine {
  @override
  EngineKind get kind => EngineKind.exo;

  final _playingCtrl = StreamController<bool>.broadcast();
  final _bufferingCtrl = StreamController<bool>.broadcast();
  final _positionCtrl = StreamController<Duration>.broadcast();
  final _durationCtrl = StreamController<Duration>.broadcast();
  final _bufferedCtrl = StreamController<Duration>.broadcast();
  final _audioTracksCtrl = StreamController<List<EngineTrack>>.broadcast();
  final _subtitleTracksCtrl = StreamController<List<EngineTrack>>.broadcast();
  final _activeAudioCtrl = StreamController<String>.broadcast();
  final _activeSubCtrl = StreamController<String>.broadcast();
  final _subtitleLinesCtrl = StreamController<List<String>>.broadcast();
  final _videoInfoCtrl = StreamController<EngineVideoInfo>.broadcast();
  final _fatalErrCtrl = StreamController<String>.broadcast();
  final _warnCtrl = StreamController<String>.broadcast();
  final _completedCtrl = StreamController<void>.broadcast();
  final _surfaceCtrl = StreamController<void>.broadcast();

  @override
  Stream<bool> get playingStream => _playingCtrl.stream;
  @override
  Stream<bool> get bufferingStream => _bufferingCtrl.stream;
  @override
  Stream<Duration> get positionStream => _positionCtrl.stream;
  @override
  Stream<Duration> get durationStream => _durationCtrl.stream;
  @override
  Stream<Duration> get bufferedStream => _bufferedCtrl.stream;
  @override
  Stream<List<EngineTrack>> get audioTracksStream => _audioTracksCtrl.stream;
  @override
  Stream<List<EngineTrack>> get subtitleTracksStream =>
      _subtitleTracksCtrl.stream;
  @override
  Stream<String> get activeAudioIdStream => _activeAudioCtrl.stream;
  @override
  Stream<String> get activeSubtitleIdStream => _activeSubCtrl.stream;
  @override
  Stream<List<String>> get subtitleLinesStream => _subtitleLinesCtrl.stream;
  @override
  Stream<EngineVideoInfo> get videoInfoStream => _videoInfoCtrl.stream;
  @override
  Stream<String> get fatalErrorStream => _fatalErrCtrl.stream;
  @override
  Stream<String> get warningStream => _warnCtrl.stream;
  @override
  Stream<void> get completedStream => _completedCtrl.stream;
  @override
  Stream<void> get surfaceChangedStream => _surfaceCtrl.stream;

  final GlobalKey _androidViewKey = GlobalKey();
  Completer<int> _viewCreated = Completer<int>();
  int? _platformViewId;
  MethodChannel? _methodChannel;
  StreamSubscription<dynamic>? _eventSub;
  bool _disposed = false;
  bool _playing = false;
  bool _lastPlayWhenReady = true;
  bool _suppressErrors = false;
  bool _hadBackgroundError = false;
  bool _useHcpp = false;
  bool _isHdrStream = false;
  int _videoWidth = 0;
  int _videoHeight = 0;
  String _videoCodec = '';
  String _videoColorLabel = '';
  double? _videoFrameRate;
  String _lastUrl = '';
  Map<String, String> _lastHeaders = const {};
  MediaSourceInfo? _lastSource;
  Duration _lastPosition = Duration.zero;
  double _lastRate = 1.0;
  double _lastVolume = 100.0;
  BoxFit _lastFit = BoxFit.contain;
  double _subtitleDelaySec = 0.0;
  Timer? _subDelayTimer;
  final Map<String, ({int group, int track})> _audioMap = {};
  final Map<String, ({int group, int track})> _subMap = {};

  static bool _sourceIndicatesHdr(MediaSourceInfo? source) =>
      source != null && (source.hasDolbyVision || source.hdrTag.isNotEmpty);

  @override
  Future<void> initialize({
    required PlayerSettings settings,
    required MediaSourceInfo? initialSource,
    required String title,
  }) async {
    if (!kIsWeb && Platform.isAndroid) {
      try {
        _useHcpp = await HybridAndroidViewController.checkIfSupported();
      } catch (_) {
        _useHcpp = false;
      }
      _isHdrStream = _sourceIndicatesHdr(initialSource);
      unawaited(PlaybackRefreshRate.setHdrColorMode(_isHdrStream));
    }
    _videoInfoCtrl.add(
      EngineVideoInfo(
        decoderLabel: 'MediaCodec + FFmpeg Audio',
        pipelineLabel: _isHdrStream
            ? 'EXO (Media3 SurfaceView · HDR 直通)'
            : 'EXO (Media3 SurfaceView)',
        isSoftwareDecode: false,
      ),
    );
  }

  @override
  int? get exoPlatformViewId => _platformViewId;

  void _onPlatformViewCreated(int viewId) {
    if (_disposed) return;
    _platformViewId = viewId;
    final wasRebuild = _methodChannel != null;
    unawaited(_eventSub?.cancel());
    _methodChannel = MethodChannel('dongwen/exo_player_$viewId');
    final evChannel = EventChannel('dongwen/exo_events_$viewId');
    _eventSub = evChannel.receiveBroadcastStream().listen(
      _handleEvent,
      onError: (_) {},
    );
    if (_viewCreated.isCompleted) {
      _viewCreated = Completer<int>()..complete(viewId);
    } else {
      _viewCreated.complete(viewId);
    }
    // PlatformView 重建（如系统配置变更/进出画中画）时自动按当前进度恢复播放，彻底消除黑屏停播
    if (wasRebuild && _lastUrl.isNotEmpty) {
      unawaited(_restoreOnRebuiltView());
    }
  }

  Future<void> _restoreOnRebuiltView() async {
    if (_disposed || _lastUrl.isEmpty) return;
    await open(
      url: _lastUrl,
      headers: _lastHeaders,
      source: _lastSource,
      startAt: _lastPosition > Duration.zero ? _lastPosition : null,
      play: _lastPlayWhenReady,
    );
    if (_disposed) return;
    if ((_lastRate - 1.0).abs() > 0.01) await setRate(_lastRate);
    if ((_lastVolume - 100.0).abs() > 0.5) await setVolume(_lastVolume);
    await setFit(_lastFit);
  }

  void _handleEvent(dynamic raw) {
    if (_disposed || raw is! Map) return;
    final m = Map<String, dynamic>.from(raw);
    switch (m['type']) {
      case 'progress':
        final pos = (m['positionMs'] as num?)?.toInt() ?? 0;
        final dur = (m['durationMs'] as num?)?.toInt() ?? 0;
        final buf = (m['bufferedMs'] as num?)?.toInt() ?? 0;
        _playing = m['playing'] == true;
        _lastPosition = Duration(milliseconds: pos);
        _positionCtrl.add(_lastPosition);
        if (dur > 0) _durationCtrl.add(Duration(milliseconds: dur));
        _bufferedCtrl.add(Duration(milliseconds: buf));
        _playingCtrl.add(_playing);
        _bufferingCtrl.add(m['buffering'] == true);
        break;

      case 'state':
        _playing = m['playing'] == true;
        _playingCtrl.add(_playing);
        _bufferingCtrl.add(m['buffering'] == true);
        if (m['ended'] == true) _completedCtrl.add(null);
        break;

      case 'videoSize':
        final fr = (m['frameRate'] as num?)?.toDouble();
        if (fr != null && fr > 0) _videoFrameRate = fr;
        _videoWidth = (m['width'] as num?)?.toInt() ?? 0;
        _videoHeight = (m['height'] as num?)?.toInt() ?? 0;
        _emitVideoInfo();
        break;

      case 'tracks':
        final fr = (m['frameRate'] as num?)?.toDouble();
        if (fr != null && fr > 0) {
          _videoFrameRate = fr;
        }
        _videoCodec = (m['videoCodec'] ?? m['videoMime'] ?? '').toString();
        _videoColorLabel = (m['colorLabel'] ?? '').toString();
        final nativeHdr = m['isHdr'] == true;
        final wantHdr = nativeHdr || _sourceIndicatesHdr(_lastSource);
        if (wantHdr != _isHdrStream) {
          _isHdrStream = wantHdr;
          unawaited(PlaybackRefreshRate.setHdrColorMode(_isHdrStream));
        }
        _audioMap.clear();
        _subMap.clear();

        final audios = <EngineTrack>[];
        for (final entry in (m['audio'] as List? ?? const [])) {
          if (entry is! Map) continue;
          final em = Map<String, dynamic>.from(entry);
          final id = (em['id'] ?? '').toString();
          _audioMap[id] = (
            group: (em['groupIndex'] as num?)?.toInt() ?? -1,
            track: (em['trackIndex'] as num?)?.toInt() ?? 0,
          );
          audios.add(
            EngineTrack(
              id: id,
              title: (em['title'] ?? '').toString(),
              language: (em['language'] ?? '').toString(),
              codec: (em['codec'] ?? '').toString(),
              channels: (em['channels'] as num?)?.toInt(),
            ),
          );
        }
        _audioTracksCtrl.add(audios);
        _activeAudioCtrl.add((m['activeAudioId'] ?? '').toString());

        final subs = <EngineTrack>[];
        for (final entry in (m['subtitle'] as List? ?? const [])) {
          if (entry is! Map) continue;
          final em = Map<String, dynamic>.from(entry);
          final id = (em['id'] ?? '').toString();
          final codec = (em['codec'] ?? '').toString();
          _subMap[id] = (
            group: (em['groupIndex'] as num?)?.toInt() ?? -1,
            track: (em['trackIndex'] as num?)?.toInt() ?? 0,
          );
          subs.add(
            EngineTrack(
              id: id,
              title: (em['title'] ?? '').toString(),
              language: (em['language'] ?? '').toString(),
              codec: codec,
              isBitmap: _isBitmapSubtitleCodec(codec),
            ),
          );
        }
        _subtitleTracksCtrl.add(subs);
        _activeSubCtrl.add((m['activeSubtitleId'] ?? 'no').toString());
        _emitVideoInfo();
        break;

      case 'subtitle':
        final lines = SubtitleHelper.cleanCueLines(
          ((m['lines'] as List?) ?? const []).map((e) => e.toString()).toList(),
        );
        _subDelayTimer?.cancel();
        final delayMs = (_subtitleDelaySec * 1000).round();
        if (delayMs > 40 && lines.isNotEmpty) {
          _subDelayTimer = Timer(Duration(milliseconds: delayMs), () {
            if (!_disposed && !_subtitleLinesCtrl.isClosed) {
              _subtitleLinesCtrl.add(lines);
            }
          });
        } else {
          _subtitleLinesCtrl.add(lines);
        }
        break;

      case 'error':
        final msg = (m['message'] ?? 'ExoPlayer 播放异常').toString();
        final code = (m['code'] ?? '').toString();
        if (_suppressErrors) {
          _hadBackgroundError = true;
          return;
        }
        _fatalErrCtrl.add('$msg ($code)');
        break;
    }
  }

  void _emitVideoInfo() {
    if (_videoInfoCtrl.isClosed) return;
    final colorDesc = [
      if (_videoColorLabel.isNotEmpty) _videoColorLabel,
      if (_videoCodec.isNotEmpty) _videoCodec,
    ].join(' · ');
    _videoInfoCtrl.add(
      EngineVideoInfo(
        width: _videoWidth,
        height: _videoHeight,
        colorInfo: colorDesc,
        decoderLabel: 'MediaCodec 硬件直通',
        pipelineLabel: _isHdrStream
            ? 'EXO (Media3 SurfaceView · HDR 直通)'
            : 'EXO (Media3 SurfaceView)',
        isSoftwareDecode: false,
        frameRate: _videoFrameRate,
      ),
    );
  }

  Future<MethodChannel?> _readyChannel() async {
    if (_disposed) return null;
    if (_methodChannel != null) return _methodChannel;
    try {
      await _viewCreated.future.timeout(const Duration(seconds: 6));
      return _methodChannel;
    } catch (_) {
      return _methodChannel;
    }
  }

  @override
  Future<void> open({
    required String url,
    required Map<String, String> headers,
    required MediaSourceInfo? source,
    Duration? startAt,
    bool play = true,
  }) async {
    _lastUrl = url;
    _lastHeaders = headers;
    _lastSource = source;
    _lastPlayWhenReady = play;
    _lastPosition = startAt ?? Duration.zero;
    _hadBackgroundError = false;
    _videoColorLabel = '';
    final wantHdr = _sourceIndicatesHdr(source);
    if (wantHdr != _isHdrStream) {
      _isHdrStream = wantHdr;
    }
    unawaited(PlaybackRefreshRate.setHdrColorMode(_isHdrStream));
    _subDelayTimer?.cancel();
    _subtitleLinesCtrl.add(const []);
    final ch = await _readyChannel();
    if (ch == null || _disposed) return;
    await ch.invokeMethod('open', {
      'url': url,
      'headers': headers,
      'startMs': (startAt?.inMilliseconds ?? 0).clamp(0, 1 << 30),
      'play': play,
    });
  }

  @override
  Future<void> play() async {
    _lastPlayWhenReady = true;
    await (await _readyChannel())?.invokeMethod('play');
  }

  @override
  Future<void> pause() async {
    _lastPlayWhenReady = false;
    await (await _readyChannel())?.invokeMethod('pause');
  }

  @override
  Future<void> playOrPause() async {
    if (_playing) {
      await pause();
    } else {
      await play();
    }
  }

  @override
  Future<void> seek(Duration position) async {
    await (await _readyChannel())?.invokeMethod('seek', {
      'ms': position.inMilliseconds.clamp(0, 1 << 30),
    });
  }

  @override
  Future<void> setRate(double rate) async {
    _lastRate = rate;
    await (await _readyChannel())?.invokeMethod('setRate', {'rate': rate});
  }

  @override
  Future<void> setVolume(double volume0To100) async {
    _lastVolume = volume0To100;
    await (await _readyChannel())?.invokeMethod('setVolume', {
      'volume': (volume0To100 / 100.0).clamp(0.0, 1.0),
    });
  }

  @override
  Future<void> setFit(BoxFit fit) async {
    _lastFit = fit;
    await (await _readyChannel())?.invokeMethod('setFit', {
      'cover': fit == BoxFit.cover,
    });
  }

  @override
  Future<void> setSubtitleDelay(double delaySec) async {
    _subtitleDelaySec = delaySec.clamp(-10.0, 10.0);
    if (_subtitleDelaySec < -0.05) {
      _warnCtrl.add('EXO 引擎仅支持字幕延后微调，提前请切换 MDK 或 MPV');
    }
  }

  @override
  Future<void> selectAudio(EngineTrack track) async {
    final mapped = _audioMap[track.id];
    if (mapped == null) return;
    await (await _readyChannel())?.invokeMethod('selectAudioTrack', {
      'groupIndex': mapped.group,
      'trackIndex': mapped.track,
    });
  }

  @override
  Future<void> selectSubtitle(EngineTrack? track) async {
    if (track == null) {
      await (await _readyChannel())?.invokeMethod('selectSubtitleTrack', {
        'groupIndex': -1,
        'trackIndex': 0,
      });
      return;
    }
    final mapped = _subMap[track.id];
    if (mapped == null) return;
    await (await _readyChannel())?.invokeMethod('selectSubtitleTrack', {
      'groupIndex': mapped.group,
      'trackIndex': mapped.track,
    });
  }

  @override
  Future<void> loadExternalSubtitle({
    required String uriOrPath,
    required String title,
    required String language,
  }) async {
    await (await _readyChannel())?.invokeMethod('loadExternalSubtitle', {
      'url': uriOrPath,
      'label': title,
      'language': language,
    });
  }

  @override
  Future<void> onAppBackground({required bool inPip}) async {
    _suppressErrors = true;
    if (!inPip) {
      await pause();
    }
  }

  @override
  Future<void> onAppResume({
    required Duration resumePosition,
    required bool wasPlaying,
  }) async {
    Future<void>.delayed(const Duration(milliseconds: 1500), () {
      _suppressErrors = false;
    });
    if (_hadBackgroundError && _lastUrl.isNotEmpty) {
      _hadBackgroundError = false;
      await open(
        url: _lastUrl,
        headers: _lastHeaders,
        source: _lastSource,
        startAt: resumePosition,
        play: wasPlaying,
      );
      return;
    }
    if (wasPlaying) {
      await play();
    }
  }

  @override
  Widget buildVideoView({
    required BoxFit fit,
    required bool routeTransitionDone,
  }) {
    if (kIsWeb || !Platform.isAndroid) {
      return const ColoredBox(color: Colors.black);
    }
    // 等待 PlayerPageRoute 130ms 纯黑入场淡入彻底完成后再挂载原生 PlatformView，
    // 防止 FlutterView.convertToImageView() 在淡入中途将竖屏详情页冻结在底层 FlutterSurfaceView 上。
    if (!routeTransitionDone) {
      return const ColoredBox(color: Colors.black);
    }
    // 1. 必须强制使用真原生视图层级合成（Android 14+ Vulkan 用 HCPP initHybridAndroidView，
    //    其余设备/盒子用 Hybrid Composition initExpensiveAndroidView），彻底杜绝默认 AndroidView
    //    在非 HCPP 设备上把 SurfaceView 退化进 8-bit SDR VirtualDisplay 导致 HDR 严重发暗。
    // 2. 用 IgnorePointer + PlatformViewHitTestBehavior.transparent 禁止原生视图截获单击手势，
    //    确保外层 GestureDetector 单击显隐 HUD 与上下滑动调亮度/音量顺畅触发。
    return IgnorePointer(
      child: Builder(
        builder: (context) {
          final layoutDirection =
              Directionality.maybeOf(context) ?? TextDirection.ltr;
          return PlatformViewLink(
            key: _androidViewKey,
            viewType: 'dongwen/exo_surface',
            surfaceFactory: (context, controller) {
              return AndroidViewSurface(
                controller: controller as AndroidViewController,
                gestureRecognizers:
                    const <Factory<OneSequenceGestureRecognizer>>{},
                hitTestBehavior: PlatformViewHitTestBehavior.transparent,
              );
            },
            onCreatePlatformView: (params) {
              final AndroidViewController controller = _useHcpp
                  ? PlatformViewsService.initHybridAndroidView(
                      id: params.id,
                      viewType: params.viewType,
                      layoutDirection: layoutDirection,
                      creationParamsCodec: const StandardMessageCodec(),
                    )
                  : PlatformViewsService.initExpensiveAndroidView(
                      id: params.id,
                      viewType: params.viewType,
                      layoutDirection: layoutDirection,
                      creationParamsCodec: const StandardMessageCodec(),
                    );
              controller
                ..addOnPlatformViewCreatedListener(
                  params.onPlatformViewCreated,
                )
                ..addOnPlatformViewCreatedListener(_onPlatformViewCreated)
                ..create();
              return controller;
            },
          );
        },
      ),
    );
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _platformViewId = null;
    if (_isHdrStream) {
      _isHdrStream = false;
      unawaited(PlaybackRefreshRate.setHdrColorMode(false));
    }
    _subDelayTimer?.cancel();
    await _eventSub?.cancel();
    _methodChannel = null;
    for (final c in <StreamController<dynamic>>[
      _playingCtrl,
      _bufferingCtrl,
      _positionCtrl,
      _durationCtrl,
      _bufferedCtrl,
      _audioTracksCtrl,
      _subtitleTracksCtrl,
      _activeAudioCtrl,
      _activeSubCtrl,
      _subtitleLinesCtrl,
      _videoInfoCtrl,
      _fatalErrCtrl,
      _warnCtrl,
      _completedCtrl,
      _surfaceCtrl,
    ]) {
      if (!c.isClosed) await c.close();
    }
  }
}

// =============================================================================
// 3. MPV 播放引擎（libmpv 0.41 + libplacebo gpu-next + media_kit_hdr）
// =============================================================================
enum _MpvOutputMode { initializing, hdrSurface, texture }

class MpvPlayerEngine extends DongwenPlayerEngine {
  @override
  EngineKind get kind => EngineKind.mpv;

  final _playingCtrl = StreamController<bool>.broadcast();
  final _bufferingCtrl = StreamController<bool>.broadcast();
  final _positionCtrl = StreamController<Duration>.broadcast();
  final _durationCtrl = StreamController<Duration>.broadcast();
  final _bufferedCtrl = StreamController<Duration>.broadcast();
  final _audioTracksCtrl = StreamController<List<EngineTrack>>.broadcast();
  final _subtitleTracksCtrl = StreamController<List<EngineTrack>>.broadcast();
  final _activeAudioCtrl = StreamController<String>.broadcast();
  final _activeSubCtrl = StreamController<String>.broadcast();
  final _subtitleLinesCtrl = StreamController<List<String>>.broadcast();
  final _videoInfoCtrl = StreamController<EngineVideoInfo>.broadcast();
  final _fatalErrCtrl = StreamController<String>.broadcast();
  final _warnCtrl = StreamController<String>.broadcast();
  final _completedCtrl = StreamController<void>.broadcast();
  final _surfaceCtrl = StreamController<void>.broadcast();

  @override
  Stream<bool> get playingStream => _playingCtrl.stream;
  @override
  Stream<bool> get bufferingStream => _bufferingCtrl.stream;
  @override
  Stream<Duration> get positionStream => _positionCtrl.stream;
  @override
  Stream<Duration> get durationStream => _durationCtrl.stream;
  @override
  Stream<Duration> get bufferedStream => _bufferedCtrl.stream;
  @override
  Stream<List<EngineTrack>> get audioTracksStream => _audioTracksCtrl.stream;
  @override
  Stream<List<EngineTrack>> get subtitleTracksStream =>
      _subtitleTracksCtrl.stream;
  @override
  Stream<String> get activeAudioIdStream => _activeAudioCtrl.stream;
  @override
  Stream<String> get activeSubtitleIdStream => _activeSubCtrl.stream;
  @override
  Stream<List<String>> get subtitleLinesStream => _subtitleLinesCtrl.stream;
  @override
  Stream<EngineVideoInfo> get videoInfoStream => _videoInfoCtrl.stream;
  @override
  Stream<String> get fatalErrorStream => _fatalErrCtrl.stream;
  @override
  Stream<String> get warningStream => _warnCtrl.stream;
  @override
  Stream<void> get completedStream => _completedCtrl.stream;
  @override
  Stream<void> get surfaceChangedStream => _surfaceCtrl.stream;

  late final Player _player;
  HdrVideoController? _hdrController;
  VideoController? _textureController;
  _MpvOutputMode _outputMode = _MpvOutputMode.initializing;
  bool _hdrAttached = false;
  bool _fellBackToTexture = false;
  bool _disposed = false;
  bool _suppressErrors = false;
  bool _mpvDrawsSubtitles = false;
  int _openGen = 0;
  int _iosAutoFixedBgraGen = -1;

  late PlayerSettings _settings;
  String _activeToneMapping = 'auto';
  String _activeDvMode = 'auto';
  String _voLabel = 'gpu-next';
  String _hwdecRuntime = '';
  bool _usingSoftwareDecode = false;
  bool _androidDvP5AutoSw = false;
  bool _androidForceHwdecCopy = false;
  bool _androidFellBackToLibmpv = false;
  VideoParams _videoParams = const VideoParams();
  Duration _lastPos = Duration.zero;
  String? _lastUrl;
  Map<String, String> _lastHeaders = const {};
  MediaSourceInfo? _lastSource;
  bool _hasStartedVideo = false;
  String _lastAppliedSig = '';
  final Map<String, AudioTrack> _audioTrackMap = {};
  final Map<String, SubtitleTrack> _subTrackMap = {};
  final List<StreamSubscription<dynamic>> _subs = [];

  @override
  bool get requiresSeeThroughScaffold =>
      _outputMode == _MpvOutputMode.hdrSurface &&
      _hdrAttached &&
      !kIsWeb &&
      (Platform.isWindows || Platform.isLinux);

  @override
  bool get engineDrawsSubtitles => _mpvDrawsSubtitles;

  bool _shouldUseSoftwareDecodeFor(MediaSourceInfo? source) {
    if (!_settings.hardwareDecode) return true;
    if (_activeDvMode == 'software') return true;
    if (_activeDvMode == 'hardware') return false;
    if (!kIsWeb &&
        Platform.isAndroid &&
        source != null &&
        source.isDolbyVisionProfile5) {
      return true;
    }
    return false;
  }

  /// iOS 端 media_kit_hdr_libs_ios 内置 FFmpeg 带有历史 GLES 补丁（ffmpeg-fix-ios-hdr-texture.patch），
  /// 会将 10-bit 视频的 VideoToolbox 默认像素格式强制改写为 8-bit BGRA：
  /// - 杜比视界 Profile 5（IPTPQc2）被 VideoToolbox 按 YCbCr→BGRA 转换后直接变成紫绿偏色；
  /// - 杜比视界 P7/P8 与 HDR10 也会被迫降级为 8-bit BGRA。
  /// 在 mpv + MoltenVK 管线下显式下发 `hwdec-image-format=p010` 可覆盖 sw_format 为真 10-bit P010
  /// （kCVPixelFormatType_420YpCbCr10BiPlanar），经 CVMetalTextureCache (r16/rg16) 零拷贝直通
  /// libplacebo 完成 DoVi RPU 色彩重塑与 Metal EDR 高亮直出。
  @visibleForTesting
  static bool needsIosP010Output(MediaSourceInfo? source) {
    if (source == null) return false;
    if (source.hasDolbyVision || source.hdrTag.isNotEmpty) return true;
    for (final v in source.videoTracks) {
      if (v.dvProfile != null) return true;
      final cs = v.colorSpace.toLowerCase();
      final ct = v.colorTransfer.toLowerCase();
      final cp = v.colorPrimaries.toLowerCase();
      final t = v.title.toUpperCase();
      if (cs.contains('bt2020') ||
          cp.contains('bt2020') ||
          ct.contains('smpte2084') ||
          ct.contains('arib-std-b67') ||
          t.contains('10BIT') ||
          t.contains('10-BIT') ||
          t.contains('MAIN 10') ||
          t.contains('MAIN10')) {
        return true;
      }
    }
    final meta = '${source.name} ${source.path}'.toUpperCase();
    return RegExp(
      r'(^|[^0-9A-Z])(10BIT|10-BIT|MAIN10|HI10P|P010)([^0-9A-Z]|$)',
    ).hasMatch(meta);
  }

  String _resolveIosHwdecImageFormat(MediaSourceInfo? source) {
    if (_shouldUseSoftwareDecodeFor(source)) return 'no';
    return needsIosP010Output(source) ? 'p010' : 'no';
  }

  String _resolveHwdecString(MediaSourceInfo? source) {
    if (_shouldUseSoftwareDecodeFor(source)) return 'no';
    if (kIsWeb) return 'auto-safe';
    // Android 优先零拷贝 mediacodec 直出 Surface，若起播超时自动切换 mediacodec-copy 保底出帧
    if (Platform.isAndroid) {
      return _androidForceHwdecCopy
          ? 'mediacodec-copy'
          : 'mediacodec,mediacodec-copy';
    }
    if (Platform.isWindows) return 'd3d11va';
    if (Platform.isIOS) {
      // 10-bit / HDR / DV 走直出 videotoolbox（use_hw_frames=true）确保 hwdec-image-format=p010 生效；
      // 避免退回 videotoolbox-copy（use_hw_frames=false 会重新触发 FFmpeg 8-bit BGRA 紫绿偏色）。
      return needsIosP010Output(source)
          ? 'videotoolbox'
          : 'videotoolbox,videotoolbox-copy';
    }
    if (Platform.isMacOS) return 'videotoolbox';
    return 'auto-safe';
  }

  List<(String, String)> _buildHdrAttachOptions(MediaSourceInfo? source) {
    final base = defaultHdrAttachOptions();
    final wantHwdec = _resolveHwdecString(source);
    final isIos = !kIsWeb && Platform.isIOS;
    // iOS (尤其 4GB 内存机型) 播放 4K 杜比视界时关闭重型 Vulkan 计算着色器与高开销上采样，
    // 防止 MoltenVK/shaderc 首帧编译超时、内存飙升或计算着色器异常，同时通过 p010 保留真 10-bit DoVi/EDR 直通。
    final iosOverrides = <String, String>{
      'hwdec-image-format': _resolveIosHwdecImageFormat(source),
      'scale': 'bilinear',
      'dscale': 'mitchell',
      'correct-downscaling': 'no',
      'linear-downscaling': 'no',
      'sigmoid-upscaling': 'no',
      'hdr-compute-peak': 'no',
    };
    final opts = <(String, String)>[];
    bool replacedHwdec = false;
    final seen = <String>{};
    for (final entry in base) {
      final k = entry.$1;
      seen.add(k);
      if (k == 'hwdec') {
        opts.add(('hwdec', wantHwdec));
        replacedHwdec = true;
      } else if (isIos && iosOverrides.containsKey(k)) {
        opts.add((k, iosOverrides[k]!));
      } else {
        opts.add(entry);
      }
    }
    if (!replacedHwdec && !kIsWeb && !Platform.isLinux) {
      opts.add(('hwdec', wantHwdec));
    }
    if (isIos) {
      for (final e in iosOverrides.entries) {
        if (!seen.contains(e.key)) opts.add((e.key, e.value));
      }
    }
    opts.add(('tone-mapping', _activeToneMapping));
    return opts;
  }

  Future<void> _applyFastMpvProperties({
    required MediaSourceInfo? source,
    required bool isAndroidGpuNext,
    bool isLocalProxy = false,
  }) async {
    final platform = _player.platform;
    if (platform is! NativePlayer) return;
    final isIos = !kIsWeb && Platform.isIOS;
    // iOS 4GB 机型受 Jetsam 严格内存上限约束，且 StreamProxy 已提供本地磁盘预读缓冲，
    // 将 libmpv 内存解复用缓冲收敛在 32MB/12MB 以内，杜绝 4K 杜比视界起播 OOM 闪退。
    final effBufMb = isIos
        ? _settings.bufferSizeMb.clamp(16, 32)
        : _settings.bufferSizeMb;
    final maxBytes = effBufMb * 1024 * 1024;
    final backBytes = isIos
        ? 12 * 1024 * 1024
        : (_settings.bufferSizeMb ~/ 2).clamp(16, 64) * 1024 * 1024;
    final hwdec = _resolveHwdecString(source);
    final iosImgFmt = isIos ? _resolveIosHwdecImageFormat(source) : '';
    final lavcFast = (source?.hasDolbyVision ?? false) ? 'no' : 'yes';
    final sig =
        '$effBufMb|$hwdec|$iosImgFmt|$lavcFast|$_activeToneMapping|$isAndroidGpuNext|$isLocalProxy|$isIos';

    if (_lastAppliedSig != sig) {
      // 对标 Infuse / SenPlayer / CapyPlayer：
      // 1. 5MB probesize + 3s analyzeduration + audio-display=no，确保 4K 10bit HEVC + 多音轨 + 内嵌超大封面秒级完成流探测
      // 2. stream-buffer-size 降至 256KB，消除每次 seek / 读尾置 moov 强制灌满 4MB 的卡顿
      // 3. 本地 StreamProxy 回环关闭 lavf multiple_requests 与 reconnect_streamed，根治 HTTP/1.1 复用冲突与幽灵重连风暴
      final streamLavfOpt = isLocalProxy
          ? 'reconnect=1,reconnect_streamed=0,reconnect_on_network_error=1,reconnect_delay_max=2,multiple_requests=0'
          : 'reconnect=1,reconnect_on_network_error=1,reconnect_delay_max=3';
      final props = <String, String>{
        'cache': 'yes',
        'cache-on-disk': 'no',
        'demuxer-max-bytes': '$maxBytes',
        'demuxer-max-back-bytes': '$backBytes',
        'demuxer-readahead-secs': isIos ? '30' : '90',
        'demuxer-seekable-cache': 'yes',
        'demuxer-lavf-probesize': '5242880',
        'demuxer-lavf-analyzeduration': '3.0',
        'demuxer-lavf-hacks': 'yes',
        'audio-display': 'no',
        'cache-pause-initial': 'no',
        'cache-pause-wait': '0.8',
        'video-sync': 'audio',
        'framedrop': 'vo',
        'hr-seek': 'no',
        'hr-seek-framedrop': 'yes',
        'network-timeout': '30',
        'stream-buffer-size': '262144',
        'force-seekable': 'yes',
        'vd-lavc-threads': isIos ? '4' : '0',
        'vd-lavc-fast': lavcFast,
        'stream-lavf-o': streamLavfOpt,
        'demuxer-lavf-o': 'fflags=+genpts+discardcorrupt,allowed_extensions=ALL',
        'hdr-compute-peak': isIos ? 'no' : 'auto',
        'tone-mapping': _activeToneMapping,
        'dither': 'fruit',
        'hwdec': hwdec,
        if (isIos) ...{
          'hwdec-image-format': iosImgFmt,
          'scale': 'bilinear',
          'dscale': 'mitchell',
          'correct-downscaling': 'no',
          'linear-downscaling': 'no',
          'sigmoid-upscaling': 'no',
        },
        if (isAndroidGpuNext) ...{
          'gpu-api': 'opengl',
          'gpu-context': 'android',
          // 升级为高锐度 spline36/mitchell + 正确线性降采样，彻底告别 bilinear 发糊
          'scale': 'spline36',
          'dscale': 'mitchell',
          'cscale': 'bilinear',
          'correct-downscaling': 'yes',
          'linear-downscaling': 'yes',
        },
      };
      await Future.wait(
        props.entries.map(
          (e) => platform.setProperty(e.key, e.value).catchError((_) {}),
        ),
      );
      if (isIos && _hdrController != null) {
        await _hdrController!.setOption('hwdec', hwdec);
        await _hdrController!.setOption('hwdec-image-format', iosImgFmt);
      }
      _lastAppliedSig = sig;
    }
    _usingSoftwareDecode = hwdec == 'no';
    _androidDvP5AutoSw = !kIsWeb &&
        Platform.isAndroid &&
        _activeDvMode == 'auto' &&
        _settings.hardwareDecode &&
        (source?.isDolbyVisionProfile5 ?? false);
    _hwdecRuntime = hwdec;
    _emitVideoInfo();
  }

  void _emitVideoInfo() {
    if (_videoInfoCtrl.isClosed) return;
    final w = _videoParams.dw ?? _videoParams.w ?? 0;
    final h = _videoParams.dh ?? _videoParams.h ?? 0;
    final color = [
      _videoParams.colormatrix ?? '',
      _videoParams.gamma ?? '',
    ].where((e) => e.isNotEmpty).join(' / ');
    final dec = _usingSoftwareDecode
        ? (_androidDvP5AutoSw ? '多线程软解 (杜比 P5 防偏色)' : '软解')
        : '硬解 ($_hwdecRuntime)';
    _videoInfoCtrl.add(
      EngineVideoInfo(
        width: w,
        height: h,
        colorInfo: color,
        decoderLabel: dec,
        pipelineLabel: 'MPV · $_voLabel',
        isSoftwareDecode: _usingSoftwareDecode,
        dvP5AutoSw: _androidDvP5AutoSw,
        frameRate: _videoFrameRate,
      ),
    );
  }

  double? _videoFrameRate;

  /// 从 libmpv 读取视频帧率：优先 container-fps，其次 estimated-vf-fps
  Future<void> _refreshVideoFrameRate() async {
    final platform = _player.platform;
    if (platform is! NativePlayer || _disposed) return;
    for (final prop in const ['container-fps', 'estimated-vf-fps']) {
      try {
        final raw = await platform.getProperty(prop);
        final v = double.tryParse(raw.trim());
        if (v != null && v.isFinite && v > 0) {
          if (_disposed) return;
          if (v != _videoFrameRate) {
            _videoFrameRate = v;
            _emitVideoInfo();
          }
          return;
        }
      } catch (_) {}
    }
  }

  @override
  Future<void> initialize({
    required PlayerSettings settings,
    required MediaSourceInfo? initialSource,
    required String title,
  }) async {
    _settings = settings;
    _activeToneMapping = settings.toneMapping;
    _activeDvMode = settings.dolbyVisionMode;
    _lastSource = initialSource;

    final initBufMb = (!kIsWeb && Platform.isIOS)
        ? settings.bufferSizeMb.clamp(16, 32)
        : settings.bufferSizeMb;
    _player = Player(
      configuration: PlayerConfiguration(
        bufferSize: initBufMb * 1024 * 1024,
        title: title,
        libass: false,
      ),
    );

    _subs.addAll([
      _player.stream.playing.listen((v) {
        if (!_disposed) _playingCtrl.add(v);
      }),
      _player.stream.buffering.listen((v) {
        if (!_disposed) _bufferingCtrl.add(v);
      }),
      _player.stream.position.listen((d) {
        if (!_disposed) {
          _lastPos = d;
          if (d > Duration.zero) _hasStartedVideo = true;
          _positionCtrl.add(d);
        }
      }),
      _player.stream.duration.listen((d) {
        if (!_disposed) _durationCtrl.add(d);
      }),
      _player.stream.buffer.listen((d) {
        if (!_disposed) _bufferedCtrl.add(d);
      }),
      _player.stream.completed.listen((done) {
        if (!_disposed && done) _completedCtrl.add(null);
      }),
      _player.stream.tracks.listen((t) {
        if (_disposed) return;
        _audioTrackMap.clear();
        final audios = <EngineTrack>[];
        for (final a in t.audio) {
          if (a.id == 'auto' || a.id == 'no') continue;
          _audioTrackMap[a.id] = a;
          audios.add(
            EngineTrack(
              id: a.id,
              title: a.title ?? '',
              language: a.language ?? '',
              codec: a.codec ?? '',
              channels: a.channelscount,
            ),
          );
        }
        _audioTracksCtrl.add(audios);

        _subTrackMap.clear();
        final subs = <EngineTrack>[];
        for (final s in t.subtitle) {
          if (s.id == 'auto' || s.id == 'no') continue;
          _subTrackMap[s.id] = s;
          final codec = s.codec ?? '';
          subs.add(
            EngineTrack(
              id: s.id,
              title: s.title ?? '',
              language: s.language ?? '',
              codec: codec,
              isBitmap: _isBitmapSubtitleCodec(codec),
            ),
          );
        }
        _subtitleTracksCtrl.add(subs);
      }),
      _player.stream.track.listen((t) {
        if (_disposed) return;
        _activeAudioCtrl.add(t.audio.id);
        _activeSubCtrl.add(t.subtitle.id);
        unawaited(_syncSubtitleRendererMode(t.subtitle));
      }),
      _player.stream.subtitle.listen((lines) {
        if (!_disposed) {
          _subtitleLinesCtrl.add(SubtitleHelper.cleanCueLines(lines));
        }
      }),
      _player.stream.videoParams.listen((vp) {
        if (_disposed) return;
        if ((vp.dw ?? 0) > 0) _hasStartedVideo = true;
        _videoParams = vp;
        _emitVideoInfo();
        unawaited(_refreshVideoFrameRate());
        // 兜底自愈：若未标注 DV/HDR/10bit 的片源在 iOS 上被 FFmpeg 补丁落入 8-bit BGRA，
        // 立即热切至真 10-bit P010 重建解码器，彻底杜绝无标签 10-bit DV/HDR 紫绿偏色。
        if (!kIsWeb &&
            Platform.isIOS &&
            !_usingSoftwareDecode &&
            _iosAutoFixedBgraGen != _openGen &&
            (vp.hwPixelformat == 'bgra' || vp.pixelformat == 'bgra')) {
          _iosAutoFixedBgraGen = _openGen;
          unawaited(_upgradeIosBgraToP010(_openGen));
        }
      }),
      _player.stream.error.listen((err) {
        if (_disposed || err.isEmpty || _suppressErrors) return;
        final lower = err.toLowerCase();
        // 忽略非致命探测日志
        if (lower.contains('avoption') ||
            lower.contains('subtitle') ||
            lower.contains('property')) {
          return;
        }
        // 非致命解码器/音频轨道告警（例如某条音轨缺失解码器，但画面仍可播放）降级为顶部轻提示，不再弹红框锁死界面！
        final isNonFatalTrackErr =
            lower.contains('failed to initialize a decoder for codec') ||
                lower.contains('could not open/initialize audio') ||
                lower.contains('audio device') ||
                lower.contains('vo/gpu');
        if (isNonFatalTrackErr || _hasStartedVideo) {
          _warnCtrl.add(err);
          return;
        }
        _fatalErrCtrl.add(err);
      }),
    ]);

    if (!kIsWeb && Platform.isAndroid) {
      final hwdec = _resolveHwdecString(initialSource);
      _textureController = VideoController(
        _player,
        configuration: VideoControllerConfiguration(
          vo: 'gpu-next',
          hwdec: hwdec,
          // 始终保持底层硬件加速上下文可用（具体软硬解由 mpv hwdec 属性动态控制），
          // 避免首集杜比 P5 软解起播后切集到 HDR10 或手动切硬解时被锁死在软解
          enableHardwareAcceleration: true,
        ),
      );
      _voLabel = 'gpu-next (GLES)';
      _outputMode = _MpvOutputMode.texture;
      _surfaceCtrl.add(null);
      await _textureController!.platform.future;
      await _applyFastMpvProperties(
        source: initialSource,
        isAndroidGpuNext: true,
      );
    } else {
      final elig = await hdrSurfaceEligibility();
      if (_disposed) return;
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
        _outputMode = _MpvOutputMode.hdrSurface;
        _surfaceCtrl.add(null);

        await _applyFastMpvProperties(
          source: initialSource,
          isAndroidGpuNext: false,
        );
        final res = await hdr.attach();
        if (_disposed) return;
        if (res == HdrAttachResult.attached) {
          _hdrAttached = true;
          _surfaceCtrl.add(null);
          unawaited(
            hdr.lost.then((_) {
              if (!_disposed && _hdrController == hdr) {
                unawaited(_fallbackFromHdrToTexture());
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
  }

  Future<void> _initTextureFallback(MediaSourceInfo? source) async {
    final hwdec = _resolveHwdecString(source);
    _textureController = VideoController(
      _player,
      configuration: VideoControllerConfiguration(
        hwdec: hwdec,
        enableHardwareAcceleration: true,
      ),
    );
    _voLabel = 'libmpv';
    _outputMode = _MpvOutputMode.texture;
    _surfaceCtrl.add(null);
    await _textureController!.platform.future;
    await _applyFastMpvProperties(source: source, isAndroidGpuNext: false);
  }

  Future<void> _fallbackFromHdrToTexture() async {
    if (_fellBackToTexture || _disposed) return;
    _fellBackToTexture = true;
    final resumePos = _lastPos;
    final hdr = _hdrController;
    _hdrController = null;
    _hdrAttached = false;
    _surfaceCtrl.add(null);
    try {
      await hdr?.detach();
    } catch (_) {}
    if (_disposed) return;

    // 回退到 libmpv 纹理前必须彻底清理 HdrVideoController 遗留的 MoltenVK / wid 属性，
    // 否则 media_kit_video iOS TextureHW 调用 mpv_render_context_create(OpenGL) 失败会触发 exit(1) 闪退！
    final platform = _player.platform;
    if (platform is NativePlayer) {
      for (final pair in const [
        ('wid', '0'),
        ('target-colorspace-hint', 'no'),
        ('gpu-context', 'auto'),
        ('gpu-api', 'auto'),
        ('vo', 'libmpv'),
      ]) {
        try {
          await platform.setProperty(pair.$1, pair.$2);
        } catch (_) {}
      }
    }
    if (_disposed) return;

    await _initTextureFallback(_lastSource);
    final url = _lastUrl;
    if (url != null && url.isNotEmpty && !_disposed) {
      await _player.open(
        Media(
          url,
          httpHeaders: _lastHeaders,
          start: resumePos.inSeconds > 2 ? resumePos : null,
        ),
        play: true,
      );
    }
  }

  Future<void> _upgradeIosBgraToP010(int gen) async {
    if (_disposed || gen != _openGen || _usingSoftwareDecode) return;
    final platform = _player.platform;
    if (platform is! NativePlayer) return;
    _lastAppliedSig = '';
    try {
      await _hdrController?.setOption('hwdec', 'videotoolbox');
      await _hdrController?.setOption('hwdec-image-format', 'p010');
      await platform.setProperty('hwdec', 'videotoolbox');
      await platform.setProperty('hwdec-image-format', 'p010');
      if (_disposed || gen != _openGen) return;
      await platform.setProperty('vid', 'no');
      await platform.setProperty('vid', 'auto');
      _hwdecRuntime = 'videotoolbox';
      _emitVideoInfo();
    } catch (_) {}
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
            .timeout(const Duration(seconds: 25));
      } on TimeoutException {
        // 慢速起播缓冲中：不要把缓冲超时误判为 HDR 渲染失败
        return;
      }
    }
    if (_disposed || gen != _openGen || _hdrController != hdr) return;
    if (_hasStartedVideo) return;
    final start = await hdr.awaitVideoOutput();
    if (_disposed || gen != _openGen || _hdrController != hdr) return;
    // 关键修复：HdrOutputStart.timedOut 仅表示 4K/DV 缓冲或首帧着色器编译较慢（>2s），
    // 绝不能在 timedOut 时强行销毁 HdrVideo 回退到 OpenGL 纹理（iOS 上会直接触发 exit(1) 闪退）！
    if (start == HdrOutputStart.failed || start == HdrOutputStart.lost) {
      await _fallbackFromHdrToTexture();
    }
  }

  /// Android MPV 首帧守卫（对标 SenPlayer / CapyPlayer）：
  /// 若 gpu-next + mediacodec 零拷贝在个别机型/4K 10bit HEVC 上 6s 仍卡起点不出帧，
  /// 先降级到 mediacodec-copy；再 5s 仍不出帧则自动切到标准 libmpv texture 重开，杜绝无限黑屏转圈。
  Future<void> _verifyAndroidOutputAfterOpen(
    int gen,
    Duration openStartPos,
  ) async {
    bool progressedOrPaused() =>
        _hasStartedVideo ||
        (_lastPos - openStartPos).inMilliseconds > 250 ||
        !_player.state.playing;

    await Future<void>.delayed(const Duration(seconds: 6));
    if (_disposed || gen != _openGen || progressedOrPaused()) {
      return;
    }
    if (!_androidForceHwdecCopy && !_usingSoftwareDecode) {
      _androidForceHwdecCopy = true;
      _lastAppliedSig = '';
      final platform = _player.platform;
      if (platform is NativePlayer) {
        try {
          await platform.setProperty('hwdec', 'mediacodec-copy');
          _hwdecRuntime = 'mediacodec-copy';
          _emitVideoInfo();
          _warnCtrl.add('MPV 硬解直出超时，已自动切换 mediacodec-copy 兼容模式');
        } catch (_) {}
      }
    }

    await Future<void>.delayed(const Duration(seconds: 5));
    if (_disposed ||
        gen != _openGen ||
        progressedOrPaused() ||
        _androidFellBackToLibmpv) {
      return;
    }
    await _fallbackAndroidGpuNextToLibmpv(gen);
  }

  Future<void> _fallbackAndroidGpuNextToLibmpv(int gen) async {
    if (_disposed || gen != _openGen || _androidFellBackToLibmpv) return;
    _androidFellBackToLibmpv = true;
    _lastAppliedSig = '';
    final url = _lastUrl;
    if (url == null || url.isEmpty) return;
    await _initTextureFallback(_lastSource);
    if (_disposed || gen != _openGen) return;
    _warnCtrl.add('gpu-next 渲染未出帧，已自动回退 libmpv 兼容渲染');
    await _applyFastMpvProperties(
      source: _lastSource,
      isAndroidGpuNext: false,
      isLocalProxy: _isLocalLoopbackUrl(url),
    );
    if (_disposed || gen != _openGen) return;
    await _player.open(
      Media(
        url,
        httpHeaders: _lastHeaders,
        start: _lastPos.inSeconds > 2 ? _lastPos : null,
      ),
      play: true,
    );
  }

  Future<void> _syncSubtitleRendererMode(SubtitleTrack track) async {
    final platform = _player.platform;
    if (platform is! NativePlayer) return;
    final isBitmap = _isBitmapSubtitleCodec(track.codec ?? '');
    if (isBitmap != _mpvDrawsSubtitles) {
      _mpvDrawsSubtitles = isBitmap;
      try {
        await platform.setProperty('sub-visibility', isBitmap ? 'yes' : 'no');
      } catch (_) {}
      _surfaceCtrl.add(null);
    }
  }

  @override
  Future<void> open({
    required String url,
    required Map<String, String> headers,
    required MediaSourceInfo? source,
    Duration? startAt,
    bool play = true,
  }) async {
    if (_disposed) return;
    final gen = ++_openGen;
    final openStartPos = startAt ?? Duration.zero;
    _lastUrl = url;
    _lastHeaders = headers;
    _lastSource = source;
    _lastPos = openStartPos;
    _videoFrameRate = null;
    _hasStartedVideo = false;
    await setSubtitleDelay(0.0);
    final isLocalProxy = _isLocalLoopbackUrl(url);
    await _applyFastMpvProperties(
      source: source,
      isAndroidGpuNext:
          !kIsWeb && Platform.isAndroid && !_androidFellBackToLibmpv,
      isLocalProxy: isLocalProxy,
    );
    if (_disposed || gen != _openGen) return;
    await _player.open(
      Media(url, httpHeaders: headers, start: startAt),
      play: play,
    );
    if (_hdrController != null) {
      unawaited(_verifyHdrOutputAfterOpen(gen));
    } else if (!kIsWeb && Platform.isAndroid && play) {
      unawaited(_verifyAndroidOutputAfterOpen(gen, openStartPos));
    }
  }

  @override
  Future<void> play() => _player.play();

  @override
  Future<void> pause() => _player.pause();

  @override
  Future<void> playOrPause() => _player.playOrPause();

  @override
  Future<void> seek(Duration position) => _player.seek(position);

  @override
  Future<void> setRate(double rate) => _player.setRate(rate);

  @override
  Future<void> setVolume(double volume0To100) =>
      _player.setVolume(volume0To100.clamp(0.0, 100.0));

  @override
  Future<void> setFit(BoxFit fit) async {
    _hdrController?.setFit(
      fit == BoxFit.cover ? HdrVideoFit.cover : HdrVideoFit.contain,
    );
  }

  @override
  Future<void> selectAudio(EngineTrack track) async {
    final t = _audioTrackMap[track.id];
    if (t != null) await _player.setAudioTrack(t);
  }

  @override
  Future<void> selectSubtitle(EngineTrack? track) async {
    if (track == null) {
      await _player.setSubtitleTrack(SubtitleTrack.no());
      return;
    }
    final t = _subTrackMap[track.id];
    if (t != null) await _player.setSubtitleTrack(t);
  }

  @override
  Future<void> loadExternalSubtitle({
    required String uriOrPath,
    required String title,
    required String language,
  }) async {
    await _player.setSubtitleTrack(
      SubtitleTrack.uri(uriOrPath, title: title, language: language),
    );
  }

  @override
  Future<void> setToneMapping(String mode) async {
    _activeToneMapping = mode;
    _lastAppliedSig = '';
    final platform = _player.platform;
    if (platform is NativePlayer) {
      try {
        await platform.setProperty('tone-mapping', mode);
      } catch (_) {}
    }
    if (_hdrController != null) {
      unawaited(_hdrController!.setOption('tone-mapping', mode));
    }
  }

  @override
  Future<void> setDecodeMode(String dvMode, MediaSourceInfo? source) async {
    if (_activeDvMode == dvMode) return;
    _activeDvMode = dvMode;
    _lastAppliedSig = '';
    final hwdec = _resolveHwdecString(source);
    final isIos = !kIsWeb && Platform.isIOS;
    final iosImgFmt = isIos ? _resolveIosHwdecImageFormat(source) : '';
    final platform = _player.platform;
    if (_hdrController != null) {
      await _hdrController!.setOption('hwdec', hwdec);
      if (isIos) {
        await _hdrController!.setOption('hwdec-image-format', iosImgFmt);
      }
    }
    if (platform is NativePlayer) {
      try {
        await platform.setProperty('hwdec', hwdec);
        if (isIos) {
          await platform.setProperty('hwdec-image-format', iosImgFmt);
        }
        // 播放中切换软硬解时循环一次 vid 迫使 libmpv 立即重建视频解码器而不断音频缓冲
        if (_hasStartedVideo) {
          await platform.setProperty('vid', 'no');
          await platform.setProperty('vid', 'auto');
        }
      } catch (_) {}
    }
    _usingSoftwareDecode = hwdec == 'no';
    _androidDvP5AutoSw = !kIsWeb &&
        Platform.isAndroid &&
        dvMode == 'auto' &&
        _settings.hardwareDecode &&
        (source?.isDolbyVisionProfile5 ?? false);
    _hwdecRuntime = hwdec;
    _emitVideoInfo();
  }

  @override
  Future<void> setSubtitleDelay(double delaySec) async {
    final platform = _player.platform;
    if (platform is NativePlayer) {
      try {
        await platform.setProperty(
          'sub-delay',
          delaySec.clamp(-10.0, 10.0).toStringAsFixed(2),
        );
      } catch (_) {}
    }
  }

  @override
  Future<void> onAppBackground({required bool inPip}) async {
    _suppressErrors = true;
    if (!inPip) {
      await _player.pause();
    }
  }

  @override
  Future<void> onAppResume({
    required Duration resumePosition,
    required bool wasPlaying,
  }) async {
    // 后台切回前台时，Android OpenGL Surface 重建可能触发瞬态 mpv 报错；屏蔽 1.5s 并平滑恢复
    Future<void>.delayed(const Duration(milliseconds: 1500), () {
      _suppressErrors = false;
    });
    if (_disposed) return;
    if (!kIsWeb && Platform.isAndroid && _lastUrl != null) {
      // 若底层 mpv 状态因后台销毁而归零，静默重开到原进度，彻底消除“划到后台再返回报播放错误”
      if (_player.state.duration == Duration.zero &&
          resumePosition > Duration.zero) {
        await open(
          url: _lastUrl!,
          headers: _lastHeaders,
          source: _lastSource,
          startAt: resumePosition,
          play: wasPlaying,
        );
        return;
      }
    }
    if (wasPlaying) {
      await _player.play();
    }
  }

  @override
  Widget buildVideoView({
    required BoxFit fit,
    required bool routeTransitionDone,
  }) {
    switch (_outputMode) {
      case _MpvOutputMode.hdrSurface when _hdrController != null:
        final hdrView = HdrVideo(
          controller: _hdrController!,
          fit: fit == BoxFit.cover ? HdrVideoFit.cover : HdrVideoFit.contain,
        );
        if (!kIsWeb && (Platform.isIOS || Platform.isMacOS)) {
          return IgnorePointer(child: hdrView);
        }
        return hdrView;
      case _MpvOutputMode.texture when _textureController != null:
        return Video(
          controller: _textureController!,
          fit: fit,
          filterQuality: FilterQuality.medium,
          controls: NoVideoControls,
          subtitleViewConfiguration: const SubtitleViewConfiguration(
            visible: false,
          ),
        );
      default:
        return const ColoredBox(color: Colors.black);
    }
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _openGen++;
    for (final s in _subs) {
      await s.cancel();
    }
    _subs.clear();
    final hdr = _hdrController;
    _hdrController = null;
    _textureController = null;
    try {
      await hdr?.detach();
    } catch (_) {}
    try {
      await _player.dispose();
    } catch (_) {}
    for (final c in <StreamController<dynamic>>[
      _playingCtrl,
      _bufferingCtrl,
      _positionCtrl,
      _durationCtrl,
      _bufferedCtrl,
      _audioTracksCtrl,
      _subtitleTracksCtrl,
      _activeAudioCtrl,
      _activeSubCtrl,
      _subtitleLinesCtrl,
      _videoInfoCtrl,
      _fatalErrCtrl,
      _warnCtrl,
      _completedCtrl,
      _surfaceCtrl,
    ]) {
      if (!c.isClosed) await c.close();
    }
  }
}

// =============================================================================
// 4. Dongwen Core 自研播放引擎（FFmpeg C API + WASAPI + Flutter PixelBufferTexture）
// =============================================================================
class DongwenCorePlayerEngine extends DongwenPlayerEngine {
  @override
  EngineKind get kind => EngineKind.core;

  final dwc.DongwenCorePlatformPlayer _core = dwc.DongwenCorePlatformPlayer();
  final List<StreamSubscription<dynamic>> _subs = [];

  final _playingCtrl = StreamController<bool>.broadcast();
  final _bufferingCtrl = StreamController<bool>.broadcast();
  final _positionCtrl = StreamController<Duration>.broadcast();
  final _durationCtrl = StreamController<Duration>.broadcast();
  final _bufferedCtrl = StreamController<Duration>.broadcast();
  final _audioTracksCtrl = StreamController<List<EngineTrack>>.broadcast();
  final _subtitleTracksCtrl = StreamController<List<EngineTrack>>.broadcast();
  final _activeAudioCtrl = StreamController<String>.broadcast();
  final _activeSubCtrl = StreamController<String>.broadcast();
  final _subtitleLinesCtrl = StreamController<List<String>>.broadcast();
  final _videoInfoCtrl = StreamController<EngineVideoInfo>.broadcast();
  final _fatalErrCtrl = StreamController<String>.broadcast();
  final _warnCtrl = StreamController<String>.broadcast();
  final _completedCtrl = StreamController<void>.broadcast();
  final _surfaceCtrl = StreamController<void>.broadcast();

  bool _disposed = false;
  bool _playing = false;
  int _videoWidth = 16;
  int _videoHeight = 9;
  String _activeAudioId = '';
  String _activeSubId = 'no';

  @override
  Stream<bool> get playingStream => _playingCtrl.stream;
  @override
  Stream<bool> get bufferingStream => _bufferingCtrl.stream;
  @override
  Stream<Duration> get positionStream => _positionCtrl.stream;
  @override
  Stream<Duration> get durationStream => _durationCtrl.stream;
  @override
  Stream<Duration> get bufferedStream => _bufferedCtrl.stream;
  @override
  Stream<List<EngineTrack>> get audioTracksStream => _audioTracksCtrl.stream;
  @override
  Stream<List<EngineTrack>> get subtitleTracksStream => _subtitleTracksCtrl.stream;
  @override
  Stream<String> get activeAudioIdStream => _activeAudioCtrl.stream;
  @override
  Stream<String> get activeSubtitleIdStream => _activeSubCtrl.stream;
  @override
  Stream<List<String>> get subtitleLinesStream => _subtitleLinesCtrl.stream;
  @override
  Stream<EngineVideoInfo> get videoInfoStream => _videoInfoCtrl.stream;
  @override
  Stream<String> get fatalErrorStream => _fatalErrCtrl.stream;
  @override
  Stream<String> get warningStream => _warnCtrl.stream;
  @override
  Stream<void> get completedStream => _completedCtrl.stream;
  @override
  Stream<void> get surfaceChangedStream => _surfaceCtrl.stream;

  @override
  Future<({Uint8List rgba, int width, int height})?> captureLowResFrame({
    int width = 256,
    int height = 144,
  }) async {
    final rgba = await _core.captureLowResRgba(width: width, height: height);
    if (rgba == null || rgba.isEmpty) return null;
    return (rgba: rgba, width: width, height: height);
  }

  @override
  Future<void> initialize({
    required PlayerSettings settings,
    required MediaSourceInfo? initialSource,
    required String title,
  }) async {
    final hwMode = settings.hardwareDecode
        ? dwc.DwHwMode.auto
        : dwc.DwHwMode.forceSw;
    await _core.initialize(
      hwMode: hwMode,
      bufferBudgetMb: settings.bufferSizeMb.clamp(16, 256),
      maxOutputWidth: 1920,
      maxOutputHeight: 1080,
    );

    _subs.addAll([
      _core.playingStream.listen((p) {
        _playing = p;
        if (!_playingCtrl.isClosed) _playingCtrl.add(p);
      }),
      _core.bufferingStream.listen((b) {
        if (!_bufferingCtrl.isClosed) _bufferingCtrl.add(b);
      }),
      _core.positionStream.listen((pos) {
        if (!_positionCtrl.isClosed) _positionCtrl.add(pos);
      }),
      _core.durationStream.listen((dur) {
        if (!_durationCtrl.isClosed) _durationCtrl.add(dur);
      }),
      _core.bufferedStream.listen((buf) {
        if (!_bufferedCtrl.isClosed) _bufferedCtrl.add(buf);
      }),
      _core.subtitleStream.listen((text) {
        if (!_subtitleLinesCtrl.isClosed) {
          _subtitleLinesCtrl.add(text.isEmpty ? const [] : text.split('\n'));
        }
      }),
      _core.videoInfoStream.listen((vi) {
        if (vi.width > 0 && vi.height > 0) {
          final sizeChanged = vi.width != _videoWidth || vi.height != _videoHeight;
          _videoWidth = vi.width;
          _videoHeight = vi.height;
          if (sizeChanged && !_surfaceCtrl.isClosed) {
            _surfaceCtrl.add(null);
          }
        }
        if (!_videoInfoCtrl.isClosed) {
          _videoInfoCtrl.add(EngineVideoInfo(
            width: vi.width,
            height: vi.height,
            frameRate: vi.frameRate > 0 ? vi.frameRate : null,
            colorInfo: vi.colorInfo,
            decoderLabel: vi.decoderLabel,
            pipelineLabel: vi.pipelineLabel.isNotEmpty ? vi.pipelineLabel : 'Dongwen Core',
            isSoftwareDecode: vi.isSoftwareDecode,
          ));
        }
      }),
      _core.tracksStream.listen((tracks) {
        final audios = <EngineTrack>[];
        final subs = <EngineTrack>[];
        for (final t in tracks) {
          if (t.type == dwc.DwTrackType.audio) {
            audios.add(EngineTrack(
              id: '${t.streamIndex}',
              title: t.title,
              language: t.language,
              codec: t.codec,
              channels: t.channels > 0 ? t.channels : null,
            ));
            if (t.isDefault && _activeAudioId.isEmpty) {
              _activeAudioId = '${t.streamIndex}';
            }
          } else if (t.type == dwc.DwTrackType.subtitle) {
            subs.add(EngineTrack(
              id: '${t.streamIndex}',
              title: t.title,
              language: t.language,
              codec: t.codec,
              isBitmap: t.isBitmap,
            ));
            if (t.isDefault && !t.isBitmap && _activeSubId == 'no') {
              _activeSubId = '${t.streamIndex}';
            }
          }
        }
        if (!_audioTracksCtrl.isClosed) _audioTracksCtrl.add(audios);
        if (!_subtitleTracksCtrl.isClosed) _subtitleTracksCtrl.add(subs);
        if (_activeAudioId.isEmpty && audios.isNotEmpty) {
          _activeAudioId = audios.first.id;
        }
        if (!_activeAudioCtrl.isClosed) _activeAudioCtrl.add(_activeAudioId);
        if (!_activeSubCtrl.isClosed) _activeSubCtrl.add(_activeSubId);
      }),
      _core.warningStream.listen((w) {
        if (!_warnCtrl.isClosed) _warnCtrl.add(w);
      }),
      _core.errorStream.listen((e) {
        if (!_fatalErrCtrl.isClosed) _fatalErrCtrl.add(e);
      }),
      _core.completedStream.listen((_) {
        if (!_completedCtrl.isClosed) _completedCtrl.add(null);
      }),
    ]);

    if (!_surfaceCtrl.isClosed) _surfaceCtrl.add(null);
  }

  @override
  Future<void> open({
    required String url,
    required Map<String, String> headers,
    required MediaSourceInfo? source,
    Duration? startAt,
    bool play = true,
  }) async {
    _activeAudioId = '';
    _activeSubId = 'no';
    final rc = await _core.open(
      url,
      headers: headers,
      startAt: startAt ?? Duration.zero,
      autoPlay: play,
    );
    if (rc != 0 && !_fatalErrCtrl.isClosed) {
      _fatalErrCtrl.add('Dongwen Core 无法打开片源 (code $rc)');
    }
  }

  @override
  Future<void> play() => _core.play();

  @override
  Future<void> pause() => _core.pause();

  @override
  Future<void> playOrPause() => _playing ? _core.pause() : _core.play();

  @override
  Future<void> seek(Duration position) => _core.seek(position);

  @override
  Future<void> setRate(double rate) => _core.setRate(rate);

  @override
  Future<void> setVolume(double volume0To100) => _core.setVolume(volume0To100);

  @override
  Future<void> setFit(BoxFit fit) async {}

  @override
  Future<void> selectAudio(EngineTrack track) async {
    final idx = int.tryParse(track.id);
    if (idx == null) return;
    _activeAudioId = track.id;
    await _core.selectTrack(dwc.DwTrackType.audio, idx);
    if (!_activeAudioCtrl.isClosed) _activeAudioCtrl.add(_activeAudioId);
  }

  @override
  Future<void> selectSubtitle(EngineTrack? track) async {
    if (track == null) {
      _activeSubId = 'no';
      await _core.selectTrack(dwc.DwTrackType.subtitle, -1);
    } else {
      final idx = int.tryParse(track.id);
      if (idx == null) return;
      _activeSubId = track.id;
      await _core.selectTrack(dwc.DwTrackType.subtitle, idx);
    }
    if (!_activeSubCtrl.isClosed) _activeSubCtrl.add(_activeSubId);
  }

  @override
  Future<void> loadExternalSubtitle({
    required String uriOrPath,
    required String title,
    required String language,
  }) async {
    if (!_warnCtrl.isClosed) {
      _warnCtrl.add('Dongwen Core 外挂字幕将在 Phase 4 接入');
    }
  }

  @override
  Future<void> setDecodeMode(String dvMode, MediaSourceInfo? source) async {
    final mode = switch (dvMode) {
      'software' => dwc.DwHwMode.forceSw,
      'hardware' => dwc.DwHwMode.forceHw,
      _ => dwc.DwHwMode.auto,
    };
    await _core.setHwMode(mode);
  }

  @override
  Future<void> setSubtitleDelay(double delaySec) => _core.setSubtitleDelay(delaySec);

  @override
  Future<void> onAppBackground({required bool inPip}) async {
    if (!inPip) await _core.pause();
  }

  @override
  Future<void> onAppResume({
    required Duration resumePosition,
    required bool wasPlaying,
  }) async {
    if (wasPlaying) await _core.play();
  }

  @override
  Widget buildVideoView({
    required BoxFit fit,
    required bool routeTransitionDone,
  }) {
    final texId = _core.textureId;
    if (texId == null) {
      return const ColoredBox(color: Colors.black);
    }
    final w = _videoWidth > 0 ? _videoWidth.toDouble() : 16.0;
    final h = _videoHeight > 0 ? _videoHeight.toDouble() : 9.0;
    return ColoredBox(
      color: Colors.black,
      child: FittedBox(
        fit: fit,
        clipBehavior: Clip.hardEdge,
        child: SizedBox(
          width: w,
          height: h,
          child: Texture(
            textureId: texId,
            filterQuality: FilterQuality.medium,
          ),
        ),
      ),
    );
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    for (final s in _subs) {
      await s.cancel();
    }
    _subs.clear();
    await _core.dispose();
    for (final c in <StreamController<dynamic>>[
      _playingCtrl,
      _bufferingCtrl,
      _positionCtrl,
      _durationCtrl,
      _bufferedCtrl,
      _audioTracksCtrl,
      _subtitleTracksCtrl,
      _activeAudioCtrl,
      _activeSubCtrl,
      _subtitleLinesCtrl,
      _videoInfoCtrl,
      _fatalErrCtrl,
      _warnCtrl,
      _completedCtrl,
      _surfaceCtrl,
    ]) {
      if (!c.isClosed) await c.close();
    }
  }
}
