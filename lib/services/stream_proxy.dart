import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

/// 影院级后台 Isolate 智能分片预取代理（127.0.0.1）：
///
/// v2.2.4 核心优化：
/// 1. 独立后台 Isolate 运行：将并发 HTTPS TLS 解密、分片内存拷贝与本地回环服务器
///    完全隔离出 Flutter UI 主线程，消除 120Hz 画面与三引擎的 GC 抖动卡顿。
/// 2. 1MB 精细分片 + 两段式首帧优先并发爬坡（1 -> 2 -> 4 路）：
///    起播/拖拽瞬间由单路全力冲刺阻塞解码的当前分片（杜绝 6 路抢带宽导致 #1 饿死 9 秒），
///    首 256KB 到达即开第 2 路，768KB 到达后拉满 4 路并发预读 24MB 滑动窗口。
/// 3. MP4 大尾 moov / MKV 尾索引保护罩 + 前 2MB 固定钉扎 + 350ms 延迟尾预热：
///    超过 64MB 的视频读取末尾 24MB 索引时，绝不抢占主播放游标、绝不淘汰起播分片。
/// 4. 302 网盘直链跨分片 8 分钟缓存 + 跨域剥离敏感鉴权头（Authorization / X-Emby-Token），
///    彻底避免每个分片重复走 302 解析以及网盘预签名 URL 400/403 拒接。
/// 5. 主动 `prepareForSeek` 提示：拖拽松手瞬间即刻取消旧预取并预热目标位置分片。
class StreamProxy {
  StreamProxy._();

  static final StreamProxy instance = StreamProxy._();

  static const int chunkSizeBytes = 1024 * 1024; // 1 MB / 片（更低首包与拖拽延迟）
  static const int maxConcurrentWorkers = 4; // 稳态 4 路并发（避免晚高峰单线抢带宽）
  static const int prefetchAheadChunks = 24; // 向前最多预取 24 MB
  static const int keepBehindChunks = 4; // 向后保留 4 MB 方便微调回退
  static const int _tailCacheBytes = 1024 * 1024; // 1 MB 尾部索引缓存
  static const int _minParallelFileBytes = 4 * 1024 * 1024; // 4 MB 以上启用分片加速

  SendPort? _workerSendPort;
  Future<int>? _starting;
  int? _port;
  int _rpcSeq = 0;
  final Map<int, Completer<dynamic>> _pendingRpcs = {};

  double _currentBytesPerSec = 0;
  DateTime _lastSpeedAt = DateTime.fromMillisecondsSinceEpoch(0);

  double get currentBytesPerSec {
    if (DateTime.now().difference(_lastSpeedAt).inMilliseconds > 3500) {
      return 0;
    }
    return _currentBytesPerSec;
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

  /// 注册播放会话并立即启动首帧优先分片预热
  Future<ProxySessionHandle> openSession({
    required String upstreamUrl,
    required Map<String, String> headers,
    String container = 'mkv',
    int? knownSizeBytes,
    int? estimatedStartByte,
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
    }) as Map;

    return ProxySessionHandle(
      id: (raw['id'] ?? '').toString(),
      localUrl: (raw['localUrl'] ?? upstreamUrl).toString(),
    );
  }

  /// 用户拖拽进度条或触发跳转前主动通知代理：立即释放旧预取并抢占目标位置分片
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
  int _seq = 0;

  double _currentBps = 0;
  int _windowBytes = 0;
  DateTime _windowStart = DateTime.now();
  Timer? _speedTimer;

  Future<void> start() async {
    _client = HttpClient()
      ..idleTimeout = const Duration(seconds: 45)
      ..connectionTimeout = const Duration(seconds: 15)
      ..maxConnectionsPerHost = 10
      ..autoUncompress = false;

    _server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server.autoCompress = false;
    _server.listen(
      _handleRequest,
      onError: (_) {},
      cancelOnError: false,
    );

    _speedTimer = Timer.periodic(const Duration(milliseconds: 450), (_) {
      final now = DateTime.now();
      final elapsedMs = now.difference(_windowStart).inMilliseconds;
      if (elapsedMs >= 400) {
        if (_windowBytes > 0) {
          final instant = (_windowBytes * 1000.0) / elapsedMs;
          _currentBps = _currentBps <= 0
              ? instant
              : (_currentBps * 0.4 + instant * 0.6);
          _windowBytes = 0;
          _windowStart = now;
          mainSendPort.send({'type': 'speed', 'bps': _currentBps});
        } else if (elapsedMs > 2500 && _currentBps > 0) {
          _currentBps = 0;
          mainSendPort.send({'type': 'speed', 'bps': 0.0});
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
    if (count > 0) _windowBytes += count;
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

        final session = _ProxySession(
          id: id,
          upstreamUri: uri,
          headers: headers,
          knownSize: knownSize,
          estimatedStartByte: estimatedStartByte,
          client: _client,
          onBytes: _recordBytes,
        );
        _sessions[id] = session;
        session.startPrewarm();

        _windowBytes = 0;
        _currentBps = 0;
        _windowStart = DateTime.now();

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

/// 单块 1MB 渐进缓冲：支持边下载边读，首个 TCP 包到达即零等待喂给播放器
class _ChunkSlot {
  _ChunkSlot({
    required this.index,
    required this.start,
    required this.expectedLength,
  });

  final int index;
  final int start;
  final int expectedLength;

  final List<Uint8List> _parts = [];
  final List<int> _partStarts = [];
  int _length = 0;
  bool _done = false;
  bool _cancelled = false;
  Object? _error;
  HttpClientRequest? activeReq;
  final List<Completer<void>> _waiters = [];

  int get length => _length;
  bool get isDone => _done;
  bool get isCancelled => _cancelled;
  Object? get error => _error;

  void add(List<int> data) {
    if (_done || _cancelled || data.isEmpty) return;
    final bytes = data is Uint8List ? data : Uint8List.fromList(data);
    _partStarts.add(_length);
    _parts.add(bytes);
    _length += bytes.length;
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
    _notifyAll();
  }

  Future<void> waitForMore() {
    if (_done || _cancelled) return Future.value();
    final c = Completer<void>();
    _waiters.add(c);
    return c.future;
  }

  Uint8List readAvailable(int localOffset, int maxBytes) {
    if (localOffset >= _length || maxBytes <= 0) return Uint8List(0);
    int lo = 0;
    int hi = _parts.length - 1;
    while (lo < hi) {
      final mid = (lo + hi + 1) >> 1;
      if (_partStarts[mid] <= localOffset) {
        lo = mid;
      } else {
        hi = mid - 1;
      }
    }
    final part = _parts[lo];
    final offInPart = localOffset - _partStarts[lo];
    final avail = min(part.length - offInPart, maxBytes);
    return Uint8List.sublistView(part, offInPart, offInPart + avail);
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

class _ProxySession {
  _ProxySession({
    required this.id,
    required this.upstreamUri,
    required this.headers,
    required this.knownSize,
    required this.estimatedStartByte,
    required this.client,
    required this.onBytes,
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

  bool disposed = false;
  int? _fileSize;
  String _contentType = 'video/x-matroska';

  // 302 网盘直链缓存（8 分钟内所有分片直连云存储，跳过重复 302 解析）
  Uri? _resolvedDirectUri;
  DateTime? _resolvedDirectAt;

  // 尾部索引（MKV Cues / MP4 小 moov）延迟预热，避免 t=0 抢占首帧带宽
  int _tailStart = -1;
  Completer<Uint8List?>? _tailCompleter;
  Uint8List? _tailBytes;
  bool _tailStarted = false;
  Timer? _tailTimer;
  Timer? _headTimer;

  /// 并发分片缓存表（chunkIndex -> _ChunkSlot）
  final Map<int, _ChunkSlot> _chunks = {};
  final Set<int> _inFlightChunks = {};
  int _activeCursorChunk = 0;
  final Set<HttpClientRequest> _activeRequests = {};

  /// 多连接安全跟踪：绝不淘汰任何活跃读连接正在读取的分片！
  int _readerSeq = 0;
  int _latestMainReaderId = 0;
  final Map<int, int> _readerChunks = {};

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

    // 1. 延迟 350ms 拉取尾部索引，优先让首帧/续播分片独享 100% 下行带宽；
    //    若播放器提前请求尾部，serve() 会立刻触发 _ensureTailStarted()
    _tailTimer = Timer(const Duration(milliseconds: 350), _ensureTailStarted);

    // 2. 中间续播时优先冲刺续播点，80ms 后再并行预热 chunk 0（片头容器头）；
    //    从头起播时仅先发 chunk 0（由两段式爬坡逐步拉升至 4 路）
    final est = estimatedStartByte;
    if (est != null && est > StreamProxy.chunkSizeBytes * 2 && est < size) {
      final resumeChunk =
          (est ~/ StreamProxy.chunkSizeBytes).clamp(0, _totalChunks - 1);
      _activeCursorChunk = resumeChunk;
      _schedulePrefetch(resumeChunk);
      _headTimer = Timer(const Duration(milliseconds: 80), () {
        if (!disposed) _ensureChunk(0);
      });
    } else {
      _activeCursorChunk = 0;
      _schedulePrefetch(0);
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

  /// 拖拽或跳播提示：立刻终止旧的冗余预取，释放带宽给新目标分片
  void onSeekHint({int? estimatedTargetByte}) {
    if (disposed) return;
    _latestMainReaderId = 0;

    final sz = _fileSize;
    int? targetChunk;
    if (estimatedTargetByte != null &&
        sz != null &&
        sz >= StreamProxy._minParallelFileBytes &&
        estimatedTargetByte >= 0 &&
        estimatedTargetByte < sz) {
      targetChunk = (estimatedTargetByte ~/ StreamProxy.chunkSizeBytes)
          .clamp(0, max(0, _totalChunks - 1));
    }

    final toCancel = <int>[];
    for (final idx in _inFlightChunks) {
      if (idx == 0 || idx == 1) continue; // 始终保留前 2MB 文件头
      if (targetChunk != null &&
          idx >= targetChunk - 1 &&
          idx <= targetChunk + 2) {
        continue;
      }
      toCancel.add(idx);
    }
    for (final idx in toCancel) {
      final slot = _chunks.remove(idx);
      slot?.cancel();
      _inFlightChunks.remove(idx);
    }

    if (targetChunk != null) {
      _activeCursorChunk = targetChunk;
      _schedulePrefetch(targetChunk);
    }
  }

  bool _isSameOrigin(Uri a, Uri b) {
    return a.scheme.toLowerCase() == b.scheme.toLowerCase() &&
        a.host.toLowerCase() == b.host.toLowerCase() &&
        a.port == b.port;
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
      // 跨域 302 跳转网盘/对象存储时剥离源站鉴权头，防止预签名 URL 报 400/401/403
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
    req.headers.set(HttpHeaders.userAgentHeader, 'DongwenPlayer/2.2.4');
    if (range != null) {
      req.headers.set(HttpHeaders.rangeHeader, range);
    }
  }

  /// 统一上游请求入口：支持 302 直链 8 分钟跨分片缓存 + 跨域鉴权头自动剥离 + 失效自动回源重签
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

      // 缓存的网盘直链如果过期（401/403/404/410），立即清缓存回源重新拿新直链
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

  /// 大文件末尾 24MB 索引探针识别（如 18GB 4K MP4 的尾置 moov / MKV Cues）：
  /// 只要当前主播放点远离 EOF（> 48MB），末尾探测绝不篡夺预取游标、绝不淘汰起播分片！
  bool _isTailIndexProbe(int byteStart) {
    final sz = _fileSize;
    if (sz == null || sz <= 64 * 1024 * 1024) return false;
    if (byteStart < sz - 24 * 1024 * 1024) return false;
    final activeByte = _activeCursorChunk * StreamProxy.chunkSizeBytes;
    return activeByte < sz - 48 * 1024 * 1024;
  }

  bool _isChunkProtectedByReaders(int chunkIdx) {
    if (chunkIdx == 0 || chunkIdx == 1) return true; // 始终钉扎前 2MB 容器头
    for (final rc in _readerChunks.values) {
      if (chunkIdx >= rc - 1 && chunkIdx <= rc + 2) {
        return true;
      }
    }
    return false;
  }

  void _evictOutOfWindow(int centerChunk) {
    final minKeep = max(0, centerChunk - StreamProxy.keepBehindChunks);
    final maxKeep = centerChunk + StreamProxy.prefetchAheadChunks + 2;
    final toRemove = <int>[];
    for (final k in _chunks.keys) {
      if (_isChunkProtectedByReaders(k)) continue;
      if (k < minKeep || k > maxKeep) {
        toRemove.add(k);
      }
    }
    for (final k in toRemove) {
      final slot = _chunks.remove(k);
      if (slot != null && !slot.isDone) {
        slot.cancel();
      }
      _inFlightChunks.remove(k);
    }
  }

  /// 两段式首帧优先并发爬坡：
  /// - 阻塞解码的 fromChunk 尚未收到 256KB：仅发 fromChunk（1 路独占全部下行带宽）
  /// - 收到 256KB ~ 768KB：升至 2 路并发（预热 fromChunk + 1）
  /// - 达到 768KB 或完成：全面展开至 4 路并发预读 24MB 滑动窗口
  void _schedulePrefetch(int fromChunk) {
    if (disposed) return;
    final total = _totalChunks;
    if (total <= 0) return;

    _activeCursorChunk = fromChunk;
    _evictOutOfWindow(fromChunk);

    var curSlot = _chunks[fromChunk];
    if (curSlot == null || curSlot.isCancelled || curSlot.error != null) {
      // 紧急阻塞分片立即发起，不受预取并发上限拖延
      curSlot = _startChunkFetch(fromChunk);
    }

    final int allowedWorkers;
    final int scanEnd;
    if (!curSlot.isDone && curSlot.length < 256 * 1024) {
      allowedWorkers = 1;
      scanEnd = fromChunk;
    } else if (!curSlot.isDone && curSlot.length < 768 * 1024) {
      allowedWorkers = 2;
      scanEnd = min(total - 1, fromChunk + 1);
    } else {
      allowedWorkers = StreamProxy.maxConcurrentWorkers;
      scanEnd = min(total - 1, fromChunk + StreamProxy.prefetchAheadChunks - 1);
    }

    for (int idx = fromChunk + 1; idx <= scanEnd; idx++) {
      if (_inFlightChunks.length >= allowedWorkers) break;
      final existing = _chunks[idx];
      if (existing != null && !existing.isCancelled && existing.error == null) {
        continue;
      }
      _startChunkFetch(idx);
    }
  }

  _ChunkSlot _ensureChunk(int idx) {
    final existing = _chunks[idx];
    if (existing != null && !existing.isCancelled && existing.error == null) {
      return existing;
    }
    return _startChunkFetch(idx);
  }

  _ChunkSlot _startChunkFetch(int idx) {
    final size = _fileSize!;
    final start = idx * StreamProxy.chunkSizeBytes;
    final end = min(size - 1, start + StreamProxy.chunkSizeBytes - 1);
    final slot = _ChunkSlot(
      index: idx,
      start: start,
      expectedLength: end - start + 1,
    );
    _chunks[idx] = slot;
    _inFlightChunks.add(idx);
    unawaited(_downloadChunk(slot, start, end));
    return slot;
  }

  Future<void> _downloadChunk(_ChunkSlot slot, int start, int end) async {
    int attempt = 0;
    bool ramp256Notified = false;
    bool ramp768Notified = false;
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

          if (resp.statusCode != 206 && resp.statusCode != 200) {
            unawaited(resp.drain<void>().catchError((_) {}));
            if (attempt >= 3) {
              slot.fail('HTTP ${resp.statusCode}');
              return;
            }
            await Future<void>.delayed(Duration(milliseconds: 220 * attempt));
            continue;
          }

          await for (final data in resp) {
            if (disposed || slot.isCancelled) {
              return;
            }
            onBytes(data.length);
            slot.add(data);
            attempt = 0;

            // 当前阻塞分片跨过 256KB / 768KB 阈值时，平滑拉升后续并发路数
            if (slot.index == _activeCursorChunk) {
              if (!ramp256Notified && slot.length >= 256 * 1024) {
                ramp256Notified = true;
                _schedulePrefetch(_activeCursorChunk);
              }
              if (!ramp768Notified && slot.length >= 768 * 1024) {
                ramp768Notified = true;
                _schedulePrefetch(_activeCursorChunk);
              }
            }

            if (slot.length >= slot.expectedLength) break;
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
      _inFlightChunks.remove(slot.index);
      if (!disposed) {
        _schedulePrefetch(_activeCursorChunk);
      }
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

        // 1. 命中尾部 1MB 索引缓存（MKV Cues / MP4 小 moov）：0ms 直接内存返回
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

        // 2. 分片滑动窗口直供（带尾 moov 保护罩与持续读取提升机制）
        await _serveFromParallelWindow(
          resp,
          start: start,
          end: end,
          fileSize: fileSize,
          hasRange: hasRange,
        );
        return;
      }
    }

    // 3. 小文件或未知大小流回退保活直通
    await _passthrough(req, resp);
  }

  Future<void> _serveFromParallelWindow(
    HttpResponse resp, {
    required int start,
    required int end,
    required int fileSize,
    required bool hasRange,
  }) async {
    final totalLen = end - start + 1;
    final readerId = ++_readerSeq;
    final bool isTailProbe = _isTailIndexProbe(start);
    final bool canBeMain = !isTailProbe && totalLen >= 512 * 1024;
    final bool isHeadProbeDuringMidResume =
        _activeCursorChunk > 2 && start < 2 * 1024 * 1024;
    bool promotedToMain = false;

    if (canBeMain &&
        _latestMainReaderId == 0 &&
        !isHeadProbeDuringMidResume) {
      promotedToMain = true;
      _latestMainReaderId = readerId;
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

        // 尾索引探针（如 18GB MP4 尾置 moov）只按需拉当前分片，绝不移动预取游标、绝不淘汰起播分片！
        if (!isTailProbe && promotedToMain && readerId == _latestMainReaderId) {
          _schedulePrefetch(chunkIdx);
        }

        int slotRetries = 0;
        var slot = _ensureChunk(chunkIdx);

        while (!disposed && !clientClosed) {
          final avail = slot.readAvailable(localOff, wantInChunk);
          if (avail.isNotEmpty) {
            try {
              resp.add(avail);
              sinceFlush += avail.length;
              // 首 64KB 立即刷出喂给解复用器，稳态每 256KB 刷一次降低系统调用开销
              if ((!firstFlushed && sinceFlush >= 64 * 1024) ||
                  sinceFlush >= 256 * 1024) {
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

            // 持续读取提升机制：短头探测（64KB）绝不抢占中段续播游标；
            // 持续读取过阈值后立即升为主连接接管滑动窗口
            if (!promotedToMain && canBeMain) {
              final threshold =
                  isHeadProbeDuringMidResume ? 384 * 1024 : 128 * 1024;
              if (bytesServed >= threshold) {
                promotedToMain = true;
                _latestMainReaderId = readerId;
                _schedulePrefetch(cursor ~/ StreamProxy.chunkSizeBytes);
              }
            }
            break;
          }
          if (slot.isDone) {
            if (slot.isCancelled &&
                slotRetries < 2 &&
                !disposed &&
                !clientClosed) {
              slotRetries++;
              slot = _ensureChunk(chunkIdx);
              continue;
            }
            if (slot.error != null || slot.length <= localOff) {
              clientClosed = true;
            }
            break;
          }
          await slot.waitForMore();
        }
      }
    } finally {
      _readerChunks.remove(readerId);
      try {
        await resp.close();
      } catch (_) {}
    }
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
    _readerChunks.clear();
    for (final slot in _chunks.values) {
      slot.cancel();
    }
    _chunks.clear();
    _inFlightChunks.clear();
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
  }
}
