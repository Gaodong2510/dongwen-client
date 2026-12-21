import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

/// 影院级后台 Isolate 多连接并发分片预取代理（127.0.0.1）：
///
/// 1. 独立后台 Isolate 运行：将 6 路并发 HTTPS TLS 解密、分片内存拷贝与本地回环服务器
///    完全隔离出 Flutter UI 主线程，彻底消除 120Hz 画面与三引擎的 GC 抖动卡顿。
/// 2. 多连接安全保护窗口：记录每一个活跃读连接所在分片，绝不互相淘汰/取消正在读的分片，
///    且仅由最新主播放连接驱动预取滑动窗口，根治「从中间续播时头探测连接与跳转连接互杀分片
///    导致一直缓冲黑屏」的顽疾。
/// 3. 智能续播预热：从中间续播时并发预热文件头（chunk 0）+ 尾索引（512KB Cues/moov）
///    + 续播估算字节附近分片，实现秒开与秒切。
class StreamProxy {
  StreamProxy._();

  static final StreamProxy instance = StreamProxy._();

  static const int chunkSizeBytes = 2 * 1024 * 1024; // 2 MB / 片
  static const int maxConcurrentWorkers = 6; // 6 路并发拉流
  static const int prefetchAheadChunks = 16; // 向前最多预取 32 MB
  static const int keepBehindChunks = 2; // 向后保留 4 MB 方便微调回退
  static const int _tailCacheBytes = 512 * 1024; // 512 KB 尾部索引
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

  /// 注册播放会话并立即启动 Tail + 头部（及续播估算位置）多路并发预热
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
      ..maxConnectionsPerHost = 14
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

/// 单块 2MB 渐进缓冲：支持边下载边读，首个 TCP 包到达即零等待喂给播放器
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

  int _tailStart = -1;
  Completer<Uint8List?>? _tailCompleter;
  Uint8List? _tailBytes;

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

    // 1. 立即并发拉取尾部索引（MKV Cues / MP4 moov）
    unawaited(_fetchTail(_tailStart, size - 1));

    // 2. 始终预热 chunk 0（容器头），如果是中间续播则同时预热续播点附近分片！
    _ensureChunk(0);
    final est = estimatedStartByte;
    if (est != null && est > StreamProxy.chunkSizeBytes * 2 && est < size) {
      final resumeChunk =
          (est ~/ StreamProxy.chunkSizeBytes).clamp(0, _totalChunks - 1);
      _activeCursorChunk = resumeChunk;
      _schedulePrefetch(resumeChunk);
    } else {
      _activeCursorChunk = 0;
      _schedulePrefetch(0);
    }
  }

  void _applyHeaders(HttpClientRequest req, {String? range}) {
    headers.forEach((k, v) {
      final lk = k.toLowerCase();
      if (lk == 'host' ||
          lk == 'range' ||
          lk == 'connection' ||
          lk == 'accept-encoding' ||
          lk == 'content-length') {
        return;
      }
      req.headers.set(k, v);
    });
    req.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
    req.headers.set(HttpHeaders.userAgentHeader, 'DongwenPlayer/2.2.3');
    if (range != null) {
      req.headers.set(HttpHeaders.rangeHeader, range);
    }
  }

  bool _isChunkProtectedByReaders(int chunkIdx) {
    if (chunkIdx == 0) return true; // 始终保留文件头 chunk 0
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

  void _schedulePrefetch(int fromChunk) {
    if (disposed) return;
    final total = _totalChunks;
    if (total <= 0) return;

    _activeCursorChunk = fromChunk;
    _evictOutOfWindow(fromChunk);

    final windowEnd = min(
      total - 1,
      fromChunk + StreamProxy.prefetchAheadChunks - 1,
    );

    for (int idx = fromChunk; idx <= windowEnd; idx++) {
      if (_inFlightChunks.length >= StreamProxy.maxConcurrentWorkers) break;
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
    try {
      while (!disposed && !slot.isCancelled && attempt < 3) {
        attempt++;
        final curStart = start + slot.length;
        if (curStart > end) {
          slot.complete();
          return;
        }
        HttpClientRequest? req;
        try {
          req = await client.getUrl(upstreamUri);
          if (disposed || slot.isCancelled) {
            req.abort();
            return;
          }
          slot.activeReq = req;
          _activeRequests.add(req);
          _applyHeaders(req, range: 'bytes=$curStart-$end');
          final resp = await req.close();
          _extractMetaFromResponse(resp);

          if (resp.statusCode != 206 && resp.statusCode != 200) {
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
          if (req != null) _activeRequests.remove(req);
          if (slot.activeReq == req) slot.activeReq = null;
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
    HttpClientRequest? req;
    try {
      req = await client.getUrl(upstreamUri);
      _activeRequests.add(req);
      _applyHeaders(req, range: 'bytes=$start-$end');
      final resp = await req.close();
      _extractMetaFromResponse(resp);
      if (resp.statusCode != 206) {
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
      if (req != null) _activeRequests.remove(req);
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

        // 1. 命中尾部索引缓存（MKV Cues / MP4 moov）：0ms 直接内存返回
        if (_tailStart >= 0 &&
            start >= _tailStart &&
            _tailCompleter != null) {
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

        // 2. 全程 6 路并发分片滑动窗口直供（多连接互不干扰）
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
    // 只有大于 512KB 的连续流请求才提升为主播放读连接（短探测请求不抢占预取游标）
    final isMainStream = totalLen >= 512 * 1024;
    if (isMainStream) {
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
    int sinceFlush = 0;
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

        // 仅最新主读连接（或唯一读连接）推动滑动窗口与淘汰，老连接绝不误杀新 seek 分片！
        if (readerId == _latestMainReaderId || _readerChunks.length <= 1) {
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
              if (sinceFlush >= 256 * 1024) {
                sinceFlush = 0;
                await resp.flush();
              }
            } catch (_) {
              clientClosed = true;
              break;
            }
            cursor += avail.length;
            break;
          }
          if (slot.isDone) {
            if (slot.isCancelled && slotRetries < 2 && !disposed && !clientClosed) {
              // 分片若被意外取消，自动无缝重拉而不中断 HTTP 206 流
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
      upReq = req.method == 'HEAD'
          ? await client.headUrl(upstreamUri)
          : await client.getUrl(upstreamUri);
      _activeRequests.add(upReq);
      _applyHeaders(
        upReq,
        range: req.headers.value(HttpHeaders.rangeHeader),
      );
      final upResp = await upReq.close();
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
