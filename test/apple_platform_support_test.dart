import 'dart:io';

import 'package:dongwen/screens/player_screen.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('iOS, macOS & Dongwen Core 3.0 single-engine platform support', () {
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

    test('PlayerScreen & AccountScreen expose pure Dongwen Core 3.0 HDR passthrough and Blu-ray ISO UI', () {
      final player = File('lib/screens/player_screen.dart').readAsStringSync();
      expect(player, contains('_engineReady = true;'));
      expect(player, contains('requiresSeeThroughScaffold'));
      expect(player, contains('DongwenPlayerEngine.isIsoSource'));
      expect(player, contains('蓝光 ISO 原盘标题'));
      expect(player, contains('章节跳转'));
      expect(player, contains('HDR 原片亮度直通'));
      expect(player, isNot(contains('暂不支持直接解码 ISO 结构')));

      final account = File('lib/screens/account_screen.dart').readAsStringSync();
      expect(account, contains('Dongwen Core 3.0'));
      expect(account, contains('HDR 原片亮度直通'));
      expect(account, contains('杜比视界 P5 / P8 动态重塑'));
      expect(account, isNot(contains('Tri-Engine')));

      final diy = File('lib/screens/diy_zone_screen.dart').readAsStringSync();
      expect(diy, isNot(contains('maxWidth: 1180')));
      expect(diy, contains('AnnotatedRegion<SystemUiOverlayStyle>'));
      expect(diy, contains('backgroundColor: Colors.transparent'));

      final mainDart = File('lib/main.dart').readAsStringSync();
      expect(mainDart, contains('SystemUiMode.edgeToEdge'));
    });

    test('iOS stuck 2x long-press safeguards and safe zone filtering', () {
      final player = File('lib/screens/player_screen.dart').readAsStringSync();
      expect(player, contains('onLongPressCancel: _endLongPressBoost'));
      expect(player, contains('onLongPressUp: _endLongPressBoost'));
      expect(player, contains('onPointerCancel:'));
      expect(player, contains('onPointerUp:'));
      expect(player, contains('didChangeMetrics()'));
      expect(player, contains('AppLifecycleState.inactive'));
      expect(player, contains('isWithinLongPressSafeZone'));

      const iphone13MiniLandscape = Size(812, 375);
      expect(
        PlayerScreen.isWithinLongPressSafeZone(
          localPosition: const Offset(406, 188),
          viewportSize: iphone13MiniLandscape,
          controlsVisible: false,
        ),
        isTrue,
      );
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
