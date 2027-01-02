import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:dongwen_core/dongwen_core.dart' as dwc;
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';

import '../models/media_models.dart';
import '../services/storage_service.dart';
import '../services/subtitle_helper.dart';

/// 冬温 100% 自研单播放引擎标识（已彻底移除全部第三方 MDK / EXO / MPV 内核）
enum EngineKind {
  core;

  String get shortTag => 'Dongwen Core';
  String get displayName => 'Dongwen Core 3.0（自研商业影院内核）';
  String get prefValue => 'core';

  static List<EngineKind> availableOnCurrentPlatform() =>
      const [EngineKind.core];

  static EngineKind resolve(String _) => EngineKind.core;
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

class EngineTitle {
  const EngineTitle({
    required this.index,
    required this.playlistId,
    required this.duration,
    required this.sizeBytes,
    this.chapterCount = 0,
    this.clipCount = 1,
    this.name = '',
  });

  final int index;
  final int playlistId;
  final Duration duration;
  final int sizeBytes;
  final int chapterCount;
  final int clipCount;
  final String name;

  String get displayLabel {
    if (name.trim().isNotEmpty) return name.trim();
    final gb = sizeBytes > 0
        ? '${(sizeBytes / (1024 * 1024 * 1024)).toStringAsFixed(1)} GB'
        : '';
    return [
      index == 0 ? '主正片' : '标题 #${index + 1}',
      if (playlistId > 0) '${playlistId.toString().padLeft(5, '0')}.mpls',
      if (gb.isNotEmpty) gb,
    ].join(' · ');
  }
}

class EngineChapter {
  const EngineChapter({
    required this.index,
    required this.start,
    required this.end,
    this.title = '',
  });

  final int index;
  final Duration start;
  final Duration end;
  final String title;

  String get displayLabel =>
      title.trim().isNotEmpty ? title.trim() : '第 ${index + 1} 章';
}

class EngineVideoInfo {
  const EngineVideoInfo({
    this.width = 0,
    this.height = 0,
    this.frameRate,
    this.bitDepth = 8,
    this.hdrFormat = dwc.DwHdrFormat.none,
    this.colorInfo = '',
    this.decoderLabel = '',
    this.pipelineLabel = '',
    this.isSoftwareDecode = false,
    this.maxCllNits = 0,
    this.maxFallNits = 0,
    this.masteringMinNits = 0,
    this.masteringMaxNits = 0,
    this.displayMaxNits = 0,
    this.hdrPassthroughActive = false,
    this.doviProfile = 0,
    this.doviRpuActive = false,
    this.isIsoDisc = false,
  });

  final int width;
  final int height;
  final double? frameRate;
  final int bitDepth;
  final dwc.DwHdrFormat hdrFormat;
  final String colorInfo;
  final String decoderLabel;
  final String pipelineLabel;
  final bool isSoftwareDecode;
  final double maxCllNits;
  final double maxFallNits;
  final double masteringMinNits;
  final double masteringMaxNits;
  final double displayMaxNits;
  final bool hdrPassthroughActive;
  final int doviProfile;
  final bool doviRpuActive;
  final bool isIsoDisc;

  bool get isHdrSource => hdrFormat.isHdr;
  bool get isDolbyVision => hdrFormat.isDolbyVision || doviProfile > 0;
}

/// 蓝光 HDMV PGS / DVD VobSub 原生图形位图字幕帧（GPU 纹理图像 + 原盘标准画布坐标）
class EngineSubtitleBitmap {
  const EngineSubtitleBitmap({
    required this.seq,
    required this.image,
    required this.canvasWidth,
    required this.canvasHeight,
    required this.x,
    required this.y,
    required this.width,
    required this.height,
  });

  final int seq;
  final ui.Image image;
  final int canvasWidth;
  final int canvasHeight;
  final int x;
  final int y;
  final int width;
  final int height;
}

/// 外挂 SRT / WebVTT / ASS / SSA 字幕解析器（零外部依赖，直接灌入 [TimedSubtitleScheduler]）
class ExternalSubtitleParser {
  static final RegExp _srtVttArrow = RegExp(
    r'((?:\d{1,2}:)?\d{1,2}:\d{2}[.,]\d{1,3})\s*-->\s*((?:\d{1,2}:)?\d{1,2}:\d{2}[.,]\d{1,3})',
  );

  static double? _parseTimestampSec(String raw) {
    final s = raw.trim().replaceAll(',', '.');
    final parts = s.split(':');
    if (parts.length < 2 || parts.length > 3) return null;
    double hours = 0;
    double mins = 0;
    double secs = 0;
    if (parts.length == 3) {
      hours = double.tryParse(parts[0]) ?? -1;
      mins = double.tryParse(parts[1]) ?? -1;
      secs = double.tryParse(parts[2]) ?? -1;
    } else {
      mins = double.tryParse(parts[0]) ?? -1;
      secs = double.tryParse(parts[1]) ?? -1;
    }
    if (hours < 0 || mins < 0 || secs < 0) return null;
    return hours * 3600.0 + mins * 60.0 + secs;
  }

  /// 解析完整字幕文本并返回填充完毕的 [TimedSubtitleScheduler]
  static int populateScheduler(
    String rawContent,
    TimedSubtitleScheduler scheduler,
  ) {
    scheduler.clear();
    var text = rawContent;
    if (text.startsWith('\uFEFF')) {
      text = text.substring(1);
    }
    text = text.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
    if (text.trim().isEmpty) return 0;

    final upperHead =
        text.length > 512 ? text.substring(0, 512).toUpperCase() : text.toUpperCase();
    final isAss = upperHead.contains('[SCRIPT INFO]') ||
        upperHead.contains('[EVENTS]') ||
        RegExp(r'^\s*Dialogue\s*:', multiLine: true, caseSensitive: false)
            .hasMatch(text);

    if (isAss) {
      return _parseAss(text, scheduler);
    }
    return _parseSrtOrVtt(text, scheduler);
  }

  static int _parseAss(String text, TimedSubtitleScheduler scheduler) {
    int startCol = 1;
    int endCol = 2;
    int textCol = 9;
    bool inEvents = false;
    int count = 0;

    for (final line in text.split('\n')) {
      final trimmed = line.trim();
      if (trimmed.isEmpty || trimmed.startsWith(';')) continue;
      if (trimmed.startsWith('[') && trimmed.endsWith(']')) {
        inEvents = trimmed.toUpperCase() == '[EVENTS]';
        continue;
      }
      if (inEvents && trimmed.toLowerCase().startsWith('format:')) {
        final cols = trimmed
            .substring(7)
            .split(',')
            .map((c) => c.trim().toLowerCase())
            .toList();
        final sIdx = cols.indexOf('start');
        final eIdx = cols.indexOf('end');
        final tIdx = cols.indexOf('text');
        if (sIdx >= 0 && eIdx >= 0 && tIdx > eIdx) {
          startCol = sIdx;
          endCol = eIdx;
          textCol = tIdx;
        }
        continue;
      }
      if (!trimmed.toLowerCase().startsWith('dialogue:')) continue;
      final payload = trimmed.substring(9);
      final fields = <String>[];
      int cur = 0;
      for (int i = 0; i < textCol; i++) {
        final comma = payload.indexOf(',', cur);
        if (comma < 0) break;
        fields.add(payload.substring(cur, comma).trim());
        cur = comma + 1;
      }
      if (fields.length < textCol || cur > payload.length) continue;
      final dialogueText = payload.substring(cur);
      final startSec = _parseTimestampSec(fields[startCol]);
      final endSec = _parseTimestampSec(fields[endCol]);
      if (startSec == null || endSec == null || endSec <= startSec) continue;

      final before = scheduler.length;
      scheduler.addCue(
        startSec: startSec,
        endSec: endSec,
        rawLines: [dialogueText],
        currentPosSec: 0,
      );
      if (scheduler.length > before) count++;
    }
    return count;
  }

  static int _parseSrtOrVtt(String text, TimedSubtitleScheduler scheduler) {
    final lines = text.split('\n');
    int i = 0;
    int count = 0;
    while (i < lines.length) {
      final line = lines[i].trim();
      if (line.isEmpty ||
          line.toUpperCase().startsWith('WEBVTT') ||
          line.startsWith('NOTE') ||
          line.startsWith('STYLE')) {
        i++;
        continue;
      }
      final m = _srtVttArrow.firstMatch(line);
      if (m == null) {
        i++;
        continue;
      }
      final startSec = _parseTimestampSec(m.group(1)!);
      final endSec = _parseTimestampSec(m.group(2)!);
      i++;
      final cueLines = <String>[];
      while (i < lines.length && lines[i].trim().isNotEmpty) {
        if (_srtVttArrow.hasMatch(lines[i])) break;
        cueLines.add(lines[i]);
        i++;
      }
      if (startSec != null &&
          endSec != null &&
          endSec > startSec &&
          cueLines.isNotEmpty) {
        final before = scheduler.length;
        scheduler.addCue(
          startSec: startSec,
          endSec: endSec,
          rawLines: cueLines,
          currentPosSec: 0,
        );
        if (scheduler.length > before) count++;
      }
    }
    return count;
  }
}

/// 统一自研播放内核接口（Dongwen Core 3.0）
abstract class DongwenPlayerEngine {
  EngineKind get kind => EngineKind.core;

  /// Windows 原生 10-bit PQ / 16-bit scRGB HDR 穿透宿主层激活时，Flutter Scaffold 设为透明
  bool get requiresSeeThroughScaffold => false;

  bool get engineDrawsSubtitles => false;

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
  Stream<List<EngineTitle>> get titlesStream;
  Stream<List<EngineChapter>> get chaptersStream;
  Stream<int> get activeTitleIndexStream;
  Stream<String> get activeAudioIdStream;
  Stream<String> get activeSubtitleIdStream;
  Stream<List<String>> get subtitleLinesStream;
  Stream<EngineSubtitleBitmap?> get subtitleBitmapStream;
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
  Future<void> selectTitle(int titleIndex);
  Future<void> loadExternalSubtitle({
    required String uriOrPath,
    required String title,
    required String language,
  });

  Future<void> setHdrPassthrough(bool enabled) async {}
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

  static DongwenPlayerEngine create([EngineKind _ = EngineKind.core]) =>
      DongwenCorePlayerEngine();

  /// 判断片源是否为 Blu-ray / 4K UHD `.iso` 原盘镜像（此类片源应绕过顺序流代理，直接走内核 64KB 随机块缓存）
  static bool isIsoSource({String? container, String? urlOrPath}) {
    final c = (container ?? '').trim().toLowerCase();
    if (c == 'iso' || c == 'udf' || c == 'bdmv') return true;
    final raw = (urlOrPath ?? '').trim();
    if (raw.isEmpty) return false;
    final path = (Uri.tryParse(raw)?.path ?? raw.split('?').first).toLowerCase();
    return path.endsWith('.iso');
  }

  /// 计算保持原生 4K / 8K 锐度的偶数像素输出尺寸（绝不强制降采样至 2560px）
  static (int, int) computeNativeTextureSize(int width, int height) {
    if (width <= 0 || height <= 0) return (1920, 1080);
    final w = width.isEven ? width : (width - 1).clamp(2, 16384);
    final h = height.isEven ? height : (height - 1).clamp(2, 16384);
    return (w, h);
  }

  static dwc.DwVideoFitMode mapBoxFit(BoxFit fit) => switch (fit) {
        BoxFit.cover => dwc.DwVideoFitMode.cover,
        BoxFit.fill => dwc.DwVideoFitMode.fill,
        BoxFit.fitWidth => dwc.DwVideoFitMode.fitWidth,
        BoxFit.fitHeight => dwc.DwVideoFitMode.fitHeight,
        _ => dwc.DwVideoFitMode.contain,
      };
}

/// 冬温自研商业级播放引擎实现（Dongwen Core 3.0）：
/// - Windows：D3D11VA 10-bit P010 零拷贝硬解 + 底层穿透 `IDXGISwapChain4` 10-bit ST.2084 PQ / 16-bit scRGB
///   原片亮度直通 + 杜比视界 P5 (`IPTPQc2`) / P8 逐帧 RPU 动态重塑着色器 + Event-Driven WASAPI + WSOLA 倍速不变调
/// - 原生支持 Blu-ray / 4K UHD `.iso`（UDF 2.50 / ISO9660 + `BDMV/PLAYLIST/*.mpls` 标题与章节无缝播放）
/// - FFI 跨平台软/硬解帧回退（在无平台插件通道环境自动走 FFI + GPU 上传渲染）
class DongwenCorePlayerEngine extends DongwenPlayerEngine {
  final dwc.DongwenCorePlatformPlayer _platform =
      dwc.DongwenCorePlatformPlayer();
  dwc.DongwenCoreController? _ffiFallback;
  Timer? _ffiFrameTimer;
  final ValueNotifier<ui.Image?> _ffiImage = ValueNotifier<ui.Image?>(null);
  int _lastFfiSeq = -1;
  bool _ffiDecodingImage = false;
  bool _usePlatformChannel = true;

  final List<StreamSubscription<dynamic>> _subs = [];
  bool _disposed = false;
  bool _playing = false;
  bool _hasFirstFrame = false;
  int _videoWidth = 1920;
  int _videoHeight = 1080;
  String _activeAudioId = '';
  String _activeSubId = 'no';
  int _subBmpDecodeGen = 0;
  ui.Image? _activeSubBmpImage;

  // 外挂 SRT / ASS / VTT 与 AI 双语字幕精确时间轴调度器
  final TimedSubtitleScheduler _extSubScheduler = TimedSubtitleScheduler();
  bool _externalSubActive = false;
  double _subtitleDelaySec = 0.0;
  Duration _latestPos = Duration.zero;
  List<String> _lastEmittedExtLines = const [];

  final _playingCtrl = StreamController<bool>.broadcast();
  final _bufferingCtrl = StreamController<bool>.broadcast();
  final _positionCtrl = StreamController<Duration>.broadcast();
  final _durationCtrl = StreamController<Duration>.broadcast();
  final _bufferedCtrl = StreamController<Duration>.broadcast();
  final _audioTracksCtrl = StreamController<List<EngineTrack>>.broadcast();
  final _subtitleTracksCtrl = StreamController<List<EngineTrack>>.broadcast();
  final _titlesCtrl = StreamController<List<EngineTitle>>.broadcast();
  final _chaptersCtrl = StreamController<List<EngineChapter>>.broadcast();
  final _activeTitleCtrl = StreamController<int>.broadcast();
  final _activeAudioCtrl = StreamController<String>.broadcast();
  final _activeSubCtrl = StreamController<String>.broadcast();
  final _subtitleLinesCtrl = StreamController<List<String>>.broadcast();
  final _subtitleBitmapCtrl =
      StreamController<EngineSubtitleBitmap?>.broadcast();
  final _videoInfoCtrl = StreamController<EngineVideoInfo>.broadcast();
  final _fatalErrCtrl = StreamController<String>.broadcast();
  final _warnCtrl = StreamController<String>.broadcast();
  final _completedCtrl = StreamController<void>.broadcast();
  final _surfaceCtrl = StreamController<void>.broadcast();

  @override
  bool get requiresSeeThroughScaffold =>
      _usePlatformChannel && _platform.requiresSeeThrough && _hasFirstFrame;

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
  Stream<List<EngineTitle>> get titlesStream => _titlesCtrl.stream;
  @override
  Stream<List<EngineChapter>> get chaptersStream => _chaptersCtrl.stream;
  @override
  Stream<int> get activeTitleIndexStream => _activeTitleCtrl.stream;
  @override
  Stream<String> get activeAudioIdStream => _activeAudioCtrl.stream;
  @override
  Stream<String> get activeSubtitleIdStream => _activeSubCtrl.stream;
  @override
  Stream<List<String>> get subtitleLinesStream => _subtitleLinesCtrl.stream;
  @override
  Stream<EngineSubtitleBitmap?> get subtitleBitmapStream =>
      _subtitleBitmapCtrl.stream;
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
    if (_usePlatformChannel) {
      final rgba =
          await _platform.captureLowResRgba(width: width, height: height);
      if (rgba == null || rgba.isEmpty) return null;
      return (rgba: rgba, width: width, height: height);
    }
    final rgba =
        _ffiFallback?.captureLowResRgba(width: width, height: height);
    if (rgba == null || rgba.isEmpty) return null;
    return (rgba: rgba, width: width, height: height);
  }

  static dwc.DwHwMode _resolveHwMode(PlayerSettings settings) {
    if (!settings.hardwareDecode || settings.dolbyVisionMode == 'software') {
      return dwc.DwHwMode.forceSw;
    }
    if (settings.dolbyVisionMode == 'hardware') {
      return dwc.DwHwMode.forceHw;
    }
    return dwc.DwHwMode.auto;
  }

  static dwc.DwHdrOutputMode _resolveHdrMode(PlayerSettings settings) =>
      settings.hdrPassthrough
          ? dwc.DwHdrOutputMode.autoPassthrough
          : dwc.DwHdrOutputMode.forceTonemap;

  @override
  Future<void> initialize({
    required PlayerSettings settings,
    required MediaSourceInfo? initialSource,
    required String title,
  }) async {
    final hwMode = _resolveHwMode(settings);
    final hdrMode = _resolveHdrMode(settings);
    final tmCurve = dwc.DwToneMapCurve.fromPref(settings.toneMapping);
    final budgetMb = settings.bufferSizeMb.clamp(16, 256);

    final platformOk = await dwc.DongwenCorePlatformPlayer.isAvailable();
    if (platformOk) {
      _usePlatformChannel = true;
      await _platform.initialize(
        hwMode: hwMode,
        hdrOutputMode: hdrMode,
        toneMapCurve: tmCurve,
        bufferBudgetMb: budgetMb,
        maxOutputWidth: 0,
        maxOutputHeight: 0,
      );
      _bindStreams(
        playing: _platform.playingStream,
        buffering: _platform.bufferingStream,
        position: _platform.positionStream,
        duration: _platform.durationStream,
        buffered: _platform.bufferedStream,
        subtitle: _platform.subtitleStream,
        subtitleBitmap: _platform.subtitleBitmapStream,
        hasFirstFrame: _platform.hasFirstFrameStream,
        videoInfo: _platform.videoInfoStream,
        tracks: _platform.tracksStream,
        titles: _platform.titlesStream,
        chapters: _platform.chaptersStream,
        activeTitle: _platform.activeTitleStream,
        warning: _platform.warningStream,
        error: _platform.errorStream,
        completed: _platform.completedStream,
      );
    } else {
      _usePlatformChannel = false;
      final ctrl = dwc.DongwenCoreController(
        hwMode: hwMode,
        hdrOutputMode: hdrMode,
        toneMapCurve: tmCurve,
        bufferBudgetMb: budgetMb,
        maxOutputWidth: 1920,
        maxOutputHeight: 1080,
      );
      _ffiFallback = ctrl;
      _bindStreams(
        playing: ctrl.playingStream,
        buffering: ctrl.stateStream.map(
          (s) =>
              s == dwc.DwState.opening ||
              s == dwc.DwState.buffering ||
              s == dwc.DwState.seeking,
        ),
        position: ctrl.positionStream,
        duration: ctrl.durationStream,
        buffered: ctrl.bufferedStream,
        subtitle: ctrl.subtitleStream,
        subtitleBitmap: ctrl.subtitleBitmapStream,
        hasFirstFrame: ctrl.hasFirstFrameStream,
        videoInfo: ctrl.videoInfoStream,
        tracks: ctrl.tracksStream,
        titles: ctrl.titlesStream,
        chapters: ctrl.chaptersStream,
        activeTitle: ctrl.activeTitleStream,
        warning: ctrl.warningStream,
        error: ctrl.errorStream,
        completed: ctrl.completedStream,
      );
      _ffiFrameTimer = Timer.periodic(
        const Duration(milliseconds: 33),
        (_) => _pumpFfiVideoFrame(),
      );
    }

    if (!_surfaceCtrl.isClosed) _surfaceCtrl.add(null);
  }

  void _bindStreams({
    required Stream<bool> playing,
    required Stream<bool> buffering,
    required Stream<Duration> position,
    required Stream<Duration> duration,
    required Stream<Duration> buffered,
    required Stream<String> subtitle,
    required Stream<dwc.CoreSubtitleBitmap?> subtitleBitmap,
    required Stream<bool> hasFirstFrame,
    required Stream<dwc.CoreVideoInfo> videoInfo,
    required Stream<List<dwc.CoreTrack>> tracks,
    required Stream<List<dwc.CoreTitle>> titles,
    required Stream<List<dwc.CoreChapter>> chapters,
    required Stream<int> activeTitle,
    required Stream<String> warning,
    required Stream<String> error,
    required Stream<void> completed,
  }) {
    _subs.addAll([
      playing.listen((p) {
        _playing = p;
        if (!_playingCtrl.isClosed) _playingCtrl.add(p);
      }),
      buffering.listen((b) {
        if (!_bufferingCtrl.isClosed) _bufferingCtrl.add(b);
      }),
      position.listen((pos) {
        _latestPos = pos;
        if (!_positionCtrl.isClosed) _positionCtrl.add(pos);
        if (_externalSubActive) {
          _syncExternalSubAt(pos);
        }
      }),
      duration.listen((dur) {
        if (!_durationCtrl.isClosed) _durationCtrl.add(dur);
      }),
      buffered.listen((buf) {
        if (!_bufferedCtrl.isClosed) _bufferedCtrl.add(buf);
      }),
      subtitle.listen((text) {
        if (_externalSubActive) return;
        if (!_subtitleLinesCtrl.isClosed) {
          _subtitleLinesCtrl.add(text.isEmpty ? const [] : text.split('\n'));
        }
      }),
      subtitleBitmap.listen((bmp) {
        if (_externalSubActive) return;
        _handleCoreSubtitleBitmap(bmp);
      }),
      hasFirstFrame.listen((ready) {
        if (_hasFirstFrame != ready) {
          _hasFirstFrame = ready;
          if (!_surfaceCtrl.isClosed) _surfaceCtrl.add(null);
        }
      }),
      videoInfo.listen((vi) {
        if (vi.width > 0 && vi.height > 0) {
          final (nw, nh) =
              DongwenPlayerEngine.computeNativeTextureSize(vi.width, vi.height);
          final sizeChanged = nw != _videoWidth || nh != _videoHeight;
          _videoWidth = nw;
          _videoHeight = nh;
          if (sizeChanged && !_surfaceCtrl.isClosed) {
            _surfaceCtrl.add(null);
          }
        }
        if (!_videoInfoCtrl.isClosed) {
          _videoInfoCtrl.add(EngineVideoInfo(
            width: vi.width,
            height: vi.height,
            frameRate: vi.frameRate > 0 ? vi.frameRate : null,
            bitDepth: vi.bitDepth,
            hdrFormat: vi.hdrFormat,
            colorInfo: vi.colorInfo,
            decoderLabel: vi.decoderLabel,
            pipelineLabel: vi.pipelineLabel.isNotEmpty
                ? vi.pipelineLabel
                : 'Dongwen Core 3.0',
            isSoftwareDecode: vi.isSoftwareDecode,
            maxCllNits: vi.maxCllNits,
            maxFallNits: vi.maxFallNits,
            masteringMinNits: vi.masteringMinNits,
            masteringMaxNits: vi.masteringMaxNits,
            displayMaxNits: vi.displayMaxNits,
            hdrPassthroughActive: vi.hdrPassthroughActive,
            doviProfile: vi.doviProfile,
            doviRpuActive: vi.doviRpuActive,
            isIsoDisc: vi.isIsoDisc,
          ));
        }
      }),
      tracks.listen((list) {
        final audios = <EngineTrack>[];
        final subs = <EngineTrack>[];
        for (final t in list) {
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
            if (t.isDefault &&
                !_externalSubActive &&
                _activeSubId == 'no') {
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
      titles.listen((list) {
        if (_titlesCtrl.isClosed) return;
        _titlesCtrl.add([
          for (final t in list)
            EngineTitle(
              index: t.index,
              playlistId: t.playlistId,
              duration: t.duration,
              sizeBytes: t.sizeBytes,
              chapterCount: t.chapterCount,
              clipCount: t.clipCount,
              name: t.name,
            ),
        ]);
      }),
      chapters.listen((list) {
        if (_chaptersCtrl.isClosed) return;
        _chaptersCtrl.add([
          for (final c in list)
            EngineChapter(
              index: c.index,
              start: c.start,
              end: c.end,
              title: c.title,
            ),
        ]);
      }),
      activeTitle.listen((idx) {
        if (!_activeTitleCtrl.isClosed) _activeTitleCtrl.add(idx);
      }),
      warning.listen((w) {
        if (!_warnCtrl.isClosed) _warnCtrl.add(w);
      }),
      error.listen((e) {
        if (!_fatalErrCtrl.isClosed) _fatalErrCtrl.add(e);
      }),
      completed.listen((_) {
        if (!_completedCtrl.isClosed) _completedCtrl.add(null);
      }),
    ]);
  }

  void _syncExternalSubAt(Duration pos) {
    if (!_externalSubActive || _subtitleLinesCtrl.isClosed) return;
    final lines = _extSubScheduler.activeLinesAt(
      pos.inMilliseconds / 1000.0,
      delaySec: _subtitleDelaySec,
    );
    if (_sameLines(lines, _lastEmittedExtLines)) return;
    _lastEmittedExtLines = lines;
    _subtitleLinesCtrl.add(lines);
  }

  static bool _sameLines(List<String> a, List<String> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  void _clearSubtitleBitmap() {
    _subBmpDecodeGen++;
    final prev = _activeSubBmpImage;
    _activeSubBmpImage = null;
    if (!_subtitleBitmapCtrl.isClosed) {
      _subtitleBitmapCtrl.add(null);
    }
    if (prev != null) {
      Future<void>.delayed(const Duration(milliseconds: 120), () {
        try {
          prev.dispose();
        } catch (_) {}
      });
    }
  }

  void _handleCoreSubtitleBitmap(dwc.CoreSubtitleBitmap? bmp) {
    if (bmp == null || bmp.width <= 0 || bmp.height <= 0 || bmp.rgba.isEmpty) {
      _clearSubtitleBitmap();
      return;
    }
    final gen = ++_subBmpDecodeGen;
    ui.decodeImageFromPixels(
      bmp.rgba,
      bmp.width,
      bmp.height,
      ui.PixelFormat.rgba8888,
      (img) {
        if (_disposed || gen != _subBmpDecodeGen || _externalSubActive) {
          img.dispose();
          return;
        }
        final prev = _activeSubBmpImage;
        _activeSubBmpImage = img;
        if (!_subtitleBitmapCtrl.isClosed) {
          _subtitleBitmapCtrl.add(EngineSubtitleBitmap(
            seq: bmp.seq,
            image: img,
            canvasWidth: bmp.canvasWidth,
            canvasHeight: bmp.canvasHeight,
            x: bmp.x,
            y: bmp.y,
            width: bmp.width,
            height: bmp.height,
          ));
        }
        if (prev != null) {
          Future<void>.delayed(const Duration(milliseconds: 120), () {
            try {
              prev.dispose();
            } catch (_) {}
          });
        }
      },
    );
  }

  void _pumpFfiVideoFrame() {
    final ctrl = _ffiFallback;
    if (_disposed || ctrl == null || _ffiDecodingImage) return;
    final maxBytes = (_videoWidth > 0 ? _videoWidth : 1920) *
        (_videoHeight > 0 ? _videoHeight : 1080) *
        4;
    final snap = ctrl.copyVideoFrame(
      maxBytes: maxBytes < 1920 * 1080 * 4 ? 1920 * 1080 * 4 : maxBytes,
    );
    if (snap == null || snap.seq == _lastFfiSeq) return;
    _lastFfiSeq = snap.seq;
    _ffiDecodingImage = true;
    ui.decodeImageFromPixels(
      snap.rgba,
      snap.width,
      snap.height,
      ui.PixelFormat.rgba8888,
      (img) {
        _ffiDecodingImage = false;
        if (_disposed) {
          img.dispose();
          return;
        }
        final prev = _ffiImage.value;
        _ffiImage.value = img;
        if (prev != null) {
          Future<void>.delayed(const Duration(milliseconds: 100), prev.dispose);
        }
      },
    );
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
    _externalSubActive = false;
    _extSubScheduler.clear();
    _lastEmittedExtLines = const [];
    _clearSubtitleBitmap();
    if (_hasFirstFrame) {
      _hasFirstFrame = false;
      if (!_surfaceCtrl.isClosed) _surfaceCtrl.add(null);
    }

    int rc;
    if (_usePlatformChannel) {
      rc = await _platform.open(
        url,
        headers: headers,
        startAt: startAt ?? Duration.zero,
        autoPlay: play,
      );
    } else {
      rc = _ffiFallback?.open(
            url,
            headers: headers,
            startAt: startAt ?? Duration.zero,
            autoPlay: play,
            asyncOpen: true,
          ) ??
          -1;
    }
    if (rc != 0 && !_fatalErrCtrl.isClosed) {
      _fatalErrCtrl.add('Dongwen Core 无法打开片源 (code $rc)');
    }
  }

  @override
  Future<void> play() async {
    if (_usePlatformChannel) {
      await _platform.play();
    } else {
      _ffiFallback?.play();
    }
  }

  @override
  Future<void> pause() async {
    if (_usePlatformChannel) {
      await _platform.pause();
    } else {
      _ffiFallback?.pause();
    }
  }

  @override
  Future<void> playOrPause() => _playing ? pause() : play();

  @override
  Future<void> seek(Duration position) async {
    _latestPos = position;
    if (_usePlatformChannel) {
      await _platform.seek(position);
    } else {
      _ffiFallback?.seek(position);
    }
    if (_externalSubActive) {
      _syncExternalSubAt(position);
    }
  }

  @override
  Future<void> setRate(double rate) async {
    if (_usePlatformChannel) {
      await _platform.setRate(rate);
    } else {
      _ffiFallback?.setRate(rate);
    }
  }

  @override
  Future<void> setVolume(double volume0To100) async {
    if (_usePlatformChannel) {
      await _platform.setVolume(volume0To100);
    } else {
      _ffiFallback?.setVolume(volume0To100);
    }
  }

  @override
  Future<void> setFit(BoxFit fit) async {
    if (_usePlatformChannel) {
      await _platform.setFitMode(DongwenPlayerEngine.mapBoxFit(fit));
    }
  }

  @override
  Future<void> selectAudio(EngineTrack track) async {
    final idx = int.tryParse(track.id);
    if (idx == null) return;
    _activeAudioId = track.id;
    if (_usePlatformChannel) {
      await _platform.selectTrack(dwc.DwTrackType.audio, idx);
    } else {
      _ffiFallback?.selectTrack(dwc.DwTrackType.audio, idx);
    }
    if (!_activeAudioCtrl.isClosed) _activeAudioCtrl.add(_activeAudioId);
  }

  @override
  Future<void> selectSubtitle(EngineTrack? track) async {
    _externalSubActive = false;
    _extSubScheduler.clear();
    _lastEmittedExtLines = const [];
    _clearSubtitleBitmap();
    if (track == null) {
      _activeSubId = 'no';
      if (_usePlatformChannel) {
        await _platform.selectTrack(dwc.DwTrackType.subtitle, -1);
      } else {
        _ffiFallback?.selectTrack(dwc.DwTrackType.subtitle, -1);
      }
      if (!_subtitleLinesCtrl.isClosed) _subtitleLinesCtrl.add(const []);
    } else {
      final idx = int.tryParse(track.id);
      if (idx == null) return;
      _activeSubId = track.id;
      if (_usePlatformChannel) {
        await _platform.selectTrack(dwc.DwTrackType.subtitle, idx);
      } else {
        _ffiFallback?.selectTrack(dwc.DwTrackType.subtitle, idx);
      }
    }
    if (!_activeSubCtrl.isClosed) _activeSubCtrl.add(_activeSubId);
  }

  @override
  Future<void> selectTitle(int titleIndex) async {
    _activeAudioId = '';
    if (!_externalSubActive) {
      _activeSubId = 'no';
    }
    if (_usePlatformChannel) {
      await _platform.selectTitle(titleIndex);
    } else {
      _ffiFallback?.selectTitle(titleIndex);
    }
  }

  @override
  Future<void> loadExternalSubtitle({
    required String uriOrPath,
    required String title,
    required String language,
  }) async {
    try {
      String path = uriOrPath;
      if (path.startsWith('file://')) {
        path = Uri.parse(path).toFilePath();
      }
      final file = File(path);
      if (!await file.exists()) {
        if (!_warnCtrl.isClosed) _warnCtrl.add('外挂字幕文件不存在');
        return;
      }
      final bytes = await file.readAsBytes();
      String content;
      try {
        content = utf8.decode(bytes);
      } catch (_) {
        content = utf8.decode(bytes, allowMalformed: true);
      }
      final count =
          ExternalSubtitleParser.populateScheduler(content, _extSubScheduler);
      if (count <= 0) {
        if (!_warnCtrl.isClosed) _warnCtrl.add('未能从外挂字幕解析出有效对白');
        return;
      }

      // 关闭内封字幕流，改由外挂高精度时间轴调度器驱动显示
      if (_usePlatformChannel) {
        await _platform.selectTrack(dwc.DwTrackType.subtitle, -1);
      } else {
        _ffiFallback?.selectTrack(dwc.DwTrackType.subtitle, -1);
      }
      _externalSubActive = true;
      _lastEmittedExtLines = const [];
      _clearSubtitleBitmap();
      _activeSubId = 'ext:$uriOrPath';
      if (!_activeSubCtrl.isClosed) _activeSubCtrl.add(_activeSubId);
      _syncExternalSubAt(_latestPos);
    } catch (e) {
      if (!_warnCtrl.isClosed) {
        _warnCtrl.add('加载外挂字幕失败：$e');
      }
    }
  }

  @override
  Future<void> setHdrPassthrough(bool enabled) async {
    final mode = enabled
        ? dwc.DwHdrOutputMode.autoPassthrough
        : dwc.DwHdrOutputMode.forceTonemap;
    if (_usePlatformChannel) {
      await _platform.setHdrOutputMode(mode);
    } else {
      _ffiFallback?.setHdrOutputMode(mode);
    }
  }

  @override
  Future<void> setToneMapping(String mode) async {
    final curve = dwc.DwToneMapCurve.fromPref(mode);
    if (_usePlatformChannel) {
      await _platform.setToneMapCurve(curve);
    } else {
      _ffiFallback?.setToneMapCurve(curve);
    }
  }

  @override
  Future<void> setDecodeMode(String dvMode, MediaSourceInfo? source) async {
    final mode = switch (dvMode) {
      'software' => dwc.DwHwMode.forceSw,
      'hardware' => dwc.DwHwMode.forceHw,
      _ => dwc.DwHwMode.auto,
    };
    if (_usePlatformChannel) {
      await _platform.setHwMode(mode);
    } else {
      _ffiFallback?.setHwMode(mode);
    }
  }

  @override
  Future<void> setSubtitleDelay(double delaySec) async {
    _subtitleDelaySec = delaySec;
    if (_usePlatformChannel) {
      await _platform.setSubtitleDelay(delaySec);
    } else {
      _ffiFallback?.setSubtitleDelay(delaySec);
    }
    if (_externalSubActive) {
      _syncExternalSubAt(_latestPos);
    }
  }

  @override
  Future<void> onAppBackground({required bool inPip}) async {
    if (!inPip) await pause();
  }

  @override
  Future<void> onAppResume({
    required Duration resumePosition,
    required bool wasPlaying,
  }) async {
    if (wasPlaying) await play();
  }

  @override
  Widget buildVideoView({
    required BoxFit fit,
    required bool routeTransitionDone,
  }) {
    // 路由进场黑幕完成前保持纯黑遮罩，防止竖转横过渡期画面提前闪烁
    if (!routeTransitionDone) {
      return const ColoredBox(color: Colors.black, child: SizedBox.expand());
    }

    // Windows 10-bit PQ / 16-bit scRGB 原生 HDR SwapChain 穿透模式：
    // 首帧未解码就绪前保持 100% 纯黑遮罩，彻底根治起播缓冲阶段穿透显示 Windows 桌面；
    // 首帧就绪后透出底层 click-through HDR HostWindow 原片亮度画面！
    if (_usePlatformChannel && _platform.swapchainPassthrough) {
      if (!_hasFirstFrame) {
        return const ColoredBox(color: Colors.black, child: SizedBox.expand());
      }
      return const SizedBox.expand();
    }

    // Android 10-bit EGL SurfaceView / iOS Metal EDR CAMetalLayer 原生 HDR 视图模式
    if (_usePlatformChannel && _platform.usePlatformView) {
      final pid = _platform.playerId;
      if (pid == null) {
        return const ColoredBox(color: Colors.black, child: SizedBox.expand());
      }
      final params = <String, dynamic>{'playerId': pid};
      Widget nativeView;
      if (!kIsWeb && Platform.isAndroid) {
        nativeView = IgnorePointer(
          child: Builder(
            builder: (context) {
              final layoutDirection =
                  Directionality.maybeOf(context) ?? TextDirection.ltr;
              return PlatformViewLink(
                key: ValueKey<String>('dw_android_hdr_view_$pid'),
                viewType: _platform.platformViewType,
                surfaceFactory: (context, controller) {
                  return AndroidViewSurface(
                    controller: controller as AndroidViewController,
                    gestureRecognizers:
                        const <Factory<OneSequenceGestureRecognizer>>{},
                    hitTestBehavior: PlatformViewHitTestBehavior.transparent,
                  );
                },
                onCreatePlatformView: (viewParams) {
                  final controller =
                      PlatformViewsService.initExpensiveAndroidView(
                    id: viewParams.id,
                    viewType: viewParams.viewType,
                    layoutDirection: layoutDirection,
                    creationParams: params,
                    creationParamsCodec: const StandardMessageCodec(),
                  );
                  controller
                      .addOnPlatformViewCreatedListener(
                        viewParams.onPlatformViewCreated,
                      );
                  unawaited(controller.create());
                  return controller;
                },
              );
            },
          ),
        );
      } else if (!kIsWeb && Platform.isIOS) {
        nativeView = IgnorePointer(
          child: UiKitView(
            key: ValueKey<String>('dw_ios_edr_view_$pid'),
            viewType: _platform.platformViewType,
            creationParams: params,
            creationParamsCodec: const StandardMessageCodec(),
            hitTestBehavior: PlatformViewHitTestBehavior.transparent,
          ),
        );
      } else {
        nativeView = const SizedBox.expand();
      }
      return ColoredBox(
        color: Colors.black,
        child: Stack(
          fit: StackFit.expand,
          children: [
            nativeView,
            if (!_hasFirstFrame)
              const ColoredBox(color: Colors.black, child: SizedBox.expand()),
          ],
        ),
      );
    }

    if (_usePlatformChannel) {
      final texId = _platform.textureId;
      if (texId == null) {
        return const ColoredBox(color: Colors.black, child: SizedBox.expand());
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

    return ColoredBox(
      color: Colors.black,
      child: ValueListenableBuilder<ui.Image?>(
        valueListenable: _ffiImage,
        builder: (_, img, __) {
          if (img == null) return const SizedBox.expand();
          return SizedBox.expand(
            child: RawImage(
              image: img,
              fit: fit,
              filterQuality: FilterQuality.medium,
            ),
          );
        },
      ),
    );
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _ffiFrameTimer?.cancel();
    _ffiFrameTimer = null;
    for (final s in _subs) {
      await s.cancel();
    }
    _subs.clear();
    await _platform.dispose();
    await _ffiFallback?.dispose();
    _ffiFallback = null;
    final img = _ffiImage.value;
    _ffiImage.value = null;
    _ffiImage.dispose();
    final subImg = _activeSubBmpImage;
    _activeSubBmpImage = null;
    if (img != null || subImg != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        try {
          img?.dispose();
        } catch (_) {}
        try {
          subImg?.dispose();
        } catch (_) {}
      });
    }
    for (final c in <StreamController<dynamic>>[
      _playingCtrl,
      _bufferingCtrl,
      _positionCtrl,
      _durationCtrl,
      _bufferedCtrl,
      _audioTracksCtrl,
      _subtitleTracksCtrl,
      _titlesCtrl,
      _chaptersCtrl,
      _activeTitleCtrl,
      _activeAudioCtrl,
      _activeSubCtrl,
      _subtitleLinesCtrl,
      _subtitleBitmapCtrl,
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
