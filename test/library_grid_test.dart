import 'package:dongwen/models/media_models.dart';
import 'package:dongwen/models/server_profile.dart';
import 'package:dongwen/providers/app_state.dart';
import 'package:dongwen/screens/library_screen.dart';
import 'package:dongwen/services/media_adapter.dart';
import 'package:dongwen/theme/dongwen_theme.dart';
import 'package:dongwen/widgets/cinema_motion.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakeLibraryAdapter extends MediaServerAdapter {
  _FakeLibraryAdapter(this.items);

  final List<MediaItem> items;
  String? lastParentId;
  String lastSortBy = 'DateCreated';
  bool? lastOnlyFavorites;

  @override
  ServerProfile get profile => const ServerProfile(
        id: 'p1',
        name: 'Test',
        type: ServerType.dongwen,
        serverUrl: 'https://example.test',
        username: 'tester',
        userId: 'u1',
        accessToken: 'tok',
      );

  @override
  Future<List<MediaLibrary>> getLibraries() async => const [
        MediaLibrary(id: 'lib_movies', name: '电影', collectionType: 'movies'),
        MediaLibrary(id: 'lib_tv', name: '国产剧', collectionType: 'tvshows'),
      ];

  @override
  Future<List<MediaItem>> getContinueWatching({int limit = 20}) async =>
      const [];

  @override
  Future<List<MediaItem>> getLatestItems({
    String? parentId,
    int limit = 20,
  }) async =>
      const [];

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
    lastParentId = parentId;
    lastSortBy = sortBy;
    lastOnlyFavorites = onlyFavorites;
    final slice = items.skip(startIndex).take(limit).toList();
    return PagedItems(items: slice, totalCount: items.length);
  }

  @override
  Future<MediaItem> getItemDetail(String itemId) async => items.first;

  @override
  Future<List<MediaItem>> getSimilarItems(
    MediaItem item, {
    int limit = 12,
  }) async =>
      const [];

  @override
  Future<List<MediaItem>> getSeasons(String seriesId) async => const [];

  @override
  Future<List<MediaItem>> getEpisodes(
    String seriesId, {
    String? seasonId,
  }) async =>
      const [];

  @override
  Future<PlaybackInfoResult> getPlaybackInfo(
    String itemId, {
    String? mediaSourceId,
  }) async =>
      PlaybackInfoResult(itemId: itemId, playSessionId: 'ps', sources: const []);

  @override
  Future<void> reportPlaybackStart({
    required String itemId,
    required String mediaSourceId,
    required String playSessionId,
    required Duration position,
  }) async {}

  @override
  Future<void> reportPlaybackProgress({
    required String itemId,
    required String mediaSourceId,
    required String playSessionId,
    required Duration position,
    required Duration duration,
    required bool isPaused,
  }) async {}

  @override
  Future<void> reportPlaybackStopped({
    required String itemId,
    required String mediaSourceId,
    required String playSessionId,
    required Duration position,
    required Duration duration,
  }) async {}

  @override
  Future<bool> setFavorite(String itemId, bool isFavorite) async => isFavorite;
}

class _FakeAppState extends AppState {
  _FakeAppState(this._adapter);

  final MediaServerAdapter _adapter;

  @override
  MediaServerAdapter? get adapter => _adapter;
}

List<MediaItem> _sampleItems(int count) {
  return List<MediaItem>.generate(
    count,
    (i) => MediaItem(
      id: 'item_$i',
      name: '测试影片 $i',
      type: i % 3 == 0 ? MediaItemType.series : MediaItemType.movie,
      year: 2020 + (i % 6),
      communityRating: 7.5 + (i % 20) * 0.1,
      overview: '测试简介 #$i',
      isRemux: i % 4 == 0,
    ),
  );
}

void main() {
  test(
    'PlayerPageRoute keeps barrierColor null for Win/Linux HDR MPV pass-through',
    () {
      final route = PlayerPageRoute<void>(builder: (_) => const SizedBox());
      expect(route.barrierColor, isNull);
    },
  );

  group('LibraryScreen pure grid flow', () {
    testWidgets(
      'opens directly in grid view without starfield toggle, supports library switching, smart sort, and favorites',
      (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final adapter = _FakeLibraryAdapter(_sampleItems(24));
        final appState = _FakeAppState(adapter);

        await tester.pumpWidget(
          MaterialApp(
            theme: DongwenTheme.dark(),
            home: Scaffold(
              body: LibraryScreen(appState: appState, isActive: true),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Direct grid view with zero starfield/galaxy toggles
        expect(find.byKey(const ValueKey('library_grid_view')), findsOneWidget);
        expect(find.byType(GridView), findsOneWidget);
        expect(
          find.byKey(const ValueKey('library_galaxy_toggle')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey('starfield_poster_galaxy')),
          findsNothing,
        );
        expect(adapter.lastSortBy, 'DateLastContentAdded');
        expect(find.text('测试影片 0'), findsAtLeastNWidgets(1));

        // Switching to a Movies library defaults to PremiereDate sort
        await tester.tap(find.text('电影'));
        await tester.pumpAndSettle();
        expect(adapter.lastParentId, 'lib_movies');
        expect(adapter.lastSortBy, 'PremiereDate');

        // Switching to a TV library returns to DateLastContentAdded sort
        await tester.tap(find.text('国产剧'));
        await tester.pumpAndSettle();
        expect(adapter.lastParentId, 'lib_tv');
        expect(adapter.lastSortBy, 'DateLastContentAdded');

        // Toggling favorites filters by favorites cleanly
        await tester.tap(find.byKey(const ValueKey('library_favorites_toggle')));
        await tester.pumpAndSettle();
        expect(adapter.lastOnlyFavorites, isTrue);
        expect(find.text('我的收藏'), findsOneWidget);
      },
    );
  });
}
