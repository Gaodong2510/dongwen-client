import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:dongwen/models/server_profile.dart';
import 'package:dongwen/services/emby_jellyfin_adapter.dart';
import 'package:dongwen/services/subtitle_helper.dart';
import 'package:dongwen/theme/dongwen_theme.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _RecordingMockAdapter implements HttpClientAdapter {
  _RecordingMockAdapter(this.onRequest);

  final Map<String, dynamic> Function(RequestOptions options) onRequest;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final body = jsonEncode(onRequest(options));
    return ResponseBody.fromString(
      body,
      200,
      headers: {
        Headers.contentTypeHeader: ['application/json; charset=utf-8'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  group('Windows GlassSurface dark-mode card regression fix', () {
    testWidgets(
      'GlassSurface on Windows blends low-alpha highlight tint over dark obsidian instead of washed-out white',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.windows;
        try {
          await tester.pumpWidget(
            MaterialApp(
              theme: DongwenTheme.dark(),
              home: Scaffold(
                body: GlassSurface(
                  key: const ValueKey('test_glass'),
                  tint: Colors.white.withValues(alpha: 0.055),
                  child: const SizedBox(width: 240, height: 64),
                ),
              ),
            ),
          );

          final coloredBoxes = tester
              .widgetList<Container>(
                find.descendant(
                  of: find.byKey(const ValueKey('test_glass')),
                  matching: find.byType(Container),
                ),
              )
              .map((c) => c.decoration)
              .whereType<BoxDecoration>()
              .where((d) => d.color != null)
              .toList();
          expect(coloredBoxes, isNotEmpty);
          final box = coloredBoxes.first;
          expect(box.color, isNotNull);
          // Must stay deep dark obsidian (luminance < 0.05), NEVER washed-out light gray (> 0.5)!
          expect(box.color!.computeLuminance(), lessThan(0.05));
        } finally {
          debugDefaultTargetPlatformOverride = null;
        }
      },
    );
  });

  group('Blu-ray HDMV_PGS_SUBTITLE selection & poster wall query acceleration', () {
    test('SubtitleHelper selects Chinese HDMV_PGS_SUBTITLE when all embedded tracks are PGS', () {
      const candidates = [
        SubtitleCandidate(
          id: 'emb:4',
          title: '内封 · 繁體中文',
          language: 'chi',
          codec: 'hdmv_pgs_subtitle',
          isExternal: false,
          isBitmap: true,
        ),
        SubtitleCandidate(
          id: 'emb:2',
          title: '内封 · 简英双语',
          language: 'chi',
          codec: 'hdmv_pgs_subtitle',
          isExternal: false,
          isBitmap: true,
        ),
      ];
      final picked = SubtitleHelper.pickPreferredSubtitle(candidates, pref: 'chs');
      expect(picked, isNotNull);
      expect(picked!.id, equals('emb:2'));
    });

    test('EmbyJellyfinAdapter omits heavy MediaSources on poster grids and tags poster URLs for CDN cache', () async {
      final recordedQueries = <String, Map<String, dynamic>>{};
      final dio = Dio();
      dio.httpClientAdapter = _RecordingMockAdapter((opts) {
        recordedQueries[opts.uri.path] = Map<String, dynamic>.from(opts.queryParameters);
        if (opts.path.endsWith('/Views')) {
          return {
            'Items': [
              {
                'Id': 'lib1',
                'Name': '电影',
                'CollectionType': 'movies',
                'ImageTags': {'Primary': 'libtag99'},
              },
            ],
          };
        }
        return {
          'TotalRecordCount': 1,
          'Items': [
            {
              'Id': 'm1',
              'Name': '超女',
              'Type': 'Movie',
              'Path': '/movies/Supergirl.2160p.REMUX.mkv',
              'ImageTags': {'Primary': 'ptag123'},
            },
          ],
        };
      });

      const profile = ServerProfile(
        id: 'dw_opt',
        name: '冬温 · 三网优化',
        type: ServerType.dongwen,
        serverUrl: 'https://cdn.dongwen.cc',
        accessToken: 'tok',
        userId: 'u1',
        username: 'tester',
      );
      final adapter = EmbyJellyfinAdapter(profile: profile, deviceId: 'd1', dio: dio);

      final libs = await adapter.getLibraries();
      expect(libs.single.imageUrl, contains('tag=libtag99'));

      final grid = await adapter.getItems(parentId: 'lib1', limit: 60);
      final itemsFields = (recordedQueries['/emby/Users/u1/Items']?['Fields'] ?? '').toString();
      expect(itemsFields.contains('MediaSources'), isFalse);
      expect(itemsFields.contains('Overview'), isFalse);
      expect(grid.items.single.isRemux, isTrue);
      expect(grid.items.single.posterUrl, contains('tag=ptag123'));
      expect(grid.items.single.posterUrl, contains('maxWidth=440'));
      expect(grid.items.single.posterUrl, contains('quality=82'));

      // Sub-library rail omits MediaSources; top-level Hero stage includes MediaSources
      await adapter.getLatestItems(parentId: 'lib1', limit: 12);
      final railFields = (recordedQueries['/emby/Users/u1/Items/Latest']?['Fields'] ?? '').toString();
      expect(railFields.contains('MediaSources'), isFalse);

      await adapter.getLatestItems(limit: 24);
      final heroFields = (recordedQueries['/emby/Users/u1/Items/Latest']?['Fields'] ?? '').toString();
      expect(heroFields.contains('MediaSources'), isTrue);
    });
  });
}
