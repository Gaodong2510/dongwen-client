import 'package:dongwen/app_version.dart';
import 'package:dongwen/changelog.dart';
import 'package:dongwen/screens/changelog_screen.dart';
import 'package:dongwen/theme/dongwen_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('更新日志包含当前版本与下一版，且版本不重复、按新到旧排列', () {
    final versions = AppChangelog.entries.map((e) => e.version).toList();
    expect(versions.toSet().length, versions.length);
    expect(versions, contains(AppVersion.version));
    expect(versions.first, '2.3.0');
    expect(AppChangelog.entries.first.unreleased, isFalse);
    final v230 = AppChangelog.entries.firstWhere((e) => e.version == '2.2.30');
    final v230Notes = v230.items.join('\n');
    expect(v230Notes, contains('Old howan'));
    expect(v230Notes, contains('muxhei'));
    List<int> parse(String v) => v.split('.').map(int.parse).toList();
    for (var i = 1; i < versions.length; i++) {
      final a = parse(versions[i - 1]);
      final b = parse(versions[i]);
      final newer = a[0] != b[0]
          ? a[0] > b[0]
          : a[1] != b[1]
              ? a[1] > b[1]
              : a[2] > b[2];
      expect(newer, isTrue, reason: '${versions[i - 1]} 应排在 ${versions[i]} 之前');
    }
    for (final e in AppChangelog.entries) {
      expect(e.items, isNotEmpty);
    }
  });

  testWidgets('更新日志页面可打开并显示最新版本与历史版本内容', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: DongwenTheme.dark(),
        home: const ChangelogScreen(),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('更新日志'), findsOneWidget);
    expect(find.text('v2.3.0'), findsOneWidget);
    expect(find.text('待发布'), findsNothing);
    expect(find.text('当前版本'), findsOneWidget);

    await tester.scrollUntilVisible(find.text('v2.2.38'), 300);
    expect(find.text('v2.2.38'), findsOneWidget);

    await tester.scrollUntilVisible(find.text('v2.2.37'), 300);
    expect(find.text('v2.2.37'), findsOneWidget);

    await tester.scrollUntilVisible(find.text('v2.2.36'), 300);
    expect(find.text('v2.2.36'), findsOneWidget);

    await tester.scrollUntilVisible(find.text('v2.2.35'), 300);
    expect(find.text('v2.2.35'), findsOneWidget);

    await tester.scrollUntilVisible(find.text('v2.2.34'), 300);
    expect(find.text('v2.2.34'), findsOneWidget);

    await tester.scrollUntilVisible(find.text('v2.2.33'), 300);
    expect(find.text('v2.2.33'), findsOneWidget);

    await tester.scrollUntilVisible(find.text('v2.2.32'), 300);
    expect(find.text('v2.2.32'), findsOneWidget);

    await tester.scrollUntilVisible(find.text('v2.2.31'), 300);
    expect(find.text('v2.2.31'), findsOneWidget);

    await tester.scrollUntilVisible(find.text('v2.2.18'), 300);
    expect(find.text('v2.2.18'), findsOneWidget);
    await tester.scrollUntilVisible(find.text('v2.2.17'), 300);
    expect(find.text('v2.2.17'), findsOneWidget);
    await tester.scrollUntilVisible(find.textContaining('AI 翻译目前因服务端'), 240);
    expect(find.textContaining('AI 翻译目前因服务端'), findsOneWidget);
  });
}
