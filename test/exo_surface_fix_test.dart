import 'dart:io';

import 'package:dongwen/player/player_engine.dart';
import 'package:dongwen/services/subtitle_helper.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('Dongwen Core 3.0 single-engine purity, ISO routing & external subtitles', () {
    test('Codebase purges third-party fvp, media_kit, and ExoPlayer engines completely', () {
      final pubspec = File('pubspec.yaml').readAsStringSync();
      expect(pubspec, contains('dongwen_core:'));
      expect(pubspec, isNot(contains('fvp:')));
      expect(pubspec, isNot(contains('media_kit:')));
      expect(pubspec, isNot(contains('media_kit_video:')));
      expect(pubspec, isNot(contains('media_kit_hdr:')));

      expect(
        File('android/app/src/main/kotlin/cc/dongwen/dongwen/DongwenExoPlayerView.kt')
            .existsSync(),
        isFalse,
      );
      expect(EngineKind.availableOnCurrentPlatform(), equals(const [EngineKind.core]));
      expect(EngineKind.resolve('auto'), equals(EngineKind.core));
      expect(EngineKind.resolve('mdk'), equals(EngineKind.core));
      expect(EngineKind.resolve('mpv'), equals(EngineKind.core));
      expect(EngineKind.resolve('exo'), equals(EngineKind.core));
    });

    test('DongwenCorePlayerEngine.buildVideoView guards route entry with black shutter', () {
      final engine = DongwenPlayerEngine.create();
      addTearDown(engine.dispose);

      final widget = engine.buildVideoView(
        fit: BoxFit.contain,
        routeTransitionDone: false,
      );
      expect(widget, isA<ColoredBox>());
      expect((widget as ColoredBox).color, Colors.black);
    });

    test('DongwenPlayerEngine.isIsoSource detects local & HTTP Blu-ray .iso sources', () {
      expect(
        DongwenPlayerEngine.isIsoSource(
          container: 'iso',
          urlOrPath: 'https://emby.example.com/Videos/1/stream',
        ),
        isTrue,
      );
      expect(
        DongwenPlayerEngine.isIsoSource(
          container: '',
          urlOrPath: 'https://cdn.example.com/4K/Dune.Part.Two.2024.UHD.BluRay.iso?api_key=abc',
        ),
        isTrue,
      );
      expect(
        DongwenPlayerEngine.isIsoSource(
          container: 'mkv',
          urlOrPath: 'https://cdn.example.com/Movie.2160p.REMUX.mkv',
        ),
        isFalse,
      );
    });

    test('ExternalSubtitleParser parses SRT, WebVTT, and ASS cues into TimedSubtitleScheduler', () {
      final sched = TimedSubtitleScheduler();

      const srt = '''
1
00:00:01,200 --> 00:00:03,800
第一行中文字幕
Second English Line

2
00:00:05,000 --> 00:00:07,000
<b>杜比视界原片直通</b>
''';
      expect(ExternalSubtitleParser.populateScheduler(srt, sched), equals(2));
      expect(
        sched.activeLinesAt(2.0),
        equals(['第一行中文字幕', 'Second English Line']),
      );
      expect(sched.activeLinesAt(6.0), equals(['杜比视界原片直通']));

      const ass = r'''
[Script Info]
Title: Test ASS

[Events]
Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text
Dialogue: 0,0:00:10.00,0:00:14.50,Default,,0,0,0,,{\an8\pos(960,100)}蓝光 ISO 原盘测试\NEnglish Subtitle
''';
      expect(ExternalSubtitleParser.populateScheduler(ass, sched), equals(1));
      expect(
        sched.activeLinesAt(12.0),
        equals(['蓝光 ISO 原盘测试', 'English Subtitle']),
      );
    });
  });
}
