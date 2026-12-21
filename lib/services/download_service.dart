import 'dart:async';
import 'dart:convert';
import 'dart:io';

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

/// 冬温原生离线缓存与断点续传下载管理器：
/// - 严格遵循冬温服务端套餐权限策略（Basic 档仅支持在线观看；Lite / Premium / 管理员与第三方 Emby/Jellyfin/Plex 完整开放离线下载）
/// - 支持 HTTP Range 断点续传、302 网盘直链跨域剥离敏感鉴权头、最多 2 路并发队列、离线直播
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
  static const int _maxRedirects = 5;

  static const String basicTierBlockedMessage =
      '当前套餐（Basic 档）仅支持在线观看，升级 Lite / Premium 套餐即可开放离线下载';

  final Directory? _baseDirOverride;
  final bool _persistEnabled;

  bool _initialized = false;
  Directory? _downloadDir;
  final List<DownloadTask> _tasks = [];
  final Map<String, HttpClientRequest> _activeRequests = {};
  final Set<String> _runningIds = {};
  final Set<String> _pauseRequested = {};
  final Set<String> _cancelRequested = {};
  DateTime _lastPersistAt = DateTime.fromMillisecondsSinceEpoch(0);

  late final HttpClient _client = HttpClient()
    ..connectionTimeout = const Duration(seconds: 20)
    ..idleTimeout = const Duration(seconds: 45)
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

  /// 生成权威下载地址：Emby / 冬温走 `/emby/Items/{id}/Download`（由服务端同步校验套餐权限），
  /// Jellyfin 走 `/Items/{id}/Download`，Plex 直取 streamUrl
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
    final dir = Directory('${appDoc.path}${Platform.pathSeparator}dongwen_downloads');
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

  /// 加入离线下载队列（若已暂停/失败则自动续传；若已完成直接返回）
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

  void pause(String id) {
    final task = findById(id);
    if (task == null) return;
    if (task.status == DownloadStatus.completed) return;
    _pauseRequested.add(id);
    task.status = DownloadStatus.paused;
    task.speedBytesPerSec = 0;
    try {
      _activeRequests.remove(id)?.abort();
    } catch (_) {}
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
    try {
      _activeRequests.remove(id)?.abort();
    } catch (_) {}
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

  /// 将已完成的离线缓存任务包装为可直接交由 PlayerScreen 本地零代理播放的 MediaItem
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
    int? rangeStart,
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
    req.headers.set(HttpHeaders.userAgentHeader, 'DongwenPlayer/2.2.4');
    if (rangeStart != null && rangeStart > 0) {
      req.headers.set(HttpHeaders.rangeHeader, 'bytes=$rangeStart-');
    }
  }

  Future<({HttpClientRequest req, HttpClientResponse resp})> _openWithRedirects({
    required String taskId,
    required Uri originUri,
    required Map<String, String> headers,
    int? rangeStart,
  }) async {
    Uri current = originUri;
    int hops = 0;
    while (true) {
      final req = await _client.getUrl(current);
      req.followRedirects = false;
      _activeRequests[taskId] = req;
      _applyRequestHeaders(
        req,
        originUri: originUri,
        targetUri: current,
        headers: headers,
        rangeStart: rangeStart,
      );
      final resp = await req.close();
      final code = resp.statusCode;
      if ((code == HttpStatus.movedPermanently ||
              code == HttpStatus.found ||
              code == HttpStatus.seeOther ||
              code == HttpStatus.temporaryRedirect ||
              code == HttpStatus.permanentRedirect) &&
          hops < _maxRedirects) {
        final loc = resp.headers.value(HttpHeaders.locationHeader);
        unawaited(resp.drain<void>().catchError((_) {}));
        if (loc != null && loc.isNotEmpty) {
          current = current.resolve(loc);
          hops++;
          continue;
        }
      }
      return (req: req, resp: resp);
    }
  }

  Future<void> _runDownload(DownloadTask task) async {
    task.status = DownloadStatus.downloading;
    task.errorMessage = null;
    task.speedBytesPerSec = 0;
    notifyListeners();

    IOSink? sink;
    try {
      final partFile = File('${task.localPath}.part');
      if (!await partFile.parent.exists()) {
        await partFile.parent.create(recursive: true);
      }

      String currentUrl = task.downloadUrl;
      bool triedFallback = false;
      bool resetTried = false;

      while (true) {
        if (_pauseRequested.contains(task.id) ||
            _cancelRequested.contains(task.id)) {
          return;
        }

        int existingBytes = await partFile.exists() ? await partFile.length() : 0;
        task.downloadedBytes = existingBytes;

        final originUri = Uri.parse(currentUrl);
        final opened = await _openWithRedirects(
          taskId: task.id,
          originUri: originUri,
          headers: task.headers,
          rangeStart: existingBytes > 0 ? existingBytes : null,
        );
        final resp = opened.resp;

        if (_pauseRequested.contains(task.id) ||
            _cancelRequested.contains(task.id)) {
          unawaited(resp.drain<void>().catchError((_) {}));
          return;
        }

        // 403 为服务端权威套餐/权限拦截：直接提示，绝不绕过回退到流地址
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

        // 404/405/501：部分第三方服务器未实现 /Download，可回退到 streamUrl
        if ((resp.statusCode == HttpStatus.notFound ||
                resp.statusCode == HttpStatus.methodNotAllowed ||
                resp.statusCode == HttpStatus.notImplemented) &&
            !triedFallback &&
            task.fallbackStreamUrl.isNotEmpty &&
            task.fallbackStreamUrl != currentUrl) {
          unawaited(resp.drain<void>().catchError((_) {}));
          triedFallback = true;
          currentUrl = task.fallbackStreamUrl;
          continue;
        }

        // 416 Range 越界：若已完整落盘直接完结，否则清零重下一次
        if (resp.statusCode == HttpStatus.requestedRangeNotSatisfiable) {
          unawaited(resp.drain<void>().catchError((_) {}));
          if (existingBytes > 0 &&
              task.totalBytes > 0 &&
              existingBytes >= task.totalBytes) {
            await _finalizePartFile(partFile, task);
            return;
          }
          if (!resetTried) {
            resetTried = true;
            if (await partFile.exists()) await partFile.delete();
            task.downloadedBytes = 0;
            continue;
          }
          throw Exception('断点续传范围异常（HTTP 416）');
        }

        if (resp.statusCode != HttpStatus.ok &&
            resp.statusCode != HttpStatus.partialContent) {
          unawaited(resp.drain<void>().catchError((_) {}));
          throw Exception('下载失败（HTTP ${resp.statusCode}）');
        }

        FileMode mode;
        if (resp.statusCode == HttpStatus.partialContent && existingBytes > 0) {
          mode = FileMode.append;
          final cr = resp.headers.value(HttpHeaders.contentRangeHeader);
          if (cr != null) {
            final slash = cr.lastIndexOf('/');
            if (slash > 0) {
              final total = int.tryParse(cr.substring(slash + 1).trim());
              if (total != null && total > 0) {
                task.totalBytes = total;
              }
            }
          } else if (resp.contentLength > 0) {
            task.totalBytes = existingBytes + resp.contentLength;
          }
        } else {
          mode = FileMode.write;
          existingBytes = 0;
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
          if (_pauseRequested.contains(task.id) ||
              _cancelRequested.contains(task.id)) {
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

        if (_pauseRequested.contains(task.id) ||
            _cancelRequested.contains(task.id)) {
          return;
        }

        if (task.totalBytes > 0 && task.downloadedBytes < task.totalBytes) {
          throw Exception('网络连接提前中断，点击继续可断点续传');
        }

        await _finalizePartFile(partFile, task);
        return;
      }
    } catch (e) {
      if (sink != null) {
        try {
          await sink.flush();
          await sink.close();
        } catch (_) {}
      }
      if (_pauseRequested.contains(task.id) ||
          _cancelRequested.contains(task.id)) {
        return;
      }
      task.status = DownloadStatus.failed;
      task.speedBytesPerSec = 0;
      task.errorMessage = e.toString().replaceFirst('Exception: ', '');
      await _persist(force: true);
      notifyListeners();
    } finally {
      _activeRequests.remove(task.id);
      _runningIds.remove(task.id);
      _pauseRequested.remove(task.id);
      _cancelRequested.remove(task.id);
      _pumpQueue();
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
