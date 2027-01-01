import 'dart:async';
import 'dart:ffi';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

import 'bindings.dart';

class CoreTrack {
  const CoreTrack({
    required this.streamIndex,
    required this.type,
    required this.title,
    required this.language,
    required this.codec,
    this.channels = 0,
    this.sampleRate = 0,
    this.width = 0,
    this.height = 0,
    this.bitDepth = 0,
    this.isDefault = false,
    this.isBitmap = false,
  });

  final int streamIndex;
  final DwTrackType type;
  final String title;
  final String language;
  final String codec;
  final int channels;
  final int sampleRate;
  final int width;
  final int height;
  final int bitDepth;
  final bool isDefault;
  final bool isBitmap;
}

class CoreVideoInfo {
  const CoreVideoInfo({
    this.width = 0,
    this.height = 0,
    this.frameRate = 0,
    this.bitDepth = 8,
    this.hdrFormat = DwHdrFormat.none,
    this.isSoftwareDecode = true,
    this.colorInfo = '',
    this.decoderLabel = '',
    this.pipelineLabel = '',
  });

  final int width;
  final int height;
  final double frameRate;
  final int bitDepth;
  final DwHdrFormat hdrFormat;
  final bool isSoftwareDecode;
  final String colorInfo;
  final String decoderLabel;
  final String pipelineLabel;
}

class CoreFrameSnapshot {
  const CoreFrameSnapshot({
    required this.rgba,
    required this.width,
    required this.height,
    required this.ptsUs,
    required this.seq,
  });

  final Uint8List rgba;
  final int width;
  final int height;
  final int ptsUs;
  final int seq;
}

/// High-level Dart controller backed by the self-owned libdongwen_core C++ engine.
class DongwenCoreController {
  DongwenCoreController({
    DongwenCoreBindings? bindings,
    String? libraryPath,
    this.hwMode = DwHwMode.auto,
    this.bufferBudgetMb = 64,
    this.maxOutputWidth = 0,
    this.maxOutputHeight = 0,
    this.pollInterval = const Duration(milliseconds: 33),
  }) : _bindings = bindings ?? DongwenCoreBindings.open(libraryPath: libraryPath) {
    final cfg = calloc<DwConfig>();
    try {
      _bindings.configInitDefault(cfg);
      cfg.ref.hwMode = hwMode.value;
      cfg.ref.bufferBudgetMb = bufferBudgetMb;
      cfg.ref.maxOutputWidth = maxOutputWidth;
      cfg.ref.maxOutputHeight = maxOutputHeight;
      _handle = _bindings.playerCreate(cfg);
      if (_handle == nullptr) {
        throw StateError('Failed to create Dongwen Core player instance');
      }
    } finally {
      calloc.free(cfg);
    }
    _pollTimer = Timer.periodic(pollInterval, (_) => _pump());
  }

  final DongwenCoreBindings _bindings;
  final DwHwMode hwMode;
  final int bufferBudgetMb;
  final int maxOutputWidth;
  final int maxOutputHeight;
  final Duration pollInterval;

  late final Pointer<DwPlayer> _handle;
  Timer? _pollTimer;
  bool _disposed = false;

  final _stateCtrl = StreamController<DwState>.broadcast();
  final _playingCtrl = StreamController<bool>.broadcast();
  final _positionCtrl = StreamController<Duration>.broadcast();
  final _durationCtrl = StreamController<Duration>.broadcast();
  final _bufferedCtrl = StreamController<Duration>.broadcast();
  final _tracksCtrl = StreamController<List<CoreTrack>>.broadcast();
  final _videoInfoCtrl = StreamController<CoreVideoInfo>.broadcast();
  final _subtitleCtrl = StreamController<String>.broadcast();
  final _warningCtrl = StreamController<String>.broadcast();
  final _errorCtrl = StreamController<String>.broadcast();
  final _completedCtrl = StreamController<void>.broadcast();

  DwState _lastState = DwState.idle;
  int _lastDurUs = -1;
  String _lastSub = '';

  Stream<DwState> get stateStream => _stateCtrl.stream;
  Stream<bool> get playingStream => _playingCtrl.stream;
  Stream<Duration> get positionStream => _positionCtrl.stream;
  Stream<Duration> get durationStream => _durationCtrl.stream;
  Stream<Duration> get bufferedStream => _bufferedCtrl.stream;
  Stream<List<CoreTrack>> get tracksStream => _tracksCtrl.stream;
  Stream<CoreVideoInfo> get videoInfoStream => _videoInfoCtrl.stream;
  Stream<String> get subtitleStream => _subtitleCtrl.stream;
  Stream<String> get warningStream => _warningCtrl.stream;
  Stream<String> get errorStream => _errorCtrl.stream;
  Stream<void> get completedStream => _completedCtrl.stream;

  String get version => _bindings.versionString().toDartString();

  DwState get state =>
      _disposed ? DwState.idle : DwState.fromValue(_bindings.playerGetState(_handle));

  Duration get position => _disposed
      ? Duration.zero
      : Duration(microseconds: _bindings.playerGetPositionUs(_handle));

  Duration get duration => _disposed
      ? Duration.zero
      : Duration(microseconds: _bindings.playerGetDurationUs(_handle));

  Duration get buffered => _disposed
      ? Duration.zero
      : Duration(microseconds: _bindings.playerGetBufferedUs(_handle));

  String probeHwBackends() {
    final buf = calloc<Uint8>(256);
    try {
      final len = _bindings.probeHwBackends(buf.cast<Utf8>(), 256);
      if (len <= 0) return '';
      return buf.cast<Utf8>().toDartString();
    } finally {
      calloc.free(buf);
    }
  }

  int open(
    String uri, {
    Map<String, String> headers = const {},
    Duration startAt = Duration.zero,
    bool autoPlay = true,
  }) {
    _ensureOpen();
    final uriPtr = uri.toNativeUtf8();
    final headersBuf = headers.entries
        .map((e) => '${e.key}: ${e.value}\r\n')
        .join();
    final headersPtr = headersBuf.isEmpty ? nullptr : headersBuf.toNativeUtf8();
    try {
      final rc = _bindings.playerOpen(
        _handle,
        uriPtr,
        headersPtr,
        startAt.inMicroseconds,
        autoPlay ? 1 : 0,
      );
      _pump();
      return rc;
    } finally {
      calloc.free(uriPtr);
      if (headersPtr != nullptr) calloc.free(headersPtr);
    }
  }

  void close() {
    if (_disposed) return;
    _bindings.playerClose(_handle);
    _pump();
  }

  int play() {
    _ensureOpen();
    final rc = _bindings.playerPlay(_handle);
    _pump();
    return rc;
  }

  int pause() {
    _ensureOpen();
    final rc = _bindings.playerPause(_handle);
    _pump();
    return rc;
  }

  int seek(Duration position) {
    _ensureOpen();
    final rc = _bindings.playerSeek(_handle, position.inMicroseconds);
    _pump();
    return rc;
  }

  int setRate(double rate) {
    _ensureOpen();
    return _bindings.playerSetRate(_handle, rate);
  }

  int setVolume(double volume0To100) {
    _ensureOpen();
    return _bindings.playerSetVolume(_handle, volume0To100);
  }

  int setHwMode(DwHwMode mode) {
    _ensureOpen();
    return _bindings.playerSetHwMode(_handle, mode.value);
  }

  int setSubtitleDelay(double delaySec) {
    _ensureOpen();
    return _bindings.playerSetSubtitleDelay(_handle, delaySec);
  }

  int selectTrack(DwTrackType type, int streamIndex) {
    _ensureOpen();
    return _bindings.playerSelectTrack(_handle, type.value, streamIndex);
  }

  List<CoreTrack> getTracks() {
    if (_disposed) return const [];
    final count = _bindings.playerGetTrackCount(_handle);
    if (count <= 0) return const [];
    final infoPtr = calloc<DwTrackInfo>();
    final out = <CoreTrack>[];
    try {
      for (var i = 0; i < count; i++) {
        if (_bindings.playerGetTrackInfo(_handle, i, infoPtr) != 0) continue;
        final ref = infoPtr.ref;
        out.add(CoreTrack(
          streamIndex: ref.streamIndex,
          type: DwTrackType.fromValue(ref.type),
          title: decodeFixedUtf8(ref.title, 128),
          language: decodeFixedUtf8(ref.language, 32),
          codec: decodeFixedUtf8(ref.codec, 64),
          channels: ref.channels,
          sampleRate: ref.sampleRate,
          width: ref.width,
          height: ref.height,
          bitDepth: ref.bitDepth,
          isDefault: ref.isDefault != 0,
          isBitmap: ref.isBitmap != 0,
        ));
      }
    } finally {
      calloc.free(infoPtr);
    }
    return out;
  }

  CoreVideoInfo getVideoInfo() {
    if (_disposed) return const CoreVideoInfo();
    final ptr = calloc<DwVideoInfo>();
    try {
      if (_bindings.playerGetVideoInfo(_handle, ptr) != 0) {
        return const CoreVideoInfo();
      }
      final ref = ptr.ref;
      return CoreVideoInfo(
        width: ref.width,
        height: ref.height,
        frameRate: ref.frameRate,
        bitDepth: ref.bitDepth,
        hdrFormat: DwHdrFormat.fromValue(ref.hdrFormat),
        isSoftwareDecode: ref.isSoftwareDecode != 0,
        colorInfo: decodeFixedUtf8(ref.colorInfo, 64),
        decoderLabel: decodeFixedUtf8(ref.decoderLabel, 64),
        pipelineLabel: decodeFixedUtf8(ref.pipelineLabel, 96),
      );
    } finally {
      calloc.free(ptr);
    }
  }

  String getActiveSubtitle() {
    if (_disposed) return '';
    final buf = calloc<Uint8>(1024);
    try {
      final len = _bindings.playerGetActiveSubtitle(_handle, buf.cast<Utf8>(), 1024);
      if (len <= 0) return '';
      return buf.cast<Utf8>().toDartString();
    } finally {
      calloc.free(buf);
    }
  }

  CoreFrameSnapshot? copyVideoFrame({required int maxBytes}) {
    if (_disposed || maxBytes <= 0) return null;
    final buf = calloc<Uint8>(maxBytes);
    final meta = calloc<DwFrameView>();
    try {
      final rc = _bindings.playerCopyVideoFrame(_handle, buf, maxBytes, meta);
      if (rc != 1) return null;
      final m = meta.ref;
      final byteCount = m.stride * m.height;
      if (byteCount <= 0 || byteCount > maxBytes) return null;
      final copy = Uint8List.fromList(buf.asTypedList(byteCount));
      return CoreFrameSnapshot(
        rgba: copy,
        width: m.width,
        height: m.height,
        ptsUs: m.ptsUs,
        seq: m.frameSeq,
      );
    } finally {
      calloc.free(buf);
      calloc.free(meta);
    }
  }

  Uint8List? captureLowResRgba({int width = 256, int height = 144}) {
    if (_disposed || width <= 0 || height <= 0) return null;
    final byteCount = width * height * 4;
    final buf = calloc<Uint8>(byteCount);
    try {
      final rc = _bindings.playerCaptureLowResRgba(
        _handle,
        width,
        height,
        buf,
        byteCount,
      );
      if (rc != 1) return null;
      return Uint8List.fromList(buf.asTypedList(byteCount));
    } finally {
      calloc.free(buf);
    }
  }

  void _pump() {
    if (_disposed) return;
    final evPtr = calloc<DwEvent>();
    try {
      while (_bindings.playerPollEvent(_handle, evPtr) == 1) {
        final ev = evPtr.ref;
        final type = DwEventType.fromValue(ev.type);
        final msg = decodeFixedUtf8(ev.message, 256);
        switch (type) {
          case DwEventType.stateChanged:
            final st = DwState.fromValue(ev.code);
            if (st != _lastState) {
              _lastState = st;
              _stateCtrl.add(st);
              _playingCtrl.add(st == DwState.playing);
            }
          case DwEventType.tracksChanged:
            _tracksCtrl.add(getTracks());
          case DwEventType.videoInfoChanged:
            _videoInfoCtrl.add(getVideoInfo());
          case DwEventType.subtitleUpdated:
            if (msg != _lastSub) {
              _lastSub = msg;
              _subtitleCtrl.add(msg);
            }
          case DwEventType.completed:
            _completedCtrl.add(null);
          case DwEventType.warning:
            if (msg.isNotEmpty) _warningCtrl.add(msg);
          case DwEventType.fatalError:
            _errorCtrl.add(msg.isNotEmpty ? msg : 'Dongwen Core error ${ev.code}');
          case DwEventType.opened:
            _tracksCtrl.add(getTracks());
            _videoInfoCtrl.add(getVideoInfo());
          case DwEventType.none:
            break;
        }
      }
    } finally {
      calloc.free(evPtr);
    }

    final durUs = _bindings.playerGetDurationUs(_handle);
    if (durUs != _lastDurUs) {
      _lastDurUs = durUs;
      _durationCtrl.add(Duration(microseconds: durUs));
    }
    _positionCtrl.add(Duration(microseconds: _bindings.playerGetPositionUs(_handle)));
    _bufferedCtrl.add(Duration(microseconds: _bindings.playerGetBufferedUs(_handle)));
  }

  void _ensureOpen() {
    if (_disposed) {
      throw StateError('DongwenCoreController has been disposed');
    }
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _pollTimer?.cancel();
    _pollTimer = null;
    _bindings.playerClose(_handle);
    _bindings.playerDestroy(_handle);
    await Future.wait([
      _stateCtrl.close(),
      _playingCtrl.close(),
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
