import 'dart:math' as math;

import 'package:dongwen/models/media_models.dart';
import 'package:dongwen/models/server_profile.dart';
import 'package:dongwen/providers/app_state.dart';
import 'package:dongwen/screens/library_screen.dart';
import 'package:dongwen/services/media_adapter.dart';
import 'package:dongwen/theme/dongwen_theme.dart';
import 'package:dongwen/widgets/library_starfield_wall.dart';
import 'package:dongwen/widgets/starfield_poster_galaxy.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakeLibraryAdapter extends MediaServerAdapter {
  _FakeLibraryAdapter(this.items);

  final List<MediaItem> items;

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
      overview: '这是一段用于星海漫游快览卡的测试简介内容 #$i。',
      isRemux: i % 4 == 0,
    ),
  );
}

void main() {
  group('3D convergence & Starfield Galaxy math', () {
    test('computePosterConvergencePose converges smoothly to identity', () {
      final start = computePosterConvergencePose(
        index: 0,
        columns: 3,
        progress: 0.0,
      );
      expect(start.settled, isFalse);
      expect(start.opacity, lessThan(0.2));

      final mid = computePosterConvergencePose(
        index: 4,
        columns: 3,
        progress: 0.45,
      );
      expect(mid.settled, isFalse);
      expect(mid.opacity, inInclusiveRange(0.0, 1.0));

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

      // Items past maxAnimatedCount skip convergence work altogether
      final farCard = computePosterConvergencePose(
        index: 30,
        columns: 3,
        progress: 0.2,
      );
      expect(farCard.settled, isTrue);
    });

    test('buildGalaxyOrbitSlots preserves center breathing corridor', () {
      final slots = buildGalaxyOrbitSlots(24);
      expect(slots.length, 24);
      for (final slot in slots) {
        final radius = math.sqrt(
          slot.laneX * slot.laneX + slot.laneY * slot.laneY,
        );
        expect(radius, greaterThanOrEqualTo(0.30));
        expect(slot.baseDepth, inInclusiveRange(0.0, 1.0));
      }
    });

    test('projectGalaxySlot applies far dimming and near fade-out', () {
      final slot = buildGalaxyOrbitSlots(12).first;
      const viewport = Size(400, 820);

      final far = projectGalaxySlot(
        slot: slot,
        zOffset: slot.baseDepth - 0.92,
        panOffset: Offset.zero,
        viewport: viewport,
        basePosterWidth: 120,
      );
      expect(far.depth, closeTo(0.92, 0.02));
      expect(far.opacity, lessThan(0.45));
      expect(far.farDimAmount, greaterThan(0.3));

      final mid = projectGalaxySlot(
        slot: slot,
        zOffset: slot.baseDepth - 0.35,
        panOffset: Offset.zero,
        viewport: viewport,
        basePosterWidth: 120,
      );
      expect(mid.opacity, greaterThan(0.75));
      expect(mid.interactive, isTrue);

      final near = projectGalaxySlot(
        slot: slot,
        zOffset: slot.baseDepth - 0.04,
        panOffset: Offset.zero,
        viewport: viewport,
        basePosterWidth: 120,
      );
      expect(near.opacity, lessThan(0.35));
    });
  });

  group('LibraryScreen convergence & StarfieldPosterGalaxy widget flow', () {
    testWidgets(
      'plays convergence on load, enters Starfield Galaxy, previews a poster, and returns cleanly to grid',
      (tester) async {
        final adapter = _FakeLibraryAdapter(_sampleItems(18));
        final appState = _FakeAppState(adapter);

        await tester.pumpWidget(
          MaterialApp(
            theme: DongwenTheme.dark(),
            home: Scaffold(
              body: LibraryScreen(appState: appState, isActive: true),
            ),
          ),
        );

        // Initial load + 780ms convergence animation completes cleanly (zero lingering ticker!)
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('library_grid_view')), findsOneWidget);
        expect(find.byKey(const ValueKey('library_galaxy_toggle')),
            findsOneWidget);
        expect(find.text('测试影片 0'), findsWidgets);

        // Enter Starfield Galaxy mode
        await tester.tap(find.byKey(const ValueKey('library_galaxy_toggle')));
        await tester.pump(const Duration(milliseconds: 420));
        expect(find.byKey(const ValueKey('starfield_poster_galaxy')),
            findsOneWidget);
        expect(find.textContaining('星海漫游'), findsOneWidget);

        // Drag vertically to fly through 3D poster space without error
        await tester.drag(
          find.byKey(const ValueKey('starfield_poster_galaxy')),
          const Offset(0, -140),
        );
        await tester.pump(const Duration(milliseconds: 80));

        // Toggle pause button to freeze cruise cleanly
        await tester.tap(find.byKey(const ValueKey('galaxy_pause_btn')));
        await tester.pump(const Duration(milliseconds: 60));
        expect(find.textContaining('已暂停巡航'), findsOneWidget);

        // Tap a visible interactive poster slot to open quick preview card
        final slotFinder = find.byWidgetPredicate(
          (w) =>
              w.key is ValueKey<String> &&
              (w.key as ValueKey<String>).value.startsWith('galaxy_slot_'),
        );
        expect(slotFinder, findsWidgets);
        // Find a mid-depth slot cleanly inside the viewport (not occluded by top bar)
        final elements = slotFinder.evaluate().toList();
        var tappedPreview = false;
        for (final el in elements.reversed) {
          final box = el.renderObject as RenderBox?;
          if (box == null || !box.hasSize) continue;
          final center = box.localToGlobal(box.size.center(Offset.zero));
          if (center.dy > 110 && center.dy < 520 && center.dx > 20 && center.dx < 780) {
            await tester.tapAt(center);
            await tester.pump(const Duration(milliseconds: 120));
            if (find
                .byKey(const ValueKey('galaxy_quick_preview_card'))
                .evaluate()
                .isNotEmpty) {
              tappedPreview = true;
              break;
            }
          }
        }
        expect(tappedPreview, isTrue);
        expect(find.text('查看详情'), findsOneWidget);

        // Dismiss preview card by tapping outside top-left, then exit back to grid
        await tester.tapAt(const Offset(12, 12));
        await tester.pump(const Duration(milliseconds: 80));
        expect(
            find.byKey(const ValueKey('galaxy_quick_preview_card')), findsNothing);

        // Exit Starfield Galaxy back to standard 3-column grid
        await tester.tap(find.byKey(const ValueKey('galaxy_exit_btn')));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('library_grid_view')), findsOneWidget);
      },
    );

    testWidgets(
      'StarfieldPosterGalaxy stops ticking when isActive becomes false (battery safeguard)',
      (tester) async {
        final items = _sampleItems(12);
        var active = true;
        late StateSetter outerSetState;

        await tester.pumpWidget(
          MaterialApp(
            theme: DongwenTheme.dark(),
            home: StatefulBuilder(
              builder: (_, setState) {
                outerSetState = setState;
                return Scaffold(
                  body: StarfieldPosterGalaxy(
                    items: items,
                    imageHeaders: const {},
                    title: '全部片库',
                    totalCount: items.length,
                    isActive: active,
                    onExitGalaxy: () {},
                    onOpenDetail: (_) {},
                  ),
                );
              },
            ),
          ),
        );

        await tester.pump(const Duration(milliseconds: 50));
        expect(tester.binding.hasScheduledFrame, isTrue);

        // Switch tab away -> ticker stops immediately, pumpAndSettle completes with zero pending frames
        outerSetState(() => active = false);
        await tester.pumpAndSettle();
        expect(tester.binding.hasScheduledFrame, isFalse);
      },
    );
  });
}
