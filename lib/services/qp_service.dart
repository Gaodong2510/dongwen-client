import '../app_version.dart';
import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:dio/io.dart';

import '../models/qp_models.dart';
import 'dongwen_api.dart';

class QpApiException implements Exception {
  QpApiException(this.message, {this.statusCode});

  final String message;
  final int? statusCode;

  @override
  String toString() => message;
}

/// 冬温官方求片 & 管理员搜片下载 API 服务层（完整复用门户 Bearer Token）
///
/// v2.2.5 高可用增强：
/// 1. 德国直连门户自动容错重试：遇空闲 Keep-Alive 死连接（Connection closed / reset / handshake）
///    或瞬态超时 / 502-504 时，立即重置底层 HttpClient 套接字池并指数退避重试（最多 3 次）。
/// 2. 401 无感重签 Token：门户 JWT 过期时自动回调 `onRefreshToken` 静默续签并透明重放请求。
/// 3. 仅在 POST/PUT 带 JSON body 时附带 Content-Type，消除非标准 GET 头。
class DongwenQpApi {
  DongwenQpApi({
    required String portalToken,
    String baseUrl = DongwenPortalApi.defaultPortalUrl,
    this.onRefreshToken,
    Dio? dio,
  })  : _portalToken = portalToken,
        baseUrl = baseUrl.replaceAll(RegExp(r'/+$'), ''),
        _customDio = dio != null,
        _dio = dio ?? _buildDio(baseUrl.replaceAll(RegExp(r'/+$'), ''));

  static Dio _buildDio(String cleanBaseUrl) {
    final d = Dio(
      BaseOptions(
        baseUrl: cleanBaseUrl,
        connectTimeout: const Duration(seconds: 20),
        sendTimeout: const Duration(seconds: 20),
        receiveTimeout: const Duration(seconds: 65),
        headers: const {
          'Accept': 'application/json',
          'User-Agent': AppVersion.userAgent,
        },
      ),
    );
    _attachFreshAdapter(d);
    return d;
  }

  static void _attachFreshAdapter(Dio d) {
    d.httpClientAdapter = IOHttpClientAdapter(
      createHttpClient: () => HttpClient()
        ..connectionTimeout = const Duration(seconds: 20)
        ..idleTimeout = const Duration(seconds: 10)
        ..maxConnectionsPerHost = 6,
    );
  }

  final String baseUrl;
  final Future<String?> Function()? onRefreshToken;
  final bool _customDio;
  final Dio _dio;
  String _portalToken;
  Future<String?>? _refreshInFlight;

  String get portalToken => _portalToken;

  void updateToken(String nextToken) {
    if (nextToken.isNotEmpty) {
      _portalToken = nextToken;
    }
  }

  void _resetStalePool() {
    if (_customDio) return;
    try {
      _dio.httpClientAdapter.close(force: true);
    } catch (_) {}
    _attachFreshAdapter(_dio);
  }

  bool _isTransientSocketError(DioException e) {
    if (e.type == DioExceptionType.connectionError ||
        e.type == DioExceptionType.connectionTimeout ||
        e.type == DioExceptionType.sendTimeout) {
      return true;
    }
    if (e.type == DioExceptionType.unknown && e.response == null) {
      final err = e.error;
      if (err is SocketException ||
          err is HttpException ||
          err is HandshakeException ||
          err is TlsException) {
        return true;
      }
      final msg = '${e.message ?? ''} ${err ?? ''}'.toLowerCase();
      return msg.contains('connection closed') ||
          msg.contains('connection reset') ||
          msg.contains('broken pipe') ||
          msg.contains('handshake') ||
          msg.contains('failed host lookup');
    }
    return false;
  }

  Future<Response<dynamic>> _exec(
    String method,
    String path, {
    Map<String, dynamic>? queryParameters,
    Object? data,
    bool idempotent = true,
  }) async {
    const maxAttempts = 3;
    bool refreshedAuth = false;

    for (int attempt = 1; attempt <= maxAttempts; attempt++) {
      try {
        final headers = <String, dynamic>{
          if (_portalToken.isNotEmpty) 'Authorization': 'Bearer $_portalToken',
          if (data != null) 'Content-Type': 'application/json',
        };
        return await _dio.request<dynamic>(
          path,
          data: data,
          queryParameters: queryParameters,
          options: Options(method: method, headers: headers),
        );
      } on DioException catch (e) {
        final code = e.response?.statusCode;

        // 401：静默重签门户 JWT 并透明重试一次
        if (code == 401 && !refreshedAuth && onRefreshToken != null) {
          refreshedAuth = true;
          final nextToken = await (_refreshInFlight ??=
              onRefreshToken!().whenComplete(() => _refreshInFlight = null));
          if (nextToken != null && nextToken.isNotEmpty) {
            _portalToken = nextToken;
            continue;
          }
        }

        // 空闲死连接 / 瞬态超时 / 502-504：重置底层 HttpClient 套接字池并指数退避重试
        final canRetrySocket = _isTransientSocketError(e);
        final canRetryTimeoutOr5xx = idempotent &&
            (e.type == DioExceptionType.receiveTimeout ||
                code == 502 ||
                code == 503 ||
                code == 504);

        if (attempt < maxAttempts && (canRetrySocket || canRetryTimeoutOr5xx)) {
          if (canRetrySocket) {
            _resetStalePool();
          }
          await Future<void>.delayed(
            Duration(milliseconds: attempt == 1 ? 350 : 950),
          );
          continue;
        }
        rethrow;
      }
    }
    throw StateError('Unreachable');
  }

  Future<Response<dynamic>> _get(
    String path, {
    Map<String, dynamic>? queryParameters,
  }) =>
      _exec('GET', path, queryParameters: queryParameters, idempotent: true);

  Future<Response<dynamic>> _post(
    String path, {
    Object? data,
    bool idempotent = false,
  }) =>
      _exec('POST', path, data: data, idempotent: idempotent);

  Future<Response<dynamic>> _delete(String path) =>
      _exec('DELETE', path, idempotent: true);

  Never _rethrow(DioException e, {String fallback = '请求失败，请稍后重试'}) {
    final code = e.response?.statusCode;
    final body = e.response?.data;
    String? msg;
    if (body is Map) {
      final d = body['detail'] ?? body['message'];
      if (d is String && d.trim().isNotEmpty) {
        msg = d.trim();
      } else if (d is List && d.isNotEmpty) {
        final first = d.first;
        if (first is Map && first['msg'] != null) {
          msg = first['msg'].toString();
        }
      }
    }
    if (msg == null || msg.isEmpty) {
      if (code == 401) {
        msg = '登录凭证已过期，请重新登录冬温账号';
      } else if (code == 403) {
        msg = '当前账号无权执行该操作';
      } else if (code == 502 || code == 503 || code == 504) {
        msg = '影视资料库或求片服务暂时繁忙（HTTP $code），请稍后重试';
      } else if (e.type == DioExceptionType.connectionTimeout ||
          e.type == DioExceptionType.receiveTimeout ||
          e.type == DioExceptionType.sendTimeout) {
        msg = '连接冬温门户超时，请检查网络后点击重试';
      } else if (_isTransientSocketError(e)) {
        msg = '连接冬温门户中断（网络波动），请点击重试';
      } else {
        msg = fallback;
      }
    }
    throw QpApiException(msg, statusCode: code);
  }

  Map<String, dynamic> _asMap(dynamic data) {
    if (data is Map<String, dynamic>) return data;
    if (data is Map) return Map<String, dynamic>.from(data);
    return const {};
  }

  // -------------------- 普通用户求片接口 --------------------

  Future<QpMeInfo> getMe() async {
    try {
      final r = await _get('/api/qp/me');
      return QpMeInfo.fromJson(_asMap(r.data));
    } on DioException catch (e) {
      _rethrow(e, fallback: '获取求片权限失败');
    }
  }

  Future<QpStats> getStats() async {
    try {
      final r = await _get('/api/qp/stats');
      return QpStats.fromJson(_asMap(r.data));
    } on DioException catch (e) {
      _rethrow(e, fallback: '获取求片统计失败');
    }
  }

  Future<QpPagedCards> discover({
    String tab = 'trending',
    int page = 1,
  }) async {
    try {
      final r = await _get(
        '/api/qp/discover',
        queryParameters: {'tab': tab, 'page': page},
      );
      return _parsePagedCards(_asMap(r.data), page);
    } on DioException catch (e) {
      _rethrow(e, fallback: '加载发现榜单失败');
    }
  }

  Future<QpPagedCards> getMaoyan(String board) async {
    try {
      final r = await _get(
        '/api/qp/maoyan',
        queryParameters: {'board': board},
      );
      return _parsePagedCards(_asMap(r.data), 1, defaultSource: 'maoyan');
    } on DioException catch (e) {
      _rethrow(e, fallback: '加载猫眼榜单失败');
    }
  }

  Future<QpPagedCards> getUpdates({
    required String board,
    int page = 1,
  }) async {
    try {
      final r = await _get(
        '/api/qp/updates',
        queryParameters: {'board': board, 'page': page},
      );
      return _parsePagedCards(_asMap(r.data), page);
    } on DioException catch (e) {
      _rethrow(e, fallback: '加载每日更新失败');
    }
  }

  Future<QpPagedCards> searchMedia({
    required String q,
    String type = 'all',
    int page = 1,
    String? source,
  }) async {
    try {
      final params = <String, dynamic>{
        'q': q.trim(),
        'type': type,
        'page': page,
      };
      if (source != null && source.isNotEmpty) params['source'] = source;
      final r = await _get(
        '/api/qp/search',
        queryParameters: params,
      );
      return _parsePagedCards(_asMap(r.data), page);
    } on DioException catch (e) {
      _rethrow(e, fallback: '搜索影视资料失败');
    }
  }

  QpPagedCards _parsePagedCards(
    Map<String, dynamic> data,
    int fallbackPage, {
    String defaultSource = '',
  }) {
    final raw = data['items'] is List ? data['items'] as List : const [];
    final items = raw
        .whereType<Map>()
        .map((m) => QpMediaCard.fromJson(Map<String, dynamic>.from(m), baseUrl))
        .toList();
    return QpPagedCards(
      items: items,
      page: (data['page'] as num?)?.toInt() ?? fallbackPage,
      totalPages: (data['total_pages'] as num?)?.toInt() ?? 1,
      source: (data['source'] ?? defaultSource).toString(),
      fallback: (data['fallback'] ?? '').toString(),
      stale: data['stale'] == true,
    );
  }

  Future<QpMediaCard?> resolveTitle(QpMediaCard card) async {
    try {
      final params = <String, dynamic>{
        'title': card.title,
        'type': card.mediaType,
      };
      if (card.year != null) params['year'] = card.year;
      if (card.source != null && card.source!.isNotEmpty) {
        params['source'] = card.source;
      }
      if (card.originalTitle != null && card.originalTitle!.isNotEmpty) {
        params['original_title'] = card.originalTitle;
      }
      if (card.bangumiId != null) params['bangumi_id'] = card.bangumiId;
      final r = await _get(
        '/api/qp/resolve',
        queryParameters: params,
      );
      final data = _asMap(r.data);
      if (data['ok'] == true &&
          (data['douban_id'] != null || data['tmdb_id'] != null)) {
        return card.copyWith(
          doubanId: data['douban_id']?.toString(),
          tmdbId: (data['tmdb_id'] as num?)?.toInt() ?? card.tmdbId,
          mediaType: data['media_type']?.toString() ?? card.mediaType,
          seasonHint: (data['season_hint'] as num?)?.toInt() ?? card.seasonHint,
        );
      }
      return null;
    } on DioException {
      return null;
    }
  }

  Future<QpMediaDetail> getMediaDetail({
    required String mediaType,
    required int tmdbId,
  }) async {
    try {
      final r = await _get(
        '/api/qp/media/${Uri.encodeComponent(mediaType)}/$tmdbId',
      );
      return QpMediaDetail.fromJson(_asMap(r.data), baseUrl);
    } on DioException catch (e) {
      _rethrow(e, fallback: '读取影视详情失败');
    }
  }

  Future<QpMediaDetail> getDoubanDetail({
    required String doubanId,
    String? mediaType,
  }) async {
    try {
      final r = await _get(
        '/api/qp/douban/${Uri.encodeComponent(doubanId)}',
        queryParameters:
            (mediaType != null && mediaType.isNotEmpty) ? {'type': mediaType} : null,
      );
      return QpMediaDetail.fromJson(_asMap(r.data), baseUrl);
    } on DioException catch (e) {
      _rethrow(e, fallback: '读取豆瓣详情失败');
    }
  }

  Future<bool> submitRequest({
    required String mediaType,
    required int tmdbId,
    String? doubanId,
    int? season,
    String? note,
  }) async {
    try {
      final payload = <String, dynamic>{
        'media_type': mediaType,
        'tmdb_id': tmdbId,
        'douban_id': (doubanId != null && doubanId.isNotEmpty) ? doubanId : null,
        'season': mediaType == 'tv' ? season : null,
        'note': (note != null && note.trim().isNotEmpty) ? note.trim() : null,
      };
      final r = await _post('/api/qp/requests', data: payload);
      final data = _asMap(r.data);
      return data['merged'] == true;
    } on DioException catch (e) {
      _rethrow(e, fallback: '提交求片失败');
    }
  }

  Future<QpPagedRequests> listRequests({
    String scope = 'mine',
    String sort = 'new',
    int page = 1,
  }) async {
    try {
      final r = await _get(
        '/api/qp/requests',
        queryParameters: {'scope': scope, 'sort': sort, 'page': page},
      );
      final data = _asMap(r.data);
      final raw = data['items'] is List ? data['items'] as List : const [];
      return QpPagedRequests(
        items: raw
            .whereType<Map>()
            .map((m) =>
                QpRequestItem.fromJson(Map<String, dynamic>.from(m), baseUrl))
            .toList(),
        total: (data['total'] as num?)?.toInt() ?? 0,
        page: page,
      );
    } on DioException catch (e) {
      _rethrow(e, fallback: '读取求片列表失败');
    }
  }

  Future<void> withdrawVote(int requestId) async {
    try {
      await _delete('/api/qp/requests/$requestId/vote');
    } on DioException catch (e) {
      _rethrow(e, fallback: '撤回求片失败');
    }
  }

  Future<List<QpFollowItem>> listFollow() async {
    try {
      final r = await _get('/api/qp/follow/list');
      final data = _asMap(r.data);
      final raw = data['items'] is List ? data['items'] as List : const [];
      return raw
          .whereType<Map>()
          .map((m) =>
              QpFollowItem.fromJson(Map<String, dynamic>.from(m), baseUrl))
          .toList();
    } on DioException catch (e) {
      _rethrow(e, fallback: '读取追更列表失败');
    }
  }

  // -------------------- 管理员接口（仅 isAdmin == true） --------------------

  Future<bool> adminGetPushLive() async {
    try {
      final r = await _get('/api/qp/admin/settings');
      return _asMap(r.data)['qp_push_live'] == true;
    } on DioException {
      return false;
    }
  }

  Future<QpPagedRequests> adminListRequests({
    String? status,
    String? q,
    String sort = 'hot',
    int page = 1,
  }) async {
    try {
      final params = <String, dynamic>{'sort': sort, 'page': page};
      if (status != null && status.isNotEmpty) params['status'] = status;
      if (q != null && q.trim().isNotEmpty) params['q'] = q.trim();
      final r = await _get(
        '/api/qp/admin/requests',
        queryParameters: params,
      );
      final data = _asMap(r.data);
      final raw = data['items'] is List ? data['items'] as List : const [];
      return QpPagedRequests(
        items: raw
            .whereType<Map>()
            .map((m) =>
                QpRequestItem.fromJson(Map<String, dynamic>.from(m), baseUrl))
            .toList(),
        total: (data['total'] as num?)?.toInt() ?? 0,
        page: page,
      );
    } on DioException catch (e) {
      _rethrow(e, fallback: '读取管理员求片队列失败');
    }
  }

  Future<QpRequestItem?> adminApproveRequest(
    int requestId, {
    bool follow = false,
    String quality = '2160p',
  }) async {
    try {
      final payload =
          follow ? {'follow': true, 'quality': quality} : {'follow': false};
      final r = await _post(
        '/api/qp/admin/requests/$requestId/approve',
        data: payload,
      );
      final item = _asMap(_asMap(r.data)['item']);
      return item.isNotEmpty ? QpRequestItem.fromJson(item, baseUrl) : null;
    } on DioException catch (e) {
      _rethrow(e, fallback: '批准操作失败');
    }
  }

  Future<QpRequestItem?> adminRejectRequest(int requestId, String reason) async {
    try {
      final r = await _post(
        '/api/qp/admin/requests/$requestId/reject',
        data: {'reason': reason.trim()},
      );
      final item = _asMap(_asMap(r.data)['item']);
      return item.isNotEmpty ? QpRequestItem.fromJson(item, baseUrl) : null;
    } on DioException catch (e) {
      _rethrow(e, fallback: '拒绝操作失败');
    }
  }

  Future<QpRequestItem?> adminReopenRequest(int requestId) async {
    try {
      final r = await _post(
        '/api/qp/admin/requests/$requestId/reopen',
        data: const {},
      );
      final item = _asMap(_asMap(r.data)['item']);
      return item.isNotEmpty ? QpRequestItem.fromJson(item, baseUrl) : null;
    } on DioException catch (e) {
      _rethrow(e, fallback: '重新打开失败');
    }
  }

  Future<QpRequestItem?> adminMarkDoneRequest(int requestId) async {
    try {
      final r = await _post(
        '/api/qp/admin/requests/$requestId/mark-done',
        data: const {},
      );
      final item = _asMap(_asMap(r.data)['item']);
      return item.isNotEmpty ? QpRequestItem.fromJson(item, baseUrl) : null;
    } on DioException catch (e) {
      _rethrow(e, fallback: '标记入库失败');
    }
  }

  Future<QpRequestItem?> adminNoteRequest(int requestId, String text) async {
    try {
      final r = await _post(
        '/api/qp/admin/requests/$requestId/note',
        data: {'text': text.trim()},
      );
      final item = _asMap(_asMap(r.data)['item']);
      return item.isNotEmpty ? QpRequestItem.fromJson(item, baseUrl) : null;
    } on DioException catch (e) {
      _rethrow(e, fallback: '保存内部备注失败');
    }
  }

  Future<QpRequestItem?> adminUserMessageRequest(
    int requestId,
    String text,
  ) async {
    try {
      final r = await _post(
        '/api/qp/admin/requests/$requestId/user-message',
        data: {'text': text.trim()},
      );
      final item = _asMap(_asMap(r.data)['item']);
      return item.isNotEmpty ? QpRequestItem.fromJson(item, baseUrl) : null;
    } on DioException catch (e) {
      _rethrow(e, fallback: '发送留言失败');
    }
  }

  Future<List<QpEventItem>> adminGetEvents(int requestId) async {
    try {
      final r = await _get(
        '/api/qp/admin/requests/$requestId/events',
      );
      final data = _asMap(r.data);
      final raw = data['items'] is List ? data['items'] as List : const [];
      return raw
          .whereType<Map>()
          .map((m) => QpEventItem.fromJson(Map<String, dynamic>.from(m)))
          .toList();
    } on DioException {
      return const [];
    }
  }

  Future<QpTorrentSearchResult> adminSearchRequestResources(
    int requestId, {
    String? keyword,
  }) async {
    try {
      final payload = <String, dynamic>{};
      if (keyword != null && keyword.trim().isNotEmpty) {
        payload['keyword'] = keyword.trim();
      }
      final r = await _post(
        '/api/qp/admin/requests/$requestId/resources',
        data: payload,
        idempotent: true,
      );
      return _parseTorrentSearch(_asMap(r.data));
    } on DioException catch (e) {
      _rethrow(e, fallback: '搜索求片资源失败');
    }
  }

  Future<QpPushOutcome> adminPushRequestResource(
    int requestId, {
    required String rid,
  }) async {
    try {
      final r = await _post(
        '/api/qp/admin/requests/$requestId/push',
        data: {'rid': rid},
      );
      return _parsePushOutcome(_asMap(r.data));
    } on DioException catch (e) {
      _rethrow(e, fallback: '推送下载失败');
    }
  }

  Future<QpTorrentSitesPayload> adminGetTorrentSites() async {
    try {
      final r = await _get('/api/qp/admin/torrents/sites');
      final data = _asMap(r.data);
      final raw = data['sites'] is List ? data['sites'] as List : const [];
      return QpTorrentSitesPayload(
        sites: raw
            .whereType<Map>()
            .map((m) => QpTorrentSite.fromJson(Map<String, dynamic>.from(m)))
            .toList(),
        pushLive: data['push_live'] == true,
      );
    } on DioException catch (e) {
      _rethrow(e, fallback: '读取站点列表失败');
    }
  }

  Future<QpTorrentSearchResult> adminDirectSearchTorrents({
    required String keyword,
    String mediaType = 'all',
    int? tmdbId,
    int? year,
    int? season,
    List<String> sites = const [],
  }) async {
    try {
      final payload = <String, dynamic>{
        'keyword': keyword.trim(),
        'media_type': mediaType,
      };
      if (tmdbId != null) payload['tmdb_id'] = tmdbId;
      if (year != null) payload['year'] = year;
      if (mediaType == 'tv' && season != null) payload['season'] = season;
      if (sites.isNotEmpty) payload['sites'] = sites;

      final r = await _post(
        '/api/qp/admin/torrents/search',
        data: payload,
        idempotent: true,
      );
      return _parseTorrentSearch(_asMap(r.data));
    } on DioException catch (e) {
      _rethrow(e, fallback: '搜索 PT 种子失败');
    }
  }

  Future<QpTorrentResolveResult> adminResolveTorrentTarget({
    required String rid,
    required String title,
    String subtitle = '',
    String mediaType = 'all',
    Map<String, dynamic>? parsed,
    int? tmdbId,
    int? season,
  }) async {
    try {
      final r = await _post(
        '/api/qp/admin/torrents/resolve',
        data: {
          'rid': rid,
          'title': title,
          'subtitle': subtitle,
          'media_type': mediaType,
          'parsed': parsed,
          'tmdb_id': tmdbId,
          'season': season,
        },
        idempotent: true,
      );
      return QpTorrentResolveResult.fromJson(_asMap(r.data), baseUrl);
    } on DioException catch (e) {
      _rethrow(e, fallback: '自动匹配整理归属失败');
    }
  }

  Future<QpPushOutcome> adminDirectPushTorrent({
    required String rid,
    required String mediaType,
    int? tmdbId,
    int? season,
    List<int>? episodes,
    bool allowWithoutTmdb = false,
  }) async {
    try {
      final payload = <String, dynamic>{
        'rid': rid,
        'media_type': mediaType,
        'tmdb_id': tmdbId,
        'season': mediaType == 'tv' ? season : null,
        'allow_without_tmdb': allowWithoutTmdb,
      };
      if (mediaType == 'tv' && episodes != null && episodes.isNotEmpty) {
        payload['episodes'] = episodes;
      }
      final r = await _post(
        '/api/qp/admin/torrents/push',
        data: payload,
      );
      return _parsePushOutcome(_asMap(r.data));
    } on DioException catch (e) {
      _rethrow(e, fallback: '推送种子到下载器失败');
    }
  }

  Future<void> adminFollowTv({
    required int tmdbId,
    required int season,
    String quality = '2160p',
    String? doubanId,
  }) async {
    try {
      await _post(
        '/api/qp/admin/follow/tv',
        data: {
          'tmdb_id': tmdbId,
          'season': season,
          'quality': quality,
          'douban_id': doubanId,
        },
      );
    } on DioException catch (e) {
      _rethrow(e, fallback: '开启追更失败');
    }
  }

  Future<QpDownloadsPayload> adminGetDownloads() async {
    try {
      final r = await _get('/api/qp/admin/downloads');
      final data = _asMap(r.data);
      final raw = data['items'] is List ? data['items'] as List : const [];
      return QpDownloadsPayload(
        online: data['online'] != false,
        message: (data['message'] ?? '').toString(),
        items: raw
            .whereType<Map>()
            .map((m) => QpDownloadTask.fromJson(Map<String, dynamic>.from(m)))
            .toList(),
      );
    } on DioException catch (e) {
      _rethrow(e, fallback: '获取下载任务列表失败');
    }
  }

  QpTorrentSearchResult _parseTorrentSearch(Map<String, dynamic> data) {
    final rawRes = data['results'] is List ? data['results'] as List : const [];
    final rawErr = data['errors'] is List ? data['errors'] as List : const [];
    final rawKw = data['keywords'] is List ? data['keywords'] as List : const [];
    return QpTorrentSearchResult(
      results: rawRes
          .whereType<Map>()
          .map((m) => QpTorrentItem.fromJson(Map<String, dynamic>.from(m)))
          .toList(),
      errors: rawErr
          .whereType<Map>()
          .map((m) => QpSiteSearchError.fromJson(Map<String, dynamic>.from(m)))
          .toList(),
      ruleGroup: (data['rule_group'] ?? '').toString(),
      keywords: rawKw.map((e) => e.toString()).toList(),
    );
  }

  QpPushOutcome _parsePushOutcome(Map<String, dynamic> data) {
    final push = _asMap(data['push']);
    final item = _asMap(data['item']);
    return QpPushOutcome(
      dryRun: data['dry_run'] == true,
      alreadyExists: push['already_exists'] == true,
      libraryName: (push['library_name'] ?? '').toString(),
      category: (push['category'] ?? '').toString(),
      updatedRequest:
          item.isNotEmpty ? QpRequestItem.fromJson(item, baseUrl) : null,
    );
  }
}
