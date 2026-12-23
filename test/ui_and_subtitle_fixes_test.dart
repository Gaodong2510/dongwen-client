import 'package:dongwen/models/media_models.dart';
import 'package:dongwen/services/danmaku_service.dart';
import 'package:dongwen/services/subtitle_helper.dart';
import 'package:dongwen/widgets/danmaku_overlay.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('SubtitleHelper.buildClientFallbackAiTrack', () {
    const baseSource = MediaSourceInfo(
      id: 'mediasource_999046598320228',
      name: 'MKV',
      container: 'mkv',
      streamUrl: 'https://stream.dongwen.cc/emby/Videos/999046598320228/stream.mkv',
      subtitleTracks: [],
    );

    test('builds AI track for unprobed Dongwen movie preferring English over French', () {
      final track = SubtitleHelper.buildClientFallbackAiTrack(
        isDongwen: true,
        isOffline: false,
        serverBaseUrl: 'https://stream.dongwen.cc/',
        accessToken: 'tok_abc',
        itemId: '999046598320228',
        source: baseSource,
        engineSubtitles: const [
          SubtitleCandidate(
            id: '0',
            title: 'Français (Canada)',
            language: 'fre',
            codec: 'subrip',
            isExternal: false,
          ),
          SubtitleCandidate(
            id: '1',
            title: 'English [SDH]',
            language: 'eng',
            codec: 'subrip',
            isExternal: false,
          ),
        ],
      );

      expect(track, isNotNull);
      expect(track!.index, equals(9001));
      expect(SubtitleHelper.isAiTrack(track), isTrue);
      expect(
        track.deliveryUrl,
        equals(
          'https://stream.dongwen.cc/emby/Videos/999046598320228/mediasource_999046598320228/Subtitles/9001/0/Stream.vtt?ord=1&api_key=tok_abc',
        ),
      );
    });

    test('preserves ffmpeg 0:s:<ord> ordinal when bitmap track precedes text track', () {
      final track = SubtitleHelper.buildClientFallbackAiTrack(
        isDongwen: true,
        isOffline: false,
        serverBaseUrl: 'https://stream.dongwen.cc',
        accessToken: 'tok',
        itemId: '123',
        source: baseSource,
        engineSubtitles: const [
          SubtitleCandidate(
            id: '0',
            title: 'English PGS',
            language: 'eng',
            codec: 'hdmv_pgs_subtitle',
            isExternal: false,
            isBitmap: true,
          ),
          SubtitleCandidate(
            id: '1',
            title: 'Japanese',
            language: 'jpn',
            codec: 'ass',
            isExternal: false,
          ),
        ],
      );

      expect(track, isNotNull);
      expect(track!.index, equals(9001));
      expect(track.deliveryUrl, contains('ord=1'));
    });

    test('returns null when Chinese subtitle already exists', () {
      final track = SubtitleHelper.buildClientFallbackAiTrack(
        isDongwen: true,
        isOffline: false,
        serverBaseUrl: 'https://stream.dongwen.cc',
        accessToken: 'tok',
        itemId: '123',
        source: baseSource,
        engineSubtitles: const [
          SubtitleCandidate(
            id: '0',
            title: '简体中文',
            language: 'chi',
            codec: 'subrip',
            isExternal: false,
          ),
          SubtitleCandidate(
            id: '1',
            title: 'English',
            language: 'eng',
            codec: 'subrip',
            isExternal: false,
          ),
        ],
      );
      expect(track, isNull);
    });

    test('returns null for non-Dongwen server, offline playback, or bitmap-only tracks', () {
      const engSub = [
        SubtitleCandidate(
          id: '0',
          title: 'English',
          language: 'eng',
          codec: 'subrip',
          isExternal: false,
        ),
      ];
      expect(
        SubtitleHelper.buildClientFallbackAiTrack(
          isDongwen: false,
          isOffline: false,
          serverBaseUrl: 'https://emby.example.com',
          accessToken: 'tok',
          itemId: '123',
          source: baseSource,
          engineSubtitles: engSub,
        ),
        isNull,
      );
      expect(
        SubtitleHelper.buildClientFallbackAiTrack(
          isDongwen: true,
          isOffline: true,
          serverBaseUrl: 'https://stream.dongwen.cc',
          accessToken: 'tok',
          itemId: '123',
          source: baseSource,
          engineSubtitles: engSub,
        ),
        isNull,
      );
      expect(
        SubtitleHelper.buildClientFallbackAiTrack(
          isDongwen: true,
          isOffline: false,
          serverBaseUrl: 'https://stream.dongwen.cc',
          accessToken: 'tok',
          itemId: '123',
          source: baseSource,
          engineSubtitles: const [
            SubtitleCandidate(
              id: '0',
              title: 'English PGS',
              language: 'eng',
              codec: 'pgs',
              isExternal: false,
            ),
          ],
        ),
        isNull,
      );
    });
  });

  group('DanmakuOverlay opacity', () {
    testWidgets('applies live Opacity widget around CustomPaint and updates immediately', (tester) async {
      final comments = [
        const DanmakuComment(
          timeSec: 1.0,
          mode: 1,
          color: Colors.white,
          text: '测试弹幕',
        ),
      ];

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 400,
              height: 200,
              child: DanmakuOverlay(
                comments: comments,
                positionSec: 1.0,
                playing: false,
                enabled: true,
                opacity: 0.85,
              ),
            ),
          ),
        ),
      );

      final opacityBefore = tester.widget<Opacity>(find.byType(Opacity));
      expect(opacityBefore.opacity, closeTo(0.85, 0.001));

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 400,
              height: 200,
              child: DanmakuOverlay(
                comments: comments,
                positionSec: 1.0,
                playing: false,
                enabled: true,
                opacity: 0.30,
              ),
            ),
          ),
        ),
      );

      final opacityAfter = tester.widget<Opacity>(find.byType(Opacity));
      expect(opacityAfter.opacity, closeTo(0.30, 0.001));
    });
  });
}
