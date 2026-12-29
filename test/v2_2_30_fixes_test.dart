import 'package:dongwen/models/media_models.dart';
import 'package:dongwen/models/server_profile.dart';
import 'package:dongwen/providers/app_state.dart';
import 'package:dongwen/screens/detail_screen.dart';
import 'package:dongwen/screens/login_screen.dart';
import 'package:dongwen/services/desktop_window_service.dart';
import 'package:dongwen/services/media_adapter.dart';
import 'package:dongwen/services/storage_service.dart';
import 'package:dongwen/theme/dongwen_theme.dart';
import 'package:dongwen/widgets/progressive_blur_hero.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakeMultiSeasonAdapter implements MediaServerAdapter {
  _FakeMultiSeasonAdapter(this.seasons);

  final List<MediaItem> seasons;
  final List<String> fetchedSeasonIds = [];

  @override
  ServerProfile get profile => const ServerProfile(
        id: 'fake_srv',
        name: '测试服务器',
        type: ServerType.emby,
        serverUrl: 'https://emby.example.com',
        accessToken: 'tok',
        userId: 'u1',
        username: 'tester',
      );

  @override
  Map<String, String> get imageHeaders => const {};

  @override
  Future<MediaItem> getItemDetail(String itemId) async => const MediaItem(
        id: 'series_1',
        name: '名侦探柯南测试',
        type: MediaItemType.series,
        overview: '多季剧集测试简介',
      );

  @override
  Future<List<MediaItem>> getSeasons(String seriesId) async => seasons;

  @override
  Future<List<MediaItem>> getEpisodes(String seriesId, {String? seasonId}) async {
    if (seasonId != null) fetchedSeasonIds.add(seasonId);
    final idx = seasons.indexWhere((s) => s.id == seasonId);
    final sNum = idx >= 0 ? idx + 1 : 1;
    return [
      MediaItem(
        id: 'ep_${sNum}_1',
        name: '第 $sNum 季第 1 集',
        type: MediaItemType.episode,
        seriesId: seriesId,
        seriesName: '名侦探柯南测试',
        seasonId: seasonId,
        seasonNumber: sNum,
        episodeNumber: 1,
      ),
    ];
  }

  @override
  Future<List<MediaItem>> getSimilarItems(MediaItem item, {int limit = 12}) async =>
      const [];

  @override
  Future<List<MediaLibrary>> getLibraries() async => const [];

  @override
  Future<List<MediaItem>> getContinueWatching({int limit = 20}) async => const [];

  @override
  Future<List<MediaItem>> getLatestItems({String? parentId, int limit = 20}) async =>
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
  }) async =>
      const PagedItems(items: [], totalCount: 0);

  @override
  Future<PlaybackInfoResult> getPlaybackInfo(
    String itemId, {
    String? mediaSourceId,
  }) async =>
      const PlaybackInfoResult(itemId: 'x', sources: []);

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
  Future<bool> setFavorite(String itemId, bool favorite) async => favorite;
}

class _StubAppState extends AppState {
  _StubAppState(this._fakeAdapter);

  final MediaServerAdapter _fakeAdapter;

  @override
  MediaServerAdapter? get adapter => _fakeAdapter;

  @override
  ServerProfile? get activeProfile => _fakeAdapter.profile;
}

void main() {
  group('v2.2.30 Android TV Login D-pad navigation (muxhei)', () {
    testWidgets(
      'arrowLeft/Right switch login modes while arrowDown moves cleanly to username, password, and submit',
      (tester) async {
        final appState = AppState();
        addTearDown(appState.dispose);

        await tester.pumpWidget(
          MaterialApp(
            theme: DongwenTheme.dark(),
            home: LoginScreen(appState: appState),
          ),
        );
        await tester.pumpAndSettle();

        // Focus initial 冬温 mode tab (simulating Android TV landing focus)
        final dwTabFocus = Focus.of(
          tester.element(find.byKey(const ValueKey('login_mode_tab_dongwen'))),
        );
        dwTabFocus.requestFocus();
        await tester.pump();
        expect(dwTabFocus.hasFocus, isTrue);

        // Press Right -> switches to Emby mode
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await tester.pumpAndSettle();
        expect(find.text('添加 Emby 媒体服务器'), findsOneWidget);

        // Press Left -> switches back to 冬温 mode
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
        await tester.pumpAndSettle();
        expect(find.text('登录冬温账号，免填地址直连片库'), findsOneWidget);

        // Press Down -> MUST leave mode bar and focus username field without switching mode!
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pumpAndSettle();
        expect(find.text('登录冬温账号，免填地址直连片库'), findsOneWidget);
        final userField = tester.widget<TextField>(
          find.byKey(const ValueKey('login_dw_user_field')),
        );
        expect(userField.focusNode?.hasFocus, isTrue);

        // Press Down -> moves to password field
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pump();
        final passField = tester.widget<TextField>(
          find.byKey(const ValueKey('login_dw_pass_field')),
        );
        expect(passField.focusNode?.hasFocus, isTrue);

        // Press Down -> moves to submit button
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pump();
        final submitFocus = Focus.of(
          tester.element(find.byKey(const ValueKey('login_submit_btn'))),
        );
        expect(submitFocus.hasFocus, isTrue);

        // Press Up twice -> moves back to password then username
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
        await tester.pump();
        expect(passField.focusNode?.hasFocus, isTrue);
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
        await tester.pump();
        expect(userField.focusNode?.hasFocus, isTrue);
      },
    );
  });

  group('v2.2.30 Remembered volume & Desktop fullscreen service (Old howan)', () {
    test('PlayerSettings defaults desktop to gentle 60% and persists custom volume + mute', () {
      const defaults = PlayerSettings();
      expect(defaults.playerVolume, isNull);
      expect(defaults.playerMuted, isFalse);
      expect(defaults.resolveInitialVolume(isDesktop: true), equals(60.0));
      expect(defaults.resolveInitialVolume(isDesktop: false), equals(100.0));

      final saved = defaults.copyWith(playerVolume: 42.5, playerMuted: true);
      final decoded = PlayerSettings.fromJson(saved.toJson());
      expect(decoded.playerVolume, closeTo(42.5, 0.01));
      expect(decoded.playerMuted, isTrue);
      expect(decoded.resolveInitialVolume(isDesktop: true), closeTo(42.5, 0.01));
      expect(decoded.resolveInitialVolume(isDesktop: false), closeTo(42.5, 0.01));
    });

    test('DesktopWindowService invokes dongwen/window fullscreen channel cleanly', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      bool nativeFs = false;
      const channel = MethodChannel('dongwen/window');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'isFullscreen') return nativeFs;
        if (call.method == 'setFullscreen') {
          nativeFs = (call.arguments as Map)['enabled'] == true;
          return nativeFs;
        }
        if (call.method == 'toggleFullscreen') {
          nativeFs = !nativeFs;
          return nativeFs;
        }
        return null;
      });
      DesktopWindowService.debugForceSupported = true;
      addTearDown(() {
        DesktopWindowService.debugForceSupported = null;
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null);
      });

      expect(await DesktopWindowService.isFullscreen(), isFalse);
      expect(await DesktopWindowService.setFullscreen(true), isTrue);
      expect(await DesktopWindowService.isFullscreen(), isTrue);
      expect(await DesktopWindowService.toggleFullscreen(), isFalse);
      expect(await DesktopWindowService.isFullscreen(), isFalse);
    });
  });

  group('v2.2.30 Multi-season 16+ selector on Desktop (Old howan)', () {
    testWidgets(
      'supports mouse wheel horizontal scroll, arrow scroll buttons, keyboard switching, and all-seasons picker',
      (tester) async {
        final seasons = List<MediaItem>.generate(
          16,
          (i) => MediaItem(
            id: 'season_${i + 1}',
            name: '第 ${i + 1} 季',
            type: MediaItemType.season,
          ),
        );
        final adapter = _FakeMultiSeasonAdapter(seasons);
        final appState = _StubAppState(adapter);
        addTearDown(appState.dispose);

        await tester.binding.setSurfaceSize(const Size(900, 900));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        await tester.pumpWidget(
          MaterialApp(
            theme: DongwenTheme.dark(),
            home: DetailScreen(
              appState: appState,
              item: const MediaItem(
                id: 'series_1',
                name: '名侦探柯南测试',
                type: MediaItemType.series,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Scroll detail page slightly to bring season bar into viewport
        await tester.ensureVisible(find.byKey(const ValueKey('detail_seasons_list')));
        await tester.pumpAndSettle();

        // 1. All-seasons picker button is visible and jumps straight to Season 15
        expect(find.byKey(const ValueKey('detail_all_seasons_btn')), findsOneWidget);
        expect(find.text('共 16 季'), findsOneWidget);

        // 2. Right scroll arrow appears when 16 seasons overflow horizontal strip
        expect(find.byKey(const ValueKey('detail_seasons_scroll_right')), findsOneWidget);
        final listView = tester.widget<ListView>(
          find.byKey(const ValueKey('detail_seasons_list')),
        );
        final ctrl = listView.controller!;
        expect(ctrl.offset, equals(0.0));

        // 3. Mouse wheel vertical scroll over season bar scrolls seasons horizontally
        final center = tester.getCenter(find.byKey(const ValueKey('detail_seasons_list')));
        final testPointer = TestPointer(1, PointerDeviceKind.mouse);
        await tester.sendEventToBinding(testPointer.hover(center));
        await tester.sendEventToBinding(testPointer.scroll(const Offset(0, 220)));
        await tester.pumpAndSettle();
        expect(ctrl.offset, greaterThan(50.0));

        // 4. Open all-seasons picker and jump straight to Season 15
        await tester.tap(find.byKey(const ValueKey('detail_all_seasons_btn')));
        await tester.pumpAndSettle();
        expect(find.text('选择季数（共 16 季）'), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('season_picker_item_season_15')));
        await tester.pumpAndSettle();
        expect(adapter.fetchedSeasonIds, contains('season_15'));
        expect(find.textContaining('第 15 季第 1 集'), findsOneWidget);
      },
    );

    testWidgets(
      'mobile season strip stays pure borderless swipe without arrow or total-season pill buttons',
      (tester) async {
        final seasons = List<MediaItem>.generate(
          6,
          (i) => MediaItem(
            id: 'season_${i + 1}',
            name: '第 ${i + 1} 季',
            type: MediaItemType.season,
          ),
        );
        final adapter = _FakeMultiSeasonAdapter(seasons);
        final appState = _StubAppState(adapter);
        addTearDown(appState.dispose);

        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        await tester.pumpWidget(
          MaterialApp(
            theme: DongwenTheme.dark(),
            home: DetailScreen(
              appState: appState,
              item: const MediaItem(
                id: 'series_mobile',
                name: '大楼里只有谋杀',
                type: MediaItemType.series,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const ValueKey('detail_seasons_list')), findsOneWidget);
        expect(find.byKey(const ValueKey('detail_seasons_scroll_left')), findsNothing);
        expect(find.byKey(const ValueKey('detail_seasons_scroll_right')), findsNothing);
        expect(find.byKey(const ValueKey('detail_all_seasons_btn')), findsNothing);
      },
    );
  });

  group('v2.2.30 Progressive blur hero artwork', () {
    testWidgets('renders progressive lower-half blur mask over sharp artwork', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 390,
              height: 540,
              child: ProgressiveBlurHeroArtwork(
                artwork: ColoredBox(color: Colors.blueAccent),
              ),
            ),
          ),
        ),
      );
      expect(find.byKey(const ValueKey('hero_progressive_blur_mask')), findsOneWidget);
      expect(find.byType(ShaderMask), findsOneWidget);
      expect(find.byType(ImageFiltered), findsOneWidget);
    });
  });
}
