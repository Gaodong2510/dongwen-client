import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:dongwen/models/media_models.dart';
import 'package:dongwen/player/player_engine.dart';
import 'package:dongwen/services/danmaku_mask_service.dart';
import 'package:dongwen/services/danmaku_service.dart';
import 'package:dongwen/services/storage_service.dart';
import 'package:dongwen/theme/dongwen_theme.dart';
import 'package:dongwen/widgets/danmaku_overlay.dart';
import 'package:dongwen/widgets/poster_card.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Future<ui.Image> _makeHalfMaskImage(int w, int h) {
  // Left half = background (alpha 0), right half = detected person (alpha 255)
  final alpha = Uint8List(w * h);
  for (int y = 0; y < h; y++) {
    for (int x = 0; x < w; x++) {
      alpha[y * w + x] = x >= w ~/ 2 ? 255 : 0;
    }
  }
  final rgba = DanmakuMaskService.alphaToRgba(alpha);
  final c = Completer<ui.Image>();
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
  group('PosterCard & MDK native playback sharpness', () {
    test('computeMemCacheWidth scales with high DPR screens without upscaling blur', () {
      expect(PosterCard.computeMemCacheWidth(108, 3.0), greaterThanOrEqualTo(370));
      expect(PosterCard.computeMemCacheWidth(108, 3.5), greaterThanOrEqualTo(430));
      expect(PosterCard.computeMemCacheWidth(140, 2.0), greaterThanOrEqualTo(360));
      expect(PosterCard.computeMemCacheWidth(300, 4.0), equals(720));
    });

    test('DongwenPlayerEngine preserves full 4K native texture resolution without 2560px downscale cap', () {
      expect(DongwenPlayerEngine.computeNativeTextureSize(3840, 2160), equals((3840, 2160)));
      expect(DongwenPlayerEngine.computeNativeTextureSize(1920, 1080), equals((1920, 1080)));
      expect(DongwenPlayerEngine.computeNativeTextureSize(3840, 1605), equals((3840, 1604)));
      expect(DongwenPlayerEngine.computeNativeTextureSize(0, 0), equals((1920, 1080)));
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

  group('PlayerSettings danmakuAntiFace & hdrPassthrough serialization', () {
    test('defaults and round-trips through JSON and copyWith', () {
      const defaults = PlayerSettings();
      expect(defaults.danmakuAntiFace, isFalse);
      expect(defaults.hdrPassthrough, isTrue);
      expect(defaults.playerEngine, equals('core'));
      expect(defaults.toJson()['danmakuAntiFace'], isFalse);
      expect(defaults.toJson()['hdrPassthrough'], isTrue);

      final updated = defaults.copyWith(
        danmakuAntiFace: true,
        hdrPassthrough: false,
      );
      expect(updated.danmakuAntiFace, isTrue);
      expect(updated.hdrPassthrough, isFalse);
      final decoded = PlayerSettings.fromJson(updated.toJson());
      expect(decoded.danmakuAntiFace, isTrue);
      expect(decoded.hdrPassthrough, isFalse);
      expect(decoded.playerEngine, equals('core'));

      final legacy = PlayerSettings.fromJson(const {'danmakuEnabled': true, 'playerEngine': 'mpv'});
      expect(legacy.danmakuAntiFace, isFalse);
      expect(legacy.hdrPassthrough, isTrue);
      expect(legacy.playerEngine, equals('core'));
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

    test('DanmakuMaskStatus reports clear live drawer diagnostics', () {
      const locked = DanmakuMaskStatus(
        active: true,
        aiAvailable: true,
        personDetected: true,
        captureSource: 'MDK 直采',
        inferenceMs: 18,
        coveragePct: 24,
      );
      expect(
        locked.describeForDrawer(enabled: true, isAndroid: true),
        contains('AI 已锁定人像遮罩（MDK 直采 · 18ms · 人物 24%）'),
      );

      const fallback = DanmakuMaskStatus(
        active: false,
        aiAvailable: false,
        lastError: 'interp_init: mock',
      );
      expect(
        fallback.describeForDrawer(enabled: true, isAndroid: true),
        contains('已自动切安全轨道避让'),
      );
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
      expect(smart.sublist(0, 3), equals([0, 1, 2]));
      expect(smart.sublist(3, 5), equals([8, 9]));
      expect(smart.toSet().length, equals(10));
      expect(smart.last, equals(5));
    });

    test('computeMaskTargetRect aligns letterboxed contain and zoomed cover video precisely', () {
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

      final fullRect = DanmakuOverlay.computeMaskTargetRect(
        canvasSize: const Size(800, 400),
        videoWidth: 1920,
        videoHeight: 1080,
        videoFit: BoxFit.contain,
        maskMatchesViewport: true,
      );
      expect(fullRect, equals(const Rect.fromLTWH(0, 0, 800, 400)));
    });

    testWidgets('paintMaskedDanmakuCanvas punches transparent dstOut cutout over person mask pixels', (tester) async {
      final mask = await tester.runAsync(() => _makeHalfMaskImage(16, 8));
      addTearDown(() => mask?.dispose());
      expect(mask, isNotNull);

      final result = await tester.runAsync(() async {
        const size = Size(64, 32);
        final recorder = ui.PictureRecorder();
        final canvas = Canvas(recorder);
        paintMaskedDanmakuCanvas(
          canvas: canvas,
          size: size,
          faceMask: mask,
          faceMaskTargetRect: Offset.zero & size,
          paintBullets: () {
            // Paint solid white horizontal danmaku bar across the entire width
            canvas.drawRect(
              const Rect.fromLTWH(0, 8, 64, 16),
              Paint()..color = const Color(0xFFFFFFFF),
            );
          },
        );
        final picture = recorder.endRecording();
        final img = await picture.toImage(64, 32);
        picture.dispose();
        final bytes = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
        img.dispose();
        return bytes!.buffer.asUint8List();
      });

      expect(result, isNotNull);
      // Sample left side (x=10, y=16, unmasked background): danmaku remains solid white (alpha == 255)
      final leftAlpha = result![(16 * 64 + 10) * 4 + 3];
      expect(leftAlpha, equals(255));
      // Sample right side (x=54, y=16, inside person mask): danmaku is cleanly punched out (alpha == 0)
      final rightAlpha = result[(16 * 64 + 54) * 4 + 3];
      expect(rightAlpha, equals(0));
    });

    testWidgets('DanmakuOverlay renders CustomPaint directly without Impeller-fragile ShaderMask', (tester) async {
      const comments = [
        DanmakuComment(timeSec: 1.0, mode: 1, color: Colors.white, text: '前方高能'),
      ];
      final mask = await tester.runAsync(() => _makeHalfMaskImage(16, 8));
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
      expect(find.byKey(const ValueKey('danmaku_canvas')), findsOneWidget);
      expect(find.byType(ShaderMask), findsNothing);
    });
  });
}
