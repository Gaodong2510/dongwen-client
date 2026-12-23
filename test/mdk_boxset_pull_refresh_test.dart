import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:dongwen/models/media_models.dart';
import 'package:dongwen/models/server_profile.dart';
import 'package:dongwen/player/player_engine.dart';
import 'package:dongwen/providers/app_state.dart';
import 'package:dongwen/screens/collection_screen.dart';
import 'package:dongwen/services/emby_jellyfin_adapter.dart';
import 'package:dongwen/services/media_adapter.dart';
import 'package:dongwen/theme/dongwen_theme.dart';
import 'package:dongwen/widgets/dongwen_pull_refresh.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fvp/mdk.dart' as mdk;

class _MockHttpAdapter implements HttpClientAdapter {
  _MockHttpAdapter(this.handler);
  final Map<String, dynamic> Function(RequestOptions options) handler;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final res = handler(options);
    return ResponseBody.fromString(
      jsonEncode(res['body'] ?? {}),
      (res['status'] as int?) ?? 200,
      headers: {
        Headers.contentTypeHeader: ['application/json; charset=utf-8'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

class _FakeCollectionAdapter extends MediaServerAdapter {
  _FakeCollectionAdapter(this.members);

  final List<MediaItem> members;
  String? lastParentId;
  String? lastIncludeTypes;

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
  Future<List<MediaLibrary>> getLibraries() async => const [];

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
    lastIncludeTypes = includeItemTypes;
    return PagedItems(items: members, totalCount: members.length);
  }

  @override
  Future<MediaItem> getItemDetail(String itemId) async => MediaItem(
        id: itemId,
        name: '宫崎骏（系列）',
        type: MediaItemType.boxSet,
        overview: '吉卜力工作室经典动画合集',
      );

  @override
  Future<List<MediaItem>> getSimilarItems(MediaItem item,
          {int limit = 12}) async =>
      const [];

  @override
  Future<List<MediaItem>> getSeasons(String seriesId) async => const [];

  @override
  Future<List<MediaItem>> getEpisodes(String seriesId,
          {String? seasonId}) async =>
      const [];

  @override
  Future<PlaybackInfoResult> getPlaybackInfo(String itemId,
          {String? mediaSourceId}) async =>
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

void main() {
  group('MdkPlayerEngine seek flags & retry heuristics', () {
    test('uses inCache only when targetMs is inside a buffered range with margin',
        () {
      final ranges = [(startMs: 10000, endMs: 40000)];
      final hit = MdkPlayerEngine.resolveSeekFlags(
        targetMs: 25000,
        bufferedRanges: ranges,
      );
      expect(hit.test(mdk.SeekFlag.inCache), isTrue);

      // Too close to end of buffered range (< 1500ms margin) -> bypass inCache
      final edge = MdkPlayerEngine.resolveSeekFlags(
        targetMs: 39200,
        bufferedRanges: ranges,
      );
      expect(edge.test(mdk.SeekFlag.inCache), isFalse);
      expect(edge.test(mdk.SeekFlag.keyFrame), isTrue);

      // Outside buffered range -> bypass inCache
      final miss = MdkPlayerEngine.resolveSeekFlags(
        targetMs: 55000,
        bufferedRanges: ranges,
      );
      expect(miss.test(mdk.SeekFlag.inCache), isFalse);
      expect(miss.test(mdk.SeekFlag.keyFrame), isTrue);
    });

    test('does not double-seek on valid long-GOP keyframe landing', () {
      // Moved from 10s to 102s when target was 120s (18s GOP gap) -> do NOT retry
      expect(
        MdkPlayerEngine.shouldRetrySeek(
          ret: 102000,
          targetMs: 120000,
          prevPosMs: 10000,
          currentPosMs: 102000,
        ),
        isFalse,
      );

      // Stuck at previous position (10s) when target was 120s -> DO retry
      expect(
        MdkPlayerEngine.shouldRetrySeek(
          ret: 10500,
          targetMs: 120000,
          prevPosMs: 10000,
          currentPosMs: 10500,
        ),
        isTrue,
      );

      // Failed seek (ret < 0) and still far from target -> DO retry
      expect(
        MdkPlayerEngine.shouldRetrySeek(
          ret: -1,
          targetMs: 120000,
          prevPosMs: 10000,
          currentPosMs: 10000,
        ),
        isTrue,
      );
    });
  });

  group('BoxSet / Collection support', () {
    test('MediaLibrary.isBoxSetLibrary detects boxsets collectionType', () {
      const boxLib = MediaLibrary(
        id: '211738',
        name: '合集',
        collectionType: 'boxsets',
      );
      const movieLib = MediaLibrary(
        id: '11556',
        name: '电影',
        collectionType: 'movies',
      );
      expect(boxLib.isBoxSetLibrary, isTrue);
      expect(movieLib.isBoxSetLibrary, isFalse);
    });

    test('EmbyJellyfinAdapter sends IncludeItemTypes=BoxSet and parses BoxSet',
        () async {
      String? capturedTypes;
      final dio = Dio(BaseOptions(baseUrl: 'https://emby.test'));
      dio.httpClientAdapter = _MockHttpAdapter((opts) {
        capturedTypes = opts.queryParameters['IncludeItemTypes']?.toString();
        return {
          'body': {
            'TotalRecordCount': 1,
            'Items': [
              {
                'Id': '224057',
                'Name': '宫崎骏（系列）',
                'Type': 'BoxSet',
                'Overview': '吉卜力经典作品',
              },
            ],
          },
        };
      });

      final adapter = EmbyJellyfinAdapter(
        profile: const ServerProfile(
          id: 's1',
          name: 'Emby',
          type: ServerType.emby,
          serverUrl: 'https://emby.test',
          username: 'tester',
          userId: 'u1',
          accessToken: 'tok',
        ),
        deviceId: 'dev_test',
        dio: dio,
      );

      final page = await adapter.getItems(
        parentId: '211738',
        includeItemTypes: 'BoxSet',
      );
      expect(capturedTypes, 'BoxSet');
      expect(page.totalCount, 1);
      expect(page.items.first.type, MediaItemType.boxSet);
      expect(page.items.first.type.label, '合集');
      expect(page.items.first.type.isPlayable, isFalse);

      await adapter.getItems(parentId: '11556');
      expect(capturedTypes, 'Movie,Series');
    });

    testWidgets('CollectionScreen displays BoxSet members and empty state',
        (tester) async {
      final members = [
        const MediaItem(
          id: 'm1',
          name: '千与千寻',
          type: MediaItemType.movie,
          year: 2001,
        ),
        const MediaItem(
          id: 'm2',
          name: '龙猫',
          type: MediaItemType.movie,
          year: 1988,
        ),
      ];
      final adapter = _FakeCollectionAdapter(members);
      final appState = _FakeAppState(adapter);
      const boxSet = MediaItem(
        id: '224057',
        name: '宫崎骏（系列）',
        type: MediaItemType.boxSet,
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: DongwenTheme.dark(),
          home: CollectionScreen(appState: appState, collection: boxSet),
        ),
      );
      await tester.pumpAndSettle();

      expect(adapter.lastParentId, '224057');
      expect(adapter.lastIncludeTypes, 'Movie,Series');
      expect(find.text('千与千寻'), findsWidgets);
      expect(find.text('龙猫'), findsWidgets);
      expect(find.text('共 2 部'), findsOneWidget);
    });
  });

  group('DongwenPullRefresh', () {
    testWidgets(
        'shows logo & orb on pull, bursts on release without spinner, and shows pending shimmer until refresh finishes',
        (tester) async {
      final refreshCompleter = Completer<void>();
      int refreshCalls = 0;

      await tester.pumpWidget(
        MaterialApp(
          theme: DongwenTheme.dark(),
          home: Scaffold(
            body: DongwenPullRefresh(
              triggerDistance: 72,
              onRefresh: () {
                refreshCalls++;
                return refreshCompleter.future;
              },
              child: ListView.builder(
                physics: const BouncingScrollPhysics(
                  parent: AlwaysScrollableScrollPhysics(),
                ),
                itemCount: 15,
                itemBuilder: (_, i) => ListTile(title: Text('Item $i')),
              ),
            ),
          ),
        ),
      );

      // Start dragging down past triggerDistance
      final gesture = await tester.startGesture(const Offset(200, 120));
      await gesture.moveBy(const Offset(0, 160));
      await tester.pump(const Duration(milliseconds: 50));

      expect(find.byKey(const ValueKey('dongwen_pull_refresh_logo')),
          findsOneWidget);
      expect(find.byKey(const ValueKey('dongwen_pull_refresh_canvas')),
          findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsNothing);

      // Release to trigger drop + burst
      await gesture.up();
      await tester.pump(const Duration(milliseconds: 50));
      expect(refreshCalls, 1);

      // Advance past drop (210ms) + burst (380ms) while onRefresh is still pending
      await tester.pump(const Duration(milliseconds: 220));
      await tester.pump(const Duration(milliseconds: 420));

      // Pending shimmer bar should be shown instead of a spinner
      expect(find.byKey(const ValueKey('dongwen_pull_refresh_pending')),
          findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsNothing);

      // Complete refresh -> pending bar disappears cleanly
      refreshCompleter.complete();
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('dongwen_pull_refresh_pending')),
          findsNothing);
    });

    testWidgets('CollectionScreen shows empty message when BoxSet has no members',
        (tester) async {
      final adapter = _FakeCollectionAdapter(const []);
      final appState = _FakeAppState(adapter);
      const boxSet = MediaItem(
        id: '224057',
        name: '空合集',
        type: MediaItemType.boxSet,
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: DongwenTheme.dark(),
          home: CollectionScreen(appState: appState, collection: boxSet),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('该合集暂无收录影片'), findsOneWidget);
    });
  });
}
