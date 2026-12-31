import 'dart:io';

import 'package:dongwen/models/media_models.dart';
import 'package:dongwen/player/player_engine.dart';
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
      expect(engine, contains("'videotoolbox,videotoolbox-copy'"));
      expect(engine, contains("'hdr-compute-peak': 'no'"));
      expect(engine, contains('start == HdrOutputStart.failed || start == HdrOutputStart.lost'));
      expect(engine, contains("('wid', '0')"));
      expect(engine, contains("('vo', 'libmpv')"));

      final diy = File('lib/screens/diy_zone_screen.dart').readAsStringSync();
      expect(diy, isNot(contains('maxWidth: 1180')));
    });

    test('v2.2.38 iOS DV Profile 5 P010 zero-copy color fix and immersive DIY status bar', () {
      final engine = File('lib/player/player_engine.dart').readAsStringSync();
      expect(engine, contains("'hwdec-image-format': _resolveIosHwdecImageFormat(source)"));
      expect(engine, contains("return needsIosP010Output(source) ? 'p010' : 'no';"));
      expect(engine, contains('_upgradeIosBgraToP010'));
      expect(engine, contains("vp.hwPixelformat == 'bgra' || vp.pixelformat == 'bgra'"));

      // Apple TV+ DV Profile 5 without pre-probed MediaStreams (like Widow's Bay S01E01)
      const dvP5 = MediaSourceInfo(
        id: 's1',
        name: "Widow's Bay.2026.S01E01.2160p.WEB-DL.DV.HEVC.DDP.5.1.Atmos",
        path: "/mnt/share/DIY专区/寡妇湾/Widow's Bay.2026.S01E01.2160p.WEB-DL.DV.HEVC.mkv",
        container: 'mkv',
        streamUrl: 'https://example.com/v.mkv',
      );
      expect(MpvPlayerEngine.needsIosP010Output(dvP5), isTrue);

      // Standard HDR10 10-bit
      const hdr10 = MediaSourceInfo(
        id: 's2',
        name: 'Movie.2160p.HDR10.HEVC',
        path: '/mnt/share/Movie.mkv',
        container: 'mkv',
        streamUrl: 'https://example.com/h.mkv',
      );
      expect(MpvPlayerEngine.needsIosP010Output(hdr10), isTrue);

      // 10-bit BT.2020 / Main 10 stream
      const anime10 = MediaSourceInfo(
        id: 's3',
        name: 'Anime.1080p',
        path: '/mnt/share/Anime.mkv',
        container: 'mkv',
        streamUrl: 'https://example.com/a.mkv',
        videoTracks: [
          MediaTrack(
            index: 0,
            type: 'video',
            title: '1080p HEVC Main 10',
            codec: 'hevc',
            colorSpace: 'bt2020nc',
          ),
        ],
      );
      expect(MpvPlayerEngine.needsIosP010Output(anime10), isTrue);

      // Standard 8-bit SDR stays on native NV12 ('no')
      const sdr8 = MediaSourceInfo(
        id: 's4',
        name: 'Show.1080p.H264.WEB-DL',
        path: '/mnt/share/Show.mkv',
        container: 'mkv',
        streamUrl: 'https://example.com/s.mkv',
        videoTracks: [
          MediaTrack(
            index: 0,
            type: 'video',
            title: '1080p H264',
            codec: 'h264',
            colorSpace: 'bt709',
          ),
        ],
      );
      expect(MpvPlayerEngine.needsIosP010Output(sdr8), isFalse);

      // DIY Zone status bar immersion: full-bleed transparent pull-refresh + edge-to-edge overlay
      final diy = File('lib/screens/diy_zone_screen.dart').readAsStringSync();
      expect(diy, contains('AnnotatedRegion<SystemUiOverlayStyle>'));
      expect(diy, contains('backgroundColor: Colors.transparent'));
      expect(diy, contains('topPadding: topInset'));
      expect(diy, isNot(contains('SafeArea(\n              bottom: false,\n              child: DongwenPullRefresh')));

      final mainDart = File('lib/main.dart').readAsStringSync();
      expect(mainDart, contains('SystemUiMode.edgeToEdge'));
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
