enum MediaItemType {
  movie,
  series,
  season,
  episode,
  boxSet,
  unknown;

  bool get isPlayable => this == movie || this == episode;

  String get label {
    switch (this) {
      case MediaItemType.movie:
        return '电影';
      case MediaItemType.series:
        return '剧集';
      case MediaItemType.season:
        return '季';
      case MediaItemType.episode:
        return '集';
      case MediaItemType.boxSet:
        return '合集';
      case MediaItemType.unknown:
        return '媒体';
    }
  }
}

class MediaLibrary {
  const MediaLibrary({
    required this.id,
    required this.name,
    this.collectionType = '',
    this.imageUrl,
  });

  final String id;
  final String name;
  final String collectionType;
  final String? imageUrl;

  bool get isRemuxLibrary =>
      name.toUpperCase().contains('REMUX') || name.contains('原盘');

  bool get isDiyLibrary =>
      id == 'diy' || name.toUpperCase().contains('DIY');

  bool get isBoxSetLibrary => collectionType.trim().toLowerCase() == 'boxsets';
}

class MediaTrack {
  const MediaTrack({
    required this.index,
    required this.type,
    required this.title,
    this.language = '',
    this.codec = '',
    this.isDefault = false,
    this.isExternal = false,
    this.deliveryUrl,
    this.channels,
    this.width,
    this.height,
    this.videoRange,
    this.colorSpace = '',
    this.colorTransfer = '',
    this.colorPrimaries = '',
    this.dvProfile,
    this.frameRate,
  });

  final int index;

  /// video | audio | subtitle
  final String type;
  final String title;
  final String language;
  final String codec;
  final bool isDefault;
  final bool isExternal;
  final String? deliveryUrl;
  final int? channels;
  final int? width;
  final int? height;
  final String? videoRange;
  final String colorSpace;
  final String colorTransfer;
  final String colorPrimaries;
  final int? dvProfile;

  /// 视频帧率（服务端元数据，如 23.976 / 24 / 25 / 30 / 50 / 60），未知时为 null
  final double? frameRate;

  String get displayLabel {
    final parts = <String>[];
    if (title.isNotEmpty) parts.add(title);
    if (language.isNotEmpty &&
        !title.toLowerCase().contains(language.toLowerCase())) {
      parts.add(language.toUpperCase());
    }
    if (codec.isNotEmpty &&
        !title.toLowerCase().contains(codec.toLowerCase())) {
      parts.add(codec.toUpperCase());
    }
    if (channels != null && channels! > 0) {
      parts.add(
        channels == 6
            ? '5.1'
            : channels == 8
                ? '7.1'
                : '${channels}ch',
      );
    }
    return parts.isEmpty ? '轨道 #$index' : parts.join(' · ');
  }
}

class MediaSourceInfo {
  const MediaSourceInfo({
    required this.id,
    required this.name,
    required this.container,
    required this.streamUrl,
    this.sizeBytes,
    this.bitrate,
    this.runtimeTicks,
    this.path = '',
    this.videoTracks = const [],
    this.audioTracks = const [],
    this.subtitleTracks = const [],
    this.headers = const {},
  });

  final String id;
  final String name;
  final String container;
  final String streamUrl;
  final int? sizeBytes;

  /// Bits per second (bps)
  final int? bitrate;

  /// Emby ticks (10,000,000 ticks = 1s), used to estimate bitrate if server omits Bitrate
  final int? runtimeTicks;
  final String path;
  final List<MediaTrack> videoTracks;
  final List<MediaTrack> audioTracks;
  final List<MediaTrack> subtitleTracks;
  final Map<String, String> headers;

  String get _metaUpper => '$name $path'.toUpperCase();

  bool get isRemux {
    final u = _metaUpper;
    return u.contains('REMUX') || u.contains('BDMV') || u.contains('原盘');
  }

  bool get is4K => resolutionTag == '4K';

  String get resolutionTag {
    final w = videoTracks.isNotEmpty ? (videoTracks.first.width ?? 0) : 0;
    final h = videoTracks.isNotEmpty ? (videoTracks.first.height ?? 0) : 0;
    if (w >= 3800 || h >= 2100) return '4K';
    if (w >= 1900 || h >= 1000) return '1080P';
    if (w >= 1200 || h >= 700) return '720P';
    final u = _metaUpper;
    if (RegExp(r'(^|[^0-9A-Z])(2160P|4K|UHD)([^0-9A-Z]|$)').hasMatch(u)) {
      return '4K';
    }
    if (RegExp(r'(^|[^0-9A-Z])(1080P|1080I|FHD)([^0-9A-Z]|$)').hasMatch(u)) {
      return '1080P';
    }
    if (RegExp(r'(^|[^0-9A-Z])720P([^0-9A-Z]|$)').hasMatch(u)) {
      return '720P';
    }
    return '';
  }

  bool get hasDolbyVision {
    if (videoTracks.isNotEmpty) {
      final r = (videoTracks.first.videoRange ?? '').toUpperCase();
      final t = videoTracks.first.title.toUpperCase();
      if (r.contains('DOVI') ||
          r.contains('DOLBY') ||
          t.contains('DOLBY VISION') ||
          t.contains('DOVI')) {
        return true;
      }
    }
    final u = _metaUpper;
    return RegExp(
      r'(^|[^0-9A-Z])(DOVI|DV|DOLBY[\s.\-_]*VISION)([^0-9A-Z]|$)',
    ).hasMatch(u);
  }

  /// 是否为无 HDR10 兼容层的纯杜比视界 Profile 5（IPTPQc2 色彩空间）。
  /// 在 Android MediaCodec 硬解下，FFmpeg hevc_mediacodec 无法透传 DV RPU 侧数据，
  /// 需由 libmpv 软解 + libplacebo (gpu-next) 完成色彩重塑以彻底消除绿紫偏色。
  bool get isDolbyVisionProfile5 {
    if (!hasDolbyVision) return false;
    if (videoTracks.isEmpty) {
      final u = _metaUpper;
      return !u.contains('HDR10') && !u.contains('HLG') && !u.contains('HDR');
    }
    final v = videoTracks.first;
    if (v.dvProfile == 5) return true;
    if (v.dvProfile != null && v.dvProfile != 5) return false;
    final vr = (v.videoRange ?? '').toUpperCase();
    if (vr.contains('HDR10') || vr.contains('HLG') || vr.contains('SDR')) {
      return false;
    }
    final cs = v.colorSpace.toLowerCase();
    final ct = v.colorTransfer.toLowerCase();
    if (cs.contains('bt2020') ||
        ct.contains('smpte2084') ||
        ct.contains('arib-std-b67')) {
      return false;
    }
    return true;
  }

  String get hdrTag {
    if (videoTracks.isNotEmpty) {
      final r = (videoTracks.first.videoRange ?? '').toUpperCase();
      final t = videoTracks.first.title.toUpperCase();
      final comb = '$r $t';
      if (comb.contains('HDR10+')) return 'HDR10+';
      if (comb.contains('HDR10')) return 'HDR10';
      if (comb.contains('HLG')) return 'HLG';
      if (comb.contains('HDR')) return 'HDR';
    }
    final u = _metaUpper;
    if (u.contains('HDR10+') || u.contains('HDR10PLUS')) return 'HDR10+';
    if (RegExp(r'(^|[^0-9A-Z])HDR10([^0-9A-Z]|$)').hasMatch(u)) return 'HDR10';
    if (RegExp(r'(^|[^0-9A-Z])HLG([^0-9A-Z]|$)').hasMatch(u)) return 'HLG';
    if (RegExp(r'(^|[^0-9A-Z])HDR([^0-9A-Z]|$)').hasMatch(u)) return 'HDR';
    return '';
  }

  String get videoRangeTag {
    if (hasDolbyVision) return 'DV';
    return hdrTag;
  }

  String get videoCodecTag {
    if (videoTracks.isNotEmpty && videoTracks.first.codec.isNotEmpty) {
      final c = videoTracks.first.codec.toUpperCase();
      if (c == 'H265' || c == 'HEVC') return 'HEVC';
      if (c == 'H264' || c == 'AVC') return 'AVC';
      return c;
    }
    final u = _metaUpper;
    if (RegExp(r'(^|[^0-9A-Z])(HEVC|H\.?265|X265)([^0-9A-Z]|$)').hasMatch(u)) {
      return 'HEVC';
    }
    if (RegExp(r'(^|[^0-9A-Z])AV1([^0-9A-Z]|$)').hasMatch(u)) return 'AV1';
    if (RegExp(r'(^|[^0-9A-Z])(AVC|H\.?264|X264)([^0-9A-Z]|$)').hasMatch(u)) {
      return 'AVC';
    }
    if (u.contains('VC-1') || u.contains('VC1')) return 'VC-1';
    return '';
  }

  bool get hasAtmos {
    for (final a in audioTracks) {
      if (a.title.toUpperCase().contains('ATMOS')) return true;
    }
    return _metaUpper.contains('ATMOS');
  }

  String get audioTag {
    if (audioTracks.isNotEmpty) {
      final a = audioTracks.first;
      final t = a.title.toUpperCase();
      final c = a.codec.toUpperCase();
      final ch = a.channels == 8
          ? ' 7.1'
          : (a.channels == 6 ? ' 5.1' : '');
      if (t.contains('ATMOS')) return 'ATMOS';
      if (c.contains('TRUEHD') || t.contains('TRUEHD')) return 'TrueHD$ch';
      if (t.contains('DTS-HD') || t.contains('DTSHD')) return 'DTS-HD$ch';
      if (c.contains('DTS')) return 'DTS$ch';
      if (c.contains('EAC3') || c.contains('DDP')) return 'DD+$ch';
      if (c.contains('AC3')) return 'DD$ch';
      if (c.isNotEmpty) return '$c$ch';
    }
    final u = _metaUpper;
    if (u.contains('ATMOS')) return 'ATMOS';
    if (u.contains('TRUEHD')) {
      return u.contains('7.1') ? 'TrueHD 7.1' : 'TrueHD';
    }
    if (u.contains('DTS-HD') || u.contains('DTSHD')) {
      return u.contains('7.1') ? 'DTS-HD 7.1' : 'DTS-HD MA';
    }
    if (u.contains('DTS-X') || u.contains('DTS:X')) return 'DTS:X';
    if (RegExp(r'(^|[^0-9A-Z])DTS([^0-9A-Z]|$)').hasMatch(u)) {
      return u.contains('5.1') ? 'DTS 5.1' : 'DTS';
    }
    if (u.contains('DDP') || u.contains('DD+') || u.contains('EAC3')) {
      return u.contains('5.1') ? 'DD+ 5.1' : 'DD+';
    }
    if (u.contains('LPCM')) return u.contains('5.1') ? 'LPCM 5.1' : 'LPCM';
    if (u.contains('FLAC')) return 'FLAC';
    if (RegExp(r'(^|[^0-9A-Z])(AC3|DD5\.1)([^0-9A-Z]|$)').hasMatch(u)) {
      return 'DD 5.1';
    }
    if (RegExp(r'(^|[^0-9A-Z])AAC([^0-9A-Z]|$)').hasMatch(u)) return 'AAC';
    return '';
  }

  String get sourceTypeTag {
    if (isRemux) return 'REMUX';
    final u = _metaUpper;
    if (u.contains('BLURAY') || u.contains('BLU-RAY') || u.contains('BDRIP')) {
      return 'Blu-ray';
    }
    if (u.contains('WEB-DL') || u.contains('WEBDL')) return 'WEB-DL';
    if (u.contains('WEBRIP')) return 'WEBRip';
    return '';
  }

  /// Actual or estimated average bitrate in bits/sec
  int? get effectiveBitrateBps {
    if (bitrate != null && bitrate! > 0) return bitrate;
    if (sizeBytes != null &&
        sizeBytes! > 0 &&
        runtimeTicks != null &&
        runtimeTicks! > 10000000) {
      final seconds = runtimeTicks! / 10000000.0;
      if (seconds > 30) {
        return ((sizeBytes! * 8) / seconds).round();
      }
    }
    return null;
  }

  String get bitrateLabel {
    final bps = effectiveBitrateBps;
    if (bps == null || bps <= 0) return '';
    final mbps = bps / 1000000.0;
    if (mbps >= 1.0) {
      return '${mbps.toStringAsFixed(mbps >= 20 ? 1 : 2)} Mbps';
    }
    return '${(bps / 1000.0).round()} kbps';
  }

  String get sizeLabel {
    if (sizeBytes == null || sizeBytes! <= 0) return '';
    final gb = sizeBytes! / (1024 * 1024 * 1024);
    if (gb >= 1) return '${gb.toStringAsFixed(gb >= 10 ? 1 : 2)} GB';
    final mb = sizeBytes! / (1024 * 1024);
    return '${mb.toStringAsFixed(0)} MB';
  }

  String get versionSummary {
    final parts = <String>[
      if (resolutionTag.isNotEmpty) resolutionTag,
      if (isRemux)
        'REMUX'
      else if (sourceTypeTag.isNotEmpty)
        sourceTypeTag,
      if (hasDolbyVision) '杜比视界',
      if (hdrTag.isNotEmpty) hdrTag,
      if (bitrateLabel.isNotEmpty) bitrateLabel,
      if (sizeLabel.isNotEmpty) sizeLabel,
    ];
    if (parts.isEmpty) return name.isNotEmpty ? name : container.toUpperCase();
    return parts.join(' · ');
  }
}

class MediaPerson {
  const MediaPerson({
    required this.id,
    required this.name,
    this.role = '',
    this.type = 'Actor',
    this.imageUrl,
  });

  final String id;
  final String name;
  final String role;
  final String type;
  final String? imageUrl;
}

class MediaItem {
  const MediaItem({
    required this.id,
    required this.name,
    required this.type,
    this.originalTitle = '',
    this.tagline = '',
    this.overview = '',
    this.year,
    this.communityRating,
    this.officialRating = '',
    this.genres = const [],
    this.studios = const [],
    this.people = const [],
    this.posterUrl,
    this.backdropUrl,
    this.logoUrl,
    this.thumbUrl,
    this.primaryAspectRatio,
    this.runtimeTicks,
    this.playbackPositionTicks = 0,
    this.played = false,
    this.isFavorite = false,
    this.seriesId,
    this.seriesName,
    this.seasonId,
    this.seasonNumber,
    this.episodeNumber,
    this.mediaSources = const [],
    this.isRemux = false,
    this.videoTag = '',
    this.path = '',
    this.parentId = '',
    this.dateCreated = '',
  });

  final String id;
  final String name;
  final MediaItemType type;
  final String originalTitle;
  final String tagline;
  final String overview;
  final int? year;
  final double? communityRating;
  final String officialRating;
  final List<String> genres;
  final List<String> studios;
  final List<MediaPerson> people;
  final String? posterUrl;
  final String? backdropUrl;
  final String? logoUrl;
  final String? thumbUrl;
  final double? primaryAspectRatio;

  /// Emby ticks (1 tick = 100ns; 10,000,000 ticks = 1s)
  final int? runtimeTicks;
  final int playbackPositionTicks;
  final bool played;
  final bool isFavorite;

  final String? seriesId;
  final String? seriesName;
  final String? seasonId;
  final int? seasonNumber;
  final int? episodeNumber;

  final List<MediaSourceInfo> mediaSources;
  final bool isRemux;
  final String videoTag;
  final String path;
  final String parentId;
  final String dateCreated;

  bool get isDiyItem =>
      parentId == 'diy' ||
      path.contains('/DIY专区/') ||
      path.endsWith('/DIY专区') ||
      mediaSources.any((s) => s.path.contains('/DIY专区/'));

  /// 升级 Emby / Jellyfin 图片 URL 的 maxWidth / quality，供全屏 Hero 舞台按高清分辨率加载，
  /// 不影响列表小海报的轻量 480px 缩略图缓存。非 maxWidth 风格 URL（如 Plex）原样返回。
  static String upgradeImageUrlResolution(
    String url, {
    int minMaxWidth = 1080,
    int quality = 92,
  }) {
    final uri = Uri.tryParse(url);
    if (uri == null || !uri.queryParameters.containsKey('maxWidth')) {
      return url;
    }
    final nextParams = Map<String, String>.from(uri.queryParameters);
    final curW = int.tryParse(nextParams['maxWidth'] ?? '') ?? 0;
    if (curW < minMaxWidth) {
      nextParams['maxWidth'] = '$minMaxWidth';
    }
    final curQ = int.tryParse(nextParams['quality'] ?? '') ?? 0;
    if (curQ > 0 && curQ < quality) {
      nextParams['quality'] = '$quality';
    }
    return uri.replace(queryParameters: nextParams).toString();
  }

  /// 是否拥有适合手机竖屏 Hero（~2:3）的竖版主海报
  bool get hasPortraitPoster {
    if (posterUrl == null || posterUrl!.isEmpty) return false;
    if (type == MediaItemType.episode) return false;
    if (primaryAspectRatio != null && primaryAspectRatio! > 1.05) {
      return false;
    }
    return true;
  }

  /// 手机竖屏 Hero / 详情页顶部主视觉图：优先 1440px / Q95 超清竖版海报（匹配旗舰 3x-3.5x 屏原生像素），
  /// 缺失或为横图时退回超清横版剧照。
  String? get portraitHeroUrl {
    if (hasPortraitPoster) {
      return upgradeImageUrlResolution(
        posterUrl!,
        minMaxWidth: 1440,
        quality: 95,
      );
    }
    if (backdropUrl != null && backdropUrl!.isNotEmpty) {
      return upgradeImageUrlResolution(
        backdropUrl!,
        minMaxWidth: 1920,
        quality: 94,
      );
    }
    return posterUrl;
  }

  /// 桌面端 / 平板横屏 Hero 主视觉图：优先 1920px / Q94 超清 16:9 横版剧照
  String? get landscapeHeroUrl {
    if (backdropUrl != null && backdropUrl!.isNotEmpty) {
      return upgradeImageUrlResolution(
        backdropUrl!,
        minMaxWidth: 1920,
        quality: 94,
      );
    }
    if (posterUrl != null && posterUrl!.isNotEmpty) {
      return upgradeImageUrlResolution(
        posterUrl!,
        minMaxWidth: 1440,
        quality: 95,
      );
    }
    return null;
  }

  Duration get runtime =>
      Duration(milliseconds: ((runtimeTicks ?? 0) ~/ 10000));

  Duration get playbackPosition =>
      Duration(milliseconds: (playbackPositionTicks ~/ 10000));

  double get progress {
    if (runtimeTicks == null || runtimeTicks! <= 0) return 0;
    return (playbackPositionTicks / runtimeTicks!).clamp(0.0, 1.0);
  }

  String get displayTitle {
    if (type == MediaItemType.episode &&
        seriesName != null &&
        seriesName!.isNotEmpty) {
      final se = episodeCode;
      return se.isNotEmpty ? '$seriesName · $se' : '$seriesName · $name';
    }
    return name;
  }

  String get episodeCode {
    if (seasonNumber != null && episodeNumber != null) {
      return 'S${seasonNumber.toString().padLeft(2, '0')}E${episodeNumber.toString().padLeft(2, '0')}';
    }
    if (episodeNumber != null) {
      return 'E${episodeNumber.toString().padLeft(2, '0')}';
    }
    return '';
  }

  String get runtimeText {
    final mins = runtime.inMinutes;
    if (mins <= 0) return '';
    if (mins >= 60) {
      final h = mins ~/ 60;
      final m = mins % 60;
      return m > 0 ? '$h小时$m分钟' : '$h小时';
    }
    return '$mins分钟';
  }
}

class PlaybackInfoResult {
  const PlaybackInfoResult({
    required this.itemId,
    required this.sources,
    this.playSessionId = '',
  });

  final String itemId;
  final List<MediaSourceInfo> sources;
  final String playSessionId;

  MediaSourceInfo? get primarySource => sources.isNotEmpty ? sources.first : null;
}

class PagedItems {
  const PagedItems({
    required this.items,
    required this.totalCount,
  });

  final List<MediaItem> items;
  final int totalCount;
}
