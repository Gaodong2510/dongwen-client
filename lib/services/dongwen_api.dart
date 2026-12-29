import '../app_version.dart';
import 'package:dio/dio.dart';
import '../models/server_profile.dart';

class DongwenCaptchaChallenge {
  const DongwenCaptchaChallenge({
    required this.token,
    required this.svgDataUri,
    required this.expiresIn,
  });

  final String token;
  final String svgDataUri;
  final int expiresIn;
}

class DongwenLoginException implements Exception {
  DongwenLoginException(
    this.message, {
    this.captchaRequired = false,
    this.isNetworkError = false,
  });

  final String message;
  final bool captchaRequired;
  final bool isNetworkError;

  @override
  String toString() => message;
}

class DiyZoneItemMeta {
  const DiyZoneItemMeta({
    required this.embyId,
    required this.name,
    required this.type,
    required this.category,
    required this.specLine,
    this.year,
    this.rating,
    this.overview = '',
    this.genres = const [],
    this.dateCreated = '',
    this.episodeCount,
  });

  final String embyId;
  final String name;
  final String type;
  final String category; // webdl | remux | encode
  final String specLine;
  final int? year;
  final double? rating;
  final String overview;
  final List<String> genres;
  final String dateCreated;
  final int? episodeCount;

  factory DiyZoneItemMeta.fromJson(Map<String, dynamic> j) {
    final rawGenres = (j['genres'] as List?) ?? const [];
    return DiyZoneItemMeta(
      embyId: (j['emby_id'] ?? '').toString(),
      name: (j['name'] ?? '').toString(),
      type: (j['type'] ?? 'Movie').toString(),
      category: (j['category'] ?? 'encode').toString(),
      specLine: (j['spec_line'] ?? '').toString(),
      year: (j['year'] as num?)?.toInt(),
      rating: (j['rating'] as num?)?.toDouble(),
      overview: (j['overview'] ?? '').toString(),
      genres: rawGenres.map((e) => e.toString()).where((s) => s.isNotEmpty).toList(),
      dateCreated: (j['date_created'] ?? '').toString(),
      episodeCount: (j['episode_count'] as num?)?.toInt(),
    );
  }
}

class DiyZonePayload {
  const DiyZonePayload({
    required this.libraryId,
    required this.total,
    required this.updatedAt,
    required this.canPlay,
    required this.items,
  });

  final String libraryId;
  final int total;
  final String updatedAt;
  final bool canPlay;
  final List<DiyZoneItemMeta> items;
}

/// 冬温官方门户 API（免填服务器地址，自动拉取用户套餐线路、流量与测速）
class DongwenPortalApi {
  DongwenPortalApi({
    this.baseUrl = defaultPortalUrl,
    Dio? dio,
  }) : _dio = dio ??
            Dio(
              BaseOptions(
                baseUrl: baseUrl,
                connectTimeout: const Duration(seconds: 12),
                receiveTimeout: const Duration(seconds: 18),
                headers: const {
                  'Accept': 'application/json',
                  'User-Agent': AppVersion.userAgent,
                },
              ),
            );

  static const String defaultPortalUrl = 'https://www.dongwen.cc';

  final String baseUrl;
  final Dio _dio;

  Future<DongwenCaptchaChallenge> fetchLoginCaptcha() async {
    final resp = await _dio.get<Map<String, dynamic>>(
      '/api/auth/captcha',
      queryParameters: const {'purpose': 'login'},
    );
    final data = resp.data ?? const {};
    return DongwenCaptchaChallenge(
      token: (data['token'] ?? '').toString(),
      svgDataUri: (data['image'] ?? '').toString(),
      expiresIn: (data['expires_in'] as num?)?.toInt() ?? 300,
    );
  }

  Future<DongwenAccountMeta> login({
    required String username,
    required String password,
    String? captchaToken,
    String? captchaCode,
  }) async {
    try {
      final payload = <String, dynamic>{
        'username': username.trim(),
        'password': password,
      };
      if (captchaToken != null && captchaToken.isNotEmpty) {
        payload['captcha_token'] = captchaToken;
        payload['captcha_code'] = (captchaCode ?? '').trim();
      }
      final resp = await _dio.post<Map<String, dynamic>>(
        '/api/auth/login',
        data: payload,
      );
      final data = resp.data ?? const {};
      final token = (data['access_token'] ?? '').toString();
      final user = (data['user'] is Map)
          ? Map<String, dynamic>.from(data['user'] as Map)
          : <String, dynamic>{};
      if (token.isEmpty) {
        throw DongwenLoginException('登录返回异常，未获取到凭证');
      }
      return _parseAccountMeta(token, user);
    } on DioException catch (e) {
      final captchaRequired =
          e.response?.headers.value('x-captcha-required') == '1';
      final body = e.response?.data;
      final isNet = e.response == null ||
          e.type == DioExceptionType.connectionTimeout ||
          e.type == DioExceptionType.receiveTimeout ||
          e.type == DioExceptionType.sendTimeout ||
          e.type == DioExceptionType.connectionError;
      String detail = '连接冬温服务器超时，请检查网络或切换 Wi-Fi / 代理后重试';
      if (body is Map && body['detail'] != null) {
        detail = body['detail'].toString();
      } else if (e.response?.statusCode == 401) {
        detail = '用户名或密码错误';
      } else if (e.response?.statusCode == 403) {
        detail = '账号已被禁用或套餐已到期';
      } else if (e.response?.statusCode != null) {
        detail = '冬温服务暂时繁忙（HTTP ${e.response!.statusCode}），请稍后重试';
      }
      throw DongwenLoginException(
        detail,
        captchaRequired: captchaRequired,
        isNetworkError: isNet,
      );
    }
  }

  Future<DongwenAccountMeta> refreshMe(String portalToken) async {
    final resp = await _dio.get<Map<String, dynamic>>(
      '/api/auth/me',
      options: Options(
        headers: {'Authorization': 'Bearer $portalToken'},
      ),
    );
    final user = resp.data ?? const <String, dynamic>{};
    return _parseAccountMeta(portalToken, user);
  }

  Future<TrafficSummary?> fetchTraffic(String portalToken) async {
    try {
      final resp = await _dio.get<Map<String, dynamic>>(
        '/api/traffic/me',
        options: Options(
          headers: {'Authorization': 'Bearer $portalToken'},
        ),
      );
      final data = resp.data;
      if (data == null) return null;
      final used = _readInt(data, ['used_bytes', 'traffic_used_bytes', 'used']);
      final limit =
          _readInt(data, ['limit_bytes', 'traffic_limit_bytes', 'limit']);
      return TrafficSummary(
        usedBytes: used,
        limitBytes: limit,
        month: (data['month'] ?? '').toString(),
        extraLines: data,
      );
    } catch (_) {
      return null;
    }
  }

  /// 拉取冬温官网 DIY 典藏片库元数据（与网页端 100% 同步分类、规格标签、归档日期与三网优化播放权限）
  Future<DiyZonePayload?> fetchDiyZone(String portalToken) async {
    if (portalToken.trim().isEmpty) return null;
    try {
      final resp = await _dio.get<Map<String, dynamic>>(
        '/api/media/diy',
        options: Options(
          headers: {'Authorization': 'Bearer $portalToken'},
          receiveTimeout: const Duration(seconds: 25),
        ),
      );
      final data = resp.data;
      if (data == null) return null;
      final rawItems = (data['items'] as List?) ?? const [];
      final items = rawItems
          .whereType<Map>()
          .map((e) => DiyZoneItemMeta.fromJson(Map<String, dynamic>.from(e)))
          .where((e) => e.embyId.isNotEmpty)
          .toList();
      return DiyZonePayload(
        libraryId: (data['library_id'] ?? 'diy').toString(),
        total: (data['total'] as num?)?.toInt() ?? items.length,
        updatedAt: (data['updated_at'] ?? '').toString(),
        canPlay: data['can_play'] != false,
        items: items,
      );
    } catch (_) {
      return null;
    }
  }

  /// 对单条冬温线路执行真实延迟测速：
  /// 1 次预热建立 TCP/TLS 复用连接，再连续测 2 次轻量 HEAD 取最小值，避免冷握手虚高
  Future<int?> pingLine(DongwenLine line) async {
    final pingDio = Dio(
      BaseOptions(
        connectTimeout: const Duration(seconds: 5),
        receiveTimeout: const Duration(seconds: 5),
        persistentConnection: true,
        headers: const {'Connection': 'keep-alive'},
      ),
    );
    try {
      final url = '${line.url}/emby/System/Ping';
      final warm = await pingDio.get<String>(
        url,
        options: Options(responseType: ResponseType.plain),
      );
      if (warm.statusCode == null || warm.statusCode! >= 500) {
        return null;
      }
      int? bestMs;
      for (int i = 0; i < 2; i++) {
        final sw = Stopwatch()..start();
        final resp = await pingDio.get<String>(
          url,
          options: Options(responseType: ResponseType.plain),
        );
        sw.stop();
        if (resp.statusCode != null && resp.statusCode! < 500) {
          final ms = sw.elapsedMilliseconds;
          if (bestMs == null || ms < bestMs) bestMs = ms;
        }
      }
      return bestMs;
    } catch (_) {
      return null;
    } finally {
      pingDio.close(force: false);
    }
  }

  DongwenAccountMeta _parseAccountMeta(
    String portalToken,
    Map<String, dynamic> user,
  ) {
    final rawLines = (user['playback_lines'] as List?) ?? const [];
    final lines = rawLines
        .whereType<Map>()
        .map((e) => DongwenLine.fromJson(Map<String, dynamic>.from(e)))
        .where((l) => l.url.isNotEmpty)
        .toList();

    // 若账号有效但后端未下发线路列表，兜底填充德国直连
    final effectiveLines = lines.isNotEmpty
        ? lines
        : const [
            DongwenLine(
              key: 'phoenix',
              name: '德国直连',
              url: 'https://de.dongwen.cc',
              hint: '默认直连线路',
            ),
          ];

    return DongwenAccountMeta(
      portalToken: portalToken,
      username: (user['emby_username'] ?? user['username'] ?? '').toString(),
      displayName: user['display_name']?.toString(),
      planTier: user['plan_tier']?.toString(),
      subscriptionStatus: user['subscription_status']?.toString(),
      daysLeft: (user['days_left'] as num?)?.toInt(),
      isAdmin: user['is_admin'] == true,
      lines: effectiveLines,
      activeLineKey: effectiveLines.first.key,
    );
  }

  int _readInt(Map<String, dynamic> map, List<String> keys) {
    for (final k in keys) {
      final v = map[k];
      if (v is num) return v.toInt();
      if (v is String) {
        final parsed = int.tryParse(v);
        if (parsed != null) return parsed;
      }
    }
    return 0;
  }
}
