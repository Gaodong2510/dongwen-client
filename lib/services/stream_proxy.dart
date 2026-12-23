import '../app_version.dart';
import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

/// 影院级后台 Isolate 连续开放长流引擎（Infuse 同款连续长流 + 256–512MB 临时磁盘缓存 + 弱网大段自适应并发）：
///
/// v2.2.6 核心架构：
/// 1. **主通道采用 Infuse / 卡皮巴拉同款「单条不封顶连续开放长流 `Range: bytes=X-`」**：
///    彻底摒弃把视频切成 1/4/8 MB 碎片的做法——不再每片触发后端 2s 级冷寻址 TTFB，
///    首包到达 0ms 立即刷给播放器，单条预热长连接直接拉满 **15–35+ MB/s**，且完美兼容 115 网盘 302 直链零风控。
/// 2. **本地 8 MB 滚动块存储 + Infuse 同款 256–512 MB 自动临时磁盘流缓存**：
///    同一条上游连续流源源不断写入本地 8 MB 滚动块，热区（当前起连续 3 块 + 首块）常驻内存 0ms 零拷贝，
///    更前方的预读块自动落盘至临时闪存目录释放 RAM（常驻内存仅 ~32–48 MB），
///    为 60–100 Mbps 4K REMUX 原盘提供 20–40 秒超深抗抖动缓冲，退出播放器自动清空零残留。
/// 3. **弱网单流限速自适应大段并发**：
///    若主连续流在首包后持续 2.2s 真实速率仍低于 6 MB/s（如晚高峰单 TCP 运营商限速且非 115 单连接网盘），
///    自动在前方 +32 MB / +64 MB 处补开 2 路 32 MB 大段连续流协同提速，兼顾快慢两种网络。
/// 4. **精准真实线速计量**：仅按真实收包窗口耗时统计实时吞吐，绝不把 TTFB 或缓冲满后的空闲等待计入分母。
class StreamProxy {
  StreamProxy._();

  static final StreamProxy instance = StreamProxy._();

  static const int chunkSizeBytes = 4 * 1024 * 1024; // 4 MB 本地滚动存储块（非上游截断，平均拖拽寻址浪费减半）
  static const int ramPrefetchAheadChunks = 16; // 无磁盘缓存回退：64 MB 内存预读
  static const int ramKeepBehindChunks = 2; // 无磁盘缓存回退：8 MB 向后保留
  static const int diskKeepBehindChunks = 8; // 磁盘缓存模式：32 MB 向后保留
  static const int _tailCacheBytes = 1024 * 1024; // 1 MB 尾部快取（小索引秒命中）
  static const int _tailIndexProbeWindowBytes = 48 * 1024 * 1024; // 48 MB 尾部大索引识别窗（覆盖 18–40MB 4K MP4 尾置 moov）
  static const int _minParallelFileBytes = 4 * 1024 * 1024; // 4 MB 以上启用流缓存引擎
  static const int _helperSegmentChunks = 8; // 弱网兜底大段：32 MB / 路
  static const int _maxHelperStreams = 2; // 弱网最多补开 2 路大段协同

  SendPort? _workerSendPort;
  Future<int>? _starting;
  int? _port;
  int _rpcSeq = 0;
  final Map<int, Completer<dynamic>> _pendingRpcs = {};

  double _currentBytesPerSec = 0;
  DateTime _lastSpeedAt = DateTime.fromMillisecondsSinceEpoch(0);
  final Map<String, int> _sessionCachedAheadBytes = {};

  double get currentBytesPerSec {
    if (DateTime.now().difference(_lastSpeedAt).inMilliseconds > 3000) {
      return 0;
    }
    return _currentBytesPerSec;
  }

  /// 返回指定会话在当前播放游标前方已连续缓存在内存/临时磁盘中的字节数（供 UI 缓冲进度条实时展示）
  int cachedAheadBytesForSession(String? sessionId) {
    if (sessionId == null || sessionId.isEmpty) return 0;
    return _sessionCachedAheadBytes[sessionId] ?? 0;
  }

  Future<int> ensureStarted() {
    if (_port != null && _workerSendPort != null) {
      return Future.value(_port!);
    }
    return _starting ??= _startIsolate();
  }

  Future<int> _startIsolate() async {
    final ready = Completer<({int port, SendPort sendPort})>();
    final rp = ReceivePort();

    rp.listen((dynamic msg) {
      if (msg is! Map) return;
      final type = msg['type'];
      if (type == 'ready') {
        final sp = msg['sendPort'] as SendPort;
        final port = msg['port'] as int;
        _workerSendPort = sp;
        _port = port;
        if (!ready.isCompleted) {
          ready.complete((port: port, sendPort: sp));
        }
      } else if (type == 'speed') {
        _currentBytesPerSec = (msg['bps'] as num?)?.toDouble() ?? 0;
        _lastSpeedAt = DateTime.now();
      } else if (type == 'cache_progress') {
        final sid = (msg['id'] ?? '').toString();
        final ahead = (msg['aheadBytes'] as num?)?.toInt() ?? 0;
        if (sid.isNotEmpty) {
          _sessionCachedAheadBytes[sid] = ahead;
        }
      } else if (type == 'rpc_ok') {
        final id = msg['rpcId'] as int;
        _pendingRpcs.remove(id)?.complete(msg['data']);
      } else if (type == 'rpc_err') {
        final id = msg['rpcId'] as int;
        _pendingRpcs.remove(id)?.completeError(msg['error'] ?? 'proxy error');
      }
    });

    await Isolate.spawn<SendPort>(
      _proxyIsolateMain,
      rp.sendPort,
      debugName: 'DongwenStreamProxy',
    );
    final res = await ready.future;
    return res.port;
  }

  Future<dynamic> _rpc(String cmd, Map<String, dynamic> args) async {
    await ensureStarted();
    final sp = _workerSendPort;
    if (sp == null) throw StateError('StreamProxy worker unavailable');
    final id = ++_rpcSeq;
    final comp = Completer<dynamic>();
    _pendingRpcs[id] = comp;
    sp.send({'cmd': cmd, 'rpcId': id, ...args});
    return comp.future;
  }

  /// 注册播放会话并立即启动连续开放长流预热 + 自动临时磁盘缓存（退出自动清空）
  Future<ProxySessionHandle> openSession({
    required String upstreamUrl,
    required Map<String, String> headers,
    String container = 'mkv',
    int? knownSizeBytes,
    int? estimatedStartByte,
    String? cacheDirPath,
    int diskCacheMb = 256,
  }) async {
    final uri = Uri.tryParse(upstreamUrl);
    if (uri == null || (uri.scheme != 'http' && uri.scheme != 'https')) {
      return ProxySessionHandle(id: '', localUrl: upstreamUrl);
    }

    _currentBytesPerSec = 0;
    final raw = await _rpc('open', {
      'upstreamUrl': upstreamUrl,
      'headers': Map<String, String>.from(headers),
      'container': container,
      'knownSizeBytes': knownSizeBytes,
      'estimatedStartByte': estimatedStartByte,
      'cacheDirPath': cacheDirPath,
      'diskCacheMb': diskCacheMb,
    }) as Map;

    return ProxySessionHandle(
      id: (raw['id'] ?? '').toString(),
      localUrl: (raw['localUrl'] ?? upstreamUrl).toString(),
    );
  }

  /// 用户拖拽进度条或触发跳转前主动通知代理：立即切换连续长流至新目标位置
  void prepareForSeek(String sessionId, {int? estimatedTargetByte}) {
    if (sessionId.isEmpty) return;
    _workerSendPort?.send({
      'cmd': 'seek_hint',
      'id': sessionId,
      'estimatedTargetByte': estimatedTargetByte,
    });
  }

  void closeSession(String sessionId) {
    if (sessionId.isEmpty) return;
    _sessionCachedAheadBytes.remove(sessionId);
    _workerSendPort?.send({'cmd': 'close', 'id': sessionId});
  }
}

class ProxySessionHandle {
  const ProxySessionHandle({
    required this.id,
    required this.localUrl,
  });

  final String id;
  final String localUrl;
}

// =============================================================================
// 独立后台 Isolate 实现（零 UI 线程占用）
// =============================================================================

Future<void> _proxyIsolateMain(SendPort mainSendPort) async {
  final worker = _ProxyWorker(mainSendPort);
  await worker.start();
}

class _ProxyWorker {
  _ProxyWorker(this.mainSendPort);

  final SendPort mainSendPort;
  final ReceivePort _cmdPort = ReceivePort();
  late final HttpServer _server;
  late final HttpClient _client;
  final Map<String, _ProxySession> _sessions = {};
  final Set<String> _cleanedCacheRoots = {};
  int _seq = 0;

  // 精准真实线速统计：仅计入真实收包窗口时长，绝不混入 TTFB 或缓冲满空闲等待
  double _currentBps = 0;
  int _windowBytes = 0;
  DateTime? _activeBurstStart;
  DateTime _lastByteAt = DateTime.fromMillisecondsSinceEpoch(0);
  Timer? _speedTimer;

  Future<void> start() async {
    _client = HttpClient()
      ..idleTimeout = const Duration(seconds: 60)
      ..connectionTimeout = const Duration(seconds: 15)
      ..maxConnectionsPerHost = 12
      ..autoUncompress = false;

    _server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server.autoCompress = false;
    _server.listen(
      _handleRequest,
      onError: (_) {},
      cancelOnError: false,
    );

    _speedTimer = Timer.periodic(const Duration(milliseconds: 300), (_) {
      final now = DateTime.now();
      if (_windowBytes > 0 && _activeBurstStart != null) {
        final sinceStartMs = now.difference(_activeBurstStart!).inMilliseconds;
        final sinceLastMs = now.difference(_lastByteAt).inMilliseconds;
        final burstActiveMs =
            _lastByteAt.difference(_activeBurstStart!).inMilliseconds;
        // 若一批突发放流已结束（距末包 >=120ms 且总字节 >=256KB），按真实收包窗口计算，绝不混入暂停空闲期
        final int effectiveMs;
        if (sinceLastMs >= 120 &&
            _windowBytes >= 256 * 1024 &&
            burstActiveMs >= 40) {
          effectiveMs = burstActiveMs;
        } else if (sinceStartMs >= 200) {
          effectiveMs = sinceStartMs;
        } else {
          return;
        }
        final instant = (_windowBytes * 1000.0) / effectiveMs;
        _currentBps = _currentBps <= 0
            ? instant
            : (_currentBps * 0.35 + instant * 0.65);
        _windowBytes = 0;
        _activeBurstStart = null;
        mainSendPort.send({'type': 'speed', 'bps': _currentBps});
      } else if (_windowBytes == 0 &&
          _currentBps > 0 &&
          now.difference(_lastByteAt).inMilliseconds > 1800) {
        _currentBps = 0;
        mainSendPort.send({'type': 'speed', 'bps': 0.0});
      }
      // 同步各活跃会话前方连续已缓存字节（内存+临时磁盘），让 UI 缓冲条真实反映 256–512MB 预读进度
      for (final s in _sessions.values) {
        if (!s.disposed) {
          final ahead = s.computeContiguousCachedAheadBytes();
          if (ahead != s.lastReportedAheadBytes) {
            s.lastReportedAheadBytes = ahead;
            mainSendPort.send({
              'type': 'cache_progress',
              'id': s.id,
              'aheadBytes': ahead,
            });
          }
        }
      }
    });

    _cmdPort.listen(_onCommand);
    mainSendPort.send({
      'type': 'ready',
      'port': _server.port,
      'sendPort': _cmdPort.sendPort,
    });
  }

  void _recordBytes(int count) {
    if (count <= 0) return;
    final now = DateTime.now();
    if (_windowBytes == 0 || _activeBurstStart == null) {
      _activeBurstStart = now;
    }
    _windowBytes += count;
    _lastByteAt = now;
  }

  void _cleanupStaleCacheRootOnce(String rootPath) {
    if (!_cleanedCacheRoots.add(rootPath)) return;
    try {
      final cacheRoot = Directory(
        '$rootPath${Platform.pathSeparator}dw_stream_cache',
      );
      if (cacheRoot.existsSync()) {
        for (final entity in cacheRoot.listSync()) {
          try {
            entity.deleteSync(recursive: true);
          } catch (_) {}
        }
      }
    } catch (_) {}
  }

  void _onCommand(dynamic raw) {
    if (raw is! Map) return;
    final cmd = raw['cmd'];
    final rpcId = raw['rpcId'] as int?;
    try {
      if (cmd == 'open') {
        final upstreamUrl = (raw['upstreamUrl'] ?? '').toString();
        final uri = Uri.parse(upstreamUrl);
        final headers = Map<String, String>.from(
          (raw['headers'] as Map?) ?? const {},
        );
        final container = (raw['container'] ?? 'mkv').toString();
        final knownSize = raw['knownSizeBytes'] as int?;
        final estimatedStartByte = raw['estimatedStartByte'] as int?;
        final cacheDirPath = raw['cacheDirPath'] as String?;
        final diskCacheMb = ((raw['diskCacheMb'] as num?)?.toInt() ?? 256)
            .clamp(64, 512);

        while (_sessions.length >= 2) {
          final oldestKey = _sessions.keys.first;
          _sessions.remove(oldestKey)?.dispose();
        }

        final id = 's${++_seq}_${Random().nextInt(999999)}';
        final safeExt = container
            .toLowerCase()
            .replaceAll(RegExp(r'[^a-z0-9]'), '')
            .trim();
        final ext = safeExt.isEmpty ? 'mkv' : safeExt;

        Directory? sessionCacheDir;
        if (cacheDirPath != null && cacheDirPath.isNotEmpty) {
          _cleanupStaleCacheRootOnce(cacheDirPath);
          try {
            final dir = Directory(
              '$cacheDirPath${Platform.pathSeparator}dw_stream_cache${Platform.pathSeparator}$id',
            );
            dir.createSync(recursive: true);
            sessionCacheDir = dir;
          } catch (_) {
            sessionCacheDir = null;
          }
        }

        final session = _ProxySession(
          id: id,
          upstreamUri: uri,
          headers: headers,
          knownSize: knownSize,
          estimatedStartByte: estimatedStartByte,
          client: _client,
          onBytes: _recordBytes,
          sessionCacheDir: sessionCacheDir,
          diskCacheMb: diskCacheMb,
        );
        _sessions[id] = session;
        session.startPrewarm();

        _windowBytes = 0;
        _currentBps = 0;
        _activeBurstStart = null;

        if (rpcId != null) {
          mainSendPort.send({
            'type': 'rpc_ok',
            'rpcId': rpcId,
            'data': {
              'id': id,
              'localUrl': 'http://127.0.0.1:${_server.port}/s/$id/stream.$ext',
            },
          });
        }
      } else if (cmd == 'seek_hint') {
        final id = (raw['id'] ?? '').toString();
        final targetByte = raw['estimatedTargetByte'] as int?;
        _sessions[id]?.onSeekHint(estimatedTargetByte: targetByte);
      } else if (cmd == 'close') {
        final id = (raw['id'] ?? '').toString();
        _sessions.remove(id)?.dispose();
      }
    } catch (e) {
      if (rpcId != null) {
        mainSendPort.send({
          'type': 'rpc_err',
          'rpcId': rpcId,
          'error': e.toString(),
        });
      }
    }
  }

  Future<void> _handleRequest(HttpRequest req) async {
    try {
      final segs = req.uri.pathSegments;
      if (segs.length < 2 || segs[0] != 's') {
        req.response.statusCode = HttpStatus.notFound;
        await req.response.close();
        return;
      }
      final session = _sessions[segs[1]];
      if (session == null || session.disposed) {
        req.response.statusCode = HttpStatus.gone;
        await req.response.close();
        return;
      }
      await session.serve(req);
    } catch (_) {
      try {
        await req.response.close();
      } catch (_) {}
    }
  }

  void dispose() {
    _speedTimer?.cancel();
    for (final s in _sessions.values) {
      s.dispose();
    }
    _sessions.clear();
  }
}

/// 单块 4MB 本地滚动存储槽（支持拖拽首块精确字节起点 dataStart，零前缀浪费；热区常驻内存 0ms 直吐，冷预读自动落盘释放内存）
class _ChunkSlot {
  _ChunkSlot({
    required this.index,
    required this.start,
    required this.expectedLength,
    this.dataStart = 0,
  }) : _writtenEnd = dataStart;

  final int index;
  final int start;
  final int expectedLength;
  final int dataStart; // 块内起始有效字节偏移（通常为 0；拖拽首块为 exactSeekByte - start，消除 0–4MB 前缀浪费）

  final List<Uint8List> _parts = [];
  final List<int> _partStarts = []; // 相对于 dataStart 的偏移
  int _writtenEnd; // 块内已写入终点偏移（范围为 [dataStart, expectedLength]）
  bool _done = false;
  bool _cancelled = false;
  Object? _error;
  HttpClientRequest? activeReq;
  final List<Completer<void>> _waiters = [];

  File? _spilledFile;
  bool _spilling = false;

  int get writtenEnd => _writtenEnd;
  int get length => _writtenEnd;
  bool get isDone => _done;
  bool get isCancelled => _cancelled;
  Object? get error => _error;
  bool get isInRam => _parts.isNotEmpty;
  bool get isSpilled => _spilledFile != null;
  bool coversOffset(int localOffset) => localOffset >= dataStart;

  void add(List<int> data) {
    if (_done || _cancelled || data.isEmpty) return;
    final bytes = data is Uint8List ? data : Uint8List.fromList(data);
    _partStarts.add(_writtenEnd - dataStart);
    _parts.add(bytes);
    _writtenEnd += bytes.length;
    _notifyAll();
  }

  void complete() {
    if (_done) return;
    _done = true;
    _notifyAll();
  }

  void fail(Object err) {
    if (_done) return;
    _done = true;
    _error = err;
    _notifyAll();
  }

  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    _done = true;
    _error ??= 'cancelled';
    try {
      activeReq?.abort();
    } catch (_) {}
    activeReq = null;
    _parts.clear();
    _partStarts.clear();
    _deleteSpilledFile();
    _notifyAll();
  }

  void disposeStorage() {
    _parts.clear();
    _partStarts.clear();
    _deleteSpilledFile();
  }

  void _deleteSpilledFile() {
    final f = _spilledFile;
    _spilledFile = null;
    if (f != null) {
      unawaited(f.delete().catchError((_) => f));
    }
  }

  Future<bool> spillToDisk(Directory sessionCacheDir) async {
    if (!_done ||
        _cancelled ||
        _error != null ||
        _spilledFile != null ||
        _spilling ||
        _parts.isEmpty) {
      return false;
    }
    _spilling = true;
    final snapshot = List<Uint8List>.from(_parts);
    final file = File(
      '${sessionCacheDir.path}${Platform.pathSeparator}c_$index.bin',
    );
    IOSink? sink;
    try {
      final out = file.openWrite();
      sink = out;
      for (final p in snapshot) {
        if (_cancelled) {
          await out.close();
          sink = null;
          unawaited(file.delete().catchError((_) => file));
          return false;
        }
        out.add(p);
      }
      await out.flush();
      await out.close();
      sink = null;
      if (_cancelled) {
        unawaited(file.delete().catchError((_) => file));
        return false;
      }
      _spilledFile = file;
      _parts.clear();
      _partStarts.clear();
      return true;
    } catch (_) {
      if (sink != null) {
        try {
          await sink.close();
        } catch (_) {}
      }
      try {
        if (await file.exists()) await file.delete();
      } catch (_) {}
      return false;
    } finally {
      _spilling = false;
    }
  }

  Future<void> waitForMore() {
    if (_done || _cancelled) return Future.value();
    final c = Completer<void>();
    _waiters.add(c);
    return c.future;
  }

  Future<Uint8List> readAvailable(int localOffset, int maxBytes) async {
    if (localOffset < dataStart || localOffset >= _writtenEnd || maxBytes <= 0) {
      return Uint8List(0);
    }
    final relOffset = localOffset - dataStart;
    if (_parts.isNotEmpty) {
      int lo = 0;
      int hi = _parts.length - 1;
      while (lo < hi) {
        final mid = (lo + hi + 1) >> 1;
        if (_partStarts[mid] <= relOffset) {
          lo = mid;
        } else {
          hi = mid - 1;
        }
      }
      final part = _parts[lo];
      final offInPart = relOffset - _partStarts[lo];
      final avail = min(part.length - offInPart, maxBytes);
      return Uint8List.sublistView(part, offInPart, offInPart + avail);
    }

    final f = _spilledFile;
    if (f != null) {
      RandomAccessFile? raf;
      try {
        raf = await f.open(mode: FileMode.read);
        await raf.setPosition(relOffset);
        final want = min(_writtenEnd - localOffset, min(maxBytes, 512 * 1024));
        return await raf.read(want);
      } catch (_) {
        return Uint8List(0);
      } finally {
        try {
          await raf?.close();
        } catch (_) {}
      }
    }
    return Uint8List(0);
  }

  void _notifyAll() {
    if (_waiters.isEmpty) return;
    final list = List<Completer<void>>.from(_waiters);
    _waiters.clear();
    for (final c in list) {
      if (!c.isCompleted) c.complete();
    }
  }
}

/// 单条连续开放长流泵：发一次 `Range: bytes=start-`（无截断），连续灌满后续所有 8MB 存储块
class _ContinuousPump {
  _ContinuousPump({
    required this.id,
    required this.startChunk,
    this.endChunkInclusive,
  });

  final int id;
  final int startChunk;
  final int? endChunkInclusive; // null = 主通道开放长流（无上限），非 null = 弱网 32MB 大段辅助流
  int currentChunk = 0;
  bool cancelled = false;
  bool paused = false;
  HttpClientRequest? activeReq;
  StreamSubscription<List<int>>? activeSub;
  Completer<void>? resumeGate;
  Completer<void>? streamDone;

  // 真实线速采样（仅首包到达后计算）
  DateTime? firstByteAt;
  int bytesReceived = 0;

  void pauseIfNeeded() {
    if (!paused && activeSub != null) {
      paused = true;
      activeSub!.pause();
    }
  }

  void wakeUp() {
    if (paused && activeSub != null) {
      paused = false;
      activeSub!.resume();
    }
    if (resumeGate != null && !resumeGate!.isCompleted) {
      resumeGate!.complete();
    }
    resumeGate = null;
  }

  void cancel() {
    if (cancelled) return;
    cancelled = true;
    wakeUp();
    try {
      activeSub?.cancel();
    } catch (_) {}
    activeSub = null;
    try {
      activeReq?.abort();
    } catch (_) {}
    activeReq = null;
    if (streamDone != null && !streamDone!.isCompleted) {
      streamDone!.complete();
    }
    streamDone = null;
  }
}

class _ProxySession {
  _ProxySession({
    required this.id,
    required this.upstreamUri,
    required this.headers,
    required this.knownSize,
    required this.estimatedStartByte,
    required this.client,
    required this.onBytes,
    this.sessionCacheDir,
    this.diskCacheMb = 256,
  });

  static const Duration _directUriTtl = Duration(minutes: 8);
  static const int _maxRedirects = 5;

  final String id;
  final Uri upstreamUri;
  final Map<String, String> headers;
  final int? knownSize;
  final int? estimatedStartByte;
  final HttpClient client;
  final void Function(int bytes) onBytes;
  final Directory? sessionCacheDir;
  final int diskCacheMb;

  bool disposed = false;
  bool _diskSpillHealthy = true;
  int? _fileSize;
  String _contentType = 'video/x-matroska';

  Uri? _resolvedDirectUri;
  DateTime? _resolvedDirectAt;

  int _tailStart = -1;
  Completer<Uint8List?>? _tailCompleter;
  Uint8List? _tailBytes;
  bool _tailStarted = false;
  Timer? _tailTimer;
  Timer? _headTimer;
  Timer? _seekPrewarmTimer;
  int lastReportedAheadBytes = -1;

  /// 本地 4MB 滚动块表（由连续开放长流顺序灌入）
  final Map<int, _ChunkSlot> _chunks = {};
  final Set<int> _oneShotClaimed = {}; // 单块独立拉取中的索引
  final Set<int> _helperClaimed = {}; // 弱网 32MB 大段辅助流认领的索引
  int _activeCursorChunk = 0;
  final Set<HttpClientRequest> _activeRequests = {};

  /// 连续长流泵管理（1 条主开放长流 + 1 条大尾置 moov/Cues 连续索引流 + 弱网自适应最多 2 条 32MB 大段辅助流）
  int _pumpSeq = 0;
  _ContinuousPump? _primaryPump;
  _ContinuousPump? _tailIndexPump;
  DateTime? _lastPrimaryStartAt;
  final Set<int> _pinnedTailChunks = {}; // 尾部大索引块钉扎表，避免被主窗口驱逐导致重复冷拉
  final List<_ContinuousPump> _helperPumps = [];

  /// 多连接安全跟踪
  int _readerSeq = 0;
  int _latestMainReaderId = 0;
  int _seekHintSeq = 0;
  final Map<int, int> _readerChunks = {};

  bool get _useDiskCache => sessionCacheDir != null && _diskSpillHealthy;

  int get _prefetchAheadChunks {
    if (_useDiskCache) {
      return (diskCacheMb ~/ 4).clamp(32, 128); // 128–512 MB 超深磁盘预读（默认 256 MB）
    }
    return StreamProxy.ramPrefetchAheadChunks; // 64 MB 纯内存回退
  }

  int get _keepBehindChunks => _useDiskCache
      ? StreamProxy.diskKeepBehindChunks
      : StreamProxy.ramKeepBehindChunks;

  int get _totalChunks {
    final sz = _fileSize;
    if (sz == null || sz <= 0) return 0;
    return (sz + StreamProxy.chunkSizeBytes - 1) ~/ StreamProxy.chunkSizeBytes;
  }

  void startPrewarm() {
    final size = knownSize;
    if (size == null || size < StreamProxy._minParallelFileBytes) {
      return;
    }
    _fileSize = size;
    _tailStart = max(0, size - StreamProxy._tailCacheBytes);
    _tailCompleter = Completer<Uint8List?>();

    // 尾部 1MB 索引延迟 250ms 拉取（若播放器提前请求立刻触发）
    _tailTimer = Timer(const Duration(milliseconds: 250), _ensureTailStarted);

    final est = estimatedStartByte;
    if (est != null && est >= StreamProxy.chunkSizeBytes && est < size) {
      final resumeChunk =
          (est ~/ StreamProxy.chunkSizeBytes).clamp(0, _totalChunks - 1);
      _activeCursorChunk = resumeChunk;
      // 主连续长流直接从续播块开启，60ms 后单次轻拉 chunk 0 片头容器信息
      _startPrimaryPumpAt(resumeChunk);
      _headTimer = Timer(const Duration(milliseconds: 60), () {
        if (!disposed) _ensureOneShotChunk(0);
      });
    } else {
      _activeCursorChunk = 0;
      _startPrimaryPumpAt(0);
    }
  }

  void _ensureTailStarted() {
    if (_tailStarted || disposed || _tailStart < 0 || _fileSize == null) {
      return;
    }
    _tailStarted = true;
    _tailTimer?.cancel();
    _tailTimer = null;
    _tailCompleter ??= Completer<Uint8List?>();
    unawaited(_fetchTail(_tailStart, _fileSize! - 1));
  }

  void onSeekHint({int? estimatedTargetByte}) {
    if (disposed) return;
    _seekPrewarmTimer?.cancel();
    _seekPrewarmTimer = null;

    final sz = _fileSize;
    if (estimatedTargetByte != null &&
        sz != null &&
        sz >= StreamProxy._minParallelFileBytes &&
        estimatedTargetByte >= 0 &&
        estimatedTargetByte < sz) {
      final targetChunk = (estimatedTargetByte ~/ StreamProxy.chunkSizeBytes)
          .clamp(0, max(0, _totalChunks - 1))
          .toInt();
      if (targetChunk == 0) {
        // 用户拖回片头（0–4MB）时重置游标，避免随后真实 Range 被误判为「续播头部探针」而无法启动主长流
        _activeCursorChunk = 0;
      }
      // 若拖拽目标落在当前播放游标 ±64MB（16 块）近距范围或已在缓存窗口内（如 ±10s 或浅冰青缓冲段，
      // 含 VBR 码率线性估算误差），绝不提前杀掉正在 25MB/s 满速运行的主长流！等精确 Range 到达后 0ms 直命中缓存！
      final minCached = max(0, _activeCursorChunk - _keepBehindChunks);
      final maxCached = min(_totalChunks - 1, _activeCursorChunk + _prefetchAheadChunks);
      final targetSlot = _chunks[targetChunk];
      final targetAlreadyDone = targetSlot != null &&
          !targetSlot.isCancelled &&
          targetSlot.error == null &&
          targetSlot.isDone;
      final isNearCursor = (targetChunk - _activeCursorChunk).abs() <= 16;
      if (isNearCursor ||
          (targetChunk >= minCached &&
              targetChunk <= maxCached &&
              targetAlreadyDone)) {
        _primaryPump?.wakeUp();
        return;
      }

      // 远距离未缓存跳转：推进主连接屏障版本号（绝不归零！），
      // 防止拖拽前仍在等待的旧长流在旧块取消后反向劫持 _primaryPump 回到旧位置，同时停掉旧长流释放带宽
      final seekBarrierId = ++_readerSeq;
      _latestMainReaderId = seekBarrierId;
      final hintSeq = ++_seekHintSeq;
      _stopHelperPumps();
      _stopPrimaryPump();

      final exactOff =
          estimatedTargetByte - targetChunk * StreamProxy.chunkSizeBytes;
      // 延迟 180ms 才按估算字节预热：给原生 MDK/MPV/EXO 足够时间发出精确 MKV Cue / MP4 moov Range，
      // 避免估算字节先发一次冷 EStream 又立刻被真实寻址杀掉
      _seekPrewarmTimer = Timer(const Duration(milliseconds: 180), () {
        _seekPrewarmTimer = null;
        if (disposed ||
            _seekHintSeq != hintSeq ||
            _latestMainReaderId != seekBarrierId) {
          return;
        }
        _ensurePrimaryCovers(
          targetChunk,
          exactLocalOffset: exactOff,
          forceRestart: true,
        );
      });
    } else {
      _activeCursorChunk = 0;
      _latestMainReaderId = ++_readerSeq;
      _seekHintSeq++;
      _stopHelperPumps();
      _stopPrimaryPump();
    }
  }

  bool _isSameOrigin(Uri a, Uri b) {
    return a.scheme.toLowerCase() == b.scheme.toLowerCase() &&
        a.host.toLowerCase() == b.host.toLowerCase() &&
        a.port == b.port;
  }

  bool _isSingleConnPreferredHost(Uri uri) {
    final h = uri.host.toLowerCase();
    return h.contains('115cdn') ||
        h.contains('115.com') ||
        h.contains('aliyundrive') ||
        h.contains('alipan') ||
        h.contains('quark.cn') ||
        h.contains('baidupcs');
  }

  void _applyHeaders(
    HttpClientRequest req, {
    required Uri targetUri,
    String? range,
  }) {
    final sameOrigin = _isSameOrigin(upstreamUri, targetUri);
    headers.forEach((k, v) {
      final lk = k.toLowerCase();
      if (lk == 'host' ||
          lk == 'range' ||
          lk == 'connection' ||
          lk == 'accept-encoding' ||
          lk == 'content-length') {
        return;
      }
      if (!sameOrigin &&
          (lk == 'authorization' ||
              lk == 'x-emby-authorization' ||
              lk == 'x-emby-token' ||
              lk == 'x-plex-token' ||
              lk == 'cookie')) {
        return;
      }
      req.headers.set(k, v);
    });
    req.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
    req.headers.set(HttpHeaders.userAgentHeader, AppVersion.userAgent);
    if (range != null) {
      req.headers.set(HttpHeaders.rangeHeader, range);
    }
  }

  Future<({HttpClientRequest req, HttpClientResponse resp, Uri finalUri})>
      _openUpstreamRequest({
    required String method,
    String? range,
    void Function(HttpClientRequest req)? onReq,
  }) async {
    final now = DateTime.now();
    final hasValidCache = _resolvedDirectUri != null &&
        _resolvedDirectAt != null &&
        now.difference(_resolvedDirectAt!) < _directUriTtl;
    Uri currentUri = hasValidCache ? _resolvedDirectUri! : upstreamUri;
    bool usedCachedDirect = hasValidCache;

    int hops = 0;
    while (true) {
      final req = method == 'HEAD'
          ? await client.headUrl(currentUri)
          : await client.getUrl(currentUri);
      req.followRedirects = false;
      onReq?.call(req);
      _activeRequests.add(req);
      _applyHeaders(req, targetUri: currentUri, range: range);

      final HttpClientResponse resp;
      try {
        resp = await req.close();
      } catch (_) {
        _activeRequests.remove(req);
        rethrow;
      }

      final code = resp.statusCode;
      if ((code == HttpStatus.movedPermanently ||
              code == HttpStatus.found ||
              code == HttpStatus.seeOther ||
              code == HttpStatus.temporaryRedirect ||
              code == HttpStatus.permanentRedirect) &&
          hops < _maxRedirects) {
        final loc = resp.headers.value(HttpHeaders.locationHeader);
        unawaited(resp.drain<void>().catchError((_) {}));
        _activeRequests.remove(req);
        if (loc != null && loc.isNotEmpty) {
          currentUri = currentUri.resolve(loc);
          _resolvedDirectUri = currentUri;
          _resolvedDirectAt = DateTime.now();
          hops++;
          continue;
        }
      }

      if (usedCachedDirect &&
          (code == HttpStatus.unauthorized ||
              code == HttpStatus.forbidden ||
              code == HttpStatus.notFound ||
              code == HttpStatus.gone)) {
        unawaited(resp.drain<void>().catchError((_) {}));
        _activeRequests.remove(req);
        _resolvedDirectUri = null;
        _resolvedDirectAt = null;
        usedCachedDirect = false;
        currentUri = upstreamUri;
        hops = 0;
        continue;
      }

      return (req: req, resp: resp, finalUri: currentUri);
    }
  }

  bool _isTailIndexProbe(int byteStart) {
    final sz = _fileSize;
    if (sz == null || sz <= 64 * 1024 * 1024) return false;
    if (byteStart < sz - StreamProxy._tailIndexProbeWindowBytes) return false;
    final activeByte = _activeCursorChunk * StreamProxy.chunkSizeBytes;
    return activeByte < sz - (StreamProxy._tailIndexProbeWindowBytes + 16 * 1024 * 1024);
  }

  bool _isChunkProtectedByReaders(int chunkIdx) {
    if (chunkIdx == 0) return true; // 始终钉扎首块容器头
    if (_pinnedTailChunks.contains(chunkIdx)) return true; // 始终钉扎尾置 moov/Cues 索引块
    for (final rc in _readerChunks.values) {
      if (chunkIdx >= rc - 1 && chunkIdx <= rc + 2) {
        return true;
      }
    }
    return false;
  }

  void _maybeSpillColdSlot(_ChunkSlot slot) {
    if (!_useDiskCache || disposed) return;
    if (!slot.isDone || slot.isCancelled || slot.error != null) return;
    if (!slot.isInRam || slot.isSpilled) return;
    if (slot.index == 0 ||
        (slot.index >= _activeCursorChunk &&
            slot.index <= _activeCursorChunk + 3)) {
      return;
    }
    final dir = sessionCacheDir;
    if (dir == null) return;
    unawaited(
      slot.spillToDisk(dir).then((ok) {
        if (!ok && slot.isInRam && !slot.isCancelled && !disposed) {
          _diskSpillHealthy = false;
        }
      }),
    );
  }

  void _evictOutOfWindow(int centerChunk) {
    final minKeep = max(0, centerChunk - _keepBehindChunks);
    final maxKeep = centerChunk + _prefetchAheadChunks + 2;
    final toRemove = <int>[];
    for (final entry in _chunks.entries) {
      final k = entry.key;
      final slot = entry.value;
      if (_isChunkProtectedByReaders(k)) continue;
      if (k < minKeep || k > maxKeep) {
        toRemove.add(k);
      } else {
        _maybeSpillColdSlot(slot);
      }
    }
    for (final k in toRemove) {
      final slot = _chunks.remove(k);
      if (slot != null) {
        if (!slot.isDone) {
          slot.cancel();
        } else {
          slot.disposeStorage();
        }
      }
      _oneShotClaimed.remove(k);
      _helperClaimed.remove(k);
    }
  }

  /// 检查某未完成块是否确实有活跃泵/单块任务正在灌入，杜绝孤儿未完成块导致 reader 永久挂起
  bool _isSlotActivelyCovered(int idx) {
    if (_oneShotClaimed.contains(idx) || _helperClaimed.contains(idx)) {
      return true;
    }
    final p = _primaryPump;
    if (p != null &&
        !p.cancelled &&
        idx >= p.currentChunk &&
        idx <= p.currentChunk + 4) {
      return true;
    }
    final tp = _tailIndexPump;
    if (tp != null &&
        !tp.cancelled &&
        idx >= tp.currentChunk &&
        idx <= (tp.endChunkInclusive ?? (_totalChunks - 1))) {
      return true;
    }
    return false;
  }

  /// 清理所有不再有任何泵负责灌入的孤儿未完成块，并立刻唤醒等待中的 reader 重新获取活块
  void _cancelOrphanedIncompleteSlots() {
    final stale = <int>[];
    for (final entry in _chunks.entries) {
      final k = entry.key;
      final slot = entry.value;
      if (!slot.isDone && !slot.isCancelled && !_isSlotActivelyCovered(k)) {
        stale.add(k);
      }
    }
    for (final k in stale) {
      _chunks.remove(k)?.cancel();
    }
  }

  int computeContiguousCachedAheadBytes() {
    if (disposed || _fileSize == null || _totalChunks <= 0) return 0;
    final startChunk = _activeCursorChunk.clamp(0, _totalChunks - 1);
    int total = 0;
    final maxScan = min(_totalChunks - 1, startChunk + _prefetchAheadChunks + 2);
    for (int k = startChunk; k <= maxScan; k++) {
      final slot = _chunks[k];
      if (slot == null || slot.isCancelled || slot.error != null) break;
      final avail = max(0, slot.writtenEnd - slot.dataStart);
      total += avail;
      if (!slot.isDone) break;
    }
    return total;
  }

  _ChunkSlot _getOrCreateSlot(int idx, {int minDataStart = 0}) {
    final existing = _chunks[idx];
    if (existing != null &&
        !existing.isCancelled &&
        existing.error == null &&
        existing.coversOffset(minDataStart)) {
      return existing;
    }
    if (existing != null && !existing.isCancelled) {
      existing.cancel();
    }
    final size = _fileSize!;
    final start = idx * StreamProxy.chunkSizeBytes;
    final end = min(size - 1, start + StreamProxy.chunkSizeBytes - 1);
    final expectedLen = end - start + 1;
    final safeDataStart =
        minDataStart.clamp(0, max(0, expectedLen - 1)).toInt();
    final slot = _ChunkSlot(
      index: idx,
      start: start,
      expectedLength: expectedLen,
      dataStart: safeDataStart,
    );
    _chunks[idx] = slot;
    return slot;
  }

  void _stopPrimaryPump() {
    final p = _primaryPump;
    _primaryPump = null;
    p?.cancel();
    _cancelOrphanedIncompleteSlots();
  }

  void _stopHelperPumps() {
    for (final h in List<_ContinuousPump>.from(_helperPumps)) {
      h.cancel();
    }
    _helperPumps.clear();
    _helperClaimed.clear();
    _cancelOrphanedIncompleteSlots();
  }

  void _stopTailIndexPump() {
    final tp = _tailIndexPump;
    _tailIndexPump = null;
    tp?.cancel();
    _cancelOrphanedIncompleteSlots();
  }

  /// 对标 Infuse / CapyPlayer：用「单条连续尾部流」拉取大尾置 MP4 moov / MKV Cues（如 18.35 MB 跨 5 块），
  /// 替代逐块 4MB 冷启动，并永久钉扎尾部索引块；拉取期间若片头已就绪则暂让主长流带宽给索引流秒开！
  _ChunkSlot _ensureTailIndexCovers(int fromChunk, {int exactLocalOffset = 0}) {
    final lastChunk = _totalChunks - 1;
    final safeChunk = fromChunk.clamp(0, max(0, lastChunk)).toInt();
    for (int k = safeChunk; k <= lastChunk; k++) {
      _pinnedTailChunks.add(k);
    }

    final existing = _chunks[safeChunk];
    if (existing != null &&
        !existing.isCancelled &&
        existing.error == null &&
        existing.coversOffset(exactLocalOffset) &&
        (existing.isDone || _isSlotActivelyCovered(safeChunk))) {
      return existing;
    }

    // 若当前已有活跃尾部连续流正在覆盖该块或紧邻前方，直接复用，绝不重复建连
    final tp = _tailIndexPump;
    if (tp != null &&
        !tp.cancelled &&
        safeChunk >= tp.currentChunk &&
        safeChunk <= tp.currentChunk + 4 &&
        (existing == null ||
            existing.isCancelled ||
            existing.coversOffset(exactLocalOffset))) {
      return _getOrCreateSlot(
        safeChunk,
        minDataStart: safeChunk == tp.currentChunk ? exactLocalOffset : 0,
      );
    }

    // 找到从 safeChunk 起第一个尚未完成的尾部块，发起单条连续 Range 直至文件末尾
    int startChunk = safeChunk;
    while (startChunk <= lastChunk) {
      final s = _chunks[startChunk];
      final needOff = startChunk == safeChunk ? exactLocalOffset : 0;
      if (s == null ||
          s.isCancelled ||
          s.error != null ||
          !s.coversOffset(needOff) ||
          !s.isDone) {
        break;
      }
      startChunk++;
    }
    if (startChunk > lastChunk) {
      return _chunks[safeChunk] ?? _getOrCreateSlot(safeChunk, minDataStart: exactLocalOffset);
    }

    _stopTailIndexPump();
    // 若片头首块已就绪，暂时让出主长流下行带宽给尾置 moov，避免预读把 moov 饿死
    if (_chunks[0]?.isDone == true && _primaryPump != null && !_primaryPump!.cancelled) {
      _primaryPump!.pauseIfNeeded();
    }

    final pump = _ContinuousPump(
      id: ++_pumpSeq,
      startChunk: startChunk,
      endChunkInclusive: lastChunk,
    )..currentChunk = startChunk;
    _tailIndexPump = pump;
    final slot = _getOrCreateSlot(
      startChunk,
      minDataStart: startChunk == safeChunk ? exactLocalOffset : 0,
    );
    unawaited(_runContinuousPump(pump, isPrimary: false, isTailIndex: true));
    return startChunk == safeChunk
        ? slot
        : (_chunks[safeChunk] ?? _getOrCreateSlot(safeChunk, minDataStart: exactLocalOffset));
  }

  /// 确保主连续开放长流正在覆盖 [fromChunk]（及精确块内偏移 [exactLocalOffset]）与前方预读窗口
  void _ensurePrimaryCovers(
    int fromChunk, {
    int exactLocalOffset = 0,
    bool forceRestart = false,
  }) {
    if (disposed || _totalChunks <= 0) return;
    _activeCursorChunk = fromChunk;
    _evictOutOfWindow(fromChunk);

    // 唤醒可能因预读窗口满而暂停的主长流
    _primaryPump?.wakeUp();

    // 校验目标块是否已有可覆盖 exactLocalOffset 的有效槽位；若原有槽位起点晚于需求则重建
    final firstExisting = _chunks[fromChunk];
    final firstValidDone = firstExisting != null &&
        !firstExisting.isCancelled &&
        firstExisting.error == null &&
        firstExisting.coversOffset(exactLocalOffset) &&
        firstExisting.isDone;

    final p = _primaryPump;
    if (!forceRestart && p != null && !p.cancelled) {
      // 1) 目标块已缓存且主长流正在前方有效预读窗口内，直接复用，绝不反复杀流重建！
      if (firstValidDone &&
          p.currentChunk >= fromChunk &&
          p.currentChunk <= fromChunk + _prefetchAheadChunks + 2) {
        return;
      }
      // 2) 主长流当前位置 <= fromChunk <= currentChunk + 4 且不缺 exactLocalOffset 前缀时复用！
      if (!firstValidDone) {
        final canReuse = fromChunk >= p.currentChunk &&
            fromChunk <= p.currentChunk + 4 &&
            (firstExisting == null ||
                firstExisting.isCancelled ||
                firstExisting.coversOffset(exactLocalOffset));
        if (canReuse) {
          _getOrCreateSlot(
            fromChunk,
            minDataStart: fromChunk == p.currentChunk ? exactLocalOffset : 0,
          );
          return;
        }
      }
    }

    // 找到从 fromChunk 起第一个尚未完成的块，避免重复拉取已缓存块
    int startChunk = fromChunk;
    final maxScan = min(_totalChunks - 1, fromChunk + _prefetchAheadChunks);
    while (startChunk <= maxScan) {
      final s = _chunks[startChunk];
      final needOff = startChunk == fromChunk ? exactLocalOffset : 0;
      if (s == null ||
          s.isCancelled ||
          s.error != null ||
          !s.coversOffset(needOff) ||
          !s.isDone) {
        break;
      }
      startChunk++;
    }
    if (startChunk > maxScan) {
      return; // 前方 256–512 MB 窗口已全部缓存就绪，零网络请求！
    }

    if (!forceRestart &&
        p != null &&
        !p.cancelled &&
        startChunk >= p.currentChunk &&
        startChunk <= p.currentChunk + 4) {
      final targetExisting = _chunks[startChunk];
      final needOff = startChunk == fromChunk ? exactLocalOffset : 0;
      if (targetExisting == null ||
          targetExisting.isCancelled ||
          targetExisting.coversOffset(needOff)) {
        _getOrCreateSlot(
          startChunk,
          minDataStart: startChunk == p.currentChunk ? needOff : 0,
        );
        return;
      }
    }

    _startPrimaryPumpAt(
      startChunk,
      initialLocalOffset: startChunk == fromChunk ? exactLocalOffset : 0,
    );
  }

  void _startPrimaryPumpAt(int startChunk, {int initialLocalOffset = 0}) {
    if (disposed || _fileSize == null || startChunk >= _totalChunks) return;
    final curP = _primaryPump;
    final existing = _chunks[startChunk];
    if (curP != null &&
        !curP.cancelled &&
        curP.startChunk == startChunk &&
        _lastPrimaryStartAt != null &&
        DateTime.now().difference(_lastPrimaryStartAt!).inMilliseconds < 400 &&
        (existing == null ||
            existing.isCancelled ||
            existing.coversOffset(initialLocalOffset))) {
      _getOrCreateSlot(startChunk, minDataStart: initialLocalOffset);
      curP.wakeUp();
      return;
    }
    _stopHelperPumps();
    _stopPrimaryPump();
    _lastPrimaryStartAt = DateTime.now();

    final pump = _ContinuousPump(
      id: ++_pumpSeq,
      startChunk: startChunk,
      endChunkInclusive: null, // 开放长流 `Range: bytes=X-`，零分片截断！
    )..currentChunk = startChunk;
    _primaryPump = pump;
    _getOrCreateSlot(startChunk, minDataStart: initialLocalOffset);
    unawaited(_runContinuousPump(pump, isPrimary: true));
  }

  /// 弱网自适应大段辅助流：仅当主连续流真实线速 < 6 MB/s 且非 115 单连接网盘时，
  /// 在前方未缓存区域补开 32 MB 大段协同拉流，既不打断主长流也不把后端打爆
  void _maybeSpawnAdaptiveHelpers(_ContinuousPump primary) {
    if (disposed || primary.cancelled || _primaryPump != primary) return;
    if (_helperPumps.length >= StreamProxy._maxHelperStreams) return;
    final targetUri = _resolvedDirectUri ?? upstreamUri;
    if (_isSingleConnPreferredHost(targetUri)) return;

    final firstAt = primary.firstByteAt;
    if (firstAt == null) return;
    final elapsedMs = DateTime.now().difference(firstAt).inMilliseconds;
    if (elapsedMs < 2200) return;

    final wireBps = (primary.bytesReceived * 1000.0) / elapsedMs;
    if (wireBps >= 6.0 * 1024 * 1024) {
      // 主连续流已经跑在 6–35+ MB/s 满速，无需额外建连！
      return;
    }

    // 寻找前方未认领的 32MB 大段起点（距主长流至少领先 4 块）
    final windowEnd = min(_totalChunks - 1, _activeCursorChunk + _prefetchAheadChunks - 1);
    int probe = max(primary.currentChunk + 4, _activeCursorChunk + 8);
    while (probe <= windowEnd &&
        _helperPumps.length < StreamProxy._maxHelperStreams) {
      final existing = _chunks[probe];
      final busy = _oneShotClaimed.contains(probe) ||
          _helperClaimed.contains(probe) ||
          (existing != null && !existing.isCancelled && existing.error == null && existing.isDone);
      if (busy) {
        probe += StreamProxy._helperSegmentChunks;
        continue;
      }
      final segEnd = min(windowEnd, probe + StreamProxy._helperSegmentChunks - 1);
      final helper = _ContinuousPump(
        id: ++_pumpSeq,
        startChunk: probe,
        endChunkInclusive: segEnd,
      )..currentChunk = probe;
      for (int k = probe; k <= segEnd; k++) {
        _helperClaimed.add(k);
        _getOrCreateSlot(k);
      }
      _helperPumps.add(helper);
      unawaited(_runContinuousPump(helper, isPrimary: false));
      probe = segEnd + 1;
    }
  }

  Future<void> _runContinuousPump(
    _ContinuousPump pump, {
    required bool isPrimary,
    bool isTailIndex = false,
  }) async {
    final size = _fileSize!;
    int curChunk = pump.startChunk;
    final int lastChunk = pump.endChunkInclusive ?? (_totalChunks - 1);
    int attempt = 0;

    try {
      while (!disposed && !pump.cancelled && curChunk <= lastChunk) {
        // 跳过已经被其他流完成的块
        while (curChunk <= lastChunk) {
          final s = _chunks[curChunk];
          if (s != null && !s.isCancelled && s.error == null && s.isDone) {
            curChunk++;
          } else {
            break;
          }
        }
        if (curChunk > lastChunk) break;

        // 主通道超出预读窗口上限时挂起等待播放推进，零多余流量
        if (isPrimary && curChunk >= _activeCursorChunk + _prefetchAheadChunks) {
          pump.resumeGate = Completer<void>();
          await pump.resumeGate!.future;
          continue;
        }

        // 决定本次连续请求的精确字节起点与终点（保留拖拽首块的精确 dataStart，零前缀浪费！）
        final existingFirst = _chunks[curChunk];
        final firstSlot = (existingFirst != null &&
                !existingFirst.isCancelled &&
                existingFirst.error == null)
            ? existingFirst
            : _getOrCreateSlot(curChunk);
        final reqStart = firstSlot.start + firstSlot.writtenEnd;
        // 主通道发无上限开放 Range (`bytes=$reqStart-`)；辅助大段发 32MB 精确 Range
        final String rangeStr;
        if (isPrimary && pump.endChunkInclusive == null) {
          rangeStr = 'bytes=$reqStart-';
        } else {
          final segEndByte = min(
            size - 1,
            (lastChunk + 1) * StreamProxy.chunkSizeBytes - 1,
          );
          rangeStr = 'bytes=$reqStart-$segEndByte';
        }

        attempt++;
        HttpClientRequest? activeReq;
        try {
          final opened = await _openUpstreamRequest(
            method: 'GET',
            range: rangeStr,
            onReq: (r) {
              activeReq = r;
              pump.activeReq = r;
            },
          );
          activeReq = opened.req;
          if (disposed || pump.cancelled) {
            activeReq?.abort();
            return;
          }
          final resp = opened.resp;
          _extractMetaFromResponse(resp);

          if (resp.statusCode != HttpStatus.partialContent &&
              resp.statusCode != HttpStatus.ok) {
            unawaited(resp.drain<void>().catchError((_) {}));
            if (attempt >= 3) {
              _failAheadWaitingSlots(curChunk, lastChunk, 'HTTP ${resp.statusCode}');
              return;
            }
            await Future<void>.delayed(Duration(milliseconds: 250 * attempt));
            continue;
          }

          int streamPos = resp.statusCode == HttpStatus.ok ? 0 : reqStart;
          final streamDone = Completer<void>();
          pump.streamDone = streamDone;
          Object? streamErr;
          bool stoppedEarly = false;

          late final StreamSubscription<List<int>> sub;
          sub = resp.listen(
            (data) {
              if (disposed || pump.cancelled || stoppedEarly) {
                stoppedEarly = true;
                unawaited(sub.cancel());
                if (!streamDone.isCompleted) streamDone.complete();
                return;
              }
              if (data.isEmpty) return;
              attempt = 0;
              onBytes(data.length);
              pump.firstByteAt ??= DateTime.now();
              pump.bytesReceived += data.length;

              final u8 = data is Uint8List ? data : Uint8List.fromList(data);
              int off = 0;
              // 若服务器返回 200 且 streamPos < reqStart，丢弃前缀对齐
              if (streamPos < reqStart) {
                final skip = min(u8.length, reqStart - streamPos);
                off += skip;
                streamPos += skip;
              }

              while (off < u8.length && curChunk <= lastChunk) {
                final cIdx = streamPos ~/ StreamProxy.chunkSizeBytes;
                if (cIdx > lastChunk) {
                  stoppedEarly = true;
                  unawaited(sub.cancel());
                  if (!streamDone.isCompleted) streamDone.complete();
                  return;
                }
                curChunk = cIdx;
                pump.currentChunk = cIdx;
                final existingSlot = _chunks[cIdx];
                final slot = (existingSlot != null &&
                        !existingSlot.isCancelled &&
                        existingSlot.error == null)
                    ? existingSlot
                    : _getOrCreateSlot(cIdx);
                final slotExpectedEnd = slot.start + slot.expectedLength;
                final slotWritePos = slot.start + slot.writtenEnd;

                // 如果该块已被弱网辅助流提前填完，跳过已缓存部分；若连续撞上多块已缓存则直接推进
                if (slot.isDone) {
                  final skipToEnd = min(u8.length - off, slotExpectedEnd - streamPos);
                  off += skipToEnd;
                  streamPos += skipToEnd;
                  if (streamPos >= slotExpectedEnd) {
                    curChunk = cIdx + 1;
                    pump.currentChunk = curChunk;
                  }
                  continue;
                }

                // 若当前流位置落后于该块已写入长度（极罕见重连边界），先对齐
                if (streamPos < slotWritePos) {
                  final skip = min(u8.length - off, slotWritePos - streamPos);
                  off += skip;
                  streamPos += skip;
                  continue;
                }

                final needInSlot = slotExpectedEnd - streamPos;
                final take = min(u8.length - off, needInSlot);
                if (take > 0) {
                  slot.add(Uint8List.sublistView(u8, off, off + take));
                  off += take;
                  streamPos += take;
                }

                if (slot.writtenEnd >= slot.expectedLength) {
                  slot.complete();
                  _helperClaimed.remove(cIdx);
                  if (isTailIndex) {
                    _pinnedTailChunks.add(cIdx);
                  }
                  _maybeSpillColdSlot(slot);
                  curChunk = cIdx + 1;
                  pump.currentChunk = curChunk;
                }
              }

              if (isPrimary) {
                // 若尾部大 moov 索引流正在拉取且片头已就绪（>=2 块），主动暂停主长流让出全部带宽给 moov 秒开
                final tailBusy =
                    _tailIndexPump != null && !_tailIndexPump!.cancelled;
                if (tailBusy && curChunk >= 2) {
                  pump.pauseIfNeeded();
                } else {
                  _maybeSpawnAdaptiveHelpers(pump);
                  // 若主连续流已提前灌满 256–512 MB 预读窗口，直接暂停 TCP 读流保活
                  if (curChunk >= _activeCursorChunk + _prefetchAheadChunks) {
                    pump.pauseIfNeeded();
                  }
                }
              }
            },
            onError: (Object e) {
              streamErr = e;
              if (!streamDone.isCompleted) streamDone.complete();
            },
            onDone: () {
              if (!streamDone.isCompleted) streamDone.complete();
            },
            cancelOnError: true,
          );
          pump.activeSub = sub;
          await streamDone.future;
          pump.activeSub = null;
          if (pump.streamDone == streamDone) pump.streamDone = null;

          if (disposed || pump.cancelled) return;
          if (streamErr != null) {
            throw streamErr!;
          }
          // 若主连续流在暂停太久后被服务端关闭，循环会自动从 curChunk 无缝续接！
          if (curChunk > lastChunk) break;
        } catch (e) {
          if (disposed || pump.cancelled) return;
          if (attempt >= 3) {
            _failAheadWaitingSlots(curChunk, lastChunk, e);
            return;
          }
          await Future<void>.delayed(Duration(milliseconds: 280 * attempt));
        } finally {
          if (activeReq != null) _activeRequests.remove(activeReq);
          if (pump.activeReq == activeReq) pump.activeReq = null;
        }
      }
    } finally {
      if (isTailIndex) {
        if (_tailIndexPump == pump) {
          _tailIndexPump = null;
        }
        // 尾部大 moov 索引拉取完成后立刻唤醒主连续长流继续全速预读
        _primaryPump?.wakeUp();
      } else if (!isPrimary) {
        _helperPumps.remove(pump);
        if (pump.endChunkInclusive != null) {
          for (int k = pump.startChunk; k <= pump.endChunkInclusive!; k++) {
            _helperClaimed.remove(k);
          }
        }
      } else if (_primaryPump == pump) {
        _primaryPump = null;
      }
      _cancelOrphanedIncompleteSlots();
    }
  }

  void _failAheadWaitingSlots(int fromChunk, int lastChunk, Object err) {
    final end = min(lastChunk, fromChunk + 4);
    for (int k = fromChunk; k <= end; k++) {
      final s = _chunks[k];
      if (s != null &&
          !s.isDone &&
          !_oneShotClaimed.contains(k) &&
          !_helperClaimed.contains(k)) {
        s.fail(err);
      }
    }
  }

  /// 单块按需拉取（用于首 4MB 钉扎块、MP4 大尾 moov 独立探针或并发有界 Range，绝不打断主连续开放长流！）
  _ChunkSlot _ensureOneShotChunk(int idx, {int minDataStart = 0}) {
    final existing = _chunks[idx];
    if (existing != null &&
        !existing.isCancelled &&
        existing.error == null &&
        existing.coversOffset(minDataStart)) {
      if (existing.isDone || _isSlotActivelyCovered(idx)) {
        return existing;
      }
    }
    final slot = _getOrCreateSlot(idx, minDataStart: minDataStart);
    if (_oneShotClaimed.contains(idx)) return slot;
    _oneShotClaimed.add(idx);
    unawaited(_fetchOneShotSlot(slot));
    return slot;
  }

  Future<void> _fetchOneShotSlot(_ChunkSlot slot) async {
    final start = slot.start;
    final end = start + slot.expectedLength - 1;
    int attempt = 0;
    try {
      while (!disposed && !slot.isCancelled && attempt < 3) {
        attempt++;
        final curStart = start + slot.length;
        if (curStart > end) {
          slot.complete();
          return;
        }
        HttpClientRequest? activeReq;
        try {
          final opened = await _openUpstreamRequest(
            method: 'GET',
            range: 'bytes=$curStart-$end',
            onReq: (r) {
              activeReq = r;
              slot.activeReq = r;
            },
          );
          activeReq = opened.req;
          if (disposed || slot.isCancelled) {
            activeReq?.abort();
            return;
          }
          final resp = opened.resp;
          _extractMetaFromResponse(resp);
          if (resp.statusCode != HttpStatus.partialContent &&
              resp.statusCode != HttpStatus.ok) {
            unawaited(resp.drain<void>().catchError((_) {}));
            if (attempt >= 3) {
              slot.fail('HTTP ${resp.statusCode}');
              return;
            }
            await Future<void>.delayed(Duration(milliseconds: 220 * attempt));
            continue;
          }
          await for (final data in resp) {
            if (disposed || slot.isCancelled) return;
            if (data.isEmpty) continue;
            onBytes(data.length);
            final remain = slot.expectedLength - slot.length;
            if (remain <= 0) break;
            if (data.length > remain) {
              final u8 = data is Uint8List ? data : Uint8List.fromList(data);
              slot.add(Uint8List.sublistView(u8, 0, remain));
            } else {
              slot.add(data);
            }
            attempt = 0;
            if (slot.length >= slot.expectedLength) {
              break;
            }
          }
          if (slot.length >= slot.expectedLength) {
            slot.complete();
            return;
          }
        } catch (e) {
          if (disposed || slot.isCancelled) return;
          if (attempt >= 3) {
            slot.fail(e);
            return;
          }
          await Future<void>.delayed(Duration(milliseconds: 250 * attempt));
        } finally {
          if (activeReq != null) _activeRequests.remove(activeReq);
          if (slot.activeReq == activeReq) slot.activeReq = null;
        }
      }
      if (!slot.isDone) {
        if (slot.length >= slot.expectedLength) {
          slot.complete();
        } else {
          slot.fail('incomplete chunk ${slot.index}');
        }
      }
    } finally {
      _oneShotClaimed.remove(slot.index);
    }
  }

  Future<void> _fetchTail(int start, int end) async {
    final comp = _tailCompleter;
    if (comp == null || disposed) return;
    HttpClientRequest? activeReq;
    try {
      final opened = await _openUpstreamRequest(
        method: 'GET',
        range: 'bytes=$start-$end',
        onReq: (r) => activeReq = r,
      );
      activeReq = opened.req;
      final resp = opened.resp;
      _extractMetaFromResponse(resp);
      if (resp.statusCode != 206) {
        unawaited(resp.drain<void>().catchError((_) {}));
        if (!comp.isCompleted) comp.complete(null);
        return;
      }
      final builder = BytesBuilder(copy: false);
      await for (final chunk in resp) {
        if (disposed) {
          if (!comp.isCompleted) comp.complete(null);
          return;
        }
        onBytes(chunk.length);
        builder.add(chunk);
      }
      final bytes = builder.toBytes();
      _tailBytes = bytes;
      if (!comp.isCompleted) comp.complete(bytes);
    } catch (_) {
      if (!comp.isCompleted) comp.complete(null);
    } finally {
      if (activeReq != null) _activeRequests.remove(activeReq);
    }
  }

  void _extractMetaFromResponse(HttpClientResponse resp) {
    final ct = resp.headers.value(HttpHeaders.contentTypeHeader);
    if (ct != null && ct.isNotEmpty) {
      _contentType = ct;
    }
    final cr = resp.headers.value(HttpHeaders.contentRangeHeader);
    if (cr != null) {
      final slash = cr.lastIndexOf('/');
      if (slash > 0) {
        final parsed = int.tryParse(cr.substring(slash + 1).trim());
        if (parsed != null && parsed > 0) {
          _fileSize = parsed;
        }
      }
    } else if (resp.statusCode == 200 && resp.contentLength > 0) {
      _fileSize = resp.contentLength;
    }
    final sz = _fileSize;
    if (_tailStart < 0 && sz != null && sz >= StreamProxy._minParallelFileBytes) {
      _tailStart = max(0, sz - StreamProxy._tailCacheBytes);
      _tailCompleter ??= Completer<Uint8List?>();
    }
  }

  Future<void> serve(HttpRequest req) async {
    final resp = req.response;
    resp.bufferOutput = false;

    if (req.method == 'HEAD' && _fileSize != null) {
      resp.statusCode = HttpStatus.ok;
      resp.headers.set(HttpHeaders.contentTypeHeader, _contentType);
      resp.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
      resp.headers.contentLength = _fileSize!;
      await resp.close();
      return;
    }

    final rangeHeader = req.headers.value(HttpHeaders.rangeHeader);
    final hasRange = rangeHeader != null && rangeHeader.trim().isNotEmpty;
    final fileSize = _fileSize;

    if (fileSize != null && fileSize >= StreamProxy._minParallelFileBytes) {
      final parsed = _parseRange(rangeHeader, fileSize);
      if (parsed != null) {
        final start = parsed.$1;
        final end = parsed.$2;

        if (_tailStart >= 0 &&
            start >= _tailStart &&
            _tailCompleter != null) {
          _ensureTailStarted();
          final tail = _tailBytes ??
              await _tailCompleter!.future
                  .timeout(const Duration(seconds: 15), onTimeout: () => null);
          if (tail != null && !disposed) {
            final off = start - _tailStart;
            if (off >= 0 && off < tail.length) {
              final wantLen = min(end - start + 1, tail.length - off);
              final slice = Uint8List.sublistView(tail, off, off + wantLen);
              resp.statusCode =
                  hasRange ? HttpStatus.partialContent : HttpStatus.ok;
              resp.headers.set(HttpHeaders.contentTypeHeader, _contentType);
              resp.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
              if (hasRange) {
                resp.headers.set(
                  HttpHeaders.contentRangeHeader,
                  'bytes $start-${start + slice.length - 1}/$fileSize',
                );
              }
              resp.headers.contentLength = slice.length;
              resp.add(slice);
              await resp.close();
              return;
            }
          }
        }

        await _serveFromContinuousCache(
          resp,
          start: start,
          end: end,
          fileSize: fileSize,
          hasRange: hasRange,
        );
        return;
      }
    }

    await _passthrough(req, resp);
  }

  Future<void> _serveFromContinuousCache(
    HttpResponse resp, {
    required int start,
    required int end,
    required int fileSize,
    required bool hasRange,
  }) async {
    final totalLen = end - start + 1;
    final readerId = ++_readerSeq;
    final startChunkIdx = start ~/ StreamProxy.chunkSizeBytes;
    final bool isTailProbe = _isTailIndexProbe(start);
    final bool isOpenEndedPlayback = totalLen >= 16 * 1024 * 1024;
    final bool canBeMain = !isTailProbe && totalLen >= 512 * 1024;
    // 中间续播/拖拽时 FFmpeg/MDK 会多次发送 bytes=0- / bytes=8722- / bytes=31943- 读 MKV 头，
    // 绝不可让这些头部探针劫持 _primaryPump 或阻止随后的真正主播放流晋升！
    // 若主长流已停且收到从片头开始的开放长流（如用户拖回片头），绝不能按头部探针忽略！
    final bool primaryStopped = _primaryPump == null || _primaryPump!.cancelled;
    final bool isHeadProbeDuringMidResume =
        _activeCursorChunk >= 1 &&
        start < StreamProxy.chunkSizeBytes &&
        !(isOpenEndedPlayback && primaryStopped);
    bool promotedToMain = false;

    if (canBeMain && !isHeadProbeDuringMidResume) {
      // 新到达的非头探针主播放流（含真实拖拽 Range 或续播目标流）：立刻晋升为主连接并取消估算预热定时器！
      final isRealSeekJump =
          _latestMainReaderId == 0 ||
          isOpenEndedPlayback ||
          (startChunkIdx - _activeCursorChunk).abs() > 2;
      if (isRealSeekJump) {
        promotedToMain = true;
        _latestMainReaderId = readerId;
        _seekPrewarmTimer?.cancel();
        _seekPrewarmTimer = null;
      }
    }

    resp.statusCode = hasRange ? HttpStatus.partialContent : HttpStatus.ok;
    resp.headers.set(HttpHeaders.contentTypeHeader, _contentType);
    resp.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
    if (hasRange) {
      resp.headers.set(
        HttpHeaders.contentRangeHeader,
        'bytes $start-$end/$fileSize',
      );
    }
    resp.headers.contentLength = totalLen;

    bool clientClosed = false;
    unawaited(
      resp.done.then<void>(
        (_) => clientClosed = true,
        onError: (_) => clientClosed = true,
      ),
    );

    _ChunkSlot acquireSlot(int chunkIdx, int localOff) {
      if (isTailProbe) {
        // 大文件尾置 moov / Cues 探针：单条连续尾部流拉完并永久钉扎，绝不逐块冷启动也绝不打断主长流！
        return _ensureTailIndexCovers(chunkIdx, exactLocalOffset: localOff);
      }
      if (promotedToMain && readerId == _latestMainReaderId) {
        _ensurePrimaryCovers(chunkIdx, exactLocalOffset: localOff);
        final s = _chunks[chunkIdx];
        if (s != null &&
            !s.isCancelled &&
            s.error == null &&
            s.coversOffset(localOff) &&
            (s.isDone || _isSlotActivelyCovered(chunkIdx))) {
          return s;
        }
        return _ensureOneShotChunk(chunkIdx, minDataStart: localOff);
      }
      // 非主连接（如头部探针 / 有界并发测试 / 已被新拖拽取代的旧流）：
      final existing = _chunks[chunkIdx];
      if (existing != null &&
          !existing.isCancelled &&
          existing.error == null &&
          existing.coversOffset(localOff) &&
          (existing.isDone || _isSlotActivelyCovered(chunkIdx))) {
        return existing;
      }
      // 已被新拖拽取代的旧开放长流：不再去反向劫持 _primaryPump，干净结束
      if (isOpenEndedPlayback &&
          _latestMainReaderId > 0 &&
          readerId < _latestMainReaderId) {
        clientClosed = true;
        return existing ?? _getOrCreateSlot(chunkIdx, minDataStart: localOff);
      }
      // 头部探针（chunk 0）或有界 Range：单块独立拉取，绝不打断 _primaryPump！
      if (chunkIdx == 0 || !isOpenEndedPlayback) {
        return _ensureOneShotChunk(chunkIdx, minDataStart: localOff);
      }
      // 真正从片头连续播放跨越到 chunk 1+ 且当前无更晚主连接时，平滑接管主长流
      _ensurePrimaryCovers(chunkIdx, exactLocalOffset: localOff);
      final s = _chunks[chunkIdx];
      if (s != null &&
          !s.isCancelled &&
          s.error == null &&
          s.coversOffset(localOff) &&
          (s.isDone || _isSlotActivelyCovered(chunkIdx))) {
        return s;
      }
      return _ensureOneShotChunk(chunkIdx, minDataStart: localOff);
    }

    int cursor = start;
    int bytesServed = 0;
    int sinceFlush = 0;
    bool firstFlushed = false;
    try {
      while (cursor <= end && !disposed && !clientClosed) {
        final chunkIdx = cursor ~/ StreamProxy.chunkSizeBytes;
        _readerChunks[readerId] = chunkIdx;
        final localOff = cursor - chunkIdx * StreamProxy.chunkSizeBytes;
        final chunkEnd = min(
          end,
          (chunkIdx + 1) * StreamProxy.chunkSizeBytes - 1,
        );
        final wantInChunk = chunkEnd - cursor + 1;

        // MP4 寻址交错防杀流保护：若当前块已有活跃/已完成的连续流槽位且已吐出字节，
        // 但本次请求落在该槽位 dataStart 之前的少量前缀（常见于音轨/字幕样本略早于视频关键帧），
        // 用轻量有界上游 Range 补齐该前缀后直接复用既有主长流，绝不杀掉主长流重建！
        final liveSlot = _chunks[chunkIdx];
        if (liveSlot != null &&
            !liveSlot.isCancelled &&
            liveSlot.error == null &&
            liveSlot.dataStart > localOff &&
            liveSlot.writtenEnd > liveSlot.dataStart &&
            (liveSlot.isDone || _isSlotActivelyCovered(chunkIdx))) {
          final prefixEnd = min(end, liveSlot.start + liveSlot.dataStart - 1);
          final prefixWritten = await _streamDirectRangeToResponse(
            resp,
            start: cursor,
            end: prefixEnd,
            isCancelled: () => disposed || clientClosed,
          );
          if (prefixWritten < 0) {
            clientClosed = true;
            break;
          }
          if (prefixWritten > 0) {
            cursor += prefixWritten;
            bytesServed += prefixWritten;
            firstFlushed = true;
            sinceFlush = 0;
            continue;
          }
        }

        var slot = acquireSlot(chunkIdx, localOff);
        if (clientClosed || disposed) break;

        int slotRetries = 0;
        while (!disposed && !clientClosed) {
          final avail = await slot.readAvailable(localOff, wantInChunk);
          if (avail.isNotEmpty) {
            try {
              resp.add(avail);
              sinceFlush += avail.length;
              // 首包立刻 0ms 刷出给解复用器，稳态每 512KB 刷一次保证 30MB/s+ 高吞吐
              if (!firstFlushed || sinceFlush >= 512 * 1024) {
                firstFlushed = true;
                sinceFlush = 0;
                await resp.flush();
              }
            } catch (_) {
              clientClosed = true;
              break;
            }
            cursor += avail.length;
            bytesServed += avail.length;

            if (!promotedToMain && canBeMain) {
              // 头部探针须真实读过 6MB（突破环回内核发送缓冲且跨越 chunk 0）才允许接管主游标
              final threshold =
                  isHeadProbeDuringMidResume ? 6 * 1024 * 1024 : 128 * 1024;
              if (bytesServed >= threshold &&
                  (_latestMainReaderId == 0 || readerId >= _latestMainReaderId)) {
                promotedToMain = true;
                _latestMainReaderId = readerId;
                _ensurePrimaryCovers(cursor ~/ StreamProxy.chunkSizeBytes);
              }
            }
            break;
          }
          if (slot.isDone) {
            if (slot.isCancelled &&
                slotRetries < 8 &&
                !disposed &&
                !clientClosed) {
              slotRetries++;
              slot = acquireSlot(chunkIdx, localOff);
              if (clientClosed || disposed) break;
              continue;
            }
            if (slot.error != null || slot.writtenEnd <= localOff) {
              clientClosed = true;
            }
            break;
          }
          // 安全防死锁守卫：若 3.5s 内无新字节到达且当前块已失去活跃泵，立刻重新拉起！
          await slot.waitForMore().timeout(
            const Duration(milliseconds: 3500),
            onTimeout: () {},
          );
          if (!disposed &&
              !clientClosed &&
              !slot.isDone &&
              slot.writtenEnd <= localOff &&
              !_isSlotActivelyCovered(chunkIdx)) {
            if (slotRetries < 6) {
              slotRetries++;
              slot = acquireSlot(chunkIdx, localOff);
            } else {
              clientClosed = true;
              break;
            }
          }
        }
      }
    } finally {
      _readerChunks.remove(readerId);
      try {
        await resp.close();
      } catch (_) {}
    }
  }

  /// 轻量有界前缀直通：仅在 MP4 寻址交错回读同一 4MB 块内 dataStart 之前的前缀时调用，
  /// 不触碰 _chunks 与 _primaryPump，返回实际写入字节数（< 0 表示下游已断开或失败）。
  Future<int> _streamDirectRangeToResponse(
    HttpResponse resp, {
    required int start,
    required int end,
    required bool Function() isCancelled,
  }) async {
    final wantTotal = end - start + 1;
    if (wantTotal <= 0) return 0;
    int written = 0;
    int attempt = 0;
    while (written < wantTotal && !isCancelled() && attempt < 3) {
      attempt++;
      final reqStart = start + written;
      HttpClientRequest? activeReq;
      try {
        final opened = await _openUpstreamRequest(
          method: 'GET',
          range: 'bytes=$reqStart-$end',
          onReq: (r) => activeReq = r,
        );
        activeReq = opened.req;
        if (isCancelled()) {
          opened.req.abort();
          return -1;
        }
        final upResp = opened.resp;
        _extractMetaFromResponse(upResp);
        if (upResp.statusCode != HttpStatus.partialContent &&
            upResp.statusCode != HttpStatus.ok) {
          unawaited(upResp.drain<void>().catchError((_) {}));
          if (attempt >= 3) return -1;
          await Future<void>.delayed(Duration(milliseconds: 200 * attempt));
          continue;
        }
        int streamPos = upResp.statusCode == HttpStatus.ok ? 0 : reqStart;
        await for (final chunk in upResp) {
          if (isCancelled()) return -1;
          if (chunk.isEmpty) continue;
          onBytes(chunk.length);
          final u8 = chunk is Uint8List ? chunk : Uint8List.fromList(chunk);
          int off = 0;
          if (streamPos < reqStart) {
            final skip = min(u8.length, reqStart - streamPos);
            off += skip;
            streamPos += skip;
          }
          final remain = wantTotal - written;
          final take = min(u8.length - off, remain);
          if (take > 0) {
            try {
              resp.add(Uint8List.sublistView(u8, off, off + take));
              await resp.flush();
            } catch (_) {
              return -1;
            }
            written += take;
            streamPos += take;
            attempt = 0;
          }
          if (written >= wantTotal) break;
        }
      } catch (_) {
        if (isCancelled()) return -1;
        if (attempt >= 3) return -1;
        await Future<void>.delayed(Duration(milliseconds: 200 * attempt));
      } finally {
        if (activeReq != null) _activeRequests.remove(activeReq);
      }
    }
    return written >= wantTotal ? written : -1;
  }

  Future<void> _passthrough(HttpRequest req, HttpResponse resp) async {
    HttpClientRequest? upReq;
    StreamSubscription<List<int>>? sub;
    bool clientClosed = false;
    unawaited(
      resp.done.then<void>(
        (_) => clientClosed = true,
        onError: (_) => clientClosed = true,
      ),
    );
    try {
      final opened = await _openUpstreamRequest(
        method: req.method == 'HEAD' ? 'HEAD' : 'GET',
        range: req.headers.value(HttpHeaders.rangeHeader),
        onReq: (r) => upReq = r,
      );
      upReq = opened.req;
      final upResp = opened.resp;
      _extractMetaFromResponse(upResp);

      resp.statusCode = upResp.statusCode;
      for (final h in [
        HttpHeaders.contentTypeHeader,
        HttpHeaders.contentRangeHeader,
        HttpHeaders.acceptRangesHeader,
        HttpHeaders.etagHeader,
        HttpHeaders.lastModifiedHeader,
      ]) {
        final v = upResp.headers.value(h);
        if (v != null) resp.headers.set(h, v);
      }
      if (upResp.contentLength >= 0) {
        resp.headers.contentLength = upResp.contentLength;
      }

      if (req.method == 'HEAD') {
        await upResp.drain<void>();
        await resp.close();
        return;
      }

      final done = Completer<void>();
      sub = upResp.listen(
        (chunk) {
          if (clientClosed || disposed) {
            sub?.cancel();
            if (!done.isCompleted) done.complete();
            return;
          }
          onBytes(chunk.length);
          try {
            resp.add(chunk);
          } catch (_) {
            sub?.cancel();
            if (!done.isCompleted) done.complete();
          }
        },
        onError: (_) {
          if (!done.isCompleted) done.complete();
        },
        onDone: () {
          if (!done.isCompleted) done.complete();
        },
        cancelOnError: true,
      );
      await done.future;
    } catch (_) {
      await sub?.cancel();
      try {
        resp.statusCode = HttpStatus.badGateway;
      } catch (_) {}
    } finally {
      if (upReq != null) _activeRequests.remove(upReq);
      try {
        await resp.close();
      } catch (_) {}
    }
  }

  (int, int)? _parseRange(String? header, int fileSize) {
    if (header == null || header.isEmpty) {
      return (0, fileSize - 1);
    }
    final m = RegExp(r'^bytes=(\d*)-(\d*)$').firstMatch(header.trim());
    if (m == null) return null;
    final sStr = m.group(1) ?? '';
    final eStr = m.group(2) ?? '';
    if (sStr.isEmpty && eStr.isNotEmpty) {
      final suffix = int.tryParse(eStr);
      if (suffix == null || suffix <= 0) return null;
      return (max(0, fileSize - suffix), fileSize - 1);
    }
    final start = int.tryParse(sStr) ?? 0;
    final end =
        eStr.isEmpty ? fileSize - 1 : (int.tryParse(eStr) ?? fileSize - 1);
    if (start < 0 || start >= fileSize) return null;
    return (start, min(end, fileSize - 1));
  }

  void dispose() {
    disposed = true;
    _tailTimer?.cancel();
    _tailTimer = null;
    _headTimer?.cancel();
    _headTimer = null;
    _seekPrewarmTimer?.cancel();
    _seekPrewarmTimer = null;
    _stopTailIndexPump();
    _stopHelperPumps();
    _stopPrimaryPump();
    _pinnedTailChunks.clear();
    _readerChunks.clear();
    for (final slot in _chunks.values) {
      slot.cancel();
    }
    _chunks.clear();
    _oneShotClaimed.clear();
    _helperClaimed.clear();
    for (final req in List<HttpClientRequest>.from(_activeRequests)) {
      try {
        req.abort();
      } catch (_) {}
    }
    _activeRequests.clear();
    if (_tailCompleter != null && !_tailCompleter!.isCompleted) {
      _tailCompleter!.complete(null);
    }
    _tailBytes = null;
    final dir = sessionCacheDir;
    if (dir != null) {
      unawaited(dir.delete(recursive: true).catchError((_) => dir));
    }
  }
}
