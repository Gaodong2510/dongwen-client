import '../models/media_models.dart';
import '../models/server_profile.dart';

class AuthResult {
  const AuthResult({
    required this.accessToken,
    required this.userId,
    required this.username,
    this.serverName = '',
  });

  final String accessToken;
  final String userId;
  final String username;
  final String serverName;
}

/// 统一媒体服务端抽象层：冬温官方 / Emby / Jellyfin / Plex 全部实现此接口
abstract class MediaServerAdapter {
  ServerProfile get profile;

  Future<List<MediaLibrary>> getLibraries();

  Future<List<MediaItem>> getContinueWatching({int limit = 20});

  Future<List<MediaItem>> getLatestItems({String? parentId, int limit = 20});

  Future<PagedItems> getItems({
    String? parentId,
    int startIndex = 0,
    int limit = 40,
    String sortBy = 'DateCreated',
    String sortOrder = 'Descending',
    String? searchTerm,
    bool? onlyFavorites,
    String? includeItemTypes,
  });

  Future<MediaItem> getItemDetail(String itemId);

  Future<List<MediaItem>> getSimilarItems(MediaItem item, {int limit = 12});

  Future<List<MediaItem>> getSeasons(String seriesId);

  Future<List<MediaItem>> getEpisodes(String seriesId, {String? seasonId});

  Future<PlaybackInfoResult> getPlaybackInfo(
    String itemId, {
    String? mediaSourceId,
  });

  Future<void> reportPlaybackStart({
    required String itemId,
    required String mediaSourceId,
    required String playSessionId,
    required Duration position,
  });

  Future<void> reportPlaybackProgress({
    required String itemId,
    required String mediaSourceId,
    required String playSessionId,
    required Duration position,
    required Duration duration,
    required bool isPaused,
  });

  Future<void> reportPlaybackStopped({
    required String itemId,
    required String mediaSourceId,
    required String playSessionId,
    required Duration position,
    required Duration duration,
  });

  Future<bool> setFavorite(String itemId, bool isFavorite);

  Map<String, String> get imageHeaders => const {};
}
