import '../app_version.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/media_models.dart';
import '../models/server_profile.dart';

enum DownloadStatus {
  queued,
  downloading,
  paused,
  completed,
  failed;

  String get label => switch (this) {
        DownloadStatus.queued => '等待下载',
        DownloadStatus.downloading => '下载中',
        DownloadStatus.paused => '已暂停',
        DownloadStatus.completed => '已缓存',
        DownloadStatus.failed => '下载失败',
      };
}

class DownloadTask {
  DownloadTask({
    required this.id,
    required this.itemId,
    required this.mediaSourceId,
    required this.title,
    this.subtitle = '',
    this.seriesName,
    this.episodeCode = '',
    this.posterUrl,
    this.thumbUrl,
    this.container = 'mkv',
    this.resolutionTag = '',
    this.videoRangeTag = '',
    this.audioTag = '',
    this.runtimeTicks,
    required this.downloadUrl,
    this.fallbackStreamUrl = '',
    this.headers = const {},
    required this.localPath,
    this.totalBytes = 0,
    this.downloadedBytes = 0,
    this.status = DownloadStatus.queued,
    this.errorMessage,
    this.speedBytesPerSec = 0,
    required this.createdAtMs,
    this.completedAtMs,
    this.isDongwenServer = false,
  });

  final String id;
  final String itemId;
  final String mediaSourceId;
  final String title;
  final String subtitle;
  final String? seriesName;
  final String episodeCode;
  final String? posterUrl;
  final String? thumbUrl;
  final String container;
  final String resolutionTag;
  final String videoRangeTag;
  final String audioTag;
  final int? runtimeTicks;
  final String downloadUrl;
  final String fallbackStreamUrl;
  final Map<String, String> headers;
  final String localPath;
  final bool isDongwenServer;

  int totalBytes;
  int downloadedBytes;
  DownloadStatus status;
  String? errorMessage;
  double speedBytesPerSec;
  final int createdAtMs;
  int? completedAtMs;

  double get progress {
    if (status == DownloadStatus.completed) return 1.0;
    if (totalBytes <= 0) return 0.0;
    return (downloadedBytes / totalBytes).clamp(0.0, 1.0);
  }

  bool get isActive =>
      status == DownloadStatus.downloading || status == DownloadStatus.queued;

  String get displaySize {
    if (status == DownloadStatus.completed) {
      final sz = totalBytes > 0 ? totalBytes : downloadedBytes;
      return formatBytes(sz);
    }
    if (totalBytes > 0) {
      return '${formatBytes(downloadedBytes)} / ${formatBytes(totalBytes)}';
    }
    return downloadedBytes > 0 ? formatBytes(downloadedBytes) : '计算中…';
  }

  String get speedLabel {
    if (status != DownloadStatus.downloading || speedBytesPerSec <= 0) {
      return status.label;
    }
    final mb = speedBytesPerSec / (1024 * 1024);
    if (mb >= 1.0) return '${mb.toStringAsFixed(mb >= 10 ? 1 : 2)} MB/s';
    return '${(speedBytesPerSec / 1024).round()} KB/s';
  }

  static String formatBytes(int bytes) {
    if (bytes <= 0) return '0 MB';
    final gb = bytes / (1024 * 1024 * 1024);
    if (gb >= 1.0) return '${gb.toStringAsFixed(gb >= 10 ? 1 : 2)} GB';
    final mb = bytes / (1024 * 1024);
    if (mb >= 1.0) return '${mb.toStringAsFixed(mb >= 100 ? 0 : 1)} MB';
    return '${(bytes / 1024).round()} KB';
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'itemId': itemId,
        'mediaSourceId': mediaSourceId,
        'title': title,
        'subtitle': subtitle,
        'seriesName': seriesName,
        'episodeCode': episodeCode,
        'posterUrl': posterUrl,
        'thumbUrl': thumbUrl,
        'container': container,
        'resolutionTag': resolutionTag,
        'videoRangeTag': videoRangeTag,
        'audioTag': audioTag,
        'runtimeTicks': runtimeTicks,
        'downloadUrl': downloadUrl,
        'fallbackStreamUrl': fallbackStreamUrl,
        'headers': headers,
        'localPath': localPath,
        'totalBytes': totalBytes,
        'downloadedBytes': downloadedBytes,
        'status': status.name,
        'errorMessage': errorMessage,
        'createdAtMs': createdAtMs,
        'completedAtMs': completedAtMs,
        'isDongwenServer': isDongwenServer,
      };

  factory DownloadTask.fromJson(Map<String, dynamic> j) {
    final stName = (j['status'] ?? 'paused').toString();
    final st = DownloadStatus.values.firstWhere(
      (e) => e.name == stName,
      orElse: () => DownloadStatus.paused,
    );
    return DownloadTask(
      id: (j['id'] ?? '').toString(),
      itemId: (j['itemId'] ?? '').toString(),
      mediaSourceId: (j['mediaSourceId'] ?? '').toString(),
      title: (j['title'] ?? '').toString(),
      subtitle: (j['subtitle'] ?? '').toString(),
      seriesName: j['seriesName']?.toString(),
      episodeCode: (j['episodeCode'] ?? '').toString(),
      posterUrl: j['posterUrl']?.toString(),
      thumbUrl: j['thumbUrl']?.toString(),
      container: (j['container'] ?? 'mkv').toString(),
      resolutionTag: (j['resolutionTag'] ?? '').toString(),
      videoRangeTag: (j['videoRangeTag'] ?? '').toString(),
      audioTag: (j['audioTag'] ?? '').toString(),
      runtimeTicks: (j['runtimeTicks'] as num?)?.toInt(),
      downloadUrl: (j['downloadUrl'] ?? '').toString(),
      fallbackStreamUrl: (j['fallbackStreamUrl'] ?? '').toString(),
      headers: j['headers'] is Map
          ? Map<String, String>.from(
              (j['headers'] as Map)
                  .map((k, v) => MapEntry(k.toString(), v.toString())),
            )
          : const {},
      localPath: (j['localPath'] ?? '').toString(),
      totalBytes: (j['totalBytes'] as num?)?.toInt() ?? 0,
      downloadedBytes: (j['downloadedBytes'] as num?)?.toInt() ?? 0,
      status: st,
      errorMessage: j['errorMessage']?.toString(),
      createdAtMs: (j['createdAtMs'] as num?)?.toInt() ??
          DateTime.now().millisecondsSinceEpoch,
      completedAtMs: (j['completedAtMs'] as num?)?.toInt(),
      isDongwenServer: j['isDongwenServer'] == true,
    );
  }
}

/// 冬温原生高速多连接断点续传离线下载管理器：
/// - 严格遵循冬温服务端套餐权限策略（Basic 档仅支持在线观看；Lite / Premium / 管理员与第三方 Emby/Jellyfin/Plex 完整开放离线下载）
/// - v2.2.5 升级为 6 路并发 3 MB 分片滑动顺序落盘（磁盘 `.part` 永远是 100% 连续无空洞前缀，随时暂停/续传零损坏，跨境线路轻松跑满 10–25+ MB/s）
/// - 支持 302 网盘直链一次解析复用到全部并发分片 + 跨域剥离敏感鉴权头
class DownloadService extends ChangeNotifier {
  DownloadService._({Directory? baseDirOverride, bool persist = true})
      : _baseDirOverride = baseDirOverride,
        _persistEnabled = persist;

  @visibleForTesting
  factory DownloadService.forTest({required Directory baseDir}) =>
      DownloadService._(baseDirOverride: baseDir, persist: false);

  static final DownloadService instance = DownloadService._();

  static const String _prefsKey = 'dongwen_downloads_v1';
  static const int maxConcurrentDownloads = 2;
  static const int parallelConnectionsPerFile = 6;
  static const int parallelSegmentBytes = 8 * 1024 * 1024; // 8 MB / 段（打满跨境 TCP BDP）
  static const int minParallelDownloadBytes = 8 * 1024 * 1024; // >= 8 MB 开启 6 路并发
  static const int _maxRedirects = 5;

  static const String basicTierBlockedMessage =
      '当前套餐（Basic 档）仅支持在线观看，升级 Lite / Premium 套餐即可开放离线下载';

  final Directory? _baseDirOverride;
  final bool _persistEnabled;

  bool _initialized = false;
  Directory? _downloadDir;
  final List<DownloadTask> _tasks = [];
  final Map<String, Set<HttpClientRequest>> _activeRequests = {};
  final Set<String> _runningIds = {};
  final Set<String> _pauseRequested = {};
  final Set<String> _cancelRequested = {};
  DateTime _lastPersistAt = DateTime.fromMillisecondsSinceEpoch(0);

  late final HttpClient _client = HttpClient()
    ..connectionTimeout = const Duration(seconds: 20)
    ..idleTimeout = const Duration(seconds: 60)
    ..maxConnectionsPerHost = 16
    ..autoUncompress = false;

  List<DownloadTask> get tasks => List.unmodifiable(_tasks);

  List<DownloadTask> get activeAndPendingTasks => _tasks
      .where((t) => t.status != DownloadStatus.completed)
      .toList(growable: false);

  List<DownloadTask> get completedTasks => _tasks
      .where((t) => t.status == DownloadStatus.completed)
      .toList(growable: false);

  int get activeCount => _tasks.where((t) => t.isActive).length;
  int get completedCount => completedTasks.length;

  int get totalCompletedBytes {
    int sum = 0;
    for (final t in _tasks) {
      if (t.status == DownloadStatus.completed) {
        sum += t.totalBytes > 0 ? t.totalBytes : t.downloadedBytes;
      }
    }
    return sum;
  }

  /// 严格对齐冬温服务端下载策略：
  /// - 第三方 Emby / Jellyfin / Plex：始终开放离线下载
  /// - 冬温官方服务器：Lite / Premium / 管理员开放离线下载；Basic（phoenix）档仅限在线播放
  static bool canDownloadForProfile(ServerProfile? profile) {
    if (profile == null) return false;
    if (profile.type != ServerType.dongwen) return true;
    final dw = profile.dongwen;
    if (dw == null) return true;
    if (dw.isAdmin) return true;
    final tier = (dw.planTier ?? '').toLowerCase().trim();
    if (tier == 'phoenix' || tier == 'basic') return false;
    return true;
  }

  static String buildDownloadUrl({
    required ServerProfile profile,
    required String itemId,
    required MediaSourceInfo source,
  }) {
    if (profile.type == ServerType.plex) {
      return source.streamUrl;
    }
    final base = profile.normalizedUrl;
    final prefix = profile.type == ServerType.jellyfin ? '' : '/emby';
    final query = <String, String>{};
    if (profile.accessToken.isNotEmpty) {
      query['api_key'] = profile.accessToken;
    }
    if (source.id.isNotEmpty) {
      query['MediaSourceId'] = source.id;
    }
    return Uri.parse('$base$prefix/Items/$itemId/Download')
        .replace(queryParameters: query.isEmpty ? null : query)
        .toString();
  }

  Future<void> init() async {
    if (_initialized) return;
    _initialized = true;
    if (kIsWeb) return;

    await _ensureDownloadDir();

    if (!_persistEnabled) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_prefsKey);
      if (raw != null && raw.isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is List) {
          _tasks.clear();
          for (final entry in decoded) {
            if (entry is! Map) continue;
            final task =
                DownloadTask.fromJson(Map<String, dynamic>.from(entry));
            if (task.id.isEmpty || task.localPath.isEmpty) continue;
            if (task.status == DownloadStatus.downloading ||
                task.status == DownloadStatus.queued) {
              task.status = DownloadStatus.paused;
              task.speedBytesPerSec = 0;
              final part = File('${task.localPath}.part');
              if (await part.exists()) {
                task.downloadedBytes = await part.length();
              }
            } else if (task.status == DownloadStatus.completed) {
              final f = File(task.localPath);
              if (!await f.exists()) {
                continue;
              }
              final actualLen = await f.length();
              if (actualLen > 0) {
                task.downloadedBytes = actualLen;
                if (task.totalBytes <= 0) task.totalBytes = actualLen;
              }
            }
            _tasks.add(task);
          }
          notifyListeners();
        }
      }
    } catch (_) {}
  }

  Future<Directory> _ensureDownloadDir() async {
    if (_downloadDir != null) return _downloadDir!;
    if (_baseDirOverride != null) {
      if (!await _baseDirOverride.exists()) {
        await _baseDirOverride.create(recursive: true);
      }
      _downloadDir = _baseDirOverride;
      return _downloadDir!;
    }
    final appDoc = await getApplicationDocumentsDirectory();
    final dir =
        Directory('${appDoc.path}${Platform.pathSeparator}dongwen_downloads');
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    _downloadDir = dir;
    return dir;
  }

  DownloadTask? findById(String id) {
    for (final t in _tasks) {
      if (t.id == id) return t;
    }
    return null;
  }

  DownloadTask? findByItemId(String itemId, {String? mediaSourceId}) {
    if (mediaSourceId != null && mediaSourceId.isNotEmpty) {
      final exact = findById('${itemId}_$mediaSourceId');
      if (exact != null) return exact;
    }
    for (final t in _tasks) {
      if (t.itemId == itemId) return t;
    }
    return null;
  }

  Future<DownloadTask> enqueue({
    required ServerProfile profile,
    required MediaItem item,
    required MediaSourceInfo source,
    String? customDownloadUrl,
  }) async {
    if (kIsWeb) {
      throw Exception('网页端暂不支持离线缓存');
    }
    if (!canDownloadForProfile(profile)) {
      throw Exception(basicTierBlockedMessage);
    }
    await init();

    final srcId = source.id.isNotEmpty ? source.id : 'default';
    final taskId = '${item.id}_$srcId';
    final existing = findById(taskId);
    if (existing != null) {
      if (existing.status == DownloadStatus.completed &&
          await File(existing.localPath).exists()) {
        return existing;
      }
      if (existing.status == DownloadStatus.paused ||
          existing.status == DownloadStatus.failed) {
        resume(existing.id);
      }
      return existing;
    }

    final dir = await _ensureDownloadDir();
    final rawExt = source.container
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9]'), '')
        .trim();
    final ext = rawExt.isEmpty ? 'mkv' : rawExt;
    final safeId = taskId.replaceAll(RegExp(r'[^a-zA-Z0-9_\-]'), '_');
    final localPath = '${dir.path}${Platform.pathSeparator}$safeId.$ext';

    final dlUrl = (customDownloadUrl != null && customDownloadUrl.isNotEmpty)
        ? customDownloadUrl
        : buildDownloadUrl(profile: profile, itemId: item.id, source: source);

    final subtitleParts = <String>[
      if (item.episodeCode.isNotEmpty) item.episodeCode,
      if (item.type == MediaItemType.episode && item.name.isNotEmpty) item.name,
      if (source.resolutionTag.isNotEmpty) source.resolutionTag,
      if (source.videoRangeTag.isNotEmpty) source.videoRangeTag,
    ];

    final task = DownloadTask(
      id: taskId,
      itemId: item.id,
      mediaSourceId: srcId,
      title: item.displayTitle,
      subtitle: subtitleParts.join(' · '),
      seriesName: item.seriesName,
      episodeCode: item.episodeCode,
      posterUrl: item.posterUrl,
      thumbUrl: item.thumbUrl ?? item.backdropUrl ?? item.posterUrl,
      container: ext,
      resolutionTag: source.resolutionTag,
      videoRangeTag: source.videoRangeTag,
      audioTag: source.audioTag,
      runtimeTicks: item.runtimeTicks ?? source.runtimeTicks,
      downloadUrl: dlUrl,
      fallbackStreamUrl: source.streamUrl,
      headers: Map<String, String>.from(source.headers),
      localPath: localPath,
      totalBytes: source.sizeBytes ?? 0,
      downloadedBytes: 0,
      status: DownloadStatus.queued,
      createdAtMs: DateTime.now().millisecondsSinceEpoch,
      isDongwenServer: profile.type == ServerType.dongwen,
    );

    _tasks.insert(0, task);
    await _persist(force: true);
    notifyListeners();
    _pumpQueue();
    return task;
  }

  void _abortActiveRequests(String id) {
    final set = _activeRequests.remove(id);
    if (set == null) return;
    for (final r in List<HttpClientRequest>.from(set)) {
      try {
        r.abort();
      } catch (_) {}
    }
  }

  void _registerRequest(String id, HttpClientRequest req) {
    (_activeRequests[id] ??= <HttpClientRequest>{}).add(req);
  }

  void _unregisterRequest(String id, HttpClientRequest req) {
    _activeRequests[id]?.remove(req);
  }

  void pause(String id) {
    final task = findById(id);
    if (task == null) return;
    if (task.status == DownloadStatus.completed) return;
    _pauseRequested.add(id);
    task.status = DownloadStatus.paused;
    task.speedBytesPerSec = 0;
    _abortActiveRequests(id);
    unawaited(_persist(force: true));
    notifyListeners();
  }

  void resume(String id) {
    final task = findById(id);
    if (task == null) return;
    if (task.status == DownloadStatus.completed ||
        task.status == DownloadStatus.downloading) {
      return;
    }
    _pauseRequested.remove(id);
    _cancelRequested.remove(id);
    task.errorMessage = null;
    task.status = DownloadStatus.queued;
    unawaited(_persist(force: true));
    notifyListeners();
    _pumpQueue();
  }

  Future<void> remove(String id) async {
    final task = findById(id);
    if (task == null) return;
    _cancelRequested.add(id);
    _pauseRequested.remove(id);
    _abortActiveRequests(id);
    _tasks.removeWhere((t) => t.id == id);
    await _persist(force: true);
    notifyListeners();

    try {
      final f = File(task.localPath);
      if (await f.exists()) await f.delete();
    } catch (_) {}
    try {
      final part = File('${task.localPath}.part');
      if (await part.exists()) await part.delete();
    } catch (_) {}
  }

  Future<void> clearCompleted() async {
    final completed = completedTasks;
    for (final t in completed) {
      await remove(t.id);
    }
  }

  MediaItem toOfflineMediaItem(DownloadTask task) {
    final src = MediaSourceInfo(
      id: task.mediaSourceId,
      name: task.title,
      container: task.container,
      streamUrl: task.localPath,
      sizeBytes: task.totalBytes > 0 ? task.totalBytes : task.downloadedBytes,
      runtimeTicks: task.runtimeTicks,
    );
    return MediaItem(
      id: task.itemId,
      name: task.title,
      type: task.episodeCode.isNotEmpty
          ? MediaItemType.episode
          : MediaItemType.movie,
      seriesName: task.seriesName,
      posterUrl: task.posterUrl,
      thumbUrl: task.thumbUrl,
      runtimeTicks: task.runtimeTicks,
      mediaSources: [src],
    );
  }

  void _pumpQueue() {
    while (_runningIds.length < maxConcurrentDownloads) {
      DownloadTask? next;
      for (final t in _tasks) {
        if (t.status == DownloadStatus.queued && !_runningIds.contains(t.id)) {
          next = t;
          break;
        }
      }
      if (next == null) break;
      _runningIds.add(next.id);
      unawaited(_runDownload(next));
    }
  }

  bool _isSameOrigin(Uri a, Uri b) {
    return a.scheme.toLowerCase() == b.scheme.toLowerCase() &&
        a.host.toLowerCase() == b.host.toLowerCase() &&
        a.port == b.port;
  }

  void _applyRequestHeaders(
    HttpClientRequest req, {
    required Uri originUri,
    required Uri targetUri,
    required Map<String, String> headers,
    String? rangeHeader,
  }) {
    final sameOrigin = _isSameOrigin(originUri, targetUri);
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
    if (rangeHeader != null && rangeHeader.isNotEmpty) {
      req.headers.set(HttpHeaders.rangeHeader, rangeHeader);
    }
  }

  Future<({HttpClientRequest req, HttpClientResponse resp, Uri finalUri})>
      _openWithRedirects({
    required String taskId,
    required Uri originUri,
    required Map<String, String> headers,
    String? rangeHeader,
  }) async {
    Uri current = originUri;
    int hops = 0;
    while (true) {
      final req = await _client.getUrl(current);
      req.followRedirects = false;
      _registerRequest(taskId, req);
      _applyRequestHeaders(
        req,
        originUri: originUri,
        targetUri: current,
        headers: headers,
        rangeHeader: rangeHeader,
      );
      final HttpClientResponse resp;
      try {
        resp = await req.close();
      } catch (_) {
        _unregisterRequest(taskId, req);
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
        _unregisterRequest(taskId, req);
        if (loc != null && loc.isNotEmpty) {
          current = current.resolve(loc);
          hops++;
          continue;
        }
      }
      return (req: req, resp: resp, finalUri: current);
    }
  }

  int? _parseTotalFromContentRange(String? cr) {
    if (cr == null) return null;
    final slash = cr.lastIndexOf('/');
    if (slash <= 0) return null;
    final parsed = int.tryParse(cr.substring(slash + 1).trim());
    return (parsed != null && parsed > 0) ? parsed : null;
  }

  bool _isStopped(String taskId) =>
      _pauseRequested.contains(taskId) || _cancelRequested.contains(taskId);

  Future<void> _runDownload(DownloadTask task) async {
    task.status = DownloadStatus.downloading;
    task.errorMessage = null;
    task.speedBytesPerSec = 0;
    notifyListeners();

    try {
      final partFile = File('${task.localPath}.part');
      if (!await partFile.parent.exists()) {
        await partFile.parent.create(recursive: true);
      }

      String currentUrl = task.downloadUrl;
      bool triedFallback = false;

      // 1. 轻量 1 字节 Range 探测：1 次 RTT 同时校验 403 权限、解析 302 网盘直链、获取精准总大小与 206 支持
      Uri? resolvedUri;
      Uri originUri = Uri.parse(currentUrl);
      bool supportsRange = false;

      while (true) {
        if (_isStopped(task.id)) return;
        originUri = Uri.parse(currentUrl);
        final probe = await _openWithRedirects(
          taskId: task.id,
          originUri: originUri,
          headers: task.headers,
          rangeHeader: 'bytes=0-0',
        );
        final pResp = probe.resp;
        try {
          if (_isStopped(task.id)) {
            unawaited(pResp.drain<void>().catchError((_) {}));
            return;
          }

          // 403 为服务端权威套餐/权限拦截：立即停止，绝不回退 streamUrl
          if (pResp.statusCode == HttpStatus.forbidden) {
            unawaited(pResp.drain<void>().catchError((_) {}));
            task.status = DownloadStatus.failed;
            task.speedBytesPerSec = 0;
            task.errorMessage = task.isDongwenServer
                ? basicTierBlockedMessage
                : '服务器拒绝离线下载（HTTP 403）';
            await _persist(force: true);
            notifyListeners();
            return;
          }

          if ((pResp.statusCode == HttpStatus.notFound ||
                  pResp.statusCode == HttpStatus.methodNotAllowed ||
                  pResp.statusCode == HttpStatus.notImplemented) &&
              !triedFallback &&
              task.fallbackStreamUrl.isNotEmpty &&
              task.fallbackStreamUrl != currentUrl) {
            unawaited(pResp.drain<void>().catchError((_) {}));
            triedFallback = true;
            currentUrl = task.fallbackStreamUrl;
            continue;
          }

          if (pResp.statusCode == HttpStatus.partialContent) {
            supportsRange = true;
            resolvedUri = probe.finalUri;
            final total = _parseTotalFromContentRange(
              pResp.headers.value(HttpHeaders.contentRangeHeader),
            );
            if (total != null && total > 0) {
              task.totalBytes = total;
            }
            unawaited(pResp.drain<void>().catchError((_) {}));
            break;
          }

          // 服务器不支持 206 Range：取消该连接并走单连接顺序下载
          resolvedUri = probe.finalUri;
          if (pResp.contentLength > 0) {
            task.totalBytes = pResp.contentLength;
          }
          unawaited(pResp.drain<void>().catchError((_) {}));
          break;
        } finally {
          _unregisterRequest(task.id, probe.req);
        }
      }

      if (_isStopped(task.id)) return;

      int existingBytes = await partFile.exists() ? await partFile.length() : 0;
      if (task.totalBytes > 0 && existingBytes > task.totalBytes) {
        await partFile.delete();
        existingBytes = 0;
      }
      if (task.totalBytes > 0 && existingBytes == task.totalBytes) {
        await _finalizePartFile(partFile, task);
        return;
      }

      // 2. 大文件（>= 8MB）且支持 Range：开启 6 路 8MB 并发分片滑动顺序落盘，轻松跑满 10–30+ MB/s！
      if (supportsRange &&
          task.totalBytes >= minParallelDownloadBytes &&
          (task.totalBytes - existingBytes) >= parallelSegmentBytes) {
        await _downloadParallelSegmented(
          task: task,
          partFile: partFile,
          originUri: originUri,
          directUri: resolvedUri,
          existingBytes: existingBytes,
        );
        return;
      }

      // 3. 小文件或不支持 Range 的源：单连接断点续传
      await _downloadSingleStream(
        task: task,
        partFile: partFile,
        originUri: originUri,
        directUri: resolvedUri,
        existingBytes: existingBytes,
      );
    } catch (e) {
      if (_isStopped(task.id)) return;
      task.status = DownloadStatus.failed;
      task.speedBytesPerSec = 0;
      task.errorMessage = e.toString().replaceFirst('Exception: ', '');
      await _persist(force: true);
      notifyListeners();
    } finally {
      _abortActiveRequests(task.id);
      _runningIds.remove(task.id);
      _pauseRequested.remove(task.id);
      _cancelRequested.remove(task.id);
      _pumpQueue();
    }
  }

  /// 6 路并发 3 MB 分片下载 + 滑动顺序落盘（磁盘 `.part` 永远是连续完整前缀，暂停即停、续传零损）
  Future<void> _downloadParallelSegmented({
    required DownloadTask task,
    required File partFile,
    required Uri originUri,
    required Uri directUri,
    required int existingBytes,
  }) async {
    final total = task.totalBytes;
    final remaining = total - existingBytes;
    final segCount =
        (remaining + parallelSegmentBytes - 1) ~/ parallelSegmentBytes;

    int nextSegToLaunch = 0;
    int nextSegToFlush = 0;
    final completedBufs = <int, Uint8List>{};
    Object? firstError;

    int liveReceivedBytes = existingBytes;
    int windowBytes = 0;
    var windowStart = DateTime.now();

    void onChunkBytes(int n) {
      liveReceivedBytes += n;
      windowBytes += n;
      task.downloadedBytes = min(total, liveReceivedBytes);
      final now = DateTime.now();
      final elapsedMs = now.difference(windowStart).inMilliseconds;
      if (elapsedMs >= 400) {
        final instant = (windowBytes * 1000.0) / elapsedMs;
        task.speedBytesPerSec = task.speedBytesPerSec <= 0
            ? instant
            : task.speedBytesPerSec * 0.35 + instant * 0.65;
        windowBytes = 0;
        windowStart = now;
        notifyListeners();
        unawaited(_persist(force: false));
      }
    }

    final fileSink = partFile.openWrite(
      mode: existingBytes > 0 ? FileMode.append : FileMode.write,
    );
    Future<void> flushChain = Future<void>.value();
    Completer<void>? flushSlotAvailable;

    Future<void> flushReadySegments() async {
      while (completedBufs.containsKey(nextSegToFlush)) {
        final data = completedBufs.remove(nextSegToFlush)!;
        fileSink.add(data);
        nextSegToFlush++;
      }
      await fileSink.flush();
      if (flushSlotAvailable != null && !flushSlotAvailable!.isCompleted) {
        flushSlotAvailable!.complete();
        flushSlotAvailable = null;
      }
    }

    Uri activeDirectUri = directUri;

    Future<Uint8List> fetchSegment(int segIdx) async {
      final start = existingBytes + segIdx * parallelSegmentBytes;
      final end = min(total - 1, start + parallelSegmentBytes - 1);
      final expectedLen = end - start + 1;

      int attempt = 0;
      final collected = BytesBuilder(copy: false);
      while (attempt < 3 && !_isStopped(task.id) && firstError == null) {
        attempt++;
        final curStart = start + collected.length;
        if (curStart > end) break;
        final target = activeDirectUri;
        HttpClientRequest? req;
        try {
          req = await _client.getUrl(target);
          req.followRedirects = false;
          _registerRequest(task.id, req);
          _applyRequestHeaders(
            req,
            originUri: originUri,
            targetUri: target,
            headers: task.headers,
            rangeHeader: 'bytes=$curStart-$end',
          );
          final resp = await req.close();

          // 若直链过期（401/403/410）或再次 302，回源重新解析直链
          if (resp.statusCode == HttpStatus.unauthorized ||
              resp.statusCode == HttpStatus.forbidden ||
              resp.statusCode == HttpStatus.gone ||
              resp.statusCode == HttpStatus.found ||
              resp.statusCode == HttpStatus.movedPermanently ||
              resp.statusCode == HttpStatus.temporaryRedirect) {
            unawaited(resp.drain<void>().catchError((_) {}));
            if (target == originUri && resp.statusCode == HttpStatus.forbidden) {
              throw Exception(
                task.isDongwenServer
                    ? basicTierBlockedMessage
                    : '服务器拒绝离线下载（HTTP 403）',
              );
            }
            final refreshed = await _openWithRedirects(
              taskId: task.id,
              originUri: originUri,
              headers: task.headers,
              rangeHeader: 'bytes=$curStart-$end',
            );
            activeDirectUri = refreshed.finalUri;
            final rResp = refreshed.resp;
            try {
              if (rResp.statusCode != HttpStatus.partialContent &&
                  rResp.statusCode != HttpStatus.ok) {
                unawaited(rResp.drain<void>().catchError((_) {}));
                throw Exception('分片下载失败（HTTP ${rResp.statusCode}）');
              }
              await for (final chunk in rResp) {
                if (_isStopped(task.id) || firstError != null) return Uint8List(0);
                collected.add(chunk);
                onChunkBytes(chunk.length);
                attempt = 0;
                if ((rResp.statusCode == HttpStatus.ok &&
                        collected.length >= expectedLen) ||
                    collected.length > expectedLen) {
                  break;
                }
              }
            } finally {
              _unregisterRequest(task.id, refreshed.req);
            }
            if (collected.length >= expectedLen) break;
            continue;
          }

          if (resp.statusCode != HttpStatus.partialContent &&
              resp.statusCode != HttpStatus.ok) {
            unawaited(resp.drain<void>().catchError((_) {}));
            if (attempt >= 3) {
              throw Exception('分片下载失败（HTTP ${resp.statusCode}）');
            }
            await Future<void>.delayed(Duration(milliseconds: 250 * attempt));
            continue;
          }

          await for (final chunk in resp) {
            if (_isStopped(task.id) || firstError != null) return Uint8List(0);
            collected.add(chunk);
            onChunkBytes(chunk.length);
            attempt = 0;
            // 正常 206 响应自然读完，保持底层 TCP+TLS Keep-Alive 长连接复用不断连
            if ((resp.statusCode == HttpStatus.ok &&
                    collected.length >= expectedLen) ||
                collected.length > expectedLen) {
              break;
            }
          }
          if (collected.length >= expectedLen) break;
        } catch (e) {
          if (_isStopped(task.id) || firstError != null) return Uint8List(0);
          if (attempt >= 3) rethrow;
          await Future<void>.delayed(Duration(milliseconds: 300 * attempt));
        } finally {
          if (req != null) _unregisterRequest(task.id, req);
        }
      }

      final out = collected.toBytes();
      if (out.length < expectedLen && !_isStopped(task.id) && firstError == null) {
        throw Exception('分片数据不完整，请点击继续断点续传');
      }
      return out.length > expectedLen
          ? Uint8List.sublistView(out, 0, expectedLen)
          : out;
    }

    Future<void> workerLoop() async {
      while (!_isStopped(task.id) && firstError == null) {
        // 限制内存超前缓冲不超过 8 段（~24MB），防止弱 IO 时内存堆积
        while (completedBufs.length >= parallelConnectionsPerFile + 2 &&
            !_isStopped(task.id) &&
            firstError == null) {
          flushSlotAvailable ??= Completer<void>();
          await flushSlotAvailable!.future;
        }
        if (_isStopped(task.id) || firstError != null) break;
        if (nextSegToLaunch >= segCount) break;
        final segIdx = nextSegToLaunch++;
        try {
          final bytes = await fetchSegment(segIdx);
          if (_isStopped(task.id) || firstError != null) break;
          completedBufs[segIdx] = bytes;
          flushChain = flushChain.then((_) => flushReadySegments());
          await flushChain;
        } catch (e) {
          firstError ??= e;
          _abortActiveRequests(task.id);
          break;
        }
      }
    }

    try {
      final workers = List.generate(
        min(parallelConnectionsPerFile, segCount),
        (_) => workerLoop(),
      );
      await Future.wait(workers);
      await flushChain;
      await fileSink.flush();
      await fileSink.close();
    } catch (_) {
      try {
        await fileSink.flush();
        await fileSink.close();
      } catch (_) {}
      rethrow;
    }

    // 暂停/取消时将 downloadedBytes 精确同步回实际已连续落盘字节数
    if (_isStopped(task.id)) {
      if (await partFile.exists()) {
        task.downloadedBytes = await partFile.length();
      }
      return;
    }

    if (firstError != null) {
      if (await partFile.exists()) {
        task.downloadedBytes = await partFile.length();
      }
      throw firstError!;
    }

    await _finalizePartFile(partFile, task);
  }

  Future<void> _downloadSingleStream({
    required DownloadTask task,
    required File partFile,
    required Uri originUri,
    required Uri directUri,
    required int existingBytes,
  }) async {
    final opened = await _openWithRedirects(
      taskId: task.id,
      originUri: originUri,
      headers: task.headers,
      rangeHeader: existingBytes > 0 ? 'bytes=$existingBytes-' : null,
    );
    final resp = opened.resp;
    IOSink? sink;
    try {
      if (resp.statusCode == HttpStatus.forbidden) {
        unawaited(resp.drain<void>().catchError((_) {}));
        task.status = DownloadStatus.failed;
        task.speedBytesPerSec = 0;
        task.errorMessage = task.isDongwenServer
            ? basicTierBlockedMessage
            : '服务器拒绝离线下载（HTTP 403）';
        await _persist(force: true);
        notifyListeners();
        return;
      }

      if (resp.statusCode != HttpStatus.ok &&
          resp.statusCode != HttpStatus.partialContent) {
        unawaited(resp.drain<void>().catchError((_) {}));
        throw Exception('下载失败（HTTP ${resp.statusCode}）');
      }

      FileMode mode;
      if (resp.statusCode == HttpStatus.partialContent && existingBytes > 0) {
        mode = FileMode.append;
        final total = _parseTotalFromContentRange(
          resp.headers.value(HttpHeaders.contentRangeHeader),
        );
        if (total != null && total > 0) {
          task.totalBytes = total;
        } else if (resp.contentLength > 0) {
          task.totalBytes = existingBytes + resp.contentLength;
        }
        task.downloadedBytes = existingBytes;
      } else {
        mode = FileMode.write;
        task.downloadedBytes = 0;
        if (resp.contentLength > 0) {
          task.totalBytes = resp.contentLength;
        }
      }

      final fileSink = partFile.openWrite(mode: mode);
      sink = fileSink;
      int windowBytes = 0;
      var windowStart = DateTime.now();

      await for (final chunk in resp) {
        if (_isStopped(task.id)) {
          await fileSink.flush();
          await fileSink.close();
          sink = null;
          return;
        }
        fileSink.add(chunk);
        task.downloadedBytes += chunk.length;
        windowBytes += chunk.length;

        final now = DateTime.now();
        final elapsedMs = now.difference(windowStart).inMilliseconds;
        if (elapsedMs >= 400) {
          final instant = (windowBytes * 1000.0) / elapsedMs;
          task.speedBytesPerSec = task.speedBytesPerSec <= 0
              ? instant
              : task.speedBytesPerSec * 0.4 + instant * 0.6;
          windowBytes = 0;
          windowStart = now;
          notifyListeners();
          unawaited(_persist(force: false));
        }
      }

      await fileSink.flush();
      await fileSink.close();
      sink = null;

      if (_isStopped(task.id)) return;
      if (task.totalBytes > 0 && task.downloadedBytes < task.totalBytes) {
        throw Exception('网络连接提前中断，点击继续可断点续传');
      }
      await _finalizePartFile(partFile, task);
    } finally {
      _unregisterRequest(task.id, opened.req);
      if (sink != null) {
        try {
          await sink.flush();
          await sink.close();
        } catch (_) {}
      }
    }
  }

  Future<void> _finalizePartFile(File partFile, DownloadTask task) async {
    final finalFile = File(task.localPath);
    if (await finalFile.exists()) {
      await finalFile.delete();
    }
    await partFile.rename(task.localPath);
    final finalLen = await finalFile.length();
    task.downloadedBytes = finalLen;
    if (task.totalBytes <= 0 || finalLen > 0) {
      task.totalBytes = finalLen;
    }
    task.status = DownloadStatus.completed;
    task.speedBytesPerSec = 0;
    task.errorMessage = null;
    task.completedAtMs = DateTime.now().millisecondsSinceEpoch;
    await _persist(force: true);
    notifyListeners();
  }

  Future<void> _persist({required bool force}) async {
    if (!_persistEnabled) return;
    final now = DateTime.now();
    if (!force && now.difference(_lastPersistAt).inMilliseconds < 2000) {
      return;
    }
    _lastPersistAt = now;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        _prefsKey,
        jsonEncode(_tasks.map((t) => t.toJson()).toList()),
      );
    } catch (_) {}
  }
}
