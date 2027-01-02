import '../app_version.dart';
import 'dart:math';

import 'package:dio/dio.dart';

import '../models/media_models.dart';
import '../models/server_profile.dart';
import 'media_adapter.dart';

/// 通用 Emby / Jellyfin / 冬温 Lumen 服务端适配器
class EmbyJellyfinAdapter implements MediaServerAdapter {
  EmbyJellyfinAdapter({
    required this.profile,
    required this.deviceId,
    this.deviceName = 'Dongwen Player',
    Dio? dio,
  }) : _dio = dio ??
            Dio(
              BaseOptions(
                connectTimeout: const Duration(seconds: 18),
                receiveTimeout: const Duration(seconds: 25),
              ),
            );

  @override
  final ServerProfile profile;
  final String deviceId;
  final String deviceName;
  final Dio _dio;

  bool get _isJellyfin => profile.type == ServerType.jellyfin;

  String get _apiPrefix => _isJellyfin ? '' : '/emby';

  String _url(String path) {
    final base = profile.normalizedUrl;
    final cleanPath = path.startsWith('/') ? path : '/$path';
    if (_apiPrefix.isNotEmpty &&
        !cleanPath.toLowerCase().startsWith('/emby/')) {
      return '$base$_apiPrefix$cleanPath';
    }
    return '$base$cleanPath';
  }

  Map<String, String> _authHeaders({String? overrideToken}) {
    final tok = overrideToken ?? profile.accessToken;
    final authValue =
        'MediaBrowser Client="Dongwen Player", Device="$deviceName", DeviceId="$deviceId", Version="${AppVersion.version}"'
        '${tok.isNotEmpty ? ', Token="$tok"' : ''}';
    return {
      'Accept': 'application/json',
      'X-Emby-Authorization': authValue,
      'Authorization': authValue,
      if (tok.isNotEmpty) 'X-Emby-Token': tok,
    };
  }

  @override
  Map<String, String> get imageHeaders => _authHeaders();

  /// 静态登录方法：适用于冬温各线路、Emby、Jellyfin
  static Future<AuthResult> authenticate({
    required String serverUrl,
    required ServerType serverType,
    required String username,
    required String password,
    required String deviceId,
    String deviceName = 'Dongwen Player',
    Dio? dio,
  }) async {
    final client = dio ??
        Dio(
          BaseOptions(
            connectTimeout: const Duration(seconds: 15),
            receiveTimeout: const Duration(seconds: 20),
          ),
        );
    final base = serverUrl.trim().replaceAll(RegExp(r'/+$'), '');
    final prefix = serverType == ServerType.jellyfin ? '' : '/emby';
    final authHeader =
        'MediaBrowser Client="Dongwen Player", Device="$deviceName", DeviceId="$deviceId", Version="${AppVersion.version}"';

    final endpoints = <String>[
      '$base$prefix/Users/AuthenticateByName',
      if (prefix.isNotEmpty) '$base/Users/AuthenticateByName',
    ];

    DioException? lastErr;
    for (final ep in endpoints) {
      try {
        final resp = await client.post<Map<String, dynamic>>(
          ep,
          data: {'Username': username.trim(), 'Pw': password},
          options: Options(
            headers: {
              'Content-Type': 'application/json',
              'Accept': 'application/json',
              'X-Emby-Authorization': authHeader,
              'Authorization': authHeader,
            },
          ),
        );
        final data = resp.data ?? const {};
        final token = (data['AccessToken'] ?? '').toString();
        final user = (data['User'] is Map)
            ? Map<String, dynamic>.from(data['User'] as Map)
            : <String, dynamic>{};
        final uid = (user['Id'] ?? '').toString();
        if (token.isEmpty || uid.isEmpty) {
          throw Exception('服务端返回了空的登录凭证');
        }
        String serverName = serverType.label;
        try {
          final info = await client.get<Map<String, dynamic>>(
            '$base$prefix/System/Info/Public',
          );
          final sn = info.data?['ServerName']?.toString();
          if (sn != null && sn.trim().isNotEmpty) {
            serverName = sn.trim();
          }
        } catch (_) {}
        return AuthResult(
          accessToken: token,
          userId: uid,
          username: (user['Name'] ?? username).toString(),
          serverName: serverName,
        );
      } on DioException catch (e) {
        lastErr = e;
        if (e.response?.statusCode == 401 || e.response?.statusCode == 403) {
          rethrow;
        }
      }
    }
    throw lastErr ?? Exception('无法连接到媒体服务器');
  }

  // 海报墙/横排列表仅请求轻量核心字段，彻底免除服务端对数百部影片联表序列化 MediaSources/MediaStreams 与长简介的数兆开销
  static const String _kPosterListFields =
      'PrimaryImageAspectRatio,Genres,Path,DateCreated';
  static const String _kHeroStageFields =
      'Overview,PrimaryImageAspectRatio,MediaSources,Genres,Path,Taglines,DateCreated';

  @override
  Future<List<MediaLibrary>> getLibraries() async {
    final resp = await _dio.get<Map<String, dynamic>>(
      _url('/Users/${profile.userId}/Views'),
      options: Options(headers: _authHeaders()),
    );
    final raw = (resp.data?['Items'] as List?) ?? const [];
    return raw.whereType<Map>().map((e) {
      final m = Map<String, dynamic>.from(e);
      final id = (m['Id'] ?? '').toString();
      final imageTags = (m['ImageTags'] is Map)
          ? Map<String, dynamic>.from(m['ImageTags'] as Map)
          : const <String, dynamic>{};
      final primaryTag = imageTags['Primary']?.toString();
      return MediaLibrary(
        id: id,
        name: (m['Name'] ?? '').toString(),
        collectionType: (m['CollectionType'] ?? '').toString(),
        imageUrl: (primaryTag != null && primaryTag.isNotEmpty)
            ? _buildImageUrl(
                id,
                'Primary',
                tag: primaryTag,
                maxWidth: 560,
                quality: 82,
              )
            : null,
      );
    }).toList();
  }

  @override
  Future<List<MediaItem>> getContinueWatching({int limit = 20}) async {
    final resp = await _dio.get<Map<String, dynamic>>(
      _url('/Users/${profile.userId}/Items/Resume'),
      queryParameters: {
        'Limit': limit,
        'Recursive': true,
        'MediaTypes': 'Video',
        'Fields': _kPosterListFields,
        'EnableImageTypes': 'Primary,Backdrop,Thumb,Logo',
      },
      options: Options(headers: _authHeaders()),
    );
    final raw = (resp.data?['Items'] as List?) ?? const [];
    return raw
        .whereType<Map>()
        .map((e) => _parseItem(Map<String, dynamic>.from(e)))
        .toList();
  }

  @override
  Future<List<MediaItem>> getLatestItems({
    String? parentId,
    int limit = 20,
  }) async {
    final isSubLibraryRail = parentId != null && parentId.isNotEmpty;
    final resp = await _dio.get<dynamic>(
      _url('/Users/${profile.userId}/Items/Latest'),
      queryParameters: {
        if (isSubLibraryRail) 'ParentId': parentId,
        'Limit': limit,
        'Fields': isSubLibraryRail ? _kPosterListFields : _kHeroStageFields,
        'EnableImageTypes':
            isSubLibraryRail ? 'Primary,Backdrop,Thumb' : 'Primary,Backdrop,Thumb,Logo',
      },
      options: Options(headers: _authHeaders()),
    );
    final data = resp.data;
    final list = data is List
        ? data
        : (data is Map && data['Items'] is List ? data['Items'] as List : const []);
    return list
        .whereType<Map>()
        .map((e) => _parseItem(Map<String, dynamic>.from(e)))
        .toList();
  }

  @override
  Future<PagedItems> getItems({
    String? parentId,
    int startIndex = 0,
    int limit = 40,
    String sortBy = 'DateCreated',
    String sortOrder = 'Descending',
    String? searchTerm,
    bool? onlyFavorites,
    String? includeItemTypes,
  }) async {
    final effectiveTypes =
        (includeItemTypes != null && includeItemTypes.trim().isNotEmpty)
            ? includeItemTypes.trim()
            : 'Movie,Series';
    final resp = await _dio.get<Map<String, dynamic>>(
      _url('/Users/${profile.userId}/Items'),
      queryParameters: {
        if (parentId != null && parentId.isNotEmpty) 'ParentId': parentId,
        'Recursive': true,
        'IncludeItemTypes': effectiveTypes,
        'StartIndex': startIndex,
        'Limit': limit,
        'SortBy': sortBy,
        'SortOrder': sortOrder,
        if (searchTerm != null && searchTerm.trim().isNotEmpty)
          'SearchTerm': searchTerm.trim(),
        if (onlyFavorites == true) 'Filters': 'IsFavorite',
        'Fields': _kPosterListFields,
        'EnableImageTypes': 'Primary,Backdrop,Thumb',
      },
      options: Options(headers: _authHeaders()),
    );
    final data = resp.data ?? const {};
    final raw = (data['Items'] as List?) ?? const [];
    final total = (data['TotalRecordCount'] as num?)?.toInt() ?? raw.length;
    return PagedItems(
      items: raw
          .whereType<Map>()
          .map((e) => _parseItem(Map<String, dynamic>.from(e)))
          .toList(),
      totalCount: total,
    );
  }

  @override
  Future<MediaItem> getItemDetail(String itemId) async {
    final resp = await _dio.get<Map<String, dynamic>>(
      _url('/Users/${profile.userId}/Items/$itemId'),
      queryParameters: const {
        'Fields':
            'Overview,PrimaryImageAspectRatio,MediaSources,Genres,Path,OriginalTitle,People,Studios,Taglines',
      },
      options: Options(headers: _authHeaders()),
    );
    return _parseItem(resp.data ?? const {});
  }

  @override
  Future<List<MediaItem>> getSimilarItems(
    MediaItem item, {
    int limit = 12,
  }) async {
    try {
      final resp = await _dio.get<Map<String, dynamic>>(
        _url('/Items/${item.id}/Similar'),
        queryParameters: {
          'UserId': profile.userId,
          'Limit': limit + 2,
          'Fields': _kPosterListFields,
          'EnableImageTypes': 'Primary,Backdrop,Thumb',
        },
        options: Options(headers: _authHeaders()),
      );
      final raw = (resp.data?['Items'] as List?) ?? const [];
      final similar = raw
          .whereType<Map>()
          .map((e) => _parseItem(Map<String, dynamic>.from(e)))
          .where((x) => x.id != item.id)
          .take(limit)
          .toList();
      if (similar.isNotEmpty) return similar;
    } catch (_) {}

    // 冬温 Lumen 等轻量服务端 /Similar 暂为空时，自动按同类型（Genres）+ 高评分智能推荐
    final includeType =
        item.type == MediaItemType.series ? 'Series' : 'Movie';
    try {
      final resp = await _dio.get<Map<String, dynamic>>(
        _url('/Users/${profile.userId}/Items'),
        queryParameters: {
          'Recursive': true,
          'IncludeItemTypes': includeType,
          if (item.genres.isNotEmpty) 'Genres': item.genres.take(2).join('|'),
          'Limit': limit + 6,
          'SortBy': 'CommunityRating',
          'SortOrder': 'Descending',
          'Fields': _kPosterListFields,
          'EnableImageTypes': 'Primary,Backdrop,Thumb',
        },
        options: Options(headers: _authHeaders()),
      );
      final raw = (resp.data?['Items'] as List?) ?? const [];
      final byGenre = raw
          .whereType<Map>()
          .map((e) => _parseItem(Map<String, dynamic>.from(e)))
          .where((x) => x.id != item.id)
          .take(limit)
          .toList();
      if (byGenre.isNotEmpty) return byGenre;
    } catch (_) {}

    try {
      final latest = await getLatestItems(limit: limit + 6);
      return latest
          .where((x) => x.id != item.id && x.type == item.type)
          .take(limit)
          .toList();
    } catch (_) {
      return const [];
    }
  }

  @override
  Future<List<MediaItem>> getSeasons(String seriesId) async {
    final resp = await _dio.get<Map<String, dynamic>>(
      _url('/Shows/$seriesId/Seasons'),
      queryParameters: {
        'UserId': profile.userId,
        'Fields': 'Overview',
      },
      options: Options(headers: _authHeaders()),
    );
    final raw = (resp.data?['Items'] as List?) ?? const [];
    return raw
        .whereType<Map>()
        .map((e) => _parseItem(Map<String, dynamic>.from(e)))
        .toList();
  }

  @override
  Future<List<MediaItem>> getEpisodes(
    String seriesId, {
    String? seasonId,
  }) async {
    final resp = await _dio.get<Map<String, dynamic>>(
      _url('/Shows/$seriesId/Episodes'),
      queryParameters: {
        'UserId': profile.userId,
        if (seasonId != null && seasonId.isNotEmpty) 'SeasonId': seasonId,
        'Fields': 'Overview,MediaSources,Path',
      },
      options: Options(headers: _authHeaders()),
    );
    final raw = (resp.data?['Items'] as List?) ?? const [];
    return raw
        .whereType<Map>()
        .map((e) => _parseItem(Map<String, dynamic>.from(e)))
        .toList();
  }

  @override
  Future<PlaybackInfoResult> getPlaybackInfo(
    String itemId, {
    String? mediaSourceId,
  }) async {
    final resp = await _dio.post<Map<String, dynamic>>(
      _url('/Items/$itemId/PlaybackInfo'),
      queryParameters: {
        'UserId': profile.userId,
        if (mediaSourceId != null && mediaSourceId.isNotEmpty)
          'MediaSourceId': mediaSourceId,
        'IsPlayback': true,
        'AutoOpenLiveStream': true,
      },
      data: {
        'DeviceProfile': {
          'Name': 'Dongwen Core 3.0',
          'MaxStreamingBitrate': 200000000,
          'DirectPlayProfiles': [
            {'Type': 'Video'},
            {'Type': 'Audio'},
          ],
          'SubtitleProfiles': [
            {'Format': 'srt', 'Method': 'External'},
            {'Format': 'ass', 'Method': 'External'},
            {'Format': 'ssa', 'Method': 'External'},
            {'Format': 'vtt', 'Method': 'External'},
            {'Format': 'subrip', 'Method': 'External'},
            {'Format': 'pgs', 'Method': 'Embed'},
            {'Format': 'pgssub', 'Method': 'Embed'},
          ],
        },
      },
      options: Options(headers: _authHeaders()),
    );
    final data = resp.data ?? const {};
    final rawSources = (data['MediaSources'] as List?) ?? const [];
    final sessionId = (data['PlaySessionId'] ??
            'dw-${DateTime.now().millisecondsSinceEpoch}-${Random().nextInt(9999)}')
        .toString();

    final sources = rawSources
        .whereType<Map>()
        .map((e) => _parseMediaSource(itemId, Map<String, dynamic>.from(e)))
        .toList();

    return PlaybackInfoResult(
      itemId: itemId,
      sources: sources,
      playSessionId: sessionId,
    );
  }

  @override
  Future<void> reportPlaybackStart({
    required String itemId,
    required String mediaSourceId,
    required String playSessionId,
    required Duration position,
  }) async {
    try {
      await _dio.post<dynamic>(
        _url('/Sessions/Playing'),
        data: {
          'ItemId': itemId,
          'MediaSourceId': mediaSourceId,
          'PlaySessionId': playSessionId,
          'PlayMethod': 'DirectPlay',
          'PositionTicks': position.inMilliseconds * 10000,
          'IsPaused': false,
          'CanSeek': true,
        },
        options: Options(headers: _authHeaders()),
      );
    } catch (_) {}
  }

  @override
  Future<void> reportPlaybackProgress({
    required String itemId,
    required String mediaSourceId,
    required String playSessionId,
    required Duration position,
    required Duration duration,
    required bool isPaused,
  }) async {
    try {
      await _dio.post<dynamic>(
        _url('/Sessions/Playing/Progress'),
        data: {
          'ItemId': itemId,
          'MediaSourceId': mediaSourceId,
          'PlaySessionId': playSessionId,
          'PlayMethod': 'DirectPlay',
          'PositionTicks': position.inMilliseconds * 10000,
          'IsPaused': isPaused,
          'EventName': isPaused ? 'Pause' : 'TimeUpdate',
        },
        options: Options(headers: _authHeaders()),
      );
    } catch (_) {}
  }

  @override
  Future<void> reportPlaybackStopped({
    required String itemId,
    required String mediaSourceId,
    required String playSessionId,
    required Duration position,
    required Duration duration,
  }) async {
    try {
      await _dio.post<dynamic>(
        _url('/Sessions/Playing/Stopped'),
        data: {
          'ItemId': itemId,
          'MediaSourceId': mediaSourceId,
          'PlaySessionId': playSessionId,
          'PositionTicks': position.inMilliseconds * 10000,
        },
        options: Options(headers: _authHeaders()),
      );
    } catch (_) {}
  }

  @override
  Future<bool> setFavorite(String itemId, bool isFavorite) async {
    final url = _url('/Users/${profile.userId}/FavoriteItems/$itemId');
    if (isFavorite) {
      await _dio.post<dynamic>(url, options: Options(headers: _authHeaders()));
    } else {
      await _dio.delete<dynamic>(url, options: Options(headers: _authHeaders()));
    }
    return isFavorite;
  }

  MediaItem _parseItem(Map<String, dynamic> m) {
    final id = (m['Id'] ?? '').toString();
    final rawType = (m['Type'] ?? '').toString().toLowerCase();
    final type = switch (rawType) {
      'movie' => MediaItemType.movie,
      'series' => MediaItemType.series,
      'season' => MediaItemType.season,
      'episode' => MediaItemType.episode,
      'boxset' => MediaItemType.boxSet,
      _ => MediaItemType.unknown,
    };

    final userData = (m['UserData'] is Map)
        ? Map<String, dynamic>.from(m['UserData'] as Map)
        : const <String, dynamic>{};

    final itemRuntimeTicks = (m['RunTimeTicks'] as num?)?.toInt();
    final rawSources = (m['MediaSources'] as List?) ?? const [];
    final sources = rawSources
        .whereType<Map>()
        .map(
          (e) => _parseMediaSource(
            id,
            Map<String, dynamic>.from(e),
            fallbackRuntimeTicks: itemRuntimeTicks,
          ),
        )
        .toList();

    final seriesId = m['SeriesId']?.toString();
    final imageTags = (m['ImageTags'] is Map)
        ? Map<String, dynamic>.from(m['ImageTags'] as Map)
        : const <String, dynamic>{};
    final backdropTags = (m['BackdropImageTags'] as List?) ?? const [];
    final parentBackdropTags =
        (m['ParentBackdropImageTags'] as List?) ?? const [];

    final rawAspect = (m['PrimaryImageAspectRatio'] as num?)?.toDouble();
    final primaryAspectRatio =
        (rawAspect != null && rawAspect.isFinite && rawAspect > 0)
            ? rawAspect
            : null;

    String? posterUrl;
    final seriesPrimaryTag = m['SeriesPrimaryImageTag']?.toString();
    if (imageTags['Primary'] != null) {
      posterUrl = _buildImageUrl(
        id,
        'Primary',
        tag: imageTags['Primary'].toString(),
        maxWidth: 440,
        quality: 82,
      );
    } else if (seriesId != null && seriesId.isNotEmpty) {
      posterUrl = _buildImageUrl(
        seriesId,
        'Primary',
        tag: (seriesPrimaryTag != null && seriesPrimaryTag.isNotEmpty)
            ? seriesPrimaryTag
            : null,
        maxWidth: 440,
        quality: 82,
      );
    }

    String? backdropUrl;
    if (backdropTags.isNotEmpty) {
      backdropUrl = _buildImageUrl(
        id,
        'Backdrop/0',
        tag: backdropTags.first.toString(),
        maxWidth: 1440,
        quality: 84,
      );
    } else if (parentBackdropTags.isNotEmpty &&
        m['ParentBackdropItemId'] != null) {
      backdropUrl = _buildImageUrl(
        m['ParentBackdropItemId'].toString(),
        'Backdrop/0',
        tag: parentBackdropTags.first.toString(),
        maxWidth: 1440,
        quality: 84,
      );
    } else if (seriesId != null && seriesId.isNotEmpty) {
      backdropUrl = _buildImageUrl(
        seriesId,
        'Backdrop/0',
        maxWidth: 1440,
        quality: 84,
      );
    }

    String? logoUrl;
    if (imageTags['Logo'] != null) {
      logoUrl = _buildImageUrl(
        id,
        'Logo',
        tag: imageTags['Logo'].toString(),
        maxWidth: 840,
        quality: 85,
      );
    } else if (m['ParentLogoItemId'] != null &&
        m['ParentLogoImageTag'] != null) {
      logoUrl = _buildImageUrl(
        m['ParentLogoItemId'].toString(),
        'Logo',
        tag: m['ParentLogoImageTag'].toString(),
        maxWidth: 840,
        quality: 85,
      );
    } else if (seriesId != null &&
        seriesId.isNotEmpty &&
        m['SeriesLogoImageTag'] != null) {
      logoUrl = _buildImageUrl(
        seriesId,
        'Logo',
        tag: m['SeriesLogoImageTag'].toString(),
        maxWidth: 840,
        quality: 85,
      );
    }

    final taglines = (m['Taglines'] as List?) ?? const [];
    final tagline = taglines.isNotEmpty ? taglines.first.toString().trim() : '';

    final studios = ((m['Studios'] as List?) ?? const [])
        .whereType<Map>()
        .map((e) => (e['Name'] ?? '').toString())
        .where((s) => s.isNotEmpty)
        .toList();

    final people = ((m['People'] as List?) ?? const [])
        .whereType<Map>()
        .take(18)
        .map((e) {
          final pm = Map<String, dynamic>.from(e);
          final pid = (pm['Id'] ?? '').toString();
          final ptag = pm['PrimaryImageTag']?.toString();
          return MediaPerson(
            id: pid,
            name: (pm['Name'] ?? '').toString(),
            role: (pm['Role'] ?? '').toString(),
            type: (pm['Type'] ?? 'Actor').toString(),
            imageUrl: (pid.isNotEmpty && ptag != null && ptag.isNotEmpty)
                ? _buildImageUrl(
                    pid,
                    'Primary',
                    tag: ptag,
                    maxWidth: 280,
                    quality: 80,
                  )
                : null,
          );
        })
        .where((p) => p.name.isNotEmpty)
        .toList();

    final thumbUrl = imageTags['Thumb'] != null
        ? _buildImageUrl(
            id,
            'Thumb',
            tag: imageTags['Thumb'].toString(),
            maxWidth: 640,
            quality: 82,
          )
        : (type == MediaItemType.episode ? posterUrl : (backdropUrl ?? posterUrl));

    final pathStr = (m['Path'] ?? '').toString();
    final isRemux = pathStr.toUpperCase().contains('REMUX') ||
        pathStr.contains('原盘') ||
        sources.any((s) => s.isRemux);

    String videoTag = '';
    if (sources.isNotEmpty) {
      final res = sources.first.resolutionTag;
      final range = sources.first.videoRangeTag;
      videoTag = [res, range].where((e) => e.isNotEmpty).join(' ');
    }

    return MediaItem(
      id: id,
      name: (m['Name'] ?? '').toString(),
      type: type,
      originalTitle: (m['OriginalTitle'] ?? '').toString(),
      tagline: tagline,
      overview: (m['Overview'] ?? '').toString(),
      year: (m['ProductionYear'] as num?)?.toInt(),
      communityRating: (m['CommunityRating'] as num?)?.toDouble(),
      officialRating: (m['OfficialRating'] ?? '').toString(),
      genres: ((m['Genres'] as List?) ?? const [])
          .map((e) => e.toString())
          .toList(),
      studios: studios,
      people: people,
      posterUrl: posterUrl,
      backdropUrl: backdropUrl,
      logoUrl: logoUrl,
      thumbUrl: thumbUrl,
      primaryAspectRatio: primaryAspectRatio,
      runtimeTicks: (m['RunTimeTicks'] as num?)?.toInt(),
      playbackPositionTicks:
          (userData['PlaybackPositionTicks'] as num?)?.toInt() ?? 0,
      played: userData['Played'] == true,
      isFavorite: userData['IsFavorite'] == true,
      seriesId: seriesId,
      seriesName: m['SeriesName']?.toString(),
      seasonId: m['SeasonId']?.toString(),
      seasonNumber: (m['ParentIndexNumber'] as num?)?.toInt(),
      episodeNumber: (m['IndexNumber'] as num?)?.toInt(),
      mediaSources: sources,
      isRemux: isRemux,
      videoTag: videoTag,
      path: pathStr,
      parentId: (m['ParentId'] ?? '').toString(),
      dateCreated: (m['DateCreated'] ?? '').toString(),
    );
  }

  MediaSourceInfo _parseMediaSource(
    String itemId,
    Map<String, dynamic> s, {
    int? fallbackRuntimeTicks,
  }) {
    final sid = (s['Id'] ?? itemId).toString();
    final container = (s['Container'] ?? 'mkv').toString().split(',').first;
    final directPath = (s['DirectStreamUrl'] ?? '').toString();

    String streamUrl;
    if (directPath.startsWith('http://') || directPath.startsWith('https://')) {
      streamUrl = directPath;
    } else if (directPath.isNotEmpty) {
      streamUrl = '${profile.normalizedUrl}$directPath';
    } else {
      streamUrl =
          '${_url('/Videos/$itemId/stream.$container')}?Static=true&MediaSourceId=${Uri.encodeQueryComponent(sid)}&api_key=${Uri.encodeQueryComponent(profile.accessToken)}&X-Emby-Device-Id=${Uri.encodeQueryComponent(deviceId)}';
    }
    if (!streamUrl.contains('api_key=') && profile.accessToken.isNotEmpty) {
      streamUrl +=
          '${streamUrl.contains('?') ? '&' : '?'}api_key=${Uri.encodeQueryComponent(profile.accessToken)}';
    }

    final videoTracks = <MediaTrack>[];
    final audioTracks = <MediaTrack>[];
    final subtitleTracks = <MediaTrack>[];

    final rawStreams = (s['MediaStreams'] as List?) ?? const [];
    for (final item in rawStreams) {
      if (item is! Map) continue;
      final st = Map<String, dynamic>.from(item);
      final stType = (st['Type'] ?? '').toString().toLowerCase();
      final idx = (st['Index'] as num?)?.toInt() ?? 0;
      String? deliveryUrl = st['DeliveryUrl']?.toString();
      if (deliveryUrl != null &&
          deliveryUrl.isNotEmpty &&
          !deliveryUrl.startsWith('http')) {
        deliveryUrl = '${profile.normalizedUrl}$deliveryUrl';
      }
      final track = MediaTrack(
        index: idx,
        type: stType,
        title: (st['DisplayTitle'] ?? st['Title'] ?? '').toString(),
        language: (st['Language'] ?? '').toString(),
        codec: (st['Codec'] ?? '').toString(),
        isDefault: st['IsDefault'] == true,
        // 仅真实外置字幕文件才标记为外挂；内封 MKV 字幕即使服务端附带 DeliveryMethod=External 也直接走原生内封零延迟解码
        isExternal: st['IsExternal'] == true,
        deliveryUrl: deliveryUrl,
        channels: (st['Channels'] as num?)?.toInt(),
        width: (st['Width'] as num?)?.toInt(),
        height: (st['Height'] as num?)?.toInt(),
        videoRange: (st['VideoRangeType'] ?? st['VideoRange'] ?? '').toString(),
        colorSpace: (st['ColorSpace'] ?? '').toString(),
        colorTransfer: (st['ColorTransfer'] ?? '').toString(),
        colorPrimaries: (st['ColorPrimaries'] ?? '').toString(),
        dvProfile: (st['DvProfile'] as num?)?.toInt(),
        frameRate: stType == 'video'
            ? _parseFrameRate(st['RealFrameRate'] ?? st['AverageFrameRate'])
            : null,
      );
      if (stType == 'video') {
        videoTracks.add(track);
      } else if (stType == 'audio') {
        audioTracks.add(track);
      } else if (stType == 'subtitle') {
        subtitleTracks.add(track);
      }
    }

    return MediaSourceInfo(
      id: sid,
      name: (s['Name'] ?? container.toUpperCase()).toString(),
      container: container,
      streamUrl: streamUrl,
      sizeBytes: (s['Size'] as num?)?.toInt(),
      bitrate: (s['Bitrate'] as num?)?.toInt(),
      runtimeTicks: (s['RunTimeTicks'] as num?)?.toInt() ?? fallbackRuntimeTicks,
      path: (s['Path'] ?? '').toString(),
      videoTracks: videoTracks,
      audioTracks: audioTracks,
      subtitleTracks: subtitleTracks,
      headers: _authHeaders(),
    );
  }

  String _buildImageUrl(
    String itemId,
    String imageType, {
    String? tag,
    int maxWidth = 440,
    int quality = 82,
  }) {
    final params = <String, String>{
      'maxWidth': '$maxWidth',
      'quality': '$quality',
      if (tag != null && tag.isNotEmpty) 'tag': tag,
    };
    final q = params.entries
        .map((e) => '${e.key}=${Uri.encodeQueryComponent(e.value)}')
        .join('&');
    return '${_url('/Items/$itemId/Images/$imageType')}?$q';
  }
}

/// 解析服务端给出的帧率：数字、"23.976"、Plex 的 "24p" / "NTSC" / "PAL" 等；无法识别返回 null
double? _parseFrameRate(dynamic raw) {
  if (raw == null) return null;
  double? v;
  if (raw is num) {
    v = raw.toDouble();
  } else {
    final s = raw.toString().trim().toLowerCase();
    if (s.isEmpty) return null;
    if (s == 'ntsc') return 29.97;
    if (s == 'pal' || s == 'secam') return 25.0;
    final m = RegExp(r'(\d+(?:\.\d+)?)').firstMatch(s);
    if (m == null) return null;
    v = double.tryParse(m.group(1)!);
  }
  if (v == null || !v.isFinite || v < 10 || v > 240) return null;
  return v;
}
