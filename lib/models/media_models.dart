enum MediaItemType {
  movie,
  series,
  season,
  episode,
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

  String get displayLabel {
    final parts = <String>[];
    if (title.isNotEmpty) parts.add(title);
    if (language.isNotEmpty && !title.toLowerCase().contains(language.toLowerCase())) {
      parts.add(language.toUpperCase());
    }
    if (codec.isNotEmpty && !title.toLowerCase().contains(codec.toLowerCase())) {
      parts.add(codec.toUpperCase());
    }
    if (channels != null && channels! > 0) {
      parts.add(channels == 6
          ? '5.1'
          : channels == 8
              ? '7.1'
              : '${channels}ch');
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
  final int? bitrate;
  final String path;
  final List<MediaTrack> videoTracks;
  final List<MediaTrack> audioTracks;
  final List<MediaTrack> subtitleTracks;
  final Map<String, String> headers;

  bool get isRemux {
    final upper = '$name $path'.toUpperCase();
    return upper.contains('REMUX') || upper.contains('BDMV') || upper.contains('原盘');
  }

  String get resolutionTag {
    final w = videoTracks.isNotEmpty ? (videoTracks.first.width ?? 0) : 0;
    final h = videoTracks.isNotEmpty ? (videoTracks.first.height ?? 0) : 0;
    if (w >= 3800 || h >= 2100) return '4K';
    if (w >= 1900 || h >= 1000) return '1080P';
    if (w >= 1200 || h >= 700) return '720P';
    return '';
  }

  String get videoRangeTag {
    if (videoTracks.isEmpty) return '';
    final r = (videoTracks.first.videoRange ?? '').toUpperCase();
    if (r.contains('DOVI') || r.contains('DOLBY')) return 'DV';
    if (r.contains('HDR')) return 'HDR';
    return '';
  }

  String get sizeLabel {
    if (sizeBytes == null || sizeBytes! <= 0) return '';
    final gb = sizeBytes! / (1024 * 1024 * 1024);
    if (gb >= 1) return '${gb.toStringAsFixed(gb >= 10 ? 1 : 2)} GB';
    final mb = sizeBytes! / (1024 * 1024);
    return '${mb.toStringAsFixed(0)} MB';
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
