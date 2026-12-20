import 'package:dongwen/models/media_models.dart';
import 'package:dongwen/providers/app_state.dart';
import 'package:dongwen/screens/login_screen.dart';
import 'package:dongwen/theme/dongwen_theme.dart';
import 'package:dongwen/widgets/poster_card.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('LoginScreen defaults to zero-config Dongwen and switches to Emby/Jellyfin/Plex',
      (tester) async {
    final state = AppState();
    await tester.pumpWidget(
      MaterialApp(
        theme: DongwenTheme.dark(),
        home: LoginScreen(appState: state),
      ),
    );

    // 默认冬温官方登录，无需填服务器地址
    expect(find.text('DONGWEN'), findsOneWidget);
    expect(find.text('一键登录冬温'), findsOneWidget);
    expect(find.text('服务器地址'), findsNothing);

    // 切换到 Emby
    await tester.tap(find.text('Emby'));
    await tester.pumpAndSettle();
    expect(find.text('连接 Emby 服务器'), findsOneWidget);
    expect(find.text('服务器地址'), findsOneWidget);

    // 切换到 Jellyfin
    await tester.tap(find.text('Jellyfin'));
    await tester.pumpAndSettle();
    expect(find.text('连接 Jellyfin 服务器'), findsOneWidget);

    // 切换到 Plex
    await tester.tap(find.text('Plex'));
    await tester.pumpAndSettle();
    expect(find.text('连接 Plex 服务器'), findsOneWidget);
    expect(find.text('X-Plex-Token'), findsOneWidget);
  });

  testWidgets('PosterCard renders title, rating, and REMUX badge',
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
    expect(find.textContaining('7.8'), findsOneWidget);
  });
}
