import 'dart:async';

import 'package:flutter/services.dart';

import 'bindings.dart';
import 'controller.dart';

/// Platform-plugin backed Dongwen Core v2 session:
/// - Windows: D3D11VA GPU Zero-Copy (DXGI Shared Handle -> Flutter GpuSurfaceTexture) + Event-Driven WASAPI + WSOLA.
/// - Zero 50ms UI rebuild storms: polls metadata at 200ms and strictly deduplicates CoreVideoInfo.
class DongwenCorePlatformPlayer {
  DongwenCorePlatformPlayer({
    this.pollInterval = const Duration(milliseconds: 200),
  });

  static const MethodChannel _channel = MethodChannel('dongwen_core/player');

  final Duration pollInterval;

  int? _playerId;
  int? _textureId;
  bool _gpuZeroCopy = false;
  String _version = 'Dongwen Core 2.0';
  String _hwBackends = '';
  Timer? _pollTimer;
  bool _polling = false;
  bool _disposed = false;
  bool _tracksDirty = true;
  bool _videoInfoDirty = true;

  DwState _lastState = DwState.idle;
  int _lastDurUs = -1;
  String _lastSub = '';
  String _lastVideoInfoSig = '';

  final _stateCtrl = StreamController<DwState>.broadcast();
  final _playingCtrl = StreamController<bool>.broadcast();
  final _bufferingCtrl = StreamController<bool>.broadcast();
  final _positionCtrl = StreamController<Duration>.broadcast();
  final _durationCtrl = StreamController<Duration>.broadcast();
  final _bufferedCtrl = StreamController<Duration>.broadcast();
  final _tracksCtrl = StreamController<List<CoreTrack>>.broadcast();
  final _videoInfoCtrl = StreamController<CoreVideoInfo>.broadcast();
  final _subtitleCtrl = StreamController<String>.broadcast();
  final _warningCtrl = StreamController<String>.broadcast();
  final _errorCtrl = StreamController<String>.broadcast();
  final _completedCtrl = StreamController<void>.broadcast();

  int? get textureId => _textureId;
  bool get gpuZeroCopy => _gpuZeroCopy;
  String get version => _version;
  String get hwBackends => _hwBackends;
  bool get isReady => _playerId != null && _textureId != null && !_disposed;

  Stream<DwState> get stateStream => _stateCtrl.stream;
  Stream<bool> get playingStream => _playingCtrl.stream;
  Stream<bool> get bufferingStream => _bufferingCtrl.stream;
  Stream<Duration> get positionStream => _positionCtrl.stream;
  Stream<Duration> get durationStream => _durationCtrl.stream;
  Stream<Duration> get bufferedStream => _bufferedCtrl.stream;
  Stream<List<CoreTrack>> get tracksStream => _tracksCtrl.stream;
  Stream<CoreVideoInfo> get videoInfoStream => _videoInfoCtrl.stream;
  Stream<String> get subtitleStream => _subtitleCtrl.stream;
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
    int bufferBudgetMb = 64,
    int maxOutputWidth = 0,
    int maxOutputHeight = 0,
  }) async {
    if (_disposed) return;
    final res = await _channel.invokeMapMethod<String, dynamic>('create', {
      'hwMode': hwMode.value,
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
    _version = (res['version'] as String?) ?? 'Dongwen Core 2.0';
    _hwBackends = (res['hwBackends'] as String?) ?? '';
    if (_playerId == null || _textureId == null) {
      throw StateError('Dongwen Core failed to allocate player or texture');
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
    _videoInfoDirty = true;
    _lastVideoInfoSig = '';
    final headersBuf = headers.entries.map((e) => '${e.key}: ${e.value}\r\n').join();
    final rc = await _channel.invokeMethod<int>('open', {
      'playerId': id,
      'uri': uri,
      'headers': headersBuf,
      'startAtUs': startAt.inMicroseconds,
      'autoPlay': autoPlay,
    });
    unawaited(_pollSnapshot(forceTracks: true));
    return rc ?? -1;
  }

  Future<void> close() async {
    final id = _playerId;
    if (id == null || _disposed) return;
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

  Future<void> _pollSnapshot({bool forceTracks = false}) async {
    final id = _playerId;
    if (id == null || _disposed || _polling) return;
    _polling = true;
    try {
      final wantTracks = forceTracks || _tracksDirty;
      final wantVi = forceTracks || _videoInfoDirty;
      final snap = await _channel.invokeMapMethod<String, dynamic>('pollSnapshot', {
        'playerId': id,
        'includeTracks': wantTracks,
        'includeVideoInfo': wantVi,
      });
      if (snap == null || _disposed) return;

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

      final sub = (snap['activeSubtitle'] as String?) ?? '';
      if (sub != _lastSub) {
        _lastSub = sub;
        _subtitleCtrl.add(sub);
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
          colorInfo: (vi['colorInfo'] as String?) ?? '',
          decoderLabel: (vi['decoderLabel'] as String?) ?? '',
          pipelineLabel: (vi['pipelineLabel'] as String?) ?? '',
        );
        final sig =
            '${info.width}x${info.height}|${info.frameRate.toStringAsFixed(3)}|${info.colorInfo}|${info.decoderLabel}|${info.pipelineLabel}|${info.isSoftwareDecode}';
        if (sig != _lastVideoInfoSig) {
          _lastVideoInfoSig = sig;
          _videoInfoCtrl.add(info);
        }
      }

      final tracksRaw = snap['tracks'];
      if (tracksRaw is List) {
        _tracksDirty = false;
        final tracks = tracksRaw
            .whereType<Map>()
            .map((raw) {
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
            })
            .toList();
        _tracksCtrl.add(tracks);
      }

      final eventsRaw = snap['events'];
      if (eventsRaw is List) {
        for (final raw in eventsRaw.whereType<Map>()) {
          final e = Map<String, dynamic>.from(raw);
          final type = DwEventType.fromValue((e['type'] as num?)?.toInt() ?? 0);
          final msg = (e['message'] as String?) ?? '';
          switch (type) {
            case DwEventType.opened:
            case DwEventType.tracksChanged:
              _tracksDirty = true;
              _videoInfoDirty = true;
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
      _videoInfoCtrl.close(),
      _subtitleCtrl.close(),
      _warningCtrl.close(),
      _errorCtrl.close(),
      _completedCtrl.close(),
    ]);
  }
}
