import 'package:dongwen/models/media_models.dart';
import 'package:dongwen/models/server_profile.dart';
import 'package:dongwen/providers/app_state.dart';
import 'package:dongwen/screens/diy_zone_screen.dart';
import 'package:dongwen/services/dongwen_api.dart';
import 'package:dongwen/services/media_adapter.dart';
import 'package:dongwen/theme/dongwen_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakeDiyAdapter extends MediaServerAdapter {
  _FakeDiyAdapter(this.items, {required this.profile});

  final List<MediaItem> items;

  @override
  final ServerProfile profile;

  @override
  Future<List<MediaLibrary>> getLibraries() async => const [
        MediaLibrary(id: 'diy', name: 'DIY专区', collectionType: 'mixed'),
      ];

  @override
  Future<List<MediaItem>> getContinueWatching({int limit = 20}) async =>
      const [];

  @override
  Future<List<MediaItem>> getLatestItems({
    String? parentId,
    int limit = 20,
  }) async =>
      items.take(limit).toList();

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
    return PagedItems(items: items, totalCount: items.length);
  }

  @override
  Future<MediaItem> getItemDetail(String itemId) async =>
      items.firstWhere((e) => e.id == itemId, orElse: () => items.first);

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

class _FakePortalApi extends DongwenPortalApi {
  _FakePortalApi(this.payload);

  final DiyZonePayload? payload;

  @override
  Future<DiyZonePayload?> fetchDiyZone(String portalToken) async => payload;
}

class _FakeDiyAppState extends AppState {
  _FakeDiyAppState(this._adapter, this._profile);

  final MediaServerAdapter _adapter;
  final ServerProfile _profile;

  @override
  MediaServerAdapter? get adapter => _adapter;

  @override
  ServerProfile? get activeProfile => _profile;
}

ServerProfile _dongwenProfile({required bool premium}) {
  return ServerProfile(
    id: 'dw_1',
    name: '冬温账号',
    type: ServerType.dongwen,
    serverUrl: 'https://cdn.dongwen.cc',
    username: 'tester',
    userId: 'u1',
    accessToken: 'emby_tok',
    dongwen: DongwenAccountMeta(
      portalToken: 'portal_tok',
      username: 'tester',
      planTier: premium ? 'premium' : 'lite',
      lines: [
        DongwenLine(
          key: premium ? 'premium' : 'lite',
          name: premium ? '三网优化' : '春川直连',
          url: premium ? 'https://cdn.dongwen.cc' : 'https://stream.dongwen.cc',
        ),
      ],
      activeLineKey: premium ? 'premium' : 'lite',
    ),
  );
}

List<MediaItem> _sampleDiyItems() => const [
      MediaItem(
        id: 'diy_1',
        name: '迷鼠',
        type: MediaItemType.movie,
        year: 2026,
        communityRating: 7.4,
        overview: '高码 DIY 精校中字精选。',
        genres: ['悬疑', '惊悚'],
        path:
            '/mnt/share/DIY专区/Mouse (2026)/Mouse.2026.2160p.AMZN.WEB-DL.DV.DDP5.1-DIY.mkv',
        parentId: 'diy',
        dateCreated: '2026-12-29T12:00:00Z',
      ),
      MediaItem(
        id: 'diy_2',
        name: '沙丘 2',
        type: MediaItemType.movie,
        year: 2024,
        communityRating: 8.6,
        overview: '4K UHD 蓝光原盘无损 REMUX 典藏。',
        genres: ['科幻', '冒险'],
        path:
            '/mnt/share/DIY专区/Dune2/Dune.Part.Two.2024.2160p.UHD.BluRay.REMUX.DV.TrueHD.Atmos-DIY.mkv',
        parentId: 'diy',
        isRemux: true,
        dateCreated: '2026-12-28T10:00:00Z',
      ),
      MediaItem(
        id: 'diy_3',
        name: '赛博朋克：边缘行者',
        type: MediaItemType.series,
        year: 2022,
        communityRating: 8.5,
        overview: '精压双语高码典藏动画。',
        genres: ['动画', '科幻'],
        path: '/mnt/share/DIY专区/赛博朋克：边缘行者 (2022)/ep01.1080p.DIY.mkv',
        parentId: 'diy',
        dateCreated: '2026-12-27T08:00:00Z',
      ),
    ];

void main() {
  group('Atelier DIY Zone screen', () {
    testWidgets(
      'syncs portal /api/media/diy metadata, switches spotlight & filters tabs cleanly (desktop)',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final profile = _dongwenProfile(premium: true);
        final items = _sampleDiyItems();
        final adapter = _FakeDiyAdapter(items, profile: profile);
        final appState = _FakeDiyAppState(adapter, profile);
        final portalApi = _FakePortalApi(
          const DiyZonePayload(
            libraryId: 'diy',
            total: 3,
            updatedAt: '12-29',
            canPlay: true,
            items: [
              DiyZoneItemMeta(
                embyId: 'diy_1',
                name: '迷鼠',
                type: 'Movie',
                category: 'webdl',
                specLine: '4K · 双语字幕 · 杜比视界 · DD+',
                year: 2026,
                rating: 7.4,
              ),
              DiyZoneItemMeta(
                embyId: 'diy_2',
                name: '沙丘 2',
                type: 'Movie',
                category: 'remux',
                specLine: '4K · 双语字幕 · 杜比视界 · TrueHD Atmos',
                year: 2024,
                rating: 8.6,
              ),
              DiyZoneItemMeta(
                embyId: 'diy_3',
                name: '赛博朋克：边缘行者',
                type: 'Series',
                category: 'encode',
                specLine: '1080P · 双语字幕',
                year: 2022,
                rating: 8.5,
                episodeCount: 10,
              ),
            ],
          ),
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: DongwenTheme.dark(),
            home: DiyZoneScreen(
              appState: appState,
              library: const MediaLibrary(id: 'diy', name: 'DIY专区'),
              portalApi: portalApi,
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const ValueKey('diy_masthead_wordmark')), findsOneWidget);
        expect(find.text('DIY 专区'), findsWidgets);
        expect(find.text('12-29 更新'), findsOneWidget);
        expect(find.text('开始放映'), findsOneWidget);
        expect(find.text('01/03'), findsOneWidget);

        // Step spotlight carousel to second curated title
        await tester.tap(find.byKey(const ValueKey('diy_spotlight_next')));
        await tester.pumpAndSettle();
        expect(find.text('02/03'), findsOneWidget);
        expect(
          find.text('4K · 双语字幕 · 杜比视界 · TrueHD Atmos'),
          findsOneWidget,
        );

        // Filter to REMUX tab
        await tester.tap(find.byKey(const ValueKey('diy_tab_remux')));
        await tester.pumpAndSettle();
        expect(find.text('REMUX 原盘'), findsOneWidget);
        expect(find.text('1 部'), findsOneWidget);
        expect(find.text('沙丘 2'), findsWidgets);
      },
    );

    testWidgets(
      'non-premium account sees preview mode and tapping play opens frosted upgrade sheet (mobile)',
      (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final profile = _dongwenProfile(premium: false);
        final items = _sampleDiyItems();
        final adapter = _FakeDiyAdapter(items, profile: profile);
        final appState = _FakeDiyAppState(adapter, profile);
        // Null portal payload tests local fallback classification cleanly too!
        final portalApi = _FakePortalApi(null);

        await tester.pumpWidget(
          MaterialApp(
            theme: DongwenTheme.dark(),
            home: DiyZoneScreen(
              appState: appState,
              library: const MediaLibrary(id: 'diy', name: 'DIY专区'),
              portalApi: portalApi,
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('三网优化 · 预览'), findsOneWidget);
        expect(find.text('解锁'), findsOneWidget);

        await tester.ensureVisible(
          find.byKey(const ValueKey('diy_spotlight_play_btn')),
        );
        await tester.tap(find.byKey(const ValueKey('diy_spotlight_play_btn')));
        await tester.pumpAndSettle();

        expect(find.text('升级三网优化，解锁典藏片库'), findsOneWidget);
        expect(find.text('前往官网升级三网优化'), findsOneWidget);
      },
    );
  });
}
