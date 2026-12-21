/// 冬温求片与管理员搜片下载数据模型（完整对接 `/api/qp/*`）
String? resolvePortalAssetUrl(String? raw, String portalBaseUrl) {
  if (raw == null) return null;
  final s = raw.trim();
  if (s.isEmpty) return null;
  if (s.startsWith('http://') || s.startsWith('https://')) return s;
  final base = portalBaseUrl.replaceAll(RegExp(r'/+$'), '');
  if (s.startsWith('/')) return '$base$s';
  return '$base/$s';
}

int? _asInt(dynamic v) {
  if (v == null) return null;
  if (v is int) return v;
  if (v is num) return v.toInt();
  return int.tryParse(v.toString());
}

double? _asDouble(dynamic v) {
  if (v == null) return null;
  if (v is double) return v;
  if (v is num) return v.toDouble();
  return double.tryParse(v.toString());
}

bool _asBool(dynamic v, {bool fallback = false}) {
  if (v is bool) return v;
  if (v is num) return v != 0;
  if (v is String) {
    final l = v.toLowerCase();
    if (l == 'true' || l == '1') return true;
    if (l == 'false' || l == '0') return false;
  }
  return fallback;
}

Map<String, dynamic> _asMap(dynamic v) {
  if (v is Map<String, dynamic>) return v;
  if (v is Map) return Map<String, dynamic>.from(v);
  return const {};
}

List<Map<String, dynamic>> _asMapList(dynamic v) {
  if (v is! List) return const [];
  return v.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();
}

const Map<int, String> kTmdbGenreMap = {
  28: '动作',
  12: '冒险',
  16: '动画',
  35: '喜剧',
  80: '犯罪',
  99: '纪录',
  18: '剧情',
  10751: '家庭',
  14: '奇幻',
  36: '历史',
  27: '恐怖',
  10402: '音乐',
  9648: '悬疑',
  10749: '爱情',
  878: '科幻',
  10770: '电视电影',
  53: '惊悚',
  10752: '战争',
  37: '西部',
  10759: '动作冒险',
  10762: '儿童',
  10763: '新闻',
  10764: '真人秀',
  10765: '科幻奇幻',
  10766: '肥皂剧',
  10767: '脱口秀',
  10768: '战争政治',
};

String formatQpBytes(int bytes) {
  if (bytes <= 0) return '—';
  const units = ['B', 'KB', 'MB', 'GB', 'TB'];
  double v = bytes.toDouble();
  int i = 0;
  while (v >= 1024 && i < units.length - 1) {
    v /= 1024;
    i++;
  }
  final digits = (v >= 100 || i < 2) ? 0 : 1;
  return '${v.toStringAsFixed(digits)} ${units[i]}';
}

String formatQpSpeed(int bytesPerSec) {
  if (bytesPerSec <= 0) return '0 B/s';
  return '${formatQpBytes(bytesPerSec)}/s';
}

String formatQpRelativeTime(String? iso) {
  if (iso == null || iso.isEmpty) return '';
  final dt = DateTime.tryParse(iso);
  if (dt == null) return '';
  final diff = DateTime.now().difference(dt.toLocal());
  if (diff.inSeconds < 60) return '刚刚';
  if (diff.inMinutes < 60) return '${diff.inMinutes} 分钟前';
  if (diff.inHours < 24) return '${diff.inHours} 小时前';
  if (diff.inDays < 30) return '${diff.inDays} 天前';
  final m = dt.month.toString().padLeft(2, '0');
  final d = dt.day.toString().padLeft(2, '0');
  return '${dt.year}-$m-$d';
}

String qpStatusLabel(
  String status, {
  double? progress,
  bool following = false,
}) {
  if (status == 'downloading' && progress != null) {
    return '下载中 ${progress.round()}%';
  }
  if (status == 'done' && following) return '追更中';
  switch (status) {
    case 'pending':
      return '待处理';
    case 'approved':
      return '已受理';
    case 'downloading':
      return '下载中';
    case 'done':
      return '已入库';
    case 'rejected':
      return '未通过';
    case 'cancelled':
      return '已撤回';
    default:
      return status.isEmpty ? '—' : status;
  }
}

String qpPromoLabel(String? promo) {
  switch ((promo ?? '').toLowerCase()) {
    case 'free':
    case 'pro_free':
    case '免费':
      return '免费';
    case '2x':
      return '2x上传';
    case '2xfree':
    case 'twoupfree':
    case 'pro_free2up':
    case '2x免费':
      return '2x免费';
    case '50%':
      return '50%';
    case '2x50%':
      return '2x50%';
    case '30%':
      return '30%';
    default:
      return promo ?? '';
  }
}

String qpSiteErrorLabel(String raw) {
  if (raw.contains('login_required')) return '登录失效';
  if (raw.contains('cloudflare')) return '站点防护拦截';
  if (raw.contains('timeout')) return '请求超时';
  if (raw.contains('rate_limited') || raw.contains('api_4')) {
    return '接口频率受限，稍后恢复';
  }
  return '暂不可用';
}

class QpMeInfo {
  const QpMeInfo({
    required this.isAdmin,
    required this.qpEnabled,
    required this.qpPoolPublic,
    required this.tierLabel,
    this.activeRemaining,
    this.dailyRemaining,
  });

  final bool isAdmin;
  final bool qpEnabled;
  final bool qpPoolPublic;
  final String tierLabel;
  final int? activeRemaining;
  final int? dailyRemaining;

  factory QpMeInfo.fromJson(Map<String, dynamic> j) {
    final quota = _asMap(j['quota']);
    return QpMeInfo(
      isAdmin: _asBool(j['is_admin']),
      qpEnabled: _asBool(j['qp_enabled'], fallback: true),
      qpPoolPublic: _asBool(j['qp_pool_public'], fallback: true),
      tierLabel: (j['tier_label'] ?? '会员').toString(),
      activeRemaining: _asInt(quota['active_remaining']),
      dailyRemaining: _asInt(quota['daily_remaining']),
    );
  }
}

class QpStats {
  const QpStats({
    this.inProgress,
    this.doneThisMonth,
    this.quotaRemaining,
    this.dailyRemaining,
  });

  final int? inProgress;
  final int? doneThisMonth;
  final int? quotaRemaining;
  final int? dailyRemaining;

  factory QpStats.fromJson(Map<String, dynamic> j) {
    return QpStats(
      inProgress: _asInt(j['in_progress']),
      doneThisMonth: _asInt(j['done_this_month']),
      quotaRemaining: _asInt(j['quota_remaining']),
      dailyRemaining: _asInt(j['daily_remaining']),
    );
  }
}

class QpMediaCard {
  const QpMediaCard({
    required this.mediaType,
    required this.title,
    this.tmdbId,
    this.doubanId,
    this.bangumiId,
    this.originalTitle,
    this.year,
    this.poster,
    this.backdrop,
    this.doubanRating,
    this.voteAverage,
    this.source,
    this.kindLabel,
    this.seasonHint,
    this.inLibrary = false,
    this.libraryItemId,
    this.requestStatus,
    this.voteCount = 0,
    this.votedByMe = false,
  });

  final String mediaType; // movie | tv
  final String title;
  final int? tmdbId;
  final String? doubanId;
  final int? bangumiId;
  final String? originalTitle;
  final int? year;
  final String? poster;
  final String? backdrop;
  final double? doubanRating;
  final double? voteAverage;
  final String? source;
  final String? kindLabel;
  final int? seasonHint;
  final bool inLibrary;
  final String? libraryItemId;
  final String? requestStatus;
  final int voteCount;
  final bool votedByMe;

  double? get displayRating => doubanRating ?? voteAverage;
  bool get isTv => mediaType == 'tv';

  QpMediaCard copyWith({
    String? mediaType,
    int? tmdbId,
    String? doubanId,
    int? seasonHint,
  }) {
    return QpMediaCard(
      mediaType: mediaType ?? this.mediaType,
      title: title,
      tmdbId: tmdbId ?? this.tmdbId,
      doubanId: doubanId ?? this.doubanId,
      bangumiId: bangumiId,
      originalTitle: originalTitle,
      year: year,
      poster: poster,
      backdrop: backdrop,
      doubanRating: doubanRating,
      voteAverage: voteAverage,
      source: source,
      kindLabel: kindLabel,
      seasonHint: seasonHint ?? this.seasonHint,
      inLibrary: inLibrary,
      libraryItemId: libraryItemId,
      requestStatus: requestStatus,
      voteCount: voteCount,
      votedByMe: votedByMe,
    );
  }

  factory QpMediaCard.fromJson(Map<String, dynamic> j, String portalUrl) {
    final req = _asMap(j['request']);
    return QpMediaCard(
      mediaType: (j['media_type'] ?? 'movie').toString(),
      title: (j['title'] ?? j['name'] ?? '').toString(),
      tmdbId: _asInt(j['tmdb_id']),
      doubanId: j['douban_id']?.toString(),
      bangumiId: _asInt(j['bangumi_id']),
      originalTitle: j['original_title']?.toString(),
      year: _asInt(j['year']),
      poster: resolvePortalAssetUrl(j['poster']?.toString(), portalUrl),
      backdrop: resolvePortalAssetUrl(j['backdrop']?.toString(), portalUrl),
      doubanRating: _asDouble(j['douban_rating']),
      voteAverage: _asDouble(j['vote_average']),
      source: j['source']?.toString(),
      kindLabel: j['kind_label']?.toString(),
      seasonHint: _asInt(j['season_hint']),
      inLibrary: _asBool(j['in_library']),
      libraryItemId: j['library_item_id']?.toString(),
      requestStatus: (j['request_status'] ?? req['status'])?.toString(),
      voteCount: _asInt(j['vote_count']) ?? _asInt(req['vote_count']) ?? 0,
      votedByMe: _asBool(j['voted_by_me']),
    );
  }
}

class QpPagedCards {
  const QpPagedCards({
    required this.items,
    required this.page,
    required this.totalPages,
    this.source = '',
    this.fallback = '',
    this.stale = false,
  });

  final List<QpMediaCard> items;
  final int page;
  final int totalPages;
  final String source;
  final String fallback;
  final bool stale;
}

class QpSeasonInfo {
  const QpSeasonInfo({
    required this.seasonNumber,
    required this.name,
    this.episodeCount = 0,
    this.airedEpisodes,
    this.haveEpisodes = 0,
    this.year,
    this.inLibrary = false,
    this.partialInLibrary = false,
    this.following = false,
    this.followQuality,
    this.libraryItemId,
    this.voteCount = 0,
    this.votedByMe = false,
    this.request,
  });

  final int seasonNumber;
  final String name;
  final int episodeCount;
  final int? airedEpisodes;
  final int haveEpisodes;
  final int? year;
  final bool inLibrary;
  final bool partialInLibrary;
  final bool following;
  final String? followQuality;
  final String? libraryItemId;
  final int voteCount;
  final bool votedByMe;
  final QpRequestItem? request;

  factory QpSeasonInfo.fromJson(Map<String, dynamic> j, String portalUrl) {
    final follow = _asMap(j['follow']);
    final reqMap = _asMap(j['request']);
    final sNum = _asInt(j['season_number']) ?? 0;
    return QpSeasonInfo(
      seasonNumber: sNum,
      name: (j['name'] ?? '第 $sNum 季').toString(),
      episodeCount: _asInt(j['episode_count']) ?? 0,
      airedEpisodes: _asInt(j['aired_episodes']),
      haveEpisodes: _asInt(j['have_episodes']) ?? 0,
      year: _asInt(j['year']),
      inLibrary: _asBool(j['in_library']),
      partialInLibrary: _asBool(j['partial_in_library']),
      following: _asBool(j['following']),
      followQuality: follow['quality']?.toString(),
      libraryItemId: j['library_item_id']?.toString(),
      voteCount: _asInt(j['vote_count']) ?? _asInt(reqMap['vote_count']) ?? 0,
      votedByMe: _asBool(j['voted_by_me']),
      request: reqMap.isNotEmpty
          ? QpRequestItem.fromJson(reqMap, portalUrl)
          : null,
    );
  }
}

class QpMediaDetail {
  const QpMediaDetail({
    required this.mediaType,
    required this.title,
    this.tmdbId,
    this.doubanId,
    this.originalTitle,
    this.tmdbTitle,
    this.baseTitle,
    this.kindLabel,
    this.year,
    this.poster,
    this.backdrop,
    this.overview = '',
    this.doubanRating,
    this.voteAverage,
    this.genres = const [],
    this.inLibrary = false,
    this.libraryItemId,
    this.votedByMe = false,
    this.isOngoing = true,
    this.seasonHint,
    this.request,
    this.seasons = const [],
    this.tmdbCandidates = const [],
  });

  final String mediaType;
  final String title;
  final int? tmdbId;
  final String? doubanId;
  final String? originalTitle;
  final String? tmdbTitle;
  final String? baseTitle;
  final String? kindLabel;
  final int? year;
  final String? poster;
  final String? backdrop;
  final String overview;
  final double? doubanRating;
  final double? voteAverage;
  final List<String> genres;
  final bool inLibrary;
  final String? libraryItemId;
  final bool votedByMe;
  final bool isOngoing;
  final int? seasonHint;
  final QpRequestItem? request;
  final List<QpSeasonInfo> seasons;
  final List<QpMediaCard> tmdbCandidates;

  bool get isTv => mediaType == 'tv';
  bool get unmapped => tmdbId == null && (doubanId?.isNotEmpty ?? false);

  factory QpMediaDetail.fromJson(Map<String, dynamic> j, String portalUrl) {
    final List<String> parsedGenres = [];
    if (j['genres'] is List) {
      for (final g in j['genres'] as List) {
        if (g is String && g.trim().isNotEmpty) {
          parsedGenres.add(g.trim());
        } else if (g is Map && g['name'] != null) {
          parsedGenres.add(g['name'].toString());
        }
      }
    } else if (j['genre_ids'] is List) {
      for (final gid in j['genre_ids'] as List) {
        final id = _asInt(gid);
        if (id != null && kTmdbGenreMap.containsKey(id)) {
          parsedGenres.add(kTmdbGenreMap[id]!);
        }
      }
    }

    final reqMap = _asMap(j['request']);
    final seasons = _asMapList(j['seasons'])
        .map((s) => QpSeasonInfo.fromJson(s, portalUrl))
        .where((s) => s.seasonNumber > 0)
        .toList();
    final cands = _asMapList(j['tmdb_candidates'])
        .map((c) => QpMediaCard.fromJson(c, portalUrl))
        .toList();

    return QpMediaDetail(
      mediaType: (j['media_type'] ?? 'movie').toString(),
      title: (j['title'] ?? '').toString(),
      tmdbId: _asInt(j['tmdb_id']),
      doubanId: j['douban_id']?.toString(),
      originalTitle: j['original_title']?.toString(),
      tmdbTitle: j['tmdb_title']?.toString(),
      baseTitle: j['base_title']?.toString(),
      kindLabel: j['kind_label']?.toString(),
      year: _asInt(j['year']),
      poster: resolvePortalAssetUrl(j['poster']?.toString(), portalUrl),
      backdrop: resolvePortalAssetUrl(j['backdrop']?.toString(), portalUrl),
      overview: (j['overview'] ?? '').toString(),
      doubanRating: _asDouble(j['douban_rating']),
      voteAverage: _asDouble(j['vote_average']),
      genres: parsedGenres.take(4).toList(),
      inLibrary: _asBool(j['in_library']),
      libraryItemId: j['library_item_id']?.toString(),
      votedByMe: _asBool(j['voted_by_me']),
      isOngoing: j['is_ongoing'] != false,
      seasonHint: _asInt(j['season_hint']),
      request: reqMap.isNotEmpty
          ? QpRequestItem.fromJson(reqMap, portalUrl)
          : null,
      seasons: seasons,
      tmdbCandidates: cands,
    );
  }
}

class QpRequestVote {
  const QpRequestVote({
    required this.id,
    required this.username,
    this.note,
    this.createdAt,
  });

  final int id;
  final String username;
  final String? note;
  final String? createdAt;

  factory QpRequestVote.fromJson(Map<String, dynamic> j) {
    return QpRequestVote(
      id: _asInt(j['id']) ?? 0,
      username: (j['username'] ?? '').toString(),
      note: j['note']?.toString(),
      createdAt: j['created_at']?.toString(),
    );
  }
}

class QpRequestItem {
  const QpRequestItem({
    required this.id,
    required this.mediaType,
    required this.title,
    required this.status,
    this.tmdbId,
    this.doubanId,
    this.originalTitle,
    this.year,
    this.season,
    this.kindLabel,
    this.poster,
    this.progress,
    this.voteCount = 0,
    this.votedByMe = false,
    this.following = false,
    this.libraryItemId,
    this.rejectReason,
    this.myNote,
    this.adminNote,
    this.userMessage,
    this.userMessageAt,
    this.createdByUsername,
    this.createdAt,
    this.votes = const [],
    this.followQuality,
    this.followPushedCount,
    this.followAiredCount,
    this.followMissing = const [],
  });

  final int id;
  final String mediaType;
  final String title;
  final String status;
  final int? tmdbId;
  final String? doubanId;
  final String? originalTitle;
  final int? year;
  final int? season;
  final String? kindLabel;
  final String? poster;
  final double? progress;
  final int voteCount;
  final bool votedByMe;
  final bool following;
  final String? libraryItemId;
  final String? rejectReason;
  final String? myNote;
  final String? adminNote;
  final String? userMessage;
  final String? userMessageAt;
  final String? createdByUsername;
  final String? createdAt;
  final List<QpRequestVote> votes;
  final String? followQuality;
  final int? followPushedCount;
  final int? followAiredCount;
  final List<int> followMissing;

  bool get isTv => mediaType == 'tv';

  String get seasonLabel {
    if (!isTv) return kindLabel ?? '电影';
    return season != null ? '第 $season 季' : '剧集';
  }

  String get statusDisplay =>
      qpStatusLabel(status, progress: progress, following: following);

  factory QpRequestItem.fromJson(Map<String, dynamic> j, String portalUrl) {
    final follow = _asMap(j['follow']);
    final missing = (follow['missing'] is List)
        ? (follow['missing'] as List)
            .map((e) => _asInt(e))
            .whereType<int>()
            .toList()
        : const <int>[];
    return QpRequestItem(
      id: _asInt(j['id']) ?? 0,
      mediaType: (j['media_type'] ?? 'movie').toString(),
      title: (j['title'] ?? '').toString(),
      status: (j['status'] ?? 'pending').toString(),
      tmdbId: _asInt(j['tmdb_id']),
      doubanId: j['douban_id']?.toString(),
      originalTitle: j['original_title']?.toString(),
      year: _asInt(j['year']),
      season: _asInt(j['season']),
      kindLabel: j['kind_label']?.toString(),
      poster: resolvePortalAssetUrl(j['poster']?.toString(), portalUrl),
      progress: _asDouble(j['progress']),
      voteCount: _asInt(j['vote_count']) ?? 0,
      votedByMe: _asBool(j['voted_by_me']),
      following: _asBool(j['following']),
      libraryItemId: j['library_item_id']?.toString(),
      rejectReason: j['reject_reason']?.toString(),
      myNote: j['my_note']?.toString(),
      adminNote: j['admin_note']?.toString(),
      userMessage: j['user_message']?.toString(),
      userMessageAt: j['user_message_at']?.toString(),
      createdByUsername: j['created_by_username']?.toString(),
      createdAt: j['created_at']?.toString(),
      votes: _asMapList(j['votes']).map(QpRequestVote.fromJson).toList(),
      followQuality: follow['quality']?.toString(),
      followPushedCount: _asInt(follow['pushed_count']),
      followAiredCount: _asInt(follow['aired']),
      followMissing: missing,
    );
  }
}

class QpPagedRequests {
  const QpPagedRequests({
    required this.items,
    required this.total,
    required this.page,
  });

  final List<QpRequestItem> items;
  final int total;
  final int page;
}

class QpFollowItem {
  const QpFollowItem({
    required this.id,
    required this.mediaType,
    required this.title,
    required this.status,
    this.season,
    this.year,
    this.poster,
    this.quality,
    this.releaseGroup,
    this.progress = const {},
  });

  final int id;
  final String mediaType;
  final String title;
  final String status;
  final int? season;
  final int? year;
  final String? poster;
  final String? quality;
  final String? releaseGroup;
  final Map<String, dynamic> progress;

  List<String> get progressLines {
    final p = progress;
    if (mediaType == 'movie') {
      final out = <String>[];
      if ((p['version'] ?? '').toString().isNotEmpty) {
        out.add(p['version'].toString());
      }
      if ((p['next_search'] ?? '').toString().isNotEmpty) {
        out.add('下次搜索 ${p['next_search']}');
      }
      return out;
    }
    final out = <String>[];
    if (_asBool(p['finished'])) {
      out.add('已完结');
    } else {
      final have = _asInt(p['have_max']);
      if (have != null && have > 0) out.add('已入库 第$have集');
      final dl = (p['downloading'] is List)
          ? (p['downloading'] as List)
              .map(_asInt)
              .whereType<int>()
              .where((e) => e > 0)
              .toList()
          : <int>[];
      if (dl.length == 1) {
        out.add('下载中 第${dl.first}集');
      } else if (dl.length > 1 && dl.length <= 4) {
        out.add('下载中 第${dl.join("、")}集');
      } else if (dl.length > 4) {
        out.add('下载中 第${dl.first}集等');
      }
    }
    final total = _asInt(p['total']);
    if (total != null && total > 0) {
      out.add(_asBool(p['total_reliable']) ? '共$total集' : '共$total集（待定）');
    }
    final nextAir = (p['next_air'] ?? '').toString();
    if (!_asBool(p['finished']) && nextAir.length >= 10) {
      final ep = _asInt(p['next_air_ep']);
      final head = (ep != null && ep > 0) ? '第$ep集' : '下一集';
      out.add('$head ${nextAir.substring(0, 10)} 播出');
    }
    return out;
  }

  factory QpFollowItem.fromJson(Map<String, dynamic> j, String portalUrl) {
    return QpFollowItem(
      id: _asInt(j['id']) ?? 0,
      mediaType: (j['media_type'] ?? 'tv').toString(),
      title: (j['title'] ?? '').toString(),
      status: (j['status'] ?? '追更中').toString(),
      season: _asInt(j['season']),
      year: _asInt(j['year']),
      poster: resolvePortalAssetUrl(j['poster']?.toString(), portalUrl),
      quality: j['quality']?.toString(),
      releaseGroup: j['release_group']?.toString(),
      progress: _asMap(j['progress']),
    );
  }
}

class QpTorrentSite {
  const QpTorrentSite({
    required this.id,
    required this.name,
    this.okLast,
    this.lastErrorShort,
  });

  final String id;
  final String name;
  final bool? okLast;
  final String? lastErrorShort;

  factory QpTorrentSite.fromJson(Map<String, dynamic> j) {
    return QpTorrentSite(
      id: (j['id'] ?? '').toString(),
      name: (j['name'] ?? '').toString(),
      okLast: j['ok_last'] is bool ? j['ok_last'] as bool : null,
      lastErrorShort: j['last_error_short']?.toString(),
    );
  }
}

class QpTorrentSitesPayload {
  const QpTorrentSitesPayload({
    required this.sites,
    required this.pushLive,
  });

  final List<QpTorrentSite> sites;
  final bool pushLive;
}

class QpSiteSearchError {
  const QpSiteSearchError({required this.siteName, required this.error});

  final String siteName;
  final String error;

  factory QpSiteSearchError.fromJson(Map<String, dynamic> j) {
    return QpSiteSearchError(
      siteName: (j['site_name'] ?? '').toString(),
      error: (j['error'] ?? '').toString(),
    );
  }
}

class QpTorrentItem {
  const QpTorrentItem({
    required this.rid,
    required this.title,
    this.subtitle = '',
    this.siteName = '',
    this.sizeBytes = 0,
    this.seeders = 0,
    this.score = 0,
    this.promo,
    this.hr = false,
    this.ruleOk = true,
    this.targetMatch,
    this.rejectReasons = const [],
    this.parsed = const {},
  });

  final String rid;
  final String title;
  final String subtitle;
  final String siteName;
  final int sizeBytes;
  final int seeders;
  final double score;
  final String? promo;
  final bool hr;
  final bool ruleOk;
  final bool? targetMatch;
  final List<String> rejectReasons;
  final Map<String, dynamic> parsed;

  String get resolutionBucket {
    final p = (parsed['resolution'] ?? '').toString().toLowerCase();
    if (p == '2160p' || p == '4k' || p == 'uhd') return '2160p';
    if (p == '1080p' || p == '1080i') return '1080p';
    final text = '$title $subtitle';
    if (RegExp(r'(?:2160p|\b4k\b|uhd)', caseSensitive: false).hasMatch(text)) {
      return '2160p';
    }
    if (RegExp(r'1080[pi]', caseSensitive: false).hasMatch(text)) {
      return '1080p';
    }
    return 'other';
  }

  bool get isFree {
    final p = (promo ?? '').toLowerCase();
    return p == 'free' ||
        p == '2xfree' ||
        p == '2x免费' ||
        p == '免费' ||
        p == 'twoupfree' ||
        p == 'pro_free' ||
        p == 'pro_free2up';
  }

  bool get isRemux {
    final src = (parsed['source'] ?? '').toString().toUpperCase();
    return src.contains('REMUX') ||
        title.toUpperCase().contains('REMUX') ||
        subtitle.contains('原盘');
  }

  List<String> get displayTags {
    final out = <String>[];
    void addStr(dynamic v) {
      final s = (v ?? '').toString().trim();
      if (s.isNotEmpty) out.add(s);
    }

    addStr(parsed['resolution']);
    addStr(parsed['hdr']);
    addStr(parsed['source']);
    addStr(parsed['codec']);
    addStr(parsed['group']);
    final sNum = _asInt(parsed['season']);
    if (sNum != null) {
      out.add('S${sNum.toString().padLeft(2, '0')}');
    }
    if (_asBool(parsed['complete_season'])) {
      out.add('整季');
    } else if (parsed['episodes'] is List &&
        (parsed['episodes'] as List).isNotEmpty) {
      final eps = (parsed['episodes'] as List)
          .map(_asInt)
          .whereType<int>()
          .toList();
      if (eps.length == 1) {
        out.add('E${eps.first}');
      } else if (eps.length > 1) {
        out.add('E${eps.first}-E${eps.last}');
      }
    }
    return out;
  }

  factory QpTorrentItem.fromJson(Map<String, dynamic> j) {
    final reasons = (j['reject_reasons'] is List)
        ? (j['reject_reasons'] as List).map((e) => e.toString()).toList()
        : const <String>[];
    return QpTorrentItem(
      rid: (j['rid'] ?? '').toString(),
      title: (j['title'] ?? '').toString(),
      subtitle: (j['subtitle'] ?? '').toString(),
      siteName: (j['site_name'] ?? '').toString(),
      sizeBytes: _asInt(j['size_bytes']) ?? 0,
      seeders: _asInt(j['seeders']) ?? 0,
      score: _asDouble(j['score']) ?? 0,
      promo: j['promo']?.toString(),
      hr: _asBool(j['hr']),
      ruleOk: _asBool(j['rule_ok'], fallback: true),
      targetMatch: j['target_match'] is bool ? j['target_match'] as bool : null,
      rejectReasons: reasons,
      parsed: _asMap(j['parsed']),
    );
  }
}

class QpTorrentSearchResult {
  const QpTorrentSearchResult({
    required this.results,
    this.errors = const [],
    this.ruleGroup = '',
    this.keywords = const [],
  });

  final List<QpTorrentItem> results;
  final List<QpSiteSearchError> errors;
  final String ruleGroup;
  final List<String> keywords;
}

class QpTorrentResolveResult {
  const QpTorrentResolveResult({
    this.selected,
    this.candidates = const [],
    this.inferredMediaType,
    this.inferredSeason,
    this.multiSeason = false,
    this.targetPreview = '',
  });

  final QpMediaCard? selected;
  final List<QpMediaCard> candidates;
  final String? inferredMediaType;
  final int? inferredSeason;
  final bool multiSeason;
  final String targetPreview;

  factory QpTorrentResolveResult.fromJson(
    Map<String, dynamic> j,
    String portalUrl,
  ) {
    final sel = _asMap(j['selected']);
    return QpTorrentResolveResult(
      selected: sel.isNotEmpty ? QpMediaCard.fromJson(sel, portalUrl) : null,
      candidates: _asMapList(j['candidates'])
          .map((c) => QpMediaCard.fromJson(c, portalUrl))
          .toList(),
      inferredMediaType: j['inferred_media_type']?.toString(),
      inferredSeason: _asInt(j['inferred_season']),
      multiSeason: _asBool(j['multi_season']),
      targetPreview: (j['target_preview'] ?? '').toString(),
    );
  }
}

class QpPushOutcome {
  const QpPushOutcome({
    required this.dryRun,
    required this.alreadyExists,
    this.libraryName = '',
    this.category = '',
    this.updatedRequest,
  });

  final bool dryRun;
  final bool alreadyExists;
  final String libraryName;
  final String category;
  final QpRequestItem? updatedRequest;

  String get targetLabel =>
      libraryName.isNotEmpty ? libraryName : (category.isNotEmpty ? category : '对应库');
}

class QpDownloadTask {
  const QpDownloadTask({
    required this.hash,
    required this.name,
    required this.state,
    required this.progress,
    this.sizeBytes = 0,
    this.dlSpeed = 0,
    this.upSpeed = 0,
    this.eta = -1,
    this.category = '',
    this.requestTitle,
    this.requestSeason,
    this.requestStatus,
  });

  final String hash;
  final String name;
  final String state;
  final double progress; // 0..1
  final int sizeBytes;
  final int dlSpeed;
  final int upSpeed;
  final int eta;
  final String category;
  final String? requestTitle;
  final int? requestSeason;
  final String? requestStatus;

  double get normalizedProgress {
    if (progress > 1.0) return (progress / 100.0).clamp(0.0, 1.0);
    return progress.clamp(0.0, 1.0);
  }

  String get stateLabel {
    final s = state.toLowerCase();
    if (s.contains('downloading') || s == 'dl' || s == 'forceddl') return '下载中';
    if (s.contains('uploading') || s.contains('seed') || s == 'stalledup') {
      return '做种中';
    }
    if (s.contains('paused') || s.contains('stopped')) return '已暂停';
    if (s.contains('stalled')) return '等待源';
    if (s.contains('checking')) return '校验中';
    if (s.contains('error') || s.contains('missing')) return '异常';
    if (s.contains('meta')) return '获取元数据';
    if (normalizedProgress >= 0.999) return '已完成';
    return state.isEmpty ? '队列中' : state;
  }

  factory QpDownloadTask.fromJson(Map<String, dynamic> j) {
    final req = _asMap(j['request']);
    return QpDownloadTask(
      hash: (j['hash'] ?? '').toString(),
      name: (j['name'] ?? '').toString(),
      state: (j['state'] ?? '').toString(),
      progress: _asDouble(j['progress']) ?? 0.0,
      sizeBytes: _asInt(j['size']) ?? _asInt(j['total_size']) ?? 0,
      dlSpeed: _asInt(j['dlspeed']) ?? 0,
      upSpeed: _asInt(j['upspeed']) ?? 0,
      eta: _asInt(j['eta']) ?? -1,
      category: (j['category'] ?? '').toString(),
      requestTitle: req['title']?.toString(),
      requestSeason: _asInt(req['season']),
      requestStatus: req['status']?.toString(),
    );
  }
}

class QpDownloadsPayload {
  const QpDownloadsPayload({
    required this.online,
    required this.items,
    this.message = '',
  });

  final bool online;
  final List<QpDownloadTask> items;
  final String message;
}

class QpEventItem {
  const QpEventItem({
    required this.id,
    required this.action,
    required this.actorName,
    this.createdAt,
    this.detail = const {},
  });

  final int id;
  final String action;
  final String actorName;
  final String? createdAt;
  final Map<String, dynamic> detail;

  String get displayText {
    const map = {
      'created': '提交求片',
      'vote': '同求',
      'unvote': '撤回同求',
      'approve': '批准',
      'approved': '批准',
      'reject': '拒绝',
      'rejected': '拒绝',
      'reopen': '重新打开',
      'reopened': '重新打开',
      'mark_done': '标记已入库',
      'done': '已入库',
      'auto_done': '片库检测到，已入库',
      'note': '内部备注',
      'user_message': '给求片人留言',
      'resources': '搜索资源',
      'search_resources': '搜索资源',
      'push_dry_run': '演练推送',
      'push_live': '推送下载',
      'direct_push_dry_run': '直接演练推送',
      'direct_push_live': '直接推送种子',
      'cancelled': '已撤回',
      'progress': '下载进度',
    };
    final base = map[action] ?? action;
    if (action == 'reject' || action == 'rejected') {
      return '$base：${detail['reason'] ?? ''}';
    }
    if (action == 'user_message') {
      return '$base：${detail['message'] ?? ''}';
    }
    if (action.contains('push')) {
      final lib = (detail['library_name'] ?? '').toString();
      final nm = (detail['name'] ?? '').toString();
      return '$base${lib.isNotEmpty ? ' → $lib' : ''}${nm.isNotEmpty ? ' · $nm' : ''}';
    }
    if (action.contains('resources')) {
      return '$base（${detail['result_count'] ?? 0} 条）';
    }
    return base;
  }

  factory QpEventItem.fromJson(Map<String, dynamic> j) {
    return QpEventItem(
      id: _asInt(j['id']) ?? 0,
      action: (j['action'] ?? '').toString(),
      actorName: (j['actor_name'] ?? '').toString(),
      createdAt: j['created_at']?.toString(),
      detail: _asMap(j['detail']),
    );
  }
}

/// 管理员搜种子预设上下文（从求片详情、管理队列或搜索页带入）
class AdminTorrentSearchContext {
  const AdminTorrentSearchContext({
    this.keyword,
    this.mediaType = 'all',
    this.tmdbId,
    this.title,
    this.originalTitle,
    this.tmdbTitle,
    this.year,
    this.poster,
    this.season,
    this.inLibrary = false,
    this.following = false,
    this.followQuality,
  });

  final String? keyword;
  final String mediaType;
  final int? tmdbId;
  final String? title;
  final String? originalTitle;
  final String? tmdbTitle;
  final int? year;
  final String? poster;
  final int? season;
  final bool inLibrary;
  final bool following;
  final String? followQuality;
}
