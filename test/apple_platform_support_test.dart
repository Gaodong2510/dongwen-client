import 'dart:io';

import 'package:dongwen/screens/player_screen.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('v2.2.34 iOS & macOS native platform support', () {
    test('iOS Podfile, Info.plist, and AppDelegate.swift configure deployment 15.0, ATS, audio session, wakelock, and brightness', () {
      final podfile = File('ios/Podfile').readAsStringSync();
      expect(podfile, contains("platform :ios, '15.0'"));
      expect(podfile, contains('flutter_install_all_ios_pods'));

      final plist = File('ios/Runner/Info.plist').readAsStringSync();
      expect(plist, contains('NSAppTransportSecurity'));
      expect(plist, contains('NSAllowsLocalNetworking'));
      expect(plist, contains('UIBackgroundModes'));
      expect(plist, contains('<string>audio</string>'));

      final appDelegate = File('ios/Runner/AppDelegate.swift').readAsStringSync();
      expect(appDelegate, contains('AVAudioSession'));
      expect(appDelegate, contains('.playback'));
      expect(appDelegate, contains('dongwen/display'));
      expect(appDelegate, contains('isIdleTimerDisabled'));
      expect(appDelegate, contains('getScreenBrightness'));
      expect(appDelegate, contains('setScreenBrightness'));
    });

    test('macOS Podfile, Release.entitlements, Info.plist, and MainFlutterWindow.swift configure deployment 12.0, loopback server, ATS, and fullscreen', () {
      final podfile = File('macos/Podfile').readAsStringSync();
      expect(podfile, contains("platform :osx, '12.0'"));
      expect(podfile, contains('flutter_install_all_macos_pods'));

      final entitlements = File('macos/Runner/Release.entitlements').readAsStringSync();
      expect(entitlements, contains('com.apple.security.network.client'));
      expect(entitlements, contains('com.apple.security.network.server'));

      final plist = File('macos/Runner/Info.plist').readAsStringSync();
      expect(plist, contains('NSAppTransportSecurity'));
      expect(plist, contains('NSAllowsLocalNetworking'));

      final windowSwift = File('macos/Runner/MainFlutterWindow.swift').readAsStringSync();
      expect(windowSwift, contains('dongwen/window'));
      expect(windowSwift, contains('toggleFullScreen'));
    });

    test('PlayerScreen mounts HdrVideo on surfaceChangedStream to prevent iOS/macOS attach deadlock', () {
      final player = File('lib/screens/player_screen.dart').readAsStringSync();
      expect(player, contains('_engineReady = true;'));
      expect(player, contains('Platform.isAndroid || Platform.isIOS'));
      expect(player, contains('EngineKind.availableOnCurrentPlatform().length > 1'));
      expect(player, contains('_drawerSegmentedBar'));
      expect(player, isNot(contains('高级色彩与诊断')));
    });

    test('v2.2.35 iOS 4K DV crash safeguards and full-width desktop DIY zone', () {
      final engine = File('lib/player/player_engine.dart').readAsStringSync();
      expect(engine, contains("if (Platform.isIOS) return 'videotoolbox,videotoolbox-copy';"));
      expect(engine, contains("'hdr-compute-peak': 'no'"));
      expect(engine, contains('start == HdrOutputStart.failed || start == HdrOutputStart.lost'));
      expect(engine, contains("('wid', '0')"));
      expect(engine, contains("('vo', 'libmpv')"));

      final diy = File('lib/screens/diy_zone_screen.dart').readAsStringSync();
      expect(diy, isNot(contains('maxWidth: 1180')));
    });

    test('v2.2.37 iOS stuck 2x long-press safeguards and safe zone filtering', () {
      final player = File('lib/screens/player_screen.dart').readAsStringSync();
      expect(player, contains('onLongPressCancel: _endLongPressBoost'));
      expect(player, contains('onLongPressUp: _endLongPressBoost'));
      expect(player, contains('onPointerCancel:'));
      expect(player, contains('onPointerUp:'));
      expect(player, contains('didChangeMetrics()'));
      expect(player, contains('AppLifecycleState.inactive'));
      expect(player, contains('isWithinLongPressSafeZone'));

      const iphone13MiniLandscape = Size(812, 375);
      // Central playback zone passes
      expect(
        PlayerScreen.isWithinLongPressSafeZone(
          localPosition: const Offset(406, 188),
          viewportSize: iphone13MiniLandscape,
          controlsVisible: false,
        ),
        isTrue,
      );
      // Thin left/right bezel grip rejected
      expect(
        PlayerScreen.isWithinLongPressSafeZone(
          localPosition: const Offset(18, 188),
          viewportSize: iphone13MiniLandscape,
          controlsVisible: false,
        ),
        isFalse,
      );
      expect(
        PlayerScreen.isWithinLongPressSafeZone(
          localPosition: const Offset(798, 188),
          viewportSize: iphone13MiniLandscape,
          controlsVisible: false,
        ),
        isFalse,
      );
      // Home indicator / bottom HUD bar rejected
      expect(
        PlayerScreen.isWithinLongPressSafeZone(
          localPosition: const Offset(406, 355),
          viewportSize: iphone13MiniLandscape,
          controlsVisible: false,
        ),
        isFalse,
      );
      expect(
        PlayerScreen.isWithinLongPressSafeZone(
          localPosition: const Offset(406, 290),
          viewportSize: iphone13MiniLandscape,
          controlsVisible: true,
        ),
        isFalse,
      );
      // Top status bar / HUD bar rejected
      expect(
        PlayerScreen.isWithinLongPressSafeZone(
          localPosition: const Offset(406, 40),
          viewportSize: iphone13MiniLandscape,
          controlsVisible: false,
        ),
        isFalse,
      );
      expect(
        PlayerScreen.isWithinLongPressSafeZone(
          localPosition: const Offset(406, 70),
          viewportSize: iphone13MiniLandscape,
          controlsVisible: true,
        ),
        isFalse,
      );
    });
  });
}
