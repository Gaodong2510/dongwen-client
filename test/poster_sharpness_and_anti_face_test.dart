import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:dongwen/models/media_models.dart';
import 'package:dongwen/services/danmaku_mask_service.dart';
import 'package:dongwen/services/danmaku_service.dart';
import 'package:dongwen/services/storage_service.dart';
import 'package:dongwen/theme/dongwen_theme.dart';
import 'package:dongwen/widgets/danmaku_overlay.dart';
import 'package:dongwen/widgets/poster_card.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Future<ui.Image> _makeTestMaskImage(int w, int h) {
  final c = Completer<ui.Image>();
  final rgba = DanmakuMaskService.alphaToRgba(
    Uint8List.fromList(List<int>.filled(w * h, 200)),
  );
  ui.decodeImageFromPixels(
    rgba,
    w,
    h,
    ui.PixelFormat.rgba8888,
    (img) => c.complete(img),
  );
  return c.future;
}

void main() {
  group('PosterCard sharpness & DPR memCacheWidth', () {
    test('computeMemCacheWidth scales with high DPR screens without upscaling blur', () {
      // 108dp card on 3.0x phone -> >= 360px (was 207px in older builds!)
      expect(PosterCard.computeMemCacheWidth(108, 3.0), greaterThanOrEqualTo(370));
      // 108dp card on 3.5x flagship phone -> ~435px
      expect(PosterCard.computeMemCacheWidth(108, 3.5), greaterThanOrEqualTo(430));
      // 140dp desktop card on 2.0x -> >= 360px
      expect(PosterCard.computeMemCacheWidth(140, 2.0), greaterThanOrEqualTo(360));
      // Clamped safely at upper bound 720px to protect GPU memory
      expect(PosterCard.computeMemCacheWidth(300, 4.0), equals(720));
    });

    testWidgets('PosterCard configures FilterQuality.medium and native DPR decode width', (tester) async {
      final item = MediaItem(
        id: 'p1',
        name: '高清海报测试',
        type: MediaItemType.movie,
        posterUrl: 'https://emby.example.com/Items/p1/Images/Primary?maxWidth=640&quality=92',
      );
      await tester.pumpWidget(
        MediaQuery(
          data: const MediaQueryData(
            size: Size(390, 844),
            devicePixelRatio: 3.5,
          ),
          child: MaterialApp(
            theme: DongwenTheme.dark(),
            home: Scaffold(
              body: PosterCard(
                item: item,
                width: 108,
                onTap: () {},
              ),
            ),
          ),
        ),
      );
      final img = tester.widget<CachedNetworkImage>(find.byType(CachedNetworkImage));
      expect(img.filterQuality, FilterQuality.medium);
      expect(img.memCacheWidth, PosterCard.computeMemCacheWidth(108, 3.5));
    });
  });

  group('PlayerSettings danmakuAntiFace serialization', () {
    test('defaults to false and round-trips through JSON and copyWith', () {
      const defaults = PlayerSettings();
      expect(defaults.danmakuAntiFace, isFalse);
      expect(defaults.toJson()['danmakuAntiFace'], isFalse);

      final enabled = defaults.copyWith(danmakuAntiFace: true);
      expect(enabled.danmakuAntiFace, isTrue);
      final decoded = PlayerSettings.fromJson(enabled.toJson());
      expect(decoded.danmakuAntiFace, isTrue);

      // Missing key in legacy JSON safely defaults to false
      final legacy = PlayerSettings.fromJson(const {'danmakuEnabled': true});
      expect(legacy.danmakuAntiFace, isFalse);
    });
  });

  group('Danmaku anti-face mask & safe-band lane routing', () {
    test('alphaToRgba expands alpha plane into white RGBA8888 bytes', () {
      final rgba = DanmakuMaskService.alphaToRgba(Uint8List.fromList([0, 128, 255]));
      expect(rgba, equals(Uint8List.fromList([
        255, 255, 255, 0,
        255, 255, 255, 128,
        255, 255, 255, 255,
      ])));
    });

    test('buildLaneOrder prioritizes top and bottom safe zones over center portrait band', () {
      final normal = DanmakuOverlay.buildLaneOrder(
        laneCount: 10,
        canvasHeight: 360,
        laneHeight: 28,
        avoidCenterBand: false,
      );
      expect(normal, equals([0, 1, 2, 3, 4, 5, 6, 7, 8, 9]));

      final smart = DanmakuOverlay.buildLaneOrder(
        laneCount: 10,
        canvasHeight: 360,
        laneHeight: 28,
        avoidCenterBand: true,
      );
      // Lanes 0,1,2 are top safe (<28%), lanes 8,9 are bottom safe (>70%); middle lanes come last
      expect(smart.sublist(0, 3), equals([0, 1, 2]));
      expect(smart.sublist(3, 5), equals([8, 9]));
      expect(smart.toSet().length, equals(10));
      // Lane nearest 48% vertical center (lane 5) must be placed at the very end
      expect(smart.last, equals(5));
    });

    test('computeMaskTargetRect aligns letterboxed contain and zoomed cover video precisely', () {
      // 16:9 video in 2:1 (800x400) viewport with BoxFit.contain -> pillarboxed centered
      final containRect = DanmakuOverlay.computeMaskTargetRect(
        canvasSize: const Size(800, 400),
        videoWidth: 1920,
        videoHeight: 1080,
        videoFit: BoxFit.contain,
        maskMatchesViewport: false,
      );
      expect(containRect.height, closeTo(400.0, 0.01));
      expect(containRect.width, closeTo(711.11, 0.1));
      expect(containRect.left, closeTo(44.44, 0.1));
      expect(containRect.top, closeTo(0.0, 0.01));

      // 16:9 video in 2:1 (800x400) viewport with BoxFit.cover -> fills width, overflows vertically
      final coverRect = DanmakuOverlay.computeMaskTargetRect(
        canvasSize: const Size(800, 400),
        videoWidth: 1920,
        videoHeight: 1080,
        videoFit: BoxFit.cover,
        maskMatchesViewport: false,
      );
      expect(coverRect.width, closeTo(800.0, 0.01));
      expect(coverRect.height, closeTo(450.0, 0.01));
      expect(coverRect.top, closeTo(-25.0, 0.01));

      // Full-viewport capture passes bounds directly
      final fullRect = DanmakuOverlay.computeMaskTargetRect(
        canvasSize: const Size(800, 400),
        videoWidth: 1920,
        videoHeight: 1080,
        videoFit: BoxFit.contain,
        maskMatchesViewport: true,
      );
      expect(fullRect, equals(const Rect.fromLTWH(0, 0, 800, 400)));
    });

    testWidgets('DanmakuOverlay wraps CustomPaint with ShaderMask(dstOut) only when faceMask is present', (tester) async {
      const comments = [
        DanmakuComment(timeSec: 1.0, mode: 1, color: Colors.white, text: '前方高能'),
      ];

      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 800,
              height: 400,
              child: DanmakuOverlay(
                comments: comments,
                positionSec: 0.5,
                playing: false,
                enabled: true,
                faceMask: null,
              ),
            ),
          ),
        ),
      );
      expect(find.byKey(const ValueKey('danmaku_face_mask_shader')), findsNothing);

      final mask = await tester.runAsync(() => _makeTestMaskImage(16, 9));
      addTearDown(() => mask?.dispose());

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 800,
              height: 400,
              child: DanmakuOverlay(
                comments: comments,
                positionSec: 0.5,
                playing: false,
                enabled: true,
                faceMask: mask,
                videoWidth: 1920,
                videoHeight: 1080,
              ),
            ),
          ),
        ),
      );
      final shaderMask = tester.widget<ShaderMask>(
        find.byKey(const ValueKey('danmaku_face_mask_shader')),
      );
      expect(shaderMask.blendMode, BlendMode.dstOut);
    });
  });
}
