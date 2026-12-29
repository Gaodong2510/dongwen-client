import 'dart:io';

import 'package:dongwen/player/player_engine.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('v2.2.33 Android EXO SurfaceView Z-order & shutter fix', () {
    test('DongwenExoPlayerView.kt elevates SurfaceView above paused FlutterSurfaceView and guards first frame with black shutter', () {
      final kt = File(
        'android/app/src/main/kotlin/cc/dongwen/dongwen/DongwenExoPlayerView.kt',
      ).readAsStringSync();

      expect(kt, contains('setZOrderMediaOverlay(true)'));
      expect(kt, contains('shutterView'));
      expect(kt, contains('override fun onRenderedFirstFrame()'));
      expect(kt, contains('shutterView.visibility = View.INVISIBLE'));
    });

    test('ExoPlayerEngine.buildVideoView returns pure black placeholder until routeTransitionDone', () {
      final engine = ExoPlayerEngine();
      addTearDown(engine.dispose);

      final widget = engine.buildVideoView(
        fit: BoxFit.contain,
        routeTransitionDone: false,
      );
      expect(widget, isA<ColoredBox>());
      expect((widget as ColoredBox).color, Colors.black);
    });
  });
}
