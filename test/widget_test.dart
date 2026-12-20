import 'package:dongwen/models/media_models.dart';
import 'package:dongwen/providers/app_state.dart';
import 'package:dongwen/screens/login_screen.dart';
import 'package:dongwen/theme/dongwen_theme.dart';
import 'package:dongwen/widgets/cinema_spec_badges.dart';
import 'package:dongwen/widgets/editorial_wordmark.dart';
import 'package:dongwen/widgets/poster_card.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets(
      'LoginScreen defaults to zero-config Dongwen and switches to Emby/Jellyfin/Plex',
      (tester) async {
    final state = AppState();
    await tester.pumpWidget(
      MaterialApp(
        theme: DongwenTheme.dark(),
        home: LoginScreen(appState: state),
      ),
    );
    await tester.pumpAndSettle();

    // 默认冬温官方登录，无需填服务器地址
    expect(find.text('DONGWEN PLAYER'), findsOneWidget);
    expect(find.text('一键登录冬温'), findsOneWidget);
    expect(find.text('地址'), findsNothing);

    // 切换到 Emby
    await tester.tap(find.text('Emby'));
    await tester.pumpAndSettle();
    expect(find.text('连接 Emby 服务器'), findsOneWidget);
    expect(find.text('地址'), findsOneWidget);

    // 切换到 Jellyfin
    await tester.tap(find.text('Jellyfin'));
    await tester.pumpAndSettle();
    expect(find.text('连接 Jellyfin 服务器'), findsOneWidget);

    // 切换到 Plex
    await tester.tap(find.text('Plex'));
    await tester.pumpAndSettle();
    expect(find.text('连接 Plex 服务器'), findsOneWidget);
    expect(find.text('Token'), findsOneWidget);
  });

  testWidgets('PosterCard renders clean title and REMUX badge without year/rating clutter',
      (tester) async {
    const item = MediaItem(
      id: '911430',
      name: 'F1：狂飙飞车',
      type: MediaItemType.movie,
      year: 2025,
      communityRating: 7.8,
      isRemux: true,
    );

    await tester.pumpWidget(
      MaterialApp(
        theme: DongwenTheme.dark(),
        home: Scaffold(
          body: PosterCard(
            item: item,
            onTap: () {},
          ),
        ),
      ),
    );

    expect(find.text('F1：狂飙飞车'), findsWidgets);
    expect(find.text('REMUX'), findsOneWidget);
    // 已去除海报下方冗余年月与评分
    expect(find.textContaining('7.8'), findsNothing);
    expect(find.textContaining('2025'), findsNothing);
  });

  testWidgets('CinemaSpecBadges parses 4K, Dolby Vision, HDR10+, REMUX, Atmos and estimated bitrate',
      (tester) async {
    const src = MediaSourceInfo(
      id: 'ms1',
      name: 'Dune.2024.2160p.UHD.BluRay.REMUX.DV.HDR10+.HEVC.TrueHD.7.1.Atmos',
      container: 'mkv',
      streamUrl: 'https://cdn.dongwen.cc/stream.mkv',
      sizeBytes: 64424509440, // 60 GB
      runtimeTicks: 90000000000, // 9000s (~2h30m -> ~57.3 Mbps)
    );

    await tester.pumpWidget(
      MaterialApp(
        theme: DongwenTheme.light(),
        home: const Scaffold(
          body: CinemaSpecBadges(source: src, isRemux: true, onDark: false),
        ),
      ),
    );

    expect(find.text('REMUX 原盘'), findsOneWidget);
    expect(find.text('4K'), findsOneWidget);
    expect(find.text('UHD'), findsOneWidget);
    expect(find.text('VISION'), findsOneWidget);
    expect(find.text('HDR10+'), findsOneWidget);
    expect(find.text('ATMOS'), findsOneWidget);
    expect(find.textContaining('Mbps'), findsOneWidget);
  });

  testWidgets('EditorialLibraryWordmark renders bespoke REMUX/Anime wordmarks and clean regular text',
      (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: DongwenTheme.light(),
        home: const Scaffold(
          body: Column(
            children: [
              EditorialLibraryWordmark(name: 'REMUX 原盘', isRemux: true),
              EditorialLibraryWordmark(name: '动画电影'),
              EditorialLibraryWordmark(name: '华语电影'),
            ],
          ),
        ),
      ),
    );

    expect(find.text('REMUX 原盘'), findsOneWidget);
    expect(find.text('华语电影'), findsOneWidget);
    expect(find.byType(ShaderMask), findsNWidgets(2));
  });
}
