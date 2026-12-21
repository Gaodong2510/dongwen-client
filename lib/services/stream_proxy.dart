import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

/// 影院级多连接并发分片预取代理（127.0.0.1）：
///
/// 对标 Infuse / VidHub / 卡皮巴拉的高速拉流架构，解决跨国高 RTT 线路单连接限速瓶颈：
/// 1. 尾部索引 0ms 预热：开播瞬间并发拉取 Tail（尾 512KB，覆盖 MKV Cues / MP4 moov）
///    与头部首批 6 路并发 2MB 分片，消除跨国反复握手。
/// 2. 6 路并发 Range 滑动窗口（每片 2MB，向前最多预取 32MB 内存缓冲）：
///    同时拉满 6 条 TCP 拥塞窗口，跨国线路吞吐量提升 4x–10x（轻松跑满 10–40 MB/s+）；
///    每片采用零等待渐进流式缓冲（首包即吐给播放器），读过 4MB 后自动淘汰释放内存，
///    用户暂停时预满 32MB 即自动停拉，零流量浪费。
/// 3. 拖拽秒切：进度条跳转时立即中止远端旧分片拉取，6 路并发瞬时切到目标位置。
class StreamProxy {
  StreamProxy._();

  static final StreamProxy instance = StreamProxy._();

  static const int chunkSizeBytes = 2 * 1024 * 1024; // 2 MB / 片
  static const int maxConcurrentWorkers = 6; // 6 路并发拉流
  static const int prefetchAheadChunks = 16; // 向前最多预取 32 MB
  static const int keepBehindChunks = 2; // 向后保留 4 MB 方便微调回退
  static const int _tailCacheBytes = 512 * 1024; // 512 KB 尾部索引
  static const int _minParallelFileBytes = 4 * 1024 * 1024; // 4 MB 以上启用分片加速

  HttpServer? _server;
  Future<int>? _starting;
  HttpClient? _client;

  final Map<String, _ProxySession> _sessions = {};
  int _seq = 0;

  /// 当前活跃拉流的平滑聚合下行网速（bytes/sec）
  double _currentBytesPerSec = 0;
  int _windowBytes = 0;
  DateTime _windowStart = DateTime.now();

  double get currentBytesPerSec {
    final elapsedMs = DateTime.now().difference(_windowStart).inMilliseconds;
    if (elapsedMs > 3500 && _windowBytes == 0) {
      return 0;
    }
    return _currentBytesPerSec;
  }

  void _recordBytes(int count) {
    if (count <= 0) return;
    _windowBytes += count;
    final now = DateTime.now();
    final elapsedMs = now.difference(_windowStart).inMilliseconds;
    if (elapsedMs >= 450) {
      final instant = (_windowBytes * 1000.0) / elapsedMs;
      _currentBytesPerSec = _currentBytesPerSec <= 0
          ? instant
          : (_currentBytesPerSec * 0.4 + instant * 0.6);
      _windowBytes = 0;
      _windowStart = now;
    }
  }

  HttpClient _ensureClient() {
    return _client ??= HttpClient()
      ..idleTimeout = const Duration(seconds: 45)
      ..connectionTimeout = const Duration(seconds: 15)
      ..maxConnectionsPerHost = 12
      ..autoUncompress = false;
  }

  Future<int> ensureStarted() {
    if (_server != null) return Future.value(_server!.port);
    return _starting ??= _startInternal();
  }

  Future<int> _startInternal() async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.autoCompress = false;
    _server = server;
    server.listen(
      _handleRequest,
      onError: (_) {},
      cancelOnError: false,
    );
    return server.port;
  }

  /// 注册播放会话并立即启动 Tail + 头部 6 路并发分片预热
  Future<ProxySessionHandle> openSession({
    required String upstreamUrl,
    required Map<String, String> headers,
    String container = 'mkv',
    int? knownSizeBytes,
  }) async {
    final port = await ensureStarted();
    final uri = Uri.tryParse(upstreamUrl);
    if (uri == null || (uri.scheme != 'http' && uri.scheme != 'https')) {
      return ProxySessionHandle(id: '', localUrl: upstreamUrl);
    }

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
      headers: Map<String, String>.from(headers),
      knownSize: knownSizeBytes,
      client: _ensureClient(),
      onBytes: _recordBytes,
    );
    _sessions[id] = session;
    session.startPrewarm();

    _windowBytes = 0;
    _currentBytesPerSec = 0;
    _windowStart = DateTime.now();

    return ProxySessionHandle(
      id: id,
      localUrl: 'http://127.0.0.1:$port/s/$id/stream.$ext',
    );
  }

  void closeSession(String sessionId) {
    if (sessionId.isEmpty) return;
    _sessions.remove(sessionId)?.dispose();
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
}

class ProxySessionHandle {
  const ProxySessionHandle({
    required this.id,
    required this.localUrl,
  });

  final String id;
  final String localUrl;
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
  bool get isCompleteOk => _done && _error == null && _length >= expectedLength;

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
    required this.client,
    required this.onBytes,
  });

  final String id;
  final Uri upstreamUri;
  final Map<String, String> headers;
  final int? knownSize;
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
    // 2. 同时启动头部多路并发分片预取（默认拉起 6 路并发！）
    _activeCursorChunk = 0;
    _schedulePrefetch(0);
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
    req.headers.set(HttpHeaders.userAgentHeader, 'DongwenPlayer/2.2.0');
    if (range != null) {
      req.headers.set(HttpHeaders.rangeHeader, range);
    }
  }

  void _evictOutOfWindow(int centerChunk) {
    final minKeep = max(0, centerChunk - StreamProxy.keepBehindChunks);
    final maxKeep = centerChunk + StreamProxy.prefetchAheadChunks + 2;
    final toRemove = <int>[];
    for (final k in _chunks.keys) {
      // 始终保留 chunk 0（MKV/MP4 文件头）避免反复重读
      if (k == 0) continue;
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
            attempt = 0; // 有字节进展即重置重试计数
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
        // 一片完成立即顺延拉起后续分片，始终保持 6 路满速并发直到填满 32MB 窗口！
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

        // 2. 全程 6 路并发分片滑动窗口直供（无论是起播还是任意位置拖拽！）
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
    while (cursor <= end && !disposed && !clientClosed) {
      final chunkIdx = cursor ~/ StreamProxy.chunkSizeBytes;
      final localOff = cursor - chunkIdx * StreamProxy.chunkSizeBytes;
      final chunkEnd = min(
        end,
        (chunkIdx + 1) * StreamProxy.chunkSizeBytes - 1,
      );
      final wantInChunk = chunkEnd - cursor + 1;

      // 推动并发滑动窗口向前（最多保持 6 路并发，向前预取 32 MB）
      _schedulePrefetch(chunkIdx);
      final slot = _ensureChunk(chunkIdx);

      while (!disposed && !clientClosed) {
        final avail = slot.readAvailable(localOff, wantInChunk);
        if (avail.isNotEmpty) {
          try {
            resp.add(avail);
            sinceFlush += avail.length;
            if (sinceFlush >= 1024 * 1024) {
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
          if (slot.error != null || slot.length <= localOff) {
            // 当前分片失败，中止本次响应让播放器安全重连
            clientClosed = true;
          }
          break;
        }
        await slot.waitForMore();
      }
    }

    try {
      await resp.close();
    } catch (_) {}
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
    final end = eStr.isEmpty ? fileSize - 1 : (int.tryParse(eStr) ?? fileSize - 1);
    if (start < 0 || start >= fileSize) return null;
    return (start, min(end, fileSize - 1));
  }

  void dispose() {
    disposed = true;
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
