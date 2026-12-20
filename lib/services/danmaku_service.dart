import 'dart:convert';
import 'dart:ui';

import 'package:dio/dio.dart';

import '../models/media_models.dart';
import '../models/server_profile.dart';
import 'dongwen_api.dart';

/// 单条弹幕数据
class DanmakuComment {
  const DanmakuComment({
    required this.timeSec,
    required this.mode,
    required this.color,
    required this.text,
  });

  /// 出现时间（秒）
  final double timeSec;

  /// 1=滚动弹幕，4=底部固定，5=顶部固定
  final int mode;

  /// ARGB 颜色
  final Color color;

  final String text;
}

class DanmakuLoadResult {
  const DanmakuLoadResult({
    required this.comments,
    this.matched = false,
    this.matchLabel = '',
    this.sourceName = '',
  });

  final List<DanmakuComment> comments;
  final bool matched;
  final String matchLabel;
  final String sourceName;
}

class DanmakuSearchAnime {
  const DanmakuSearchAnime({
    required this.animeId,
    required this.title,
    this.typeDescription = '',
    this.episodes = const [],
  });

  final int animeId;
  final String title;
  final String typeDescription;
  final List<DanmakuSearchEpisode> episodes;
}

class DanmakuSearchEpisode {
  const DanmakuSearchEpisode({
    required this.episodeId,
    required this.title,
  });

  final int episodeId;
  final String title;
}

/// 冬温官方弹幕服务 + 自定义弹弹play v2 兼容弹幕源适配器
class DanmakuService {
  DanmakuService({Dio? dio})
      : _dio = dio ??
            Dio(
              BaseOptions(
                connectTimeout: const Duration(seconds: 15),
                receiveTimeout: const Duration(seconds: 45),
              ),
            );

  final Dio _dio;

  bool canUseDongwenOfficial(ServerProfile? profile) {
    if (profile == null || profile.type != ServerType.dongwen) return false;
    return (profile.dongwen?.portalToken ?? '').isNotEmpty;
  }

  Map<String, String> _portalHeaders(ServerProfile profile) {
    final tok = profile.dongwen?.portalToken ?? '';
    return {
      'Accept': 'application/json',
      if (tok.isNotEmpty) 'Authorization': 'Bearer $tok',
    };
  }

  /// 自动加载影片弹幕（冬温官方账号走 www.dongwen.cc/api/danmaku 多源合并库；
  /// 第三方 Emby/Jellyfin/Plex 支持用户自定义弹弹play兼容 API 地址）
  Future<DanmakuLoadResult> loadForItem({
    required ServerProfile? profile,
    required MediaItem item,
    String customApiBase = '',
    int? manualEpisodeId,
    int maxPerMinute = 120,
  }) async {
    final customBase = customApiBase.trim().replaceAll(RegExp(r'/+$'), '');

    if (canUseDongwenOfficial(profile) && customBase.isEmpty) {
      return _loadDongwenOfficial(
        profile: profile!,
        itemId: item.id,
        episodeId: manualEpisodeId,
        pm: maxPerMinute,
      );
    }

    if (customBase.isNotEmpty) {
      if (manualEpisodeId != null) {
        return _loadCustomEpisodeComments(customBase, manualEpisodeId);
      }
      return _loadCustomAutoMatch(customBase, item);
    }

    return const DanmakuLoadResult(comments: [], matched: false);
  }

  Future<DanmakuLoadResult> _loadDongwenOfficial({
    required ServerProfile profile,
    required String itemId,
    int? episodeId,
    int pm = 120,
  }) async {
    final resp = await _dio.get<dynamic>(
      '${DongwenPortalApi.defaultPortalUrl}/api/danmaku/item/$itemId',
      queryParameters: {
        'pm': pm,
        if (episodeId != null) 'episode_id': episodeId,
      },
      options: Options(headers: _portalHeaders(profile)),
    );

    final matchHdr = resp.headers.value('x-danmaku-match') ?? '';
    String label = '';
    if (matchHdr.isNotEmpty) {
      try {
        final parts = Uri.decodeComponent(matchHdr).split('|');
        label = parts.take(2).where((e) => e.trim().isNotEmpty).join(' · ');
      } catch (_) {}
    }

    final parsed = parsePayload(resp.data);
    return DanmakuLoadResult(
      comments: parsed,
      matched: parsed.isNotEmpty,
      matchLabel: label,
      sourceName: '冬温官方弹幕库',
    );
  }

  Future<DanmakuLoadResult> _loadCustomAutoMatch(
    String base,
    MediaItem item,
  ) async {
    final keyword = (item.seriesName != null && item.seriesName!.isNotEmpty)
        ? item.seriesName!
        : item.name;
    final animes = await search(
      profile: null,
      keyword: keyword,
      customApiBase: base,
    );
    if (animes.isEmpty) {
      return const DanmakuLoadResult(comments: [], matched: false);
    }
    final targetAnime = animes.first;
    final eps = targetAnime.episodes.isNotEmpty
        ? targetAnime.episodes
        : await getEpisodes(
            profile: null,
            animeId: targetAnime.animeId,
            customApiBase: base,
          );
    if (eps.isEmpty) {
      return const DanmakuLoadResult(comments: [], matched: false);
    }
    final epIdx = ((item.episodeNumber ?? 1) - 1).clamp(0, eps.length - 1);
    final chosen = eps[epIdx];
    final res = await _loadCustomEpisodeComments(base, chosen.episodeId);
    return DanmakuLoadResult(
      comments: res.comments,
      matched: res.comments.isNotEmpty,
      matchLabel: '${targetAnime.title} · ${chosen.title}',
      sourceName: '自定义弹幕源',
    );
  }

  Future<DanmakuLoadResult> _loadCustomEpisodeComments(
    String base,
    int episodeId,
  ) async {
    final resp = await _dio.get<dynamic>(
      '$base/api/v2/comment/$episodeId',
      queryParameters: const {'withRelated': true},
    );
    final parsed = parsePayload(resp.data);
    return DanmakuLoadResult(
      comments: parsed,
      matched: parsed.isNotEmpty,
      sourceName: '自定义弹幕源',
    );
  }

  /// 手动搜索弹幕源（用于自动匹配不准或更换来源）
  Future<List<DanmakuSearchAnime>> search({
    required ServerProfile? profile,
    required String keyword,
    String customApiBase = '',
  }) async {
    final kw = keyword.trim();
    if (kw.isEmpty) return const [];
    final customBase = customApiBase.trim().replaceAll(RegExp(r'/+$'), '');

    final Response<dynamic> resp;
    if (canUseDongwenOfficial(profile) && customBase.isEmpty) {
      resp = await _dio.get<dynamic>(
        '${DongwenPortalApi.defaultPortalUrl}/api/danmaku/search',
        queryParameters: {'keyword': kw},
        options: Options(headers: _portalHeaders(profile!)),
      );
    } else if (customBase.isNotEmpty) {
      resp = await _dio.get<dynamic>(
        '$customBase/api/v2/search/episodes',
        queryParameters: {'anime': kw},
      );
    } else {
      return const [];
    }

    final data = resp.data is Map
        ? Map<String, dynamic>.from(resp.data as Map)
        : const <String, dynamic>{};
    final raw = (data['animes'] as List?) ?? const [];
    return raw.whereType<Map>().map((e) {
      final m = Map<String, dynamic>.from(e);
      final rawEps = (m['episodes'] as List?) ?? const [];
      return DanmakuSearchAnime(
        animeId: (m['animeId'] as num?)?.toInt() ?? 0,
        title: (m['animeTitle'] ?? m['title'] ?? '').toString(),
        typeDescription: (m['typeDescription'] ?? m['type'] ?? '').toString(),
        episodes: rawEps.whereType<Map>().map((ep) {
          final em = Map<String, dynamic>.from(ep);
          return DanmakuSearchEpisode(
            episodeId: (em['episodeId'] as num?)?.toInt() ?? 0,
            title: (em['episodeTitle'] ?? em['title'] ?? '').toString(),
          );
        }).where((ep) => ep.episodeId > 0).toList(),
      );
    }).where((a) => a.animeId > 0 && a.title.isNotEmpty).toList();
  }

  Future<List<DanmakuSearchEpisode>> getEpisodes({
    required ServerProfile? profile,
    required int animeId,
    String customApiBase = '',
  }) async {
    final customBase = customApiBase.trim().replaceAll(RegExp(r'/+$'), '');
    final Response<dynamic> resp;
    if (canUseDongwenOfficial(profile) && customBase.isEmpty) {
      resp = await _dio.get<dynamic>(
        '${DongwenPortalApi.defaultPortalUrl}/api/danmaku/anime/$animeId',
        options: Options(headers: _portalHeaders(profile!)),
      );
    } else if (customBase.isNotEmpty) {
      resp = await _dio.get<dynamic>('$customBase/api/v2/bangumi/$animeId');
    } else {
      return const [];
    }
    final data = resp.data is Map
        ? Map<String, dynamic>.from(resp.data as Map)
        : const <String, dynamic>{};
    final raw = (data['episodes'] as List?) ??
        ((data['bangumi'] is Map ? (data['bangumi'] as Map)['episodes'] : null)
            as List?) ??
        const [];
    return raw.whereType<Map>().map((ep) {
      final em = Map<String, dynamic>.from(ep);
      return DanmakuSearchEpisode(
        episodeId: (em['episodeId'] as num?)?.toInt() ?? 0,
        title: (em['episodeTitle'] ?? em['title'] ?? '').toString(),
      );
    }).where((e) => e.episodeId > 0).toList();
  }

  /// 同时兼容冬温压缩数组格式 `[time, mode, colorInt, text]` 与弹弹play `{p, m}` 对象格式
  static List<DanmakuComment> parsePayload(dynamic raw) {
    dynamic data = raw;
    if (data is String) {
      try {
        data = jsonDecode(data);
      } catch (_) {
        return const [];
      }
    }
    List<dynamic> list = const [];
    if (data is Map) {
      final c = data['comments'] ?? data['c'] ?? data['data'];
      if (c is List) list = c;
    } else if (data is List) {
      list = data;
    }

    final out = <DanmakuComment>[];
    for (final entry in list) {
      if (entry is List && entry.length >= 4) {
        final t = (entry[0] as num?)?.toDouble() ?? -1;
        final mode = (entry[1] as num?)?.toInt() ?? 1;
        final colorInt = (entry[2] as num?)?.toInt() ?? 0xFFFFFF;
        final text = entry[3].toString().trim();
        if (t >= 0 && text.isNotEmpty) {
          out.add(
            DanmakuComment(
              timeSec: t,
              mode: mode,
              color: Color(0xFF000000 | (colorInt & 0xFFFFFF)),
              text: text,
            ),
          );
        }
      } else if (entry is Map) {
        final p = (entry['p'] ?? '').toString().split(',');
        final text = (entry['m'] ?? entry['text'] ?? '').toString().trim();
        if (p.isNotEmpty && text.isNotEmpty) {
          final t = double.tryParse(p[0]) ?? -1;
          final mode = p.length > 1 ? (int.tryParse(p[1]) ?? 1) : 1;
          final colorInt = p.length > 2 ? (int.tryParse(p[2]) ?? 0xFFFFFF) : 0xFFFFFF;
          if (t >= 0) {
            out.add(
              DanmakuComment(
                timeSec: t,
                mode: mode,
                color: Color(0xFF000000 | (colorInt & 0xFFFFFF)),
                text: text,
              ),
            );
          }
        }
      }
    }
    out.sort((a, b) => a.timeSec.compareTo(b.timeSec));
    return out;
  }
}
