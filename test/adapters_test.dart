import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:dongwen/models/media_models.dart';
import 'package:dongwen/models/server_profile.dart';
import 'package:dongwen/services/dongwen_api.dart';
import 'package:dongwen/services/emby_jellyfin_adapter.dart';
import 'package:dongwen/services/plex_adapter.dart';
import 'package:flutter_test/flutter_test.dart';

class _MockAdapter implements HttpClientAdapter {
  _MockAdapter(this.handler);

  final Map<String, dynamic> Function(RequestOptions options) handler;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final res = handler(options);
    final status = (res['status'] as int?) ?? 200;
    final body = jsonEncode(res['body'] ?? {});
    return ResponseBody.fromString(
      body,
      status,
      headers: {
        Headers.contentTypeHeader: ['application/json; charset=utf-8'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  group('DongwenPortalApi', () {
    test('parses login response and playback_lines cleanly', () async {
      final dio = Dio(BaseOptions(baseUrl: 'https://www.dongwen.cc'));
      dio.httpClientAdapter = _MockAdapter((opts) {
        expect(opts.path, '/api/auth/login');
        return {
          'body': {
            'access_token': 'jwt_abc',
            'user': {
              'username': 'alice',
              'emby_username': 'alice',
              'display_name': 'Alice',
              'plan_tier': 'premium',
              'days_left': 42,
              'is_admin': false,
              'playback_lines': [
                {
                  'key': 'premium',
                  'name': '三网优化',
                  'url': 'https://cdn.dongwen.cc/',
                  'hint': '低延迟推荐',
                },
                {
                  'key': 'phoenix',
                  'name': '德国直连',
                  'url': 'https://de.dongwen.cc',
                  'hint': '含 REMUX 原盘',
                },
              ],
            },
          },
        };
      });

      final api = DongwenPortalApi(dio: dio);
      final meta = await api.login(username: 'alice', password: 'secret');
      expect(meta.portalToken, 'jwt_abc');
      expect(meta.planTier, 'premium');
      expect(meta.daysLeft, 42);
      expect(meta.lines.length, 2);
      expect(meta.lines.first.url, 'https://cdn.dongwen.cc');
      expect(meta.activeLine?.key, 'premium');
    });

    test('maps connectionTimeout to clean Chinese network error', () async {
      final dio = Dio(BaseOptions(baseUrl: 'https://www.dongwen.cc'));
      dio.httpClientAdapter = _MockAdapter((opts) {
        throw DioException(
          requestOptions: opts,
          type: DioExceptionType.connectionTimeout,
          message: 'The request connection took longer than 0:00:06.000000',
        );
      });
      final api = DongwenPortalApi(dio: dio);
      try {
        await api.login(username: 'alice', password: 'secret');
        fail('should throw DongwenLoginException');
      } on DongwenLoginException catch (e) {
        expect(e.isNetworkError, isTrue);
        expect(e.message, contains('超时'));
      }
    });
  });

  group('EmbyJellyfinAdapter', () {
    const embyProfile = ServerProfile(
      id: 'dw_alice',
      name: '冬温 · 德国直连',
      type: ServerType.dongwen,
      serverUrl: 'https://de.dongwen.cc',
      accessToken: 'tok123',
      userId: 'uid001',
      username: 'alice',
    );

    test('parses REMUX item, playback info, and stream/subtitle URLs', () async {
      final dio = Dio();
      dio.httpClientAdapter = _MockAdapter((opts) {
        if (opts.path.endsWith('/PlaybackInfo')) {
          return {
            'body': {
              'PlaySessionId': 'sess-9',
              'MediaSources': [
                {
                  'Id': 'src-1',
                  'Name': 'F1.2025.2160p.UHD.BluRay.REMUX.mkv',
                  'Container': 'mkv',
                  'Size': 97753456640,
                  'DirectStreamUrl':
                      '/emby/Videos/911430/stream.mkv?Static=true&MediaSourceId=src-1&api_key=tok123',
                  'MediaStreams': [
                    {
                      'Index': 0,
                      'Type': 'Video',
                      'Codec': 'hevc',
                      'Width': 3840,
                      'Height': 2160,
                      'VideoRangeType': 'DOVIWithHDR10',
                    },
                    {
                      'Index': 1,
                      'Type': 'Audio',
                      'Codec': 'truehd',
                      'Channels': 8,
                      'Language': 'eng',
                    },
                    {
                      'Index': 2,
                      'Type': 'Subtitle',
                      'Title': '简体中文',
                      'Language': 'chi',
                      'Codec': 'srt',
                      'IsExternal': false,
                      'DeliveryMethod': 'External',
                      'DeliveryUrl':
                          '/emby/Videos/911430/src-1/Subtitles/2/0/Stream.srt?api_key=tok123',
                    },
                    {
                      'Index': 3,
                      'Type': 'Subtitle',
                      'Title': '外挂简体',
                      'Language': 'chi',
                      'Codec': 'ass',
                      'IsExternal': true,
                      'DeliveryMethod': 'External',
                      'DeliveryUrl':
                          '/emby/Videos/911430/src-1/Subtitles/3/0/Stream.ass?api_key=tok123',
                    },
                  ],
                },
              ],
            },
          };
        }
        return {'body': {}};
      });

      final adapter = EmbyJellyfinAdapter(
        profile: embyProfile,
        deviceId: 'dev-1',
        dio: dio,
      );
      final info = await adapter.getPlaybackInfo('911430');
      expect(info.playSessionId, 'sess-9');
      final src = info.primarySource!;
      expect(src.isRemux, isTrue);
      expect(src.resolutionTag, '4K');
      expect(src.videoRangeTag, 'DV');
      expect(src.streamUrl, startsWith('https://de.dongwen.cc/emby/Videos/911430/stream.mkv'));
      expect(src.subtitleTracks.length, 2);
      // 内封字幕即使服务器返回 DeliveryMethod=External，也必须识别为 isExternal=false（避免触发服务端 503 抽字幕）
      expect(src.subtitleTracks[0].isExternal, isFalse);
      expect(
        src.subtitleTracks[0].deliveryUrl,
        startsWith('https://de.dongwen.cc/emby/Videos/911430/src-1/Subtitles/2/'),
      );
      // 只有 IsExternal=true 的独立外挂字幕才标为 isExternal=true
      expect(src.subtitleTracks[1].isExternal, isTrue);
    });
  });

  group('PlexAdapter', () {
    const plexProfile = ServerProfile(
      id: 'plex_1',
      name: 'My Plex',
      type: ServerType.plex,
      serverUrl: 'https://plex.example.com:32400',
      accessToken: 'plextok',
      userId: 'mach1',
      username: 'bob',
    );

    test('parses libraries and direct-play metadata', () async {
      final dio = Dio();
      dio.httpClientAdapter = _MockAdapter((opts) {
        if (opts.path.endsWith('/library/sections')) {
          return {
            'body': {
              'MediaContainer': {
                'Directory': [
                  {'key': '1', 'title': '电影', 'type': 'movie'},
                  {'key': '2', 'title': '剧集', 'type': 'show'},
                ],
              },
            },
          };
        }
        if (opts.path.endsWith('/library/metadata/42')) {
          return {
            'body': {
              'MediaContainer': {
                'Metadata': [
                  {
                    'ratingKey': '42',
                    'title': '星际穿越',
                    'type': 'movie',
                    'year': 2014,
                    'duration': 10140000,
                    'viewOffset': 600000,
                    'Media': [
                      {
                        'id': '100',
                        'container': 'mkv',
                        'videoResolution': '4k',
                        'Part': [
                          {
                            'id': '200',
                            'key': '/library/parts/200/file.mkv',
                            'size': 64424509440,
                            'file': '/movies/Interstellar.REMUX.mkv',
                          },
                        ],
                      },
                    ],
                  },
                ],
              },
            },
          };
        }
        return {'body': {}};
      });

      final adapter = PlexAdapter(
        profile: plexProfile,
        clientId: 'dw-test',
        dio: dio,
      );
      final libs = await adapter.getLibraries();
      expect(libs.length, 2);
      expect(libs.first.name, '电影');

      final info = await adapter.getPlaybackInfo('42');
      final src = info.primarySource!;
      expect(
        src.streamUrl,
        'https://plex.example.com:32400/library/parts/200/file.mkv?X-Plex-Token=plextok',
      );
      expect(src.isRemux, isTrue);
    });
  });

  group('ServerProfile serialization', () {
    test('round-trips Dongwen profile with lineTokens', () {
      const p = ServerProfile(
        id: 'dw_1',
        name: '冬温 · 德国直连',
        type: ServerType.dongwen,
        serverUrl: 'https://de.dongwen.cc',
        accessToken: 'abc',
        userId: 'u1',
        username: 'alice',
        lineTokens: {'phoenix': 'abc', 'lite': 'def'},
        dongwen: DongwenAccountMeta(
          portalToken: 'ptok',
          username: 'alice',
          planTier: 'lite',
          lines: [
            DongwenLine(
              key: 'phoenix',
              name: '德国直连',
              url: 'https://de.dongwen.cc',
            ),
          ],
          activeLineKey: 'phoenix',
        ),
      );
      final restored = ServerProfile.fromJson(p.toJson());
      expect(restored.type, ServerType.dongwen);
      expect(restored.lineTokens['lite'], 'def');
      expect(restored.dongwen?.activeLine?.url, 'https://de.dongwen.cc');
      expect(MediaItemType.movie.isPlayable, isTrue);
    });
  });
}
