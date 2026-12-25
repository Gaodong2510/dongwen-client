import 'package:dio/dio.dart';

import '../models/media_models.dart';
import '../models/server_profile.dart';
import 'media_adapter.dart';

class PlexPinSession {
  const PlexPinSession({
    required this.id,
    required this.code,
    required this.authUrl,
  });

  final int id;
  final String code;
  final String authUrl;
}

/// Plex Media Server 完整适配器（支持直接 Token 连接、片库浏览、直连播放与进度同步）
class PlexAdapter implements MediaServerAdapter {
  PlexAdapter({
    required this.profile,
    required this.clientId,
    Dio? dio,
  }) : _dio = dio ??
            Dio(
              BaseOptions(
                connectTimeout: const Duration(seconds: 12),
                receiveTimeout: const Duration(seconds: 20),
              ),
            );

  @override
  final ServerProfile profile;
  final String clientId;
  final Dio _dio;

  Map<String, String> get _headers => {
        'Accept': 'application/json',
        'X-Plex-Token': profile.accessToken,
        'X-Plex-Client-Identifier': clientId,
        'X-Plex-Product': 'Dongwen',
        'X-Plex-Version': '1.0.0',
        'X-Plex-Platform': 'Flutter',
      };

  @override
  Map<String, String> get imageHeaders => _headers;

  static Future<AuthResult> verifyToken({
    required String serverUrl,
    required String plexToken,
    required String clientId,
    Dio? dio,
  }) async {
    final client = dio ??
        Dio(
          BaseOptions(
            connectTimeout: const Duration(seconds: 12),
            receiveTimeout: const Duration(seconds: 15),
          ),
        );
    final base = serverUrl.trim().replaceAll(RegExp(r'/+$'), '');
    final resp = await client.get<Map<String, dynamic>>(
      '$base/',
      options: Options(
        headers: {
          'Accept': 'application/json',
          'X-Plex-Token': plexToken.trim(),
          'X-Plex-Client-Identifier': clientId,
          'X-Plex-Product': 'Dongwen',
          'X-Plex-Version': '1.0.0',
        },
      ),
    );
    final mc = (resp.data?['MediaContainer'] is Map)
        ? Map<String, dynamic>.from(resp.data!['MediaContainer'] as Map)
        : const <String, dynamic>{};
    final serverName = (mc['friendlyName'] ?? 'Plex Server').toString();
    final machineId = (mc['machineIdentifier'] ?? 'plex-user').toString();
    final username = (mc['myPlexUsername'] ?? 'Plex').toString();
    return AuthResult(
      accessToken: plexToken.trim(),
      userId: machineId,
      username: username,
      serverName: serverName,
    );
  }

  /// 创建 Plex.tv PIN 登录会话（扫码/网页授权后可轮询换取 authToken）
  static Future<PlexPinSession> createPin(String clientId, {Dio? dio}) async {
    final client = dio ?? Dio();
    final resp = await client.post<Map<String, dynamic>>(
      'https://plex.tv/api/v2/pins',
      queryParameters: const {'strong': 'true'},
      options: Options(
        headers: {
          'Accept': 'application/json',
          'X-Plex-Product': 'Dongwen',
          'X-Plex-Client-Identifier': clientId,
        },
      ),
    );
    final data = resp.data ?? const {};
    final id = (data['id'] as num?)?.toInt() ?? 0;
    final code = (data['code'] ?? '').toString();
    final authUrl =
        'https://app.plex.tv/auth#?clientID=${Uri.encodeQueryComponent(clientId)}&code=${Uri.encodeQueryComponent(code)}&context%5Bdevice%5D%5Bproduct%5D=Dongwen';
    return PlexPinSession(id: id, code: code, authUrl: authUrl);
  }

  static Future<String?> pollPinToken(
    int pinId,
    String clientId, {
    Dio? dio,
  }) async {
    final client = dio ?? Dio();
    final resp = await client.get<Map<String, dynamic>>(
      'https://plex.tv/api/v2/pins/$pinId',
      options: Options(
        headers: {
          'Accept': 'application/json',
          'X-Plex-Product': 'Dongwen',
          'X-Plex-Client-Identifier': clientId,
        },
      ),
    );
    final tok = resp.data?['authToken']?.toString();
    return (tok != null && tok.isNotEmpty) ? tok : null;
  }

  @override
  Future<List<MediaLibrary>> getLibraries() async {
    final resp = await _dio.get<Map<String, dynamic>>(
      '${profile.normalizedUrl}/library/sections',
      options: Options(headers: _headers),
    );
    final mc = _container(resp.data);
    final dirs = (mc['Directory'] as List?) ?? const [];
    return dirs.whereType<Map>().map((e) {
      final m = Map<String, dynamic>.from(e);
      return MediaLibrary(
        id: (m['key'] ?? '').toString(),
        name: (m['title'] ?? '').toString(),
        collectionType: (m['type'] ?? '').toString(),
        imageUrl: _imgUrl(m['composite']?.toString() ?? m['art']?.toString()),
      );
    }).toList();
  }

  @override
  Future<List<MediaItem>> getContinueWatching({int limit = 20}) async {
    final resp = await _dio.get<Map<String, dynamic>>(
      '${profile.normalizedUrl}/library/onDeck',
      queryParameters: {
        'X-Plex-Container-Start': 0,
        'X-Plex-Container-Size': limit,
      },
      options: Options(headers: _headers),
    );
    final list = (_container(resp.data)['Metadata'] as List?) ?? const [];
    return list
        .whereType<Map>()
        .map((e) => _parseMetadata(Map<String, dynamic>.from(e)))
        .toList();
  }

  @override
  Future<List<MediaItem>> getLatestItems({
    String? parentId,
    int limit = 20,
  }) async {
    final path = (parentId != null && parentId.isNotEmpty)
        ? '/library/sections/$parentId/recentlyAdded'
        : '/library/recentlyAdded';
    final resp = await _dio.get<Map<String, dynamic>>(
      '${profile.normalizedUrl}$path',
      queryParameters: {
        'X-Plex-Container-Start': 0,
        'X-Plex-Container-Size': limit,
      },
      options: Options(headers: _headers),
    );
    final list = (_container(resp.data)['Metadata'] as List?) ?? const [];
    return list
        .whereType<Map>()
        .map((e) => _parseMetadata(Map<String, dynamic>.from(e)))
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
    if (searchTerm != null && searchTerm.trim().isNotEmpty) {
      final resp = await _dio.get<Map<String, dynamic>>(
        '${profile.normalizedUrl}/hubs/search',
        queryParameters: {'query': searchTerm.trim(), 'limit': limit},
        options: Options(headers: _headers),
      );
      final hubs = (_container(resp.data)['Hub'] as List?) ?? const [];
      final out = <MediaItem>[];
      for (final h in hubs) {
        if (h is! Map) continue;
        final type = (h['type'] ?? '').toString();
        if (type != 'movie' && type != 'show' && type != 'episode') continue;
        final meta = (h['Metadata'] as List?) ?? const [];
        for (final m in meta) {
          if (m is Map) out.add(_parseMetadata(Map<String, dynamic>.from(m)));
        }
      }
      return PagedItems(items: out, totalCount: out.length);
    }

    String sectionId = parentId ?? '';
    if (sectionId.isEmpty) {
      final libs = await getLibraries();
      if (libs.isEmpty) return const PagedItems(items: [], totalCount: 0);
      sectionId = libs.first.id;
    }
    final plexSort = switch (sortBy) {
      'SortName' => 'titleSort:${sortOrder == 'Ascending' ? 'asc' : 'desc'}',
      'CommunityRating' =>
        'audienceRating:${sortOrder == 'Ascending' ? 'asc' : 'desc'}',
      'PremiereDate' =>
        'originallyAvailableAt:${sortOrder == 'Ascending' ? 'asc' : 'desc'}',
      'DateLastContentAdded' =>
        'updatedAt:${sortOrder == 'Ascending' ? 'asc' : 'desc'}',
      _ => 'addedAt:${sortOrder == 'Ascending' ? 'asc' : 'desc'}',
    };

    final resp = await _dio.get<Map<String, dynamic>>(
      '${profile.normalizedUrl}/library/sections/$sectionId/all',
      queryParameters: {
        'sort': plexSort,
        'X-Plex-Container-Start': startIndex,
        'X-Plex-Container-Size': limit,
      },
      options: Options(headers: _headers),
    );
    final mc = _container(resp.data);
    final list = (mc['Metadata'] as List?) ?? const [];
    final total = (mc['totalSize'] as num?)?.toInt() ?? list.length;
    return PagedItems(
      items: list
          .whereType<Map>()
          .map((e) => _parseMetadata(Map<String, dynamic>.from(e)))
          .toList(),
      totalCount: total,
    );
  }

  @override
  Future<MediaItem> getItemDetail(String itemId) async {
    final resp = await _dio.get<Map<String, dynamic>>(
      '${profile.normalizedUrl}/library/metadata/$itemId',
      options: Options(headers: _headers),
    );
    final list = (_container(resp.data)['Metadata'] as List?) ?? const [];
    if (list.isEmpty || list.first is! Map) {
      throw Exception('未找到 Plex 媒体元数据 #$itemId');
    }
    return _parseMetadata(Map<String, dynamic>.from(list.first as Map));
  }

  @override
  Future<List<MediaItem>> getSimilarItems(
    MediaItem item, {
    int limit = 12,
  }) async {
    try {
      final resp = await _dio.get<Map<String, dynamic>>(
        '${profile.normalizedUrl}/library/metadata/${item.id}/similar',
        queryParameters: {'X-Plex-Container-Size': limit},
        options: Options(headers: _headers),
      );
      final list = (_container(resp.data)['Metadata'] as List?) ?? const [];
      final out = list
          .whereType<Map>()
          .map((e) => _parseMetadata(Map<String, dynamic>.from(e)))
          .where((x) => x.id != item.id)
          .take(limit)
          .toList();
      if (out.isNotEmpty) return out;
    } catch (_) {}
    try {
      final latest = await getLatestItems(limit: limit + 4);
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
      '${profile.normalizedUrl}/library/metadata/$seriesId/children',
      options: Options(headers: _headers),
    );
    final list = (_container(resp.data)['Metadata'] as List?) ?? const [];
    return list
        .whereType<Map>()
        .map((e) => _parseMetadata(Map<String, dynamic>.from(e)))
        .toList();
  }

  @override
  Future<List<MediaItem>> getEpisodes(
    String seriesId, {
    String? seasonId,
  }) async {
    final path = (seasonId != null && seasonId.isNotEmpty)
        ? '/library/metadata/$seasonId/children'
        : '/library/metadata/$seriesId/allLeaves';
    final resp = await _dio.get<Map<String, dynamic>>(
      '${profile.normalizedUrl}$path',
      options: Options(headers: _headers),
    );
    final list = (_container(resp.data)['Metadata'] as List?) ?? const [];
    return list
        .whereType<Map>()
        .map((e) => _parseMetadata(Map<String, dynamic>.from(e)))
        .toList();
  }

  @override
  Future<PlaybackInfoResult> getPlaybackInfo(
    String itemId, {
    String? mediaSourceId,
  }) async {
    final detail = await getItemDetail(itemId);
    final sources = mediaSourceId != null && mediaSourceId.isNotEmpty
        ? detail.mediaSources.where((s) => s.id == mediaSourceId).toList()
        : detail.mediaSources;
    return PlaybackInfoResult(
      itemId: itemId,
      sources: sources.isNotEmpty ? sources : detail.mediaSources,
      playSessionId: 'plex-$itemId-${DateTime.now().millisecondsSinceEpoch}',
    );
  }

  @override
  Future<void> reportPlaybackStart({
    required String itemId,
    required String mediaSourceId,
    required String playSessionId,
    required Duration position,
  }) async {
    await _sendTimeline(itemId, 'playing', position, Duration.zero);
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
    await _sendTimeline(
      itemId,
      isPaused ? 'paused' : 'playing',
      position,
      duration,
    );
  }

  @override
  Future<void> reportPlaybackStopped({
    required String itemId,
    required String mediaSourceId,
    required String playSessionId,
    required Duration position,
    required Duration duration,
  }) async {
    await _sendTimeline(itemId, 'stopped', position, duration);
  }

  Future<void> _sendTimeline(
    String itemId,
    String state,
    Duration position,
    Duration duration,
  ) async {
    try {
      await _dio.get<dynamic>(
        '${profile.normalizedUrl}/:/timeline',
        queryParameters: {
          'ratingKey': itemId,
          'key': '/library/metadata/$itemId',
          'state': state,
          'time': position.inMilliseconds,
          if (duration.inMilliseconds > 0) 'duration': duration.inMilliseconds,
        },
        options: Options(headers: _headers),
      );
    } catch (_) {}
  }

  @override
  Future<bool> setFavorite(String itemId, bool isFavorite) async {
    try {
      await _dio.get<dynamic>(
        '${profile.normalizedUrl}/:/rate',
        queryParameters: {
          'key': itemId,
          'identifier': 'com.plexapp.plugins.library',
          'rating': isFavorite ? 10 : -1,
        },
        options: Options(headers: _headers),
      );
      return isFavorite;
    } catch (_) {
      return !isFavorite;
    }
  }

  Map<String, dynamic> _container(Map<String, dynamic>? data) {
    if (data == null) return const {};
    if (data['MediaContainer'] is Map) {
      return Map<String, dynamic>.from(data['MediaContainer'] as Map);
    }
    return data;
  }

  String? _imgUrl(String? path) {
    if (path == null || path.isEmpty) return null;
    if (path.startsWith('http://') || path.startsWith('https://')) return path;
    final clean = path.startsWith('/') ? path : '/$path';
    return '${profile.normalizedUrl}$clean?X-Plex-Token=${Uri.encodeQueryComponent(profile.accessToken)}';
  }

  MediaItem _parseMetadata(Map<String, dynamic> m) {
    final id = (m['ratingKey'] ?? '').toString();
    final rawType = (m['type'] ?? '').toString().toLowerCase();
    final type = switch (rawType) {
      'movie' => MediaItemType.movie,
      'show' => MediaItemType.series,
      'season' => MediaItemType.season,
      'episode' => MediaItemType.episode,
      'collection' => MediaItemType.boxSet,
      _ => MediaItemType.unknown,
    };

    final durationMs = (m['duration'] as num?)?.toInt() ?? 0;
    final viewOffsetMs = (m['viewOffset'] as num?)?.toInt() ?? 0;
    final genres = ((m['Genre'] as List?) ?? const [])
        .whereType<Map>()
        .map((e) => (e['tag'] ?? '').toString())
        .where((s) => s.isNotEmpty)
        .toList();

    final sources = <MediaSourceInfo>[];
    final mediaList = (m['Media'] as List?) ?? const [];
    for (final mediaRaw in mediaList) {
      if (mediaRaw is! Map) continue;
      final media = Map<String, dynamic>.from(mediaRaw);
      final parts = (media['Part'] as List?) ?? const [];
      for (final partRaw in parts) {
        if (partRaw is! Map) continue;
        final part = Map<String, dynamic>.from(partRaw);
        final partKey = (part['key'] ?? '').toString();
        if (partKey.isEmpty) continue;
        final streamUrl =
            '${profile.normalizedUrl}$partKey?X-Plex-Token=${Uri.encodeQueryComponent(profile.accessToken)}';
        final container =
            (part['container'] ?? media['container'] ?? 'mkv').toString();
        final file = (part['file'] ?? '').toString();
        final videoTracks = <MediaTrack>[];
        final audioTracks = <MediaTrack>[];
        final subtitleTracks = <MediaTrack>[];

        final streams = (part['Stream'] as List?) ?? const [];
        for (final sRaw in streams) {
          if (sRaw is! Map) continue;
          final st = Map<String, dynamic>.from(sRaw);
          final streamType = (st['streamType'] as num?)?.toInt() ?? 0;
          final key = st['key']?.toString();
          final track = MediaTrack(
            index: (st['index'] as num?)?.toInt() ?? 0,
            type: streamType == 1
                ? 'video'
                : streamType == 2
                    ? 'audio'
                    : 'subtitle',
            title: (st['displayTitle'] ?? st['title'] ?? '').toString(),
            language: (st['languageCode'] ?? st['language'] ?? '').toString(),
            codec: (st['codec'] ?? '').toString(),
            isDefault: st['default'] == true,
            isExternal: key != null && key.isNotEmpty,
            deliveryUrl: key != null && key.isNotEmpty
                ? '${profile.normalizedUrl}$key?X-Plex-Token=${Uri.encodeQueryComponent(profile.accessToken)}'
                : null,
            channels: (st['channels'] as num?)?.toInt(),
            width: (st['width'] as num?)?.toInt(),
            height: (st['height'] as num?)?.toInt(),
            videoRange: (st['DOVIPresent'] == true)
                ? 'DOVI'
                : (st['colorTrc']?.toString().contains('2084') == true
                    ? 'HDR'
                    : ''),
            frameRate:
                streamType == 1 ? _parseFrameRate(st['frameRate']) : null,
          );
          if (streamType == 1) {
            videoTracks.add(track);
          } else if (streamType == 2) {
            audioTracks.add(track);
          } else if (streamType == 3) {
            subtitleTracks.add(track);
          }
        }

        sources.add(
          MediaSourceInfo(
            id: (part['id'] ?? media['id'] ?? id).toString(),
            name: (media['videoResolution'] != null)
                ? '${media['videoResolution'].toString().toUpperCase()} · ${container.toUpperCase()}'
                : container.toUpperCase(),
            container: container,
            streamUrl: streamUrl,
            sizeBytes: (part['size'] as num?)?.toInt(),
            bitrate: media['bitrate'] != null
                ? ((media['bitrate'] as num).toInt() * 1000)
                : null,
            runtimeTicks: durationMs > 0 ? durationMs * 10000 : null,
            path: file,
            videoTracks: videoTracks,
            audioTracks: audioTracks,
            subtitleTracks: subtitleTracks,
            headers: _headers,
          ),
        );
      }
    }

    final isRemux = sources.any((s) => s.isRemux);
    final videoTag = sources.isNotEmpty
        ? [sources.first.resolutionTag, sources.first.videoRangeTag]
            .where((e) => e.isNotEmpty)
            .join(' ')
        : '';

    final studios = m['studio'] != null && m['studio'].toString().isNotEmpty
        ? [m['studio'].toString()]
        : const <String>[];
    final people = <MediaPerson>[
      for (final d in ((m['Director'] as List?) ?? const []).whereType<Map>())
        MediaPerson(
          id: (d['id'] ?? '').toString(),
          name: (d['tag'] ?? '').toString(),
          role: '导演',
          type: 'Director',
          imageUrl: _imgUrl(d['thumb']?.toString()),
        ),
      for (final r in ((m['Role'] as List?) ?? const []).whereType<Map>().take(15))
        MediaPerson(
          id: (r['id'] ?? '').toString(),
          name: (r['tag'] ?? '').toString(),
          role: (r['role'] ?? '').toString(),
          type: 'Actor',
          imageUrl: _imgUrl(r['thumb']?.toString()),
        ),
    ].where((p) => p.name.isNotEmpty).toList();

    return MediaItem(
      id: id,
      name: (m['title'] ?? '').toString(),
      type: type,
      originalTitle: (m['originalTitle'] ?? '').toString(),
      tagline: (m['tagline'] ?? '').toString(),
      overview: (m['summary'] ?? '').toString(),
      year: (m['year'] as num?)?.toInt(),
      communityRating:
          ((m['audienceRating'] ?? m['rating']) as num?)?.toDouble(),
      officialRating: (m['contentRating'] ?? '').toString(),
      genres: genres,
      studios: studios,
      people: people,
      posterUrl: _imgUrl(
        type == MediaItemType.episode
            ? (m['grandparentThumb']?.toString() ?? m['thumb']?.toString())
            : m['thumb']?.toString(),
      ),
      backdropUrl: _imgUrl(
        m['art']?.toString() ?? m['grandparentArt']?.toString(),
      ),
      thumbUrl: _imgUrl(m['thumb']?.toString() ?? m['art']?.toString()),
      runtimeTicks: durationMs * 10000,
      playbackPositionTicks: viewOffsetMs * 10000,
      played: ((m['viewCount'] as num?)?.toInt() ?? 0) > 0,
      isFavorite: ((m['userRating'] as num?)?.toDouble() ?? 0) >= 8,
      seriesId: m['grandparentRatingKey']?.toString(),
      seriesName: m['grandparentTitle']?.toString(),
      seasonId: m['parentRatingKey']?.toString(),
      seasonNumber: (m['parentIndex'] as num?)?.toInt(),
      episodeNumber: (m['index'] as num?)?.toInt(),
      mediaSources: sources,
      isRemux: isRemux,
      videoTag: videoTag,
    );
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
