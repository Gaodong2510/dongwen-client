import 'package:dongwen/models/media_models.dart';
import 'package:dongwen/models/server_profile.dart';
import 'package:dongwen/providers/app_state.dart';
import 'package:dongwen/screens/library_screen.dart';
import 'package:dongwen/services/media_adapter.dart';
import 'package:dongwen/theme/dongwen_theme.dart';
import 'package:dongwen/widgets/cinema_motion.dart';
import 'package:dongwen/widgets/library_starfield_wall.dart';
import 'package:dongwen/widgets/starfield_poster_galaxy.dart';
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
        MediaLibrary(id: 'lib_remux', name: '4K REMUX', collectionType: 'movies'),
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

List<MediaItem> _sampleItems(int count) {
  return List<MediaItem>.generate(
    count,
    (i) => MediaItem(
      id: 'item_$i',
      name: '测试影片 $i',
      type: i % 3 == 0 ? MediaItemType.series : MediaItemType.movie,
      year: 2020 + (i % 6),
      communityRating: 7.5 + (i % 20) * 0.1,
      overview: '这是一段用于星海海报墙快览卡的测试简介内容 #$i。',
      isRemux: i % 4 == 0,
    ),
  );
}

void main() {
  group('3D convergence & Starfield-to-5-column-wall math', () {
    test('computePosterConvergencePose converges upright to identity', () {
      final start = computePosterConvergencePose(
        index: 0,
        columns: 3,
        progress: 0.0,
      );
      expect(start.settled, isFalse);
      expect(start.opacity, lessThan(0.2));

      final end = computePosterConvergencePose(
        index: 4,
        columns: 3,
        progress: 1.0,
      );
      expect(end.settled, isTrue);
      expect(end.dx, 0);
      expect(end.dy, 0);
      expect(end.scale, 1);
      expect(end.opacity, 1);
    });

    test(
      'mobile 390x844 uses 5 compact columns and foreground starfield cards never overlap each other',
      () {
        final metrics = StarfieldWallMetrics.forViewport(
          const Size(390, 844),
          topSafe: 44,
          bottomSafe: 34,
        );
        expect(metrics.columns, 5);
        expect(metrics.cardWidth, inInclusiveRange(60.0, 76.0));

        // Check initial starfield state (scroll == 0): all 6 foreground focal posters must be strictly disjoint
        // across the entire 0..2pi weightless floating cycle, and 0 / 2pi must wrap seamlessly.
        const twoPi = 6.283185307179586;
        for (var step = 0; step <= 12; step++) {
          final phase = twoPi * (step / 12.0);
          final fgRects = <Rect>[];
          for (var i = 0; i < 6; i++) {
            final pose = computeStarfieldWallCardPose(
              index: i,
              scrollPixels: 0.0,
              metrics: metrics,
              ambientPhase: phase,
              ambientAmplitude: 1.0,
            );
            final rect = pose.boundsFor(metrics);
            for (var j = 0; j < fgRects.length; j++) {
              expect(
                rect.overlaps(fgRects[j]),
                isFalse,
                reason:
                    'Foreground card $i ($rect) must not overlap card $j (${fgRects[j]}) at phase=$phase',
              );
            }
            fgRects.add(rect);
          }
        }

        // Seamless loop continuity: ambientPhase == 0 and 2*pi produce identical poses
        for (var i = 0; i < 30; i++) {
          final p0 = computeStarfieldWallCardPose(
            index: i,
            scrollPixels: 0.0,
            metrics: metrics,
            ambientPhase: 0.0,
            ambientAmplitude: 1.0,
          );
          final pEnd = computeStarfieldWallCardPose(
            index: i,
            scrollPixels: 0.0,
            metrics: metrics,
            ambientPhase: twoPi,
            ambientAmplitude: 1.0,
          );
          expect(pEnd.centerX, closeTo(p0.centerX, 1e-6));
          expect(pEnd.centerY, closeTo(p0.centerY, 1e-6));
          expect(pEnd.scale, closeTo(p0.scale, 1e-6));
          expect(pEnd.opacity, closeTo(p0.opacity, 1e-6));
        }

        // Confirm ambient floating actually moves cards when ambientAmplitude > 0
        final a0 = computeStarfieldWallCardPose(
          index: 0,
          scrollPixels: 0.0,
          metrics: metrics,
          ambientPhase: 0.0,
          ambientAmplitude: 1.0,
        );
        final aQuarter = computeStarfieldWallCardPose(
          index: 0,
          scrollPixels: 0.0,
          metrics: metrics,
          ambientPhase: twoPi * 0.25,
          ambientAmplitude: 1.0,
        );
        expect(
          (aQuarter.centerX - a0.centerX).abs() +
              (aQuarter.centerY - a0.centerY).abs(),
          greaterThan(2.0),
        );
      },
    );

    test(
      'scrolling to morphScrollDistance locks all cards into a non-overlapping staggered 5-column wall',
      () {
        final metrics = StarfieldWallMetrics.forViewport(
          const Size(390, 844),
          topSafe: 24,
          bottomSafe: 24,
        );

        final wallRects = <Rect>[];
        final colTops = <double>[];
        for (var i = 0; i < 25; i++) {
          final pose = computeStarfieldWallCardPose(
            index: i,
            scrollPixels: metrics.morphScrollDistance,
            metrics: metrics,
          );
          expect(pose.scale, closeTo(1.0, 1e-4));
          expect(pose.opacity, closeTo(1.0, 1e-4));
          expect(pose.dimAmount, closeTo(0.0, 1e-4));

          final rect = pose.boundsFor(metrics);
          if (i < 5) colTops.add(rect.top);
          for (var j = 0; j < wallRects.length; j++) {
            expect(
              rect.deflate(0.5).overlaps(wallRects[j].deflate(0.5)),
              isFalse,
              reason: 'Assembled wall card $i must not overlap card $j',
            );
          }
          wallRects.add(rect);
        }

        // Columns must have distinct staggered vertical offsets (editorial masonry filmstrip look)
        expect(colTops.toSet().length, 5);
      },
    );

    test(
      'adaptive columns scale 3/4/5 for small/medium/large libraries, and optical rack-focus + 3D tilt parallax settle to 0 on wall',
      () {
        final small = StarfieldWallMetrics.forViewport(
          const Size(390, 844),
          itemCount: 8,
        );
        final medium = StarfieldWallMetrics.forViewport(
          const Size(390, 844),
          itemCount: 18,
        );
        final large = StarfieldWallMetrics.forViewport(
          const Size(390, 844),
          itemCount: 50,
        );
        expect(small.columns, 3);
        expect(medium.columns, 4);
        expect(large.columns, 5);
        expect(small.cardWidth, greaterThan(medium.cardWidth));
        expect(medium.cardWidth, greaterThan(large.cardWidth));

        // Optical Rack Focus: deep midground card is blurred at scroll == 0 when enhancedEffects is on,
        // sharp (0.0) when enhancedEffects is off, and sharp (0.0) once morphed into wall.
        final deepEnhanced = computeStarfieldWallCardPose(
          index: 20,
          scrollPixels: 0.0,
          metrics: large,
          enhancedEffects: true,
        );
        final deepEco = computeStarfieldWallCardPose(
          index: 20,
          scrollPixels: 0.0,
          metrics: large,
          enhancedEffects: false,
        );
        final deepWall = computeStarfieldWallCardPose(
          index: 20,
          scrollPixels: large.morphScrollDistance,
          metrics: large,
          enhancedEffects: true,
        );
        expect(deepEnhanced.blurSigma, greaterThan(0.5));
        expect(deepEco.blurSigma, 0.0);
        expect(deepWall.blurSigma, 0.0);

        // Gyroscope 3D parallax: foreground (z ~ 0.12) and deep space (z ~ 0.70) shift in opposite directions
        final fgRest = computeStarfieldWallCardPose(
          index: 0,
          scrollPixels: 0.0,
          metrics: large,
          tiltOffset: Offset.zero,
        );
        final fgTilted = computeStarfieldWallCardPose(
          index: 0,
          scrollPixels: 0.0,
          metrics: large,
          tiltOffset: const Offset(1.0, 0.0),
        );
        final bgRest = computeStarfieldWallCardPose(
          index: 22,
          scrollPixels: 0.0,
          metrics: large,
          tiltOffset: Offset.zero,
        );
        final bgTilted = computeStarfieldWallCardPose(
          index: 22,
          scrollPixels: 0.0,
          metrics: large,
          tiltOffset: const Offset(1.0, 0.0),
        );
        expect(fgTilted.centerX - fgRest.centerX, greaterThan(35.0));
        expect(bgTilted.centerX - bgRest.centerX, lessThan(-20.0));
        expect(fgTilted.tiltX, greaterThan(0.15));
      },
    );

    test(
      'wide desktop starfield expands to 54 cards with 10 non-overlapping foreground anchors, and PlayerPageRoute keeps barrierColor null for Win/Linux HDR MPV',
      () {
        final wide = StarfieldWallMetrics.forViewport(
          const Size(1280, 800),
          itemCount: 80,
        );
        expect(wide.isWideViewport, isTrue);
        expect(wide.maxStarfieldCards, 54);

        final fgRects = <Rect>[];
        for (var i = 0; i < 10; i++) {
          final pose = computeStarfieldWallCardPose(
            index: i,
            scrollPixels: 0.0,
            metrics: wide,
          );
          final rect = pose.boundsFor(wide);
          for (var j = 0; j < fgRects.length; j++) {
            expect(
              rect.overlaps(fgRects[j]),
              isFalse,
              reason:
                  'Wide foreground card $i ($rect) must not overlap card $j (${fgRects[j]})',
            );
          }
          fgRects.add(rect);
        }

        // Regression guard: barrierColor must stay null so Windows/Linux media_kit_hdr shows through
        final route = PlayerPageRoute<void>(builder: (_) => const SizedBox());
        expect(route.barrierColor, isNull);
      },
    );
  });

  group('LibraryScreen & StarfieldPosterGalaxy scroll-morph flow', () {
    testWidgets(
      'opens in Starfield mode by default, supports smart sort & library switching, morphs to wall, and toggles grid',
      (tester) async {
        final adapter = _FakeLibraryAdapter(_sampleItems(50));
        final appState = _FakeAppState(adapter);

        await tester.pumpWidget(
          MaterialApp(
            theme: DongwenTheme.dark(),
            home: Scaffold(
              body: LibraryScreen(appState: appState, isActive: true),
            ),
          ),
        );

        // LibraryScreen now defaults directly to Starfield view (no longer grid by default)
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 450));
        expect(
          find.byKey(const ValueKey('starfield_poster_galaxy_clip')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('starfield_poster_galaxy')),
          findsOneWidget,
        );
        // Default sort for All/Series is DateLastContentAdded (最新更新)
        expect(adapter.lastSortBy, 'DateLastContentAdded');
        // Symmetric top capsules: left library switcher + right grid exit
        expect(find.byKey(const ValueKey('galaxy_library_btn')), findsOneWidget);
        expect(find.byKey(const ValueKey('galaxy_exit_btn')), findsOneWidget);
        expect(
          find.descendant(
            of: find.byKey(const ValueKey('galaxy_library_btn')),
            matching: find.text('全部片库'),
          ),
          findsOneWidget,
        );
        // Weightless breathing ticker is active while viewing the top starfield
        expect(tester.binding.hasScheduledFrame, isTrue);

        // Open frosted glass library picker right inside Starfield mode
        await tester.tap(find.byKey(const ValueKey('galaxy_library_btn')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(
          find.byKey(const ValueKey('galaxy_library_picker_sheet')),
          findsOneWidget,
        );
        // Opening picker pauses background ambient ticker (0 FPS while sheet open)
        await tester.pump(const Duration(milliseconds: 2600));
        await tester.pumpAndSettle();
        expect(tester.binding.hasScheduledFrame, isFalse);

        // Switch to '电影' (collectionType: movies) -> smart default sort switches to PremiereDate (上映时间)!
        await tester.tap(
          find.byKey(const ValueKey('galaxy_lib_option_lib_movies')),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 450));
        expect(
          find.byKey(const ValueKey('galaxy_library_picker_sheet')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey('starfield_poster_galaxy_clip')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('starfield_poster_galaxy')),
          findsOneWidget,
        );
        expect(adapter.lastParentId, 'lib_movies');
        expect(adapter.lastSortBy, 'PremiereDate');
        expect(
          find.descendant(
            of: find.byKey(const ValueKey('galaxy_library_btn')),
            matching: find.text('电影'),
          ),
          findsOneWidget,
        );

        // Also test manually changing sort order via the glass picker
        await tester.tap(find.byKey(const ValueKey('galaxy_library_btn')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 260));
        await tester.tap(
          find.byKey(const ValueKey('galaxy_sort_CommunityRating')),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 450));
        expect(adapter.lastSortBy, 'CommunityRating');

        // Scroll up to morph starfield into the 5-column staggered poster wall
        await tester.drag(
          find.byKey(const ValueKey('starfield_wall_scroller')),
          const Offset(0, -680),
        );
        await tester.pumpAndSettle();
        // Once morphed into the 5-column poster wall and column spring settles, 0 FPS idle
        expect(tester.binding.hasScheduledFrame, isFalse);

        // Tap a poster on the assembled 5-column wall -> opens quick preview card
        final slotFinder = find.byWidgetPredicate(
          (w) =>
              w.key is ValueKey<String> &&
              (w.key as ValueKey<String>).value.startsWith('galaxy_slot_'),
        );
        expect(slotFinder, findsWidgets);

        var openedPreview = false;
        for (final el in slotFinder.evaluate()) {
          final box = el.renderObject as RenderBox?;
          if (box == null || !box.hasSize) continue;
          final center = box.localToGlobal(box.size.center(Offset.zero));
          if (center.dy > 120 &&
              center.dy < 480 &&
              center.dx > 30 &&
              center.dx < 760) {
            await tester.tapAt(center);
            await tester.pump(const Duration(milliseconds: 120));
            if (find
                .byKey(const ValueKey('galaxy_quick_preview_card'))
                .evaluate()
                .isNotEmpty) {
              openedPreview = true;
              break;
            }
          }
        }
        expect(openedPreview, isTrue);
        expect(find.text('查看详情'), findsOneWidget);

        // Dismiss preview card by tapping backdrop
        await tester.tapAt(const Offset(12, 12));
        await tester.pump(const Duration(milliseconds: 80));
        expect(
          find.byKey(const ValueKey('galaxy_quick_preview_card')),
          findsNothing,
        );

        // Exit to optional standard 3-column grid
        await tester.tap(find.byKey(const ValueKey('galaxy_exit_btn')));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('library_grid_view')), findsOneWidget);

        // Re-enter Starfield from grid toggle
        await tester.tap(find.byKey(const ValueKey('library_galaxy_toggle')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 420));
        expect(
          find.byKey(const ValueKey('starfield_poster_galaxy_clip')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('starfield_poster_galaxy')),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'StarfieldPosterGalaxy power-saving mode (enhancedEffects: false) settles to 0 FPS even at top starfield',
      (tester) async {
        final items = _sampleItems(30);
        await tester.pumpWidget(
          MaterialApp(
            theme: DongwenTheme.dark(),
            home: Scaffold(
              body: StarfieldPosterGalaxy(
                items: items,
                imageHeaders: const {},
                title: '全部片库',
                totalCount: items.length,
                isActive: true,
                enhancedEffects: false,
                gyroParallaxEnabled: false,
                onExitGalaxy: () {},
                onOpenDetail: (_) {},
              ),
            ),
          ),
        );

        await tester.pump(const Duration(milliseconds: 2500));
        await tester.pumpAndSettle();
        expect(tester.binding.hasScheduledFrame, isFalse);
      },
    );
  });
}
