import 'dart:async';

import 'package:flutter/services.dart';

import 'bindings.dart';
import 'controller.dart';

/// Platform-plugin backed Dongwen Core 3.0 session:
/// - Windows: D3D11VA 10-bit P010 Zero-Copy + Direct Flip-Model IDXGISwapChain4
///   (R10G10B10A2_UNORM BT.2020 ST.2084 PQ / R16G16B16A16_FLOAT scRGB HDR Passthrough)
///   + Dolby Vision P5/P8 RPU Shader + Event-Driven WASAPI + WSOLA.
/// - Polls metadata at 200ms and strictly deduplicates CoreVideoInfo to eliminate UI rebuild storms.
class DongwenCorePlatformPlayer {
  DongwenCorePlatformPlayer({
    this.pollInterval = const Duration(milliseconds: 200),
  });

  static const MethodChannel _channel = MethodChannel('dongwen_core/player');

  final Duration pollInterval;

  int? _playerId;
  int? _textureId;
  bool _gpuZeroCopy = false;
  bool _swapchainPassthrough = false;
  bool _requiresSeeThrough = false;
  bool _usePlatformView = false;
  String _platformViewType = 'dongwen_core/video_view';
  bool _hasFirstFrame = false;
  String _version = 'Dongwen Core 3.0';
  String _hwBackends = '';
  Timer? _pollTimer;
  bool _polling = false;
  bool _disposed = false;
  bool _tracksDirty = true;
  bool _titlesDirty = true;
  bool _chaptersDirty = true;
  bool _videoInfoDirty = true;

  DwState _lastState = DwState.idle;
  int _lastDurUs = -1;
  int _lastActiveTitle = -1;
  String _lastSub = '';
  int _lastSubBitmapSeq = 0;
  String _lastVideoInfoSig = '';

  final _stateCtrl = StreamController<DwState>.broadcast();
  final _playingCtrl = StreamController<bool>.broadcast();
  final _bufferingCtrl = StreamController<bool>.broadcast();
  final _positionCtrl = StreamController<Duration>.broadcast();
  final _durationCtrl = StreamController<Duration>.broadcast();
  final _bufferedCtrl = StreamController<Duration>.broadcast();
  final _tracksCtrl = StreamController<List<CoreTrack>>.broadcast();
  final _titlesCtrl = StreamController<List<CoreTitle>>.broadcast();
  final _chaptersCtrl = StreamController<List<CoreChapter>>.broadcast();
  final _activeTitleCtrl = StreamController<int>.broadcast();
  final _videoInfoCtrl = StreamController<CoreVideoInfo>.broadcast();
  final _subtitleCtrl = StreamController<String>.broadcast();
  final _subtitleBitmapCtrl =
      StreamController<CoreSubtitleBitmap?>.broadcast();
  final _firstFrameCtrl = StreamController<bool>.broadcast();
  final _warningCtrl = StreamController<String>.broadcast();
  final _errorCtrl = StreamController<String>.broadcast();
  final _completedCtrl = StreamController<void>.broadcast();

  int? get playerId => _playerId;
  int? get textureId => (_textureId != null && _textureId! >= 0) ? _textureId : null;
  bool get gpuZeroCopy => _gpuZeroCopy;
  bool get swapchainPassthrough => _swapchainPassthrough;
  bool get requiresSeeThrough => _requiresSeeThrough;
  bool get usePlatformView => _usePlatformView;
  String get platformViewType => _platformViewType;
  bool get hasFirstFrame => _hasFirstFrame;
  String get version => _version;
  String get hwBackends => _hwBackends;
  bool get isReady =>
      _playerId != null &&
      (_swapchainPassthrough ||
          _usePlatformView ||
          (_textureId != null && _textureId! >= 0)) &&
      !_disposed;

  Stream<DwState> get stateStream => _stateCtrl.stream;
  Stream<bool> get playingStream => _playingCtrl.stream;
  Stream<bool> get bufferingStream => _bufferingCtrl.stream;
  Stream<Duration> get positionStream => _positionCtrl.stream;
  Stream<Duration> get durationStream => _durationCtrl.stream;
  Stream<Duration> get bufferedStream => _bufferedCtrl.stream;
  Stream<List<CoreTrack>> get tracksStream => _tracksCtrl.stream;
  Stream<List<CoreTitle>> get titlesStream => _titlesCtrl.stream;
  Stream<List<CoreChapter>> get chaptersStream => _chaptersCtrl.stream;
  Stream<int> get activeTitleStream => _activeTitleCtrl.stream;
  Stream<CoreVideoInfo> get videoInfoStream => _videoInfoCtrl.stream;
  Stream<String> get subtitleStream => _subtitleCtrl.stream;
  Stream<CoreSubtitleBitmap?> get subtitleBitmapStream =>
      _subtitleBitmapCtrl.stream;
  Stream<bool> get hasFirstFrameStream => _firstFrameCtrl.stream;
  Stream<String> get warningStream => _warningCtrl.stream;
  Stream<String> get errorStream => _errorCtrl.stream;
  Stream<void> get completedStream => _completedCtrl.stream;

  static Future<bool> isAvailable() async {
    try {
      final res = await _channel.invokeMethod<bool>('isAvailable');
      return res == true;
    } catch (_) {
      return false;
    }
  }

  Future<void> initialize({
    DwHwMode hwMode = DwHwMode.auto,
    DwHdrOutputMode hdrOutputMode = DwHdrOutputMode.autoPassthrough,
    DwToneMapCurve toneMapCurve = DwToneMapCurve.auto,
    int bufferBudgetMb = 64,
    int maxOutputWidth = 0,
    int maxOutputHeight = 0,
  }) async {
    if (_disposed) return;
    final res = await _channel.invokeMapMethod<String, dynamic>('create', {
      'hwMode': hwMode.value,
      'hdrOutputMode': hdrOutputMode.value,
      'toneMapCurve': toneMapCurve.value,
      'bufferBudgetMb': bufferBudgetMb,
      'maxOutputWidth': maxOutputWidth,
      'maxOutputHeight': maxOutputHeight,
    });
    if (res == null) {
      throw StateError('Dongwen Core plugin returned empty create response');
    }
    _playerId = (res['playerId'] as num?)?.toInt();
    _textureId = (res['textureId'] as num?)?.toInt();
    _gpuZeroCopy = res['gpuZeroCopy'] == true;
    _swapchainPassthrough = res['swapchainPassthrough'] == true;
    _requiresSeeThrough = res['requiresSeeThrough'] == true;
    _usePlatformView = res['usePlatformView'] == true;
    _platformViewType =
        (res['platformViewType'] as String?) ?? 'dongwen_core/video_view';
    _version = (res['version'] as String?) ?? 'Dongwen Core 3.0';
    _hwBackends = (res['hwBackends'] as String?) ?? '';
    if (_playerId == null ||
        (!_swapchainPassthrough &&
            !_usePlatformView &&
            (_textureId == null || _textureId! < 0))) {
      throw StateError('Dongwen Core failed to allocate player or video output');
    }
    _pollTimer?.cancel();
    _pollTimer = Timer.periodic(pollInterval, (_) => _pollSnapshot());
  }

  Future<int> open(
    String uri, {
    Map<String, String> headers = const {},
    Duration startAt = Duration.zero,
    bool autoPlay = true,
  }) async {
    final id = _playerId;
    if (id == null || _disposed) return -1;
    _tracksDirty = true;
    _titlesDirty = true;
    _chaptersDirty = true;
    _videoInfoDirty = true;
    _lastVideoInfoSig = '';
    if (_hasFirstFrame) {
      _hasFirstFrame = false;
      _firstFrameCtrl.add(false);
    }
    if (_lastSubBitmapSeq != 0) {
      _lastSubBitmapSeq = 0;
      _subtitleBitmapCtrl.add(null);
    }
    final headersBuf =
        headers.entries.map((e) => '${e.key}: ${e.value}\r\n').join();
    final rc = await _channel.invokeMethod<int>('open', {
      'playerId': id,
      'uri': uri,
      'headers': headersBuf,
      'startAtUs': startAt.inMicroseconds,
      'autoPlay': autoPlay,
    });
    unawaited(_pollSnapshot(forceAll: true));
    return rc ?? -1;
  }

  Future<void> close() async {
    final id = _playerId;
    if (id == null || _disposed) return;
    if (_hasFirstFrame) {
      _hasFirstFrame = false;
      _firstFrameCtrl.add(false);
    }
    if (_lastSubBitmapSeq != 0) {
      _lastSubBitmapSeq = 0;
      _subtitleBitmapCtrl.add(null);
    }
    await _channel.invokeMethod<void>('close', {'playerId': id});
    unawaited(_pollSnapshot());
  }

  Future<void> play() async {
    final id = _playerId;
    if (id == null || _disposed) return;
    await _channel.invokeMethod<void>('play', {'playerId': id});
  }

  Future<void> pause() async {
    final id = _playerId;
    if (id == null || _disposed) return;
    await _channel.invokeMethod<void>('pause', {'playerId': id});
  }

  Future<void> seek(Duration position) async {
    final id = _playerId;
    if (id == null || _disposed) return;
    await _channel.invokeMethod<void>('seek', {
      'playerId': id,
      'positionUs': position.inMicroseconds,
    });
  }

  Future<void> setRate(double rate) async {
    final id = _playerId;
    if (id == null || _disposed) return;
    await _channel.invokeMethod<void>('setRate', {
      'playerId': id,
      'rate': rate,
    });
  }

  Future<void> setVolume(double volume0To100) async {
    final id = _playerId;
    if (id == null || _disposed) return;
    await _channel.invokeMethod<void>('setVolume', {
      'playerId': id,
      'volume': volume0To100,
    });
  }

  Future<void> setHwMode(DwHwMode mode) async {
    final id = _playerId;
    if (id == null || _disposed) return;
    await _channel.invokeMethod<void>('setHwMode', {
      'playerId': id,
      'hwMode': mode.value,
    });
  }

  Future<void> setHdrOutputMode(DwHdrOutputMode mode) async {
    final id = _playerId;
    if (id == null || _disposed) return;
    _videoInfoDirty = true;
    await _channel.invokeMethod<void>('setHdrOutputMode', {
      'playerId': id,
      'hdrOutputMode': mode.value,
    });
  }

  Future<void> setToneMapCurve(DwToneMapCurve curve) async {
    final id = _playerId;
    if (id == null || _disposed) return;
    _videoInfoDirty = true;
    await _channel.invokeMethod<void>('setToneMapCurve', {
      'playerId': id,
      'toneMapCurve': curve.value,
    });
  }

  Future<void> setFitMode(DwVideoFitMode fitMode) async {
    final id = _playerId;
    if (id == null || _disposed) return;
    await _channel.invokeMethod<void>('setFitMode', {
      'playerId': id,
      'fitMode': fitMode.value,
    });
  }

  Future<void> setSubtitleDelay(double delaySec) async {
    final id = _playerId;
    if (id == null || _disposed) return;
    await _channel.invokeMethod<void>('setSubtitleDelay', {
      'playerId': id,
      'delaySec': delaySec,
    });
  }

  Future<void> selectTrack(DwTrackType type, int streamIndex) async {
    final id = _playerId;
    if (id == null || _disposed) return;
    await _channel.invokeMethod<void>('selectTrack', {
      'playerId': id,
      'trackType': type.value,
      'streamIndex': streamIndex,
    });
  }

  Future<void> selectTitle(int titleIndex) async {
    final id = _playerId;
    if (id == null || _disposed) return;
    _tracksDirty = true;
    _chaptersDirty = true;
    _videoInfoDirty = true;
    await _channel.invokeMethod<void>('selectTitle', {
      'playerId': id,
      'titleIndex': titleIndex,
    });
    unawaited(_pollSnapshot(forceAll: true));
  }

  Future<Uint8List?> captureLowResRgba({int width = 256, int height = 144}) async {
    final id = _playerId;
    if (id == null || _disposed) return null;
    try {
      return await _channel.invokeMethod<Uint8List>('captureLowResRgba', {
        'playerId': id,
        'width': width,
        'height': height,
      });
    } catch (_) {
      return null;
    }
  }

  Future<void> _pollSnapshot({bool forceAll = false}) async {
    final id = _playerId;
    if (id == null || _disposed || _polling) return;
    _polling = true;
    try {
      final snap = await _channel.invokeMapMethod<String, dynamic>('pollSnapshot', {
        'playerId': id,
        'includeTracks': forceAll || _tracksDirty,
        'includeTitles': forceAll || _titlesDirty,
        'includeChapters': forceAll || _chaptersDirty,
        'includeVideoInfo': forceAll || _videoInfoDirty,
        'lastSubtitleBitmapSeq': _lastSubBitmapSeq,
      });
      if (snap == null || _disposed) return;

      final firstFrame = snap['hasFirstFrame'] == true;
      if (firstFrame != _hasFirstFrame) {
        _hasFirstFrame = firstFrame;
        _firstFrameCtrl.add(firstFrame);
      }

      final state = DwState.fromValue((snap['state'] as num?)?.toInt() ?? 0);
      if (state != _lastState) {
        _lastState = state;
        _stateCtrl.add(state);
        _playingCtrl.add(state == DwState.playing);
        _bufferingCtrl.add(
          state == DwState.opening ||
              state == DwState.buffering ||
              state == DwState.seeking,
        );
      }

      final posUs = (snap['positionUs'] as num?)?.toInt() ?? 0;
      final durUs = (snap['durationUs'] as num?)?.toInt() ?? 0;
      final bufUs = (snap['bufferedUs'] as num?)?.toInt() ?? 0;
      _positionCtrl.add(Duration(microseconds: posUs));
      _bufferedCtrl.add(Duration(microseconds: bufUs));
      if (durUs != _lastDurUs) {
        _lastDurUs = durUs;
        _durationCtrl.add(Duration(microseconds: durUs));
      }

      final activeTitle = (snap['activeTitle'] as num?)?.toInt() ?? 0;
      if (activeTitle != _lastActiveTitle) {
        _lastActiveTitle = activeTitle;
        _activeTitleCtrl.add(activeTitle);
      }

      final sub = (snap['activeSubtitle'] as String?) ?? '';
      if (sub != _lastSub) {
        _lastSub = sub;
        _subtitleCtrl.add(sub);
      }

      final bmpSeq = (snap['subtitleBitmapSeq'] as num?)?.toInt() ?? 0;
      if (bmpSeq == 0 && _lastSubBitmapSeq != 0) {
        _lastSubBitmapSeq = 0;
        _subtitleBitmapCtrl.add(null);
      } else if (bmpSeq != 0 && bmpSeq != _lastSubBitmapSeq) {
        final bmRaw = snap['subtitleBitmap'];
        if (bmRaw is Map) {
          final bm = Map<String, dynamic>.from(bmRaw);
          final rgba = bm['rgba'];
          if (rgba is Uint8List && rgba.isNotEmpty) {
            _lastSubBitmapSeq = bmpSeq;
            _subtitleBitmapCtrl.add(CoreSubtitleBitmap(
              seq: bmpSeq,
              canvasWidth: (bm['canvasWidth'] as num?)?.toInt() ?? 1920,
              canvasHeight: (bm['canvasHeight'] as num?)?.toInt() ?? 1080,
              x: (bm['x'] as num?)?.toInt() ?? 0,
              y: (bm['y'] as num?)?.toInt() ?? 0,
              width: (bm['width'] as num?)?.toInt() ?? 0,
              height: (bm['height'] as num?)?.toInt() ?? 0,
              rgba: rgba,
            ));
          }
        }
      }

      final viRaw = snap['videoInfo'];
      if (viRaw is Map) {
        _videoInfoDirty = false;
        final vi = Map<String, dynamic>.from(viRaw);
        final info = CoreVideoInfo(
          width: (vi['width'] as num?)?.toInt() ?? 0,
          height: (vi['height'] as num?)?.toInt() ?? 0,
          frameRate: (vi['frameRate'] as num?)?.toDouble() ?? 0,
          bitDepth: (vi['bitDepth'] as num?)?.toInt() ?? 8,
          hdrFormat: DwHdrFormat.fromValue((vi['hdrFormat'] as num?)?.toInt() ?? 0),
          isSoftwareDecode: vi['isSoftwareDecode'] == true,
          maxCllNits: (vi['maxCllNits'] as num?)?.toDouble() ?? 0,
          maxFallNits: (vi['maxFallNits'] as num?)?.toDouble() ?? 0,
          masteringMinNits: (vi['masteringMinNits'] as num?)?.toDouble() ?? 0,
          masteringMaxNits: (vi['masteringMaxNits'] as num?)?.toDouble() ?? 0,
          displayMaxNits: (vi['displayMaxNits'] as num?)?.toDouble() ?? 0,
          hdrPassthroughActive: vi['hdrPassthroughActive'] == true,
          doviProfile: (vi['doviProfile'] as num?)?.toInt() ?? 0,
          doviRpuActive: vi['doviRpuActive'] == true,
          isIsoDisc: vi['isIsoDisc'] == true,
          colorInfo: (vi['colorInfo'] as String?) ?? '',
          decoderLabel: (vi['decoderLabel'] as String?) ?? '',
          pipelineLabel: (vi['pipelineLabel'] as String?) ?? '',
        );
        final sig =
            '${info.width}x${info.height}|${info.frameRate.toStringAsFixed(3)}|${info.colorInfo}|'
            '${info.decoderLabel}|${info.pipelineLabel}|${info.isSoftwareDecode}|'
            '${info.hdrPassthroughActive}|${info.doviRpuActive}|${info.maxCllNits.round()}|'
            '${info.displayMaxNits.round()}|${info.isIsoDisc}';
        if (sig != _lastVideoInfoSig) {
          _lastVideoInfoSig = sig;
          _videoInfoCtrl.add(info);
        }
      }

      final tracksRaw = snap['tracks'];
      if (tracksRaw is List) {
        _tracksDirty = false;
        final tracks = tracksRaw.whereType<Map>().map((raw) {
          final m = Map<String, dynamic>.from(raw);
          return CoreTrack(
            streamIndex: (m['streamIndex'] as num?)?.toInt() ?? -1,
            type: DwTrackType.fromValue((m['type'] as num?)?.toInt() ?? 0),
            title: (m['title'] as String?) ?? '',
            language: (m['language'] as String?) ?? '',
            codec: (m['codec'] as String?) ?? '',
            channels: (m['channels'] as num?)?.toInt() ?? 0,
            sampleRate: (m['sampleRate'] as num?)?.toInt() ?? 0,
            width: (m['width'] as num?)?.toInt() ?? 0,
            height: (m['height'] as num?)?.toInt() ?? 0,
            bitDepth: (m['bitDepth'] as num?)?.toInt() ?? 0,
            isDefault: m['isDefault'] == true,
            isBitmap: m['isBitmap'] == true,
          );
        }).toList();
        _tracksCtrl.add(tracks);
      }

      final titlesRaw = snap['titles'];
      if (titlesRaw is List) {
        _titlesDirty = false;
        final titles = titlesRaw.whereType<Map>().map((raw) {
          final m = Map<String, dynamic>.from(raw);
          return CoreTitle(
            index: (m['index'] as num?)?.toInt() ?? 0,
            playlistId: (m['playlistId'] as num?)?.toInt() ?? 0,
            duration: Duration(
              microseconds: (m['durationUs'] as num?)?.toInt() ?? 0,
            ),
            sizeBytes: (m['sizeBytes'] as num?)?.toInt() ?? 0,
            chapterCount: (m['chapterCount'] as num?)?.toInt() ?? 0,
            clipCount: (m['clipCount'] as num?)?.toInt() ?? 1,
            name: (m['name'] as String?) ?? '',
          );
        }).toList();
        _titlesCtrl.add(titles);
      }

      final chaptersRaw = snap['chapters'];
      if (chaptersRaw is List) {
        _chaptersDirty = false;
        final chapters = chaptersRaw.whereType<Map>().map((raw) {
          final m = Map<String, dynamic>.from(raw);
          return CoreChapter(
            index: (m['index'] as num?)?.toInt() ?? 0,
            start: Duration(microseconds: (m['startUs'] as num?)?.toInt() ?? 0),
            end: Duration(microseconds: (m['endUs'] as num?)?.toInt() ?? 0),
            title: (m['title'] as String?) ?? '',
          );
        }).toList();
        _chaptersCtrl.add(chapters);
      }

      final eventsRaw = snap['events'];
      if (eventsRaw is List) {
        for (final raw in eventsRaw.whereType<Map>()) {
          final e = Map<String, dynamic>.from(raw);
          final type = DwEventType.fromValue((e['type'] as num?)?.toInt() ?? 0);
          final msg = (e['message'] as String?) ?? '';
          switch (type) {
            case DwEventType.opened:
              _tracksDirty = true;
              _titlesDirty = true;
              _chaptersDirty = true;
              _videoInfoDirty = true;
            case DwEventType.tracksChanged:
              _tracksDirty = true;
            case DwEventType.titlesChanged:
              _titlesDirty = true;
            case DwEventType.chaptersChanged:
              _chaptersDirty = true;
            case DwEventType.videoInfoChanged:
              _videoInfoDirty = true;
            case DwEventType.completed:
              _completedCtrl.add(null);
            case DwEventType.warning:
              if (msg.isNotEmpty) _warningCtrl.add(msg);
            case DwEventType.fatalError:
              _errorCtrl.add(msg.isNotEmpty ? msg : 'Dongwen Core error');
            default:
              break;
          }
        }
      }
    } catch (_) {
      // Ignore transient poll errors during teardown.
    } finally {
      _polling = false;
    }
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _pollTimer?.cancel();
    _pollTimer = null;
    final id = _playerId;
    _playerId = null;
    _textureId = null;
    if (id != null) {
      try {
        await _channel.invokeMethod<void>('dispose', {'playerId': id});
      } catch (_) {}
    }
    await Future.wait([
      _stateCtrl.close(),
      _playingCtrl.close(),
      _bufferingCtrl.close(),
      _positionCtrl.close(),
      _durationCtrl.close(),
      _bufferedCtrl.close(),
      _tracksCtrl.close(),
      _titlesCtrl.close(),
      _chaptersCtrl.close(),
      _activeTitleCtrl.close(),
      _videoInfoCtrl.close(),
      _subtitleCtrl.close(),
      _subtitleBitmapCtrl.close(),
      _firstFrameCtrl.close(),
      _warningCtrl.close(),
      _errorCtrl.close(),
      _completedCtrl.close(),
    ]);
  }
}
