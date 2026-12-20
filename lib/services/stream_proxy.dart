import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

/// 轻量级本地 HTTP Range 并发预热与保活加速代理（127.0.0.1）：
///
/// 解决远程 HTTPS 流媒体在 libmpv 下的两大启动/拖拉瓶颈：
/// 1. MKV（Cues 索引在文件尾）/ MP4（尾部 moov）起播时，原生 FFmpeg/libmpv 必须串行执行
///    「读头部 -> 断连新建 TLS 读尾部索引 -> 断连新建 TLS 回跳首帧」3 次跨国握手；
///    本代理在点击播放瞬间并发拉取 Head（前 3MB，流式边下边喂不等待）+ Tail（尾 512KB），
///    命中内存缓存 0ms 响应，将起播与续播耗时缩短 3x–5x。
/// 2. 维护持久化 HTTP Keep-Alive 连接池，实时统计下行网速供播放器 HUD 展示，
///    并在切换剧集/线路/退出播放器时立即中断上游连接，零额外流量浪费。
class StreamProxy {
  StreamProxy._();

  static final StreamProxy instance = StreamProxy._();

  static const int _headCacheBytes = 3 * 1024 * 1024; // 3 MB
  static const int _tailCacheBytes = 512 * 1024; // 512 KB
  static const int _minPrewarmFileBytes = 6 * 1024 * 1024; // 6 MB

  HttpServer? _server;
  Future<int>? _starting;
  HttpClient? _client;

  final Map<String, _ProxySession> _sessions = {};
  int _seq = 0;

  /// 当前活跃拉流的平滑瞬时网速（bytes/sec），供播放器 HUD 实时展示
  double _currentBytesPerSec = 0;
  int _windowBytes = 0;
  DateTime _windowStart = DateTime.now();

  double get currentBytesPerSec {
    final elapsedMs = DateTime.now().difference(_windowStart).inMilliseconds;
    if (elapsedMs > 4000 && _windowBytes == 0) {
      return 0;
    }
    return _currentBytesPerSec;
  }

  void _recordBytes(int count) {
    if (count <= 0) return;
    _windowBytes += count;
    final now = DateTime.now();
    final elapsedMs = now.difference(_windowStart).inMilliseconds;
    if (elapsedMs >= 500) {
      final instant = (_windowBytes * 1000.0) / elapsedMs;
      _currentBytesPerSec = _currentBytesPerSec <= 0
          ? instant
          : (_currentBytesPerSec * 0.45 + instant * 0.55);
      _windowBytes = 0;
      _windowStart = now;
    }
  }

  HttpClient _ensureClient() {
    return _client ??= HttpClient()
      ..idleTimeout = const Duration(seconds: 45)
      ..connectionTimeout = const Duration(seconds: 15)
      ..maxConnectionsPerHost = 8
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

  /// 注册一个播放会话并立即在后台并发预热 Head + Tail（若已知文件大小）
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

    // 仅保留最近 1 个旧会话，避免切换剧集/版本占用内存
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

/// 零拷贝分块渐进缓冲：支持边下载边读，任意 offset 零等待读取已到达字节
class _ChunkedProgressiveBuffer {
  final List<Uint8List> _chunks = [];
  final List<int> _chunkStarts = [];
  int _length = 0;
  bool _done = false;
  Object? _error;
  final List<Completer<void>> _waiters = [];

  int get length => _length;
  bool get isDone => _done;
  Object? get error => _error;

  void add(List<int> data) {
    if (_done || data.isEmpty) return;
    final bytes = data is Uint8List ? data : Uint8List.fromList(data);
    _chunkStarts.add(_length);
    _chunks.add(bytes);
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

  Future<void> waitForMore() {
    if (_done) return Future.value();
    final c = Completer<void>();
    _waiters.add(c);
    return c.future;
  }

  /// 读取从 [offset] 起最多 [maxBytes] 的已到达字节（返回空列表表示当前未到达）
  Uint8List readAvailable(int offset, int maxBytes) {
    if (offset >= _length || maxBytes <= 0) return Uint8List(0);
    // 二分定位首个覆盖 offset 的分片
    int lo = 0;
    int hi = _chunks.length - 1;
    while (lo < hi) {
      final mid = (lo + hi + 1) >> 1;
      if (_chunkStarts[mid] <= offset) {
        lo = mid;
      } else {
        hi = mid - 1;
      }
    }
    final chunk = _chunks[lo];
    final localStart = offset - _chunkStarts[lo];
    final avail = min(chunk.length - localStart, maxBytes);
    return Uint8List.sublistView(chunk, localStart, localStart + avail);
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

  _ChunkedProgressiveBuffer? _headBuf;
  int _headLimit = 0;

  int _tailStart = -1;
  Completer<Uint8List?>? _tailCompleter;
  Uint8List? _tailBytes;

  final Set<HttpClientRequest> _activeRequests = {};

  void startPrewarm() {
    final size = knownSize;
    if (size == null || size < StreamProxy._minPrewarmFileBytes) {
      return;
    }
    _fileSize = size;
    _headLimit = min(StreamProxy._headCacheBytes, size);
    _headBuf = _ChunkedProgressiveBuffer();
    _tailStart = max(0, size - StreamProxy._tailCacheBytes);
    _tailCompleter = Completer<Uint8List?>();

    // 并发拉取 Head（渐进流式）与 Tail（尾部 MKV Cues / MP4 moov）
    unawaited(_fetchHead(0, _headLimit - 1));
    unawaited(_fetchTail(_tailStart, size - 1));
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
    req.headers.set(HttpHeaders.userAgentHeader, 'Dongwen/1.3.0 libmpv');
    if (range != null) {
      req.headers.set(HttpHeaders.rangeHeader, range);
    }
  }

  Future<void> _fetchHead(int start, int end) async {
    final buf = _headBuf;
    if (buf == null || disposed) return;
    HttpClientRequest? req;
    try {
      req = await client.getUrl(upstreamUri);
      _activeRequests.add(req);
      _applyHeaders(req, range: 'bytes=$start-$end');
      final resp = await req.close();
      _extractMetaFromResponse(resp);
      if (resp.statusCode != 200 && resp.statusCode != 206) {
        buf.fail('HTTP ${resp.statusCode}');
        return;
      }
      await for (final chunk in resp) {
        if (disposed) {
          buf.fail('disposed');
          return;
        }
        onBytes(chunk.length);
        buf.add(chunk);
        if (buf.length >= _headLimit) break;
      }
      buf.complete();
    } catch (e) {
      buf.fail(e);
    } finally {
      if (req != null) _activeRequests.remove(req);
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

    if (fileSize != null && fileSize > 0) {
      final parsed = _parseRange(rangeHeader, fileSize);
      if (parsed != null) {
        final start = parsed.$1;
        final end = parsed.$2;

        // 1. 命中尾部缓存（MKV Cues / MP4 moov）：0ms 直接内存返回！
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

        // 2. 命中头部渐进缓存（起播 Header + 首 GOP）：零等待边下边喂 + 二次读取瞬时命中！
        final headBuf = _headBuf;
        if (headBuf != null && start < _headLimit && headBuf.error == null) {
          final totalLen = end - start + 1;
          resp.statusCode =
              hasRange ? HttpStatus.partialContent : HttpStatus.ok;
          resp.headers.set(HttpHeaders.contentTypeHeader, _contentType);
          resp.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
          if (hasRange) {
            resp.headers.set(
              HttpHeaders.contentRangeHeader,
              'bytes $start-$end/$fileSize',
            );
          }
          resp.headers.contentLength = totalLen;

          int cursor = start;
          final headTargetEnd = min(end + 1, _headLimit);
          bool clientClosed = false;
          unawaited(
            resp.done.then<void>(
              (_) => clientClosed = true,
              onError: (_) => clientClosed = true,
            ),
          );

          while (cursor < headTargetEnd && !disposed && !clientClosed) {
            final avail = headBuf.readAvailable(cursor, headTargetEnd - cursor);
            if (avail.isNotEmpty) {
              try {
                resp.add(avail);
              } catch (_) {
                clientClosed = true;
                break;
              }
              cursor += avail.length;
              continue;
            }
            if (headBuf.isDone) break;
            await headBuf.waitForMore();
          }

          if (clientClosed || disposed) {
            try {
              await resp.close();
            } catch (_) {}
            return;
          }

          if (cursor > end) {
            await resp.close();
            return;
          }

          // 若播放器继续向后读取超过头部 3MB 缓存，无缝衔接上游续传
          await _pipeUpstreamBody(
            resp,
            start: cursor,
            end: end,
            isClosed: () => clientClosed || disposed,
          );
          try {
            await resp.close();
          } catch (_) {}
          return;
        }
      }
    }

    // 3. 常规 Range / 任意进度条跳转直通（复用 Keep-Alive 连接池 + 实时测速）
    await _passthrough(req, resp);
  }

  Future<void> _pipeUpstreamBody(
    HttpResponse resp, {
    required int start,
    required int end,
    required bool Function() isClosed,
  }) async {
    int cursor = start;
    int attempt = 0;
    while (cursor <= end && !isClosed() && attempt < 3) {
      attempt++;
      HttpClientRequest? upReq;
      StreamSubscription<List<int>>? sub;
      bool streamErrored = false;
      try {
        upReq = await client.getUrl(upstreamUri);
        _activeRequests.add(upReq);
        _applyHeaders(upReq, range: 'bytes=$cursor-$end');
        final upResp = await upReq.close();
        if (upResp.statusCode != 200 && upResp.statusCode != 206) {
          return;
        }
        final done = Completer<void>();
        sub = upResp.listen(
          (chunk) {
            if (isClosed()) {
              sub?.cancel();
              if (!done.isCompleted) done.complete();
              return;
            }
            onBytes(chunk.length);
            try {
              resp.add(chunk);
              cursor += chunk.length;
              attempt = 0; // 有进展即清零连续重试次数
            } catch (_) {
              sub?.cancel();
              if (!done.isCompleted) done.complete();
            }
          },
          onError: (_) {
            streamErrored = true;
            if (!done.isCompleted) done.complete();
          },
          onDone: () {
            if (!done.isCompleted) done.complete();
          },
          cancelOnError: true,
        );
        await done.future;
      } catch (_) {
        streamErrored = true;
        await sub?.cancel();
      } finally {
        if (upReq != null) _activeRequests.remove(upReq);
      }
      if (!streamErrored || isClosed()) break;
      await Future<void>.delayed(Duration(milliseconds: 300 * attempt));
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
    final end = eStr.isEmpty ? fileSize - 1 : (int.tryParse(eStr) ?? fileSize - 1);
    if (start < 0 || start >= fileSize) return null;
    return (start, min(end, fileSize - 1));
  }

  void dispose() {
    disposed = true;
    for (final req in List<HttpClientRequest>.from(_activeRequests)) {
      try {
        req.abort();
      } catch (_) {}
    }
    _activeRequests.clear();
    _headBuf?.fail('disposed');
    if (_tailCompleter != null && !_tailCompleter!.isCompleted) {
      _tailCompleter!.complete(null);
    }
    _tailBytes = null;
  }
}
