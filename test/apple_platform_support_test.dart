import 'dart:io';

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
    });
  });
}
