import 'dart:io';
import 'dart:typed_data';

import 'package:dongwen/models/media_models.dart';
import 'package:dongwen/models/server_profile.dart';
import 'package:dongwen/services/danmaku_service.dart';
import 'package:dongwen/services/download_service.dart';
import 'package:dongwen/services/qp_service.dart';
import 'package:dongwen/services/storage_service.dart';
import 'package:dongwen/services/stream_proxy.dart';
import 'package:dongwen/services/subtitle_helper.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('Dolby Vision Profile 5 detection', () {
    test('detects pure Dolby Vision Profile 5 without BT.2020/PQ fallback', () {
      const src = MediaSourceInfo(
        id: 'ms_dv5',
        name: '欢迎来龙餐馆.2026.2160p.WEB-DL.DoVi HQ.H265 10bit.60fps',
        container: 'mkv',
        streamUrl: 'https://cdn.dongwen.cc/stream.mkv',
        videoTracks: [
          MediaTrack(
            index: 0,
            type: 'video',
            title: '4K HEVC Dolby Vision',
            codec: 'hevc',
            width: 3840,
            height: 2080,
            videoRange: 'DolbyVision',
          ),
        ],
      );
      expect(src.hasDolbyVision, isTrue);
      expect(src.isDolbyVisionProfile5, isTrue);
    });

    test('distinguishes Dolby Vision Profile 7/8.1 with HDR10 base layer', () {
      const src = MediaSourceInfo(
        id: 'ms_dv8',
        name: 'Movie.2160p.UHD.BluRay.REMUX.DV.HDR10',
        container: 'mkv',
        streamUrl: 'https://cdn.dongwen.cc/stream.mkv',
        videoTracks: [
          MediaTrack(
            index: 0,
            type: 'video',
            title: '4K HEVC Dolby Vision',
            codec: 'hevc',
            width: 3840,
            height: 2160,
            videoRange: 'DolbyVision',
            colorSpace: 'bt2020nc',
            colorTransfer: 'smpte2084',
            colorPrimaries: 'bt2020',
          ),
        ],
      );
      expect(src.hasDolbyVision, isTrue);
      expect(src.isDolbyVisionProfile5, isFalse);
    });

    test('respects explicit DvProfile field', () {
      const p5 = MediaSourceInfo(
        id: 'ms_p5',
        name: 'Demo',
        container: 'mkv',
        streamUrl: 'https://cdn.dongwen.cc/stream.mkv',
        videoTracks: [
          MediaTrack(
            index: 0,
            type: 'video',
            title: 'DV',
            codec: 'hevc',
            videoRange: 'DOVI',
            dvProfile: 5,
          ),
        ],
      );
      const p8 = MediaSourceInfo(
        id: 'ms_p8',
        name: 'Demo',
        container: 'mkv',
        streamUrl: 'https://cdn.dongwen.cc/stream.mkv',
        videoTracks: [
          MediaTrack(
            index: 0,
            type: 'video',
            title: 'DV',
            codec: 'hevc',
            videoRange: 'DOVI',
            dvProfile: 8,
          ),
        ],
      );
      expect(p5.isDolbyVisionProfile5, isTrue);
      expect(p8.isDolbyVisionProfile5, isFalse);
    });

    test('returns false for regular HDR10 and SDR', () {
      const hdr = MediaSourceInfo(
        id: 'ms_hdr',
        name: 'Movie.2160p.HDR10',
        container: 'mkv',
        streamUrl: 'https://cdn.dongwen.cc/stream.mkv',
        videoTracks: [
          MediaTrack(
            index: 0,
            type: 'video',
            title: 'HDR10',
            codec: 'hevc',
            videoRange: 'HDR 10',
            colorSpace: 'bt2020nc',
            colorTransfer: 'smpte2084',
          ),
        ],
      );
      expect(hdr.hasDolbyVision, isFalse);
      expect(hdr.isDolbyVisionProfile5, isFalse);
    });
  });

  group('SubtitleHelper Simplified Chinese preference & AI track detection', () {
    test('prefers Simplified Chinese over Traditional and English, never auto-picks AI track', () {
      const candidates = [
        SubtitleCandidate(
          id: 'emb:0',
          title: 'English',
          language: 'eng',
          codec: 'subrip',
          isExternal: false,
        ),
        SubtitleCandidate(
          id: 'emb:1',
          title: '繁體中文',
          language: 'zh-TW',
          codec: 'ass',
          isExternal: false,
        ),
        SubtitleCandidate(
          id: 'emb:2',
          title: '简体中英双语',
          language: 'zh-CN',
          codec: 'ass',
          isExternal: false,
        ),
        SubtitleCandidate(
          id: 'ext:9000',
          title: 'AI 双语翻译 (简体)',
          language: 'chi',
          codec: 'vtt',
          isExternal: true,
          deliveryUrl: 'https://example.com/sub.vtt',
          isAiTranslation: true,
        ),
      ];

      final pickedChs = SubtitleHelper.pickPreferredSubtitle(candidates, pref: 'chs');
      expect(pickedChs?.id, 'emb:2');

      final pickedCht = SubtitleHelper.pickPreferredSubtitle(candidates, pref: 'cht');
      expect(pickedCht?.id, 'emb:1');

      final pickedOff = SubtitleHelper.pickPreferredSubtitle(candidates, pref: 'off');
      expect(pickedOff, isNull);
    });

    test('never auto-selects AI translation track even when it is the only Chinese track', () {
      const candidates = [
        SubtitleCandidate(
          id: 'emb:0',
          title: 'English',
          language: 'eng',
          codec: 'subrip',
          isExternal: false,
        ),
        SubtitleCandidate(
          id: 'ext:9002',
          title: 'AI 双语翻译 (点击生成)',
          language: 'zh-CN',
          codec: 'vtt',
          isExternal: true,
          deliveryUrl: 'https://example.com/ai.vtt',
          isAiTranslation: true,
        ),
      ];
      expect(SubtitleHelper.pickPreferredSubtitle(candidates, pref: 'chs'), isNull);
    });

    test('locates server AI translation track by Index >= 9000', () {
      const src = MediaSourceInfo(
        id: 'ms1',
        name: 'Foreign.Movie.mkv',
        container: 'mkv',
        streamUrl: 'https://cdn.dongwen.cc/m.mkv',
        subtitleTracks: [
          MediaTrack(index: 2, type: 'subtitle', title: 'English', language: 'eng', codec: 'srt'),
          MediaTrack(
            index: 9002,
            type: 'subtitle',
            title: 'AI 双语翻译 (点击生成)',
            language: 'chi',
            codec: 'vtt',
            isExternal: true,
            deliveryUrl: 'https://cdn.dongwen.cc/emby/Videos/1/ms1/Subtitles/9002/0/Stream.vtt',
          ),
        ],
      );
      final ai = SubtitleHelper.findServerAiTrack(src);
      expect(ai, isNotNull);
      expect(ai!.index, 9002);
    });

    test('strips MKV ASS packet headers, override tags, HTML, and drawing vectors', () {
      expect(
        SubtitleHelper.cleanCueLines([
          r'3,0,Default,,0,0,0,,北极熊有限的狩猎季节\N变得越来越短',
        ]),
        ['北极熊有限的狩猎季节', '变得越来越短'],
      );
      expect(
        SubtitleHelper.cleanCueLines([
          r'Dialogue: 0,0:01:02.00,0:01:05.00,Default,,0,0,0,,{\an8\fn微软雅黑}测试<i>双语</i>字幕',
        ]),
        ['测试双语字幕'],
      );
      expect(
        SubtitleHelper.cleanCueLines([
          r'{\p1}m 0 0 l 120 0 120 40 0 40',
          r'4,0,Logo,,0,0,0,,m 0 0 l 1920 0 1920 1080 0 1080',
        ]),
        isEmpty,
      );
      expect(
        SubtitleHelper.cleanCueLines([
          r'12,-1,OP,,0,0,0,,正常台词 m 100 meters away',
        ]),
        ['正常台词 m 100 meters away'],
      );
    });

    test('TimedSubtitleScheduler syncs early-demuxed MDK cues to exact playback clock & supports delay offset', () {
      final sched = TimedSubtitleScheduler();
      // Exact early-buffered cues emitted by libmdk at pos=122.3s on Asteroid City (3.4s..16s ahead!)
      sched.addCue(
        startSec: 125.808,
        endSec: 130.187,
        rawLines: const ['0,0,Default,,0,0,0,,然而看个男人打字是挺无趣的'],
        currentPosSec: 122.372,
      );
      sched.addCue(
        startSec: 130.271,
        endSec: 134.692,
        rawLines: const ['1,0,Default,,0,0,0,,快转跳过几个月痛苦的创作过程'],
        currentPosSec: 123.039,
      );
      sched.addCue(
        startSec: 140.573,
        endSec: 143.033,
        rawLines: const ['4,0,Default,,0,0,0,,接着剧团来到了舞台上'],
        currentPosSec: 124.624,
      );
      // Overlapping second speaker cue during 127..129s
      sched.addCue(
        startSec: 127.0,
        endSec: 129.0,
        rawLines: const ['（旁白补充）'],
        currentPosSec: 122.5,
      );

      // Must NOT display future cues early at pos=124.7s!
      expect(sched.activeLinesAt(124.7), isEmpty);
      // Displays exact cue #1 at 126.0s
      expect(sched.activeLinesAt(126.0), ['然而看个男人打字是挺无趣的']);
      // Displays both overlapping cues at 128.0s
      expect(sched.activeLinesAt(128.0), ['然而看个男人打字是挺无趣的', '（旁白补充）']);
      // Transitions cleanly to cue #2 at 131.0s
      expect(sched.activeLinesAt(131.0), ['快转跳过几个月痛苦的创作过程']);
      // Clears cleanly in gap between cue #2 (134.692) and cue #3 (140.573)
      expect(sched.activeLinesAt(136.0), isEmpty);
      // Displays cue #3 at 141.0s
      expect(sched.activeLinesAt(141.0), ['接着剧团来到了舞台上']);
      // Positive +1.5s delay postpones cue #1 (125.808 -> 127.308)
      expect(sched.activeLinesAt(126.5, delaySec: 1.5), isEmpty);
      expect(sched.activeLinesAt(127.5, delaySec: 1.5), ['然而看个男人打字是挺无趣的']);
      // Negative -1.0s delay advances cue #1 (125.808 -> 124.808)
      expect(sched.activeLinesAt(125.0, delaySec: -1.0), ['然而看个男人打字是挺无趣的']);

      // Explicit clear empties queue on track/episode switch
      sched.clear();
      expect(sched.isNotEmpty, isFalse);
    });

    test('TimedSubtitleScheduler retains full 2500-cue external/AI subtitle burst at pos=0 across arbitrary seeks & long overlaps', () {
      final sched = TimedSubtitleScheduler();
      // Long 40-second top sign overlapping many short dialogue lines
      sched.addCue(
        startSec: 100.0,
        endSec: 140.0,
        rawLines: const ['【地点：小行星城】'],
        currentPosSec: 0.0,
      );
      // Simulate libmdk reading an entire 2-hour external/AI VTT file in one burst at pos=0s
      for (int i = 0; i < 2500; i++) {
        final s = i * 3.0 + 1.0;
        sched.addCue(
          startSec: s,
          endSec: s + 2.2,
          rawLines: ['0,0,Default,,0,0,0,,第${i + 1}句双语台词\\NLine ${i + 1}'],
          currentPosSec: 0.0,
        );
      }

      expect(sched.length, 2501);
      // First cue (00:01) must NOT be evicted!
      expect(sched.activeLinesAt(1.5), ['第1句双语台词', 'Line 1']);
      // Long sign overlaps short cue #42 (start=124.0..126.2) at t=125.0
      expect(
        sched.activeLinesAt(125.0),
        ['【地点：小行星城】', '第42句双语台词', 'Line 42'],
      );
      // Arbitrary seek forward to 1h+ (cue #1250 -> start=3748.0..3750.2)
      expect(sched.activeLinesAt(3749.0), ['第1250句双语台词', 'Line 1250']);
      // Arbitrary seek to finale (cue #2500 -> start=7498.0..7500.2)
      expect(sched.activeLinesAt(7499.0), ['第2500句双语台词', 'Line 2500']);
      // Seek back to beginning still resolves cue #1 cleanly
      expect(sched.activeLinesAt(2.0), ['第1句双语台词', 'Line 1']);
    });
  });

  group('DanmakuService payload parsing', () {
    test('parses Dongwen compact array format sorted by time', () {
      final list = DanmakuService.parsePayload({
        'comments': [
          [12.5, 5, 0xFF0000, '顶部红字'],
          [3.2, 1, 0xFFFFFF, '前方高能'],
          [8.0, 4, 0x00FF00, '底部字幕'],
        ],
      });
      expect(list.length, 3);
      expect(list[0].timeSec, 3.2);
      expect(list[0].mode, 1);
      expect(list[0].text, '前方高能');
      expect(list[1].timeSec, 8.0);
      expect(list[1].mode, 4);
      expect(list[2].timeSec, 12.5);
      expect(list[2].mode, 5);
    });

    test('parses DanDanPlay v2 {p, m} object format', () {
      final list = DanmakuService.parsePayload({
        'comments': [
          {'p': '45.8,1,16777215,123', 'm': '名场面打卡'},
          {'p': '10.0,5,16711680,456', 'm': '开头核能'},
        ],
      });
      expect(list.length, 2);
      expect(list[0].timeSec, 10.0);
      expect(list[0].mode, 5);
      expect(list[0].text, '开头核能');
      expect(list[1].timeSec, 45.8);
      expect(list[1].text, '名场面打卡');
    });
  });

  group('PlayerSettings serialization', () {
    test('loads legacy v1.2.0 settings with safe v2.1.0 defaults and migrates huge 36px subtitle', () {
      final s = PlayerSettings.fromJson({
        'hardwareDecode': true,
        'bufferSizeMb': 128,
        'darkTheme': false,
        'subtitleFontSize': 36,
      });
      expect(s.hardwareDecode, isTrue);
      expect(s.bufferSizeMb, 128);
      expect(s.darkTheme, isTrue);
      expect(s.subtitleFontSize, 22);
      expect(s.dolbyVisionMode, 'auto');
      expect(s.toneMapping, 'auto');
      expect(s.fastStartProxy, isTrue);
      expect(s.showPlaybackStats, isFalse);
      expect(s.hdrPassthrough, isTrue);
      expect(s.playerEngine, 'core');
      expect(s.subtitlePref, 'chs');
      expect(s.danmakuEnabled, isTrue);
      expect(s.autoPipOnBackground, isTrue);
    });

    test('round-trips all v2.1.0 fields', () {
      const s = PlayerSettings(
        hardwareDecode: true,
        hdrPassthrough: false,
        bufferSizeMb: 64,
        darkTheme: true,
        subtitleFontSize: 24,
        dolbyVisionMode: 'software',
        toneMapping: 'bt.2446a',
        fastStartProxy: false,
        showPlaybackStats: true,
        playerEngine: 'core',
        subtitlePref: 'cht',
        danmakuEnabled: false,
        danmakuOpacity: 0.72,
        danmakuFontSize: 22.0,
        danmakuArea: 0.75,
        danmakuSpeed: 1.2,
        danmakuCustomApi: 'https://danmu.example.com',
        autoPipOnBackground: false,
      );
      final back = PlayerSettings.fromJson(s.toJson());
      expect(back.hdrPassthrough, isFalse);
      expect(back.dolbyVisionMode, 'software');
      expect(back.subtitleFontSize, 24);
      expect(back.toneMapping, 'bt.2446a');
      expect(back.fastStartProxy, isFalse);
      expect(back.showPlaybackStats, isTrue);
      expect(back.playerEngine, 'core');
      expect(back.subtitlePref, 'cht');
      expect(back.danmakuEnabled, isFalse);
      expect(back.danmakuOpacity, 0.72);
      expect(back.danmakuFontSize, 22.0);
      expect(back.danmakuArea, 0.75);
      expect(back.danmakuSpeed, 1.2);
      expect(back.danmakuCustomApi, 'https://danmu.example.com');
      expect(back.autoPipOnBackground, isFalse);
    });
  });

  group('StreamProxy parallel prewarm & Range serving', () {
    test('serves Head, Tail (Cues), continuation, and mid-file Range accurately', () async {
      const fileSize = 7 * 1024 * 1024;
      final content = Uint8List(fileSize);
      for (int i = 0; i < fileSize; i++) {
        content[i] = (i * 31 + 17) & 0xFF;
      }

      int upstreamHits = 0;
      final upstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      upstream.listen((req) async {
        upstreamHits++;
        final rng = req.headers.value(HttpHeaders.rangeHeader);
        int start = 0;
        int end = fileSize - 1;
        if (rng != null) {
          final m = RegExp(r'^bytes=(\d+)-(\d*)$').firstMatch(rng);
          if (m != null) {
            start = int.parse(m.group(1)!);
            if (m.group(2)!.isNotEmpty) {
              end = int.parse(m.group(2)!);
            }
          }
        }
        req.response.statusCode = HttpStatus.partialContent;
        req.response.headers.set(HttpHeaders.contentTypeHeader, 'video/x-matroska');
        req.response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
        req.response.headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes $start-$end/$fileSize',
        );
        req.response.headers.contentLength = end - start + 1;
        req.response.add(Uint8List.sublistView(content, start, end + 1));
        await req.response.close();
      });

      final client = HttpClient();
      try {
        final handle = await StreamProxy.instance.openSession(
          upstreamUrl: 'http://127.0.0.1:${upstream.port}/movie.mkv',
          headers: const {'X-Emby-Token': 'test-tok'},
          container: 'mkv',
          knownSizeBytes: fileSize,
        );

        Future<Uint8List> getRange(int start, int end) async {
          final req = await client.getUrl(Uri.parse(handle.localUrl));
          req.headers.set(HttpHeaders.rangeHeader, 'bytes=$start-$end');
          final resp = await req.close();
          expect(resp.statusCode, HttpStatus.partialContent);
          final b = BytesBuilder(copy: false);
          await for (final c in resp) {
            b.add(c);
          }
          return b.toBytes();
        }

        final head = await getRange(0, 16383);
        expect(head, equals(Uint8List.sublistView(content, 0, 16384)));

        const tailOff = fileSize - 65536;
        final tail1 = await getRange(tailOff, fileSize - 1);
        expect(tail1, equals(Uint8List.sublistView(content, tailOff, fileSize)));

        // Wait briefly for concurrent prewarm workers to finish 7MB file (4 chunks)
        await Future<void>.delayed(const Duration(milliseconds: 120));
        final hitsAfterPrewarm = upstreamHits;

        final tail2 = await getRange(tailOff + 100, tailOff + 2099);
        expect(
          tail2,
          equals(Uint8List.sublistView(content, tailOff + 100, tailOff + 2100)),
        );
        expect(upstreamHits, equals(hitsAfterPrewarm));

        // Cross-chunk read spanning across 2MB chunk boundaries (chunk 0 -> 1 -> 2)
        const spanStart = 2 * 1024 * 1024 - 4096;
        const spanEnd = 4 * 1024 * 1024 + 8191;
        final span = await getRange(spanStart, spanEnd);
        expect(
          span,
          equals(Uint8List.sublistView(content, spanStart, spanEnd + 1)),
        );

        // Concurrent Head + Mid-file resume readers must never evict each other
        const resumeStart = 5 * 1024 * 1024;
        final both = await Future.wait([
          getRange(0, 2 * 1024 * 1024 + 4095),
          getRange(resumeStart, resumeStart + 1024 * 1024 - 1),
        ]);
        expect(
          both[0],
          equals(Uint8List.sublistView(content, 0, 2 * 1024 * 1024 + 4096)),
        );
        expect(
          both[1],
          equals(Uint8List.sublistView(content, resumeStart, resumeStart + 1024 * 1024)),
        );

        StreamProxy.instance.closeSession(handle.id);
        await Future<void>.delayed(const Duration(milliseconds: 50));
        final goneReq = await client.getUrl(Uri.parse(handle.localUrl));
        final goneResp = await goneReq.close();
        expect(goneResp.statusCode, HttpStatus.gone);
        await goneResp.drain<void>();
      } finally {
        client.close(force: true);
        await upstream.close(force: true);
      }
    });

    test('prewarms head + estimated mid-video resume byte cleanly on openSession', () async {
      const fileSize = 16 * 1024 * 1024;
      final content = Uint8List(fileSize);
      for (int i = 0; i < fileSize; i++) {
        content[i] = (i * 13 + 7) & 0xFF;
      }

      final requestedStarts = <int>[];
      final upstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      upstream.listen((req) async {
        final rng = req.headers.value(HttpHeaders.rangeHeader);
        int start = 0;
        int end = fileSize - 1;
        if (rng != null) {
          final m = RegExp(r'^bytes=(\d+)-(\d*)$').firstMatch(rng);
          if (m != null) {
            start = int.parse(m.group(1)!);
            if (m.group(2)!.isNotEmpty) {
              end = int.parse(m.group(2)!);
            }
          }
        }
        requestedStarts.add(start);
        req.response.statusCode = HttpStatus.partialContent;
        req.response.headers.set(HttpHeaders.contentTypeHeader, 'video/x-matroska');
        req.response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
        req.response.headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes $start-$end/$fileSize',
        );
        req.response.headers.contentLength = end - start + 1;
        req.response.add(Uint8List.sublistView(content, start, end + 1));
        await req.response.close();
      });

      final client = HttpClient();
      try {
        const resumeByte = 8 * 1024 * 1024;
        final handle = await StreamProxy.instance.openSession(
          upstreamUrl: 'http://127.0.0.1:${upstream.port}/signal_s01e06.mkv',
          headers: const {},
          container: 'mkv',
          knownSizeBytes: fileSize,
          estimatedStartByte: resumeByte,
        );
        await Future<void>.delayed(const Duration(milliseconds: 180));

        // 确认并发预热了 chunk 0（片头）与 resumeByte 所在 8MB 分片
        expect(requestedStarts, contains(0));
        expect(requestedStarts, contains(resumeByte));

        // 模拟 MDK 先 prepare(0) 读片头，再 seek 到 06:06（resumeByte），全程精准字节命中
        Future<Uint8List> getRange(int s, int e) async {
          final req = await client.getUrl(Uri.parse(handle.localUrl));
          req.headers.set(HttpHeaders.rangeHeader, 'bytes=$s-$e');
          final resp = await req.close();
          expect(resp.statusCode, HttpStatus.partialContent);
          final b = BytesBuilder(copy: false);
          await for (final c in resp) {
            b.add(c);
          }
          return b.toBytes();
        }

        final head = await getRange(0, 65535);
        expect(head, equals(Uint8List.sublistView(content, 0, 65536)));

        final mid = await getRange(resumeByte + 1234, resumeByte + 524287);
        expect(
          mid,
          equals(Uint8List.sublistView(content, resumeByte + 1234, resumeByte + 524288)),
        );

        StreamProxy.instance.closeSession(handle.id);
      } finally {
        client.close(force: true);
        await upstream.close(force: true);
      }
    });

    test('protects startup chunks from MP4 large tail moov probe eviction', () async {
      const fileSize = 80 * 1024 * 1024; // 80 MB virtual 4K MP4
      int chunk0Hits = 0;
      final upstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      upstream.listen((req) async {
        final rng = req.headers.value(HttpHeaders.rangeHeader);
        int start = 0;
        int end = fileSize - 1;
        if (rng != null) {
          final m = RegExp(r'^bytes=(\d+)-(\d*)$').firstMatch(rng);
          if (m != null) {
            start = int.parse(m.group(1)!);
            if (m.group(2)!.isNotEmpty) {
              end = int.parse(m.group(2)!);
            }
          }
        }
        if (start == 0) chunk0Hits++;
        final len = (end - start + 1).clamp(0, 2 * 1024 * 1024);
        final buf = Uint8List(len);
        for (int i = 0; i < len; i++) {
          buf[i] = ((start + i) * 7 + 3) & 0xFF;
        }
        req.response.statusCode = HttpStatus.partialContent;
        req.response.headers.set(HttpHeaders.contentTypeHeader, 'video/mp4');
        req.response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
        req.response.headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes $start-${start + len - 1}/$fileSize',
        );
        req.response.headers.contentLength = len;
        req.response.add(buf);
        await req.response.close();
      });

      final client = HttpClient();
      try {
        final handle = await StreamProxy.instance.openSession(
          upstreamUrl: 'http://127.0.0.1:${upstream.port}/xueba_4k.mp4',
          headers: const {},
          container: 'mp4',
          knownSizeBytes: fileSize,
        );

        Future<Uint8List> getRange(int s, int e) async {
          final req = await client.getUrl(Uri.parse(handle.localUrl));
          req.headers.set(HttpHeaders.rangeHeader, 'bytes=$s-$e');
          final resp = await req.close();
          expect(resp.statusCode, HttpStatus.partialContent);
          final b = BytesBuilder(copy: false);
          await for (final c in resp) {
            b.add(c);
          }
          return b.toBytes();
        }

        // 1. Read startup header & chunk 0
        final h1 = await getRange(0, 65535);
        expect(h1.length, 65536);
        final hitsAfterHead = chunk0Hits;
        expect(hitsAfterHead, 1);

        // 2. Simulate FFmpeg reading large tail MP4 moov at EOF - 10 MB
        const moovStart = fileSize - 10 * 1024 * 1024;
        final moov = await getRange(moovStart, moovStart + 2 * 1024 * 1024 - 1);
        expect(moov.length, 2 * 1024 * 1024);
        expect(moov[0], equals((moovStart * 7 + 3) & 0xFF));

        // 3. Read chunk 0 & chunk 1 again — MUST hit pinned memory cache (zero re-fetch)
        final h2 = await getRange(0, 128 * 1024 - 1);
        expect(h2.length, 128 * 1024);
        expect(chunk0Hits, equals(hitsAfterHead));

        StreamProxy.instance.closeSession(handle.id);
      } finally {
        client.close(force: true);
        await upstream.close(force: true);
      }
    });

    test('fetches 18MB multi-chunk tail MP4 moov via a single continuous tail stream and pins it', () async {
      const fileSize = 96 * 1024 * 1024; // 96 MB virtual 4K MP4
      const moovLen = 18 * 1024 * 1024; // 18 MB tail moov spanning 5 chunks
      const moovStart = fileSize - moovLen;
      int tailUpstreamHits = 0;
      final upstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      upstream.listen((req) async {
        final rng = req.headers.value(HttpHeaders.rangeHeader);
        int start = 0;
        int end = fileSize - 1;
        if (rng != null) {
          final m = RegExp(r'^bytes=(\d+)-(\d*)$').firstMatch(rng);
          if (m != null) {
            start = int.parse(m.group(1)!);
            if (m.group(2)!.isNotEmpty) {
              end = int.parse(m.group(2)!);
            }
          }
        }
        if (start >= moovStart && start < fileSize - 1024 * 1024) {
          tailUpstreamHits++;
        }
        final len = end - start + 1;
        req.response.statusCode = HttpStatus.partialContent;
        req.response.headers.set(HttpHeaders.contentTypeHeader, 'video/mp4');
        req.response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
        req.response.headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes $start-$end/$fileSize',
        );
        req.response.headers.contentLength = len;
        const step = 512 * 1024;
        int pos = start;
        while (pos <= end) {
          final n = (end - pos + 1).clamp(0, step);
          final buf = Uint8List(n);
          for (int i = 0; i < n; i++) {
            buf[i] = ((pos + i) * 5 + 11) & 0xFF;
          }
          req.response.add(buf);
          pos += n;
        }
        await req.response.close();
      });

      final client = HttpClient();
      try {
        final handle = await StreamProxy.instance.openSession(
          upstreamUrl: 'http://127.0.0.1:${upstream.port}/xueba_18mb_moov.mp4',
          headers: const {},
          container: 'mp4',
          knownSizeBytes: fileSize,
        );

        Future<Uint8List> getRange(int s, int e) async {
          final req = await client.getUrl(Uri.parse(handle.localUrl));
          req.headers.set(HttpHeaders.rangeHeader, 'bytes=$s-$e');
          final resp = await req.close();
          expect(resp.statusCode, HttpStatus.partialContent);
          final b = BytesBuilder(copy: false);
          await for (final c in resp) {
            b.add(c);
          }
          return b.toBytes();
        }

        // 1. Read startup header
        final h = await getRange(0, 32767);
        expect(h.length, 32768);

        // 2. Read entire 18 MB tail moov in one open-ended probe
        final moov = await getRange(moovStart, fileSize - 1);
        expect(moov.length, moovLen);
        expect(moov.first, equals((moovStart * 5 + 11) & 0xFF));
        expect(moov.last, equals(((fileSize - 1) * 5 + 11) & 0xFF));
        // Must have fetched the 18 MB moov in 1 continuous upstream request, not 5 cold chunks
        expect(tailUpstreamHits, equals(1));

        // 3. Re-read moov start after head playback — MUST hit pinned tail cache (still 1 upstream hit)
        final moovAgain = await getRange(moovStart, moovStart + 256 * 1024 - 1);
        expect(moovAgain.length, 256 * 1024);
        expect(tailUpstreamHits, equals(1));

        StreamProxy.instance.closeSession(handle.id);
      } finally {
        client.close(force: true);
        await upstream.close(force: true);
      }
    });

    test('caches 302 direct-link redirect across chunks and strips cross-origin auth headers', () async {
      const fileSize = 24 * 1024 * 1024; // 3 × 8MB chunks
      int originHits = 0;
      int storageHits = 0;
      bool leakedAuth = false;

      final storage = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      storage.listen((req) async {
        storageHits++;
        if (req.headers.value('authorization') != null ||
            req.headers.value('x-emby-token') != null ||
            req.headers.value('x-emby-authorization') != null ||
            req.headers.value('cookie') != null) {
          leakedAuth = true;
          req.response.statusCode = HttpStatus.forbidden;
          await req.response.close();
          return;
        }
        final rng = req.headers.value(HttpHeaders.rangeHeader);
        int start = 0;
        int end = fileSize - 1;
        if (rng != null) {
          final m = RegExp(r'^bytes=(\d+)-(\d*)$').firstMatch(rng);
          if (m != null) {
            start = int.parse(m.group(1)!);
            if (m.group(2)!.isNotEmpty) {
              end = int.parse(m.group(2)!);
            }
          }
        }
        final len = end - start + 1;
        final buf = Uint8List(len);
        for (int i = 0; i < len; i++) {
          buf[i] = ((start + i) * 11 + 5) & 0xFF;
        }
        req.response.statusCode = HttpStatus.partialContent;
        req.response.headers.set(HttpHeaders.contentTypeHeader, 'video/x-matroska');
        req.response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
        req.response.headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes $start-$end/$fileSize',
        );
        req.response.headers.contentLength = len;
        req.response.add(buf);
        await req.response.close();
      });

      final origin = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      origin.listen((req) async {
        originHits++;
        req.response.statusCode = HttpStatus.found;
        req.response.headers.set(
          HttpHeaders.locationHeader,
          'http://127.0.0.1:${storage.port}/cloud/direct.mkv?sign=ok',
        );
        await req.response.close();
      });

      final client = HttpClient();
      try {
        final handle = await StreamProxy.instance.openSession(
          upstreamUrl: 'http://127.0.0.1:${origin.port}/emby/Videos/kid302/stream.mkv',
          headers: const {
            'Authorization': 'MediaBrowser Token="secret"',
            'X-Emby-Token': 'secret',
            'X-Emby-Authorization': 'MediaBrowser Token="secret"',
            'Cookie': 'sid=abc',
          },
          container: 'mkv',
          knownSizeBytes: fileSize,
        );

        Future<Uint8List> getRange(int s, int e) async {
          final req = await client.getUrl(Uri.parse(handle.localUrl));
          req.headers.set(HttpHeaders.rangeHeader, 'bytes=$s-$e');
          final resp = await req.close();
          expect(resp.statusCode, HttpStatus.partialContent);
          final b = BytesBuilder(copy: false);
          await for (final c in resp) {
            b.add(c);
          }
          return b.toBytes();
        }

        final part1 = await getRange(0, 2 * 1024 * 1024 - 1);
        final part2 = await getRange(16 * 1024 * 1024, 17 * 1024 * 1024 - 1);
        expect(part1[0], equals(5));
        expect(part2[0], equals(((16 * 1024 * 1024) * 11 + 5) & 0xFF));
        expect(leakedAuth, isFalse);
        // Continuous open-ended stream serves the whole 24MB with minimal storage hits (1–2)
        expect(storageHits, greaterThanOrEqualTo(1));
        expect(storageHits, lessThanOrEqualTo(3));
        // 302 resolved once and cached across subsequent requests
        expect(originHits, equals(1));

        StreamProxy.instance.closeSession(handle.id);
      } finally {
        client.close(force: true);
        await origin.close(force: true);
        await storage.close(force: true);
      }
    });

    test('prepareForSeek prewarms target region and serves bytes accurately', () async {
      const fileSize = 128 * 1024 * 1024; // 128 MB > 64 MB RAM prewarm window
      final requestedStarts = <int>[];
      final upstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      upstream.listen((req) async {
        final rng = req.headers.value(HttpHeaders.rangeHeader);
        int start = 0;
        int end = fileSize - 1;
        if (rng != null) {
          final m = RegExp(r'^bytes=(\d+)-(\d*)$').firstMatch(rng);
          if (m != null) {
            start = int.parse(m.group(1)!);
            if (m.group(2)!.isNotEmpty) {
              end = int.parse(m.group(2)!);
            }
          }
        }
        requestedStarts.add(start);
        final len = end - start + 1;
        req.response.statusCode = HttpStatus.partialContent;
        req.response.headers.set(HttpHeaders.contentTypeHeader, 'video/x-matroska');
        req.response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
        req.response.headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes $start-$end/$fileSize',
        );
        req.response.headers.contentLength = len;
        try {
          int pos = start;
          while (pos <= end) {
            final take = (end - pos + 1) < (256 * 1024) ? (end - pos + 1) : (256 * 1024);
            final buf = Uint8List(take);
            for (int i = 0; i < take; i += 4096) {
              buf[i] = (((pos + i) ~/ 4096) * 5 + 1) & 0xFF;
            }
            req.response.add(buf);
            await req.response.flush();
            pos += take;
            // Pace slightly so open-ended stream behaves like real network during seek abort
            await Future<void>.delayed(const Duration(milliseconds: 2));
          }
          await req.response.close();
        } catch (_) {}
      });

      final client = HttpClient();
      try {
        final handle = await StreamProxy.instance.openSession(
          upstreamUrl: 'http://127.0.0.1:${upstream.port}/seek_demo.mkv',
          headers: const {},
          container: 'mkv',
          knownSizeBytes: fileSize,
        );
        await Future<void>.delayed(const Duration(milliseconds: 60));

        const targetByte = 96 * 1024 * 1024;
        StreamProxy.instance.prepareForSeek(
          handle.id,
          estimatedTargetByte: targetByte,
        );
        for (int i = 0; i < 20 && !requestedStarts.contains(targetByte); i++) {
          await Future<void>.delayed(const Duration(milliseconds: 30));
        }
        expect(requestedStarts, contains(targetByte));

        final req = await client.getUrl(Uri.parse(handle.localUrl));
        req.headers.set(
          HttpHeaders.rangeHeader,
          'bytes=$targetByte-${targetByte + 65535}',
        );
        final resp = await req.close();
        expect(resp.statusCode, HttpStatus.partialContent);
        final b = BytesBuilder(copy: false);
        await for (final c in resp) {
          b.add(c);
        }
        final data = b.toBytes();
        expect(data.length, 65536);
        expect(data[0], equals((((targetByte ~/ 4096) * 5) + 1) & 0xFF));

        StreamProxy.instance.closeSession(handle.id);
      } finally {
        client.close(force: true);
        await upstream.close(force: true);
      }
    });

    test('streams 32MB via a single continuous open-ended Range without chunk chopping', () async {
      const fileSize = 32 * 1024 * 1024;
      final distinctClientPorts = <int>{};
      final observedRanges = <String>[];
      int totalRequests = 0;

      final upstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      upstream.listen((req) async {
        totalRequests++;
        final rp = req.connectionInfo?.remotePort;
        if (rp != null) distinctClientPorts.add(rp);
        final rng = req.headers.value(HttpHeaders.rangeHeader);
        if (rng != null) observedRanges.add(rng);
        int start = 0;
        int end = fileSize - 1;
        if (rng != null) {
          final m = RegExp(r'^bytes=(\d+)-(\d*)$').firstMatch(rng);
          if (m != null) {
            start = int.parse(m.group(1)!);
            if (m.group(2)!.isNotEmpty) {
              end = int.parse(m.group(2)!);
            }
          }
        }
        final len = end - start + 1;
        final buf = Uint8List(len);
        for (int i = 0; i < len; i += 4096) {
          buf[i] = ((start + i) ~/ 4096) & 0xFF;
        }
        req.response.statusCode = HttpStatus.partialContent;
        req.response.headers.set(HttpHeaders.contentTypeHeader, 'video/x-matroska');
        req.response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
        req.response.headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes $start-$end/$fileSize',
        );
        req.response.headers.contentLength = len;
        req.response.add(buf);
        await req.response.close();
      });

      final client = HttpClient();
      try {
        final handle = await StreamProxy.instance.openSession(
          upstreamUrl: 'http://127.0.0.1:${upstream.port}/remux_32mb.mkv',
          headers: const {},
          container: 'mkv',
          knownSizeBytes: fileSize,
        );

        Future<Uint8List> getRange(int s, int e) async {
          final req = await client.getUrl(Uri.parse(handle.localUrl));
          req.headers.set(HttpHeaders.rangeHeader, 'bytes=$s-$e');
          final resp = await req.close();
          expect(resp.statusCode, HttpStatus.partialContent);
          final b = BytesBuilder(copy: false);
          await for (final c in resp) {
            b.add(c);
          }
          return b.toBytes();
        }

        // Wait briefly for the single continuous stream to pour the 32MB loopback stream
        await Future<void>.delayed(const Duration(milliseconds: 120));

        const spanStart = 8 * 1024 * 1024 - 4096;
        const spanEnd = 16 * 1024 * 1024 + 4095;
        final span = await getRange(spanStart, spanEnd);
        expect(span.length, equals(spanEnd - spanStart + 1));
        expect(span[0], equals((spanStart ~/ 4096) & 0xFF));
        expect(span[4096], equals(((spanStart + 4096) ~/ 4096) & 0xFF));

        final tailRead = await getRange(24 * 1024 * 1024, 24 * 1024 * 1024 + 4095);
        expect(tailRead[0], equals(((24 * 1024 * 1024) ~/ 4096) & 0xFF));

        // Prove primary stream sent open-ended `bytes=0-` and served all 32MB without 4-8MB chunk chopping!
        expect(observedRanges, contains('bytes=0-'));
        expect(totalRequests, lessThanOrEqualTo(2)); // 1 continuous stream (+ optional 1MB tail probe)
        expect(distinctClientPorts.length, lessThanOrEqualTo(totalRequests));

        StreamProxy.instance.closeSession(handle.id);
      } finally {
        client.close(force: true);
        await upstream.close(force: true);
      }
    });

    test('reports accurate active-window speed without idle-time dilution', () async {
      const fileSize = 24 * 1024 * 1024;
      final upstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      upstream.listen((req) async {
        // Simulate 450ms backend TTFB before sending 24MB burst over 350ms
        await Future<void>.delayed(const Duration(milliseconds: 450));
        final rng = req.headers.value(HttpHeaders.rangeHeader);
        int start = 0;
        int end = fileSize - 1;
        if (rng != null) {
          final m = RegExp(r'^bytes=(\d+)-(\d*)$').firstMatch(rng);
          if (m != null) {
            start = int.parse(m.group(1)!);
            if (m.group(2)!.isNotEmpty) end = int.parse(m.group(2)!);
          }
        }
        final len = end - start + 1;
        req.response.statusCode = HttpStatus.partialContent;
        req.response.headers.set(HttpHeaders.contentTypeHeader, 'video/x-matroska');
        req.response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
        req.response.headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes $start-$end/$fileSize',
        );
        req.response.headers.contentLength = len;
        // Send in 4 chunks spaced by 90ms (~360ms active window => ~65 MB/s real wire rate)
        final sliceLen = (len / 4).ceil();
        int sent = 0;
        while (sent < len) {
          final take = (len - sent) < sliceLen ? (len - sent) : sliceLen;
          req.response.add(Uint8List(take));
          await req.response.flush();
          sent += take;
          if (sent < len) {
            await Future<void>.delayed(const Duration(milliseconds: 90));
          }
        }
        await req.response.close();
      });

      try {
        final handle = await StreamProxy.instance.openSession(
          upstreamUrl: 'http://127.0.0.1:${upstream.port}/speed_meter.mkv',
          headers: const {},
          container: 'mkv',
          knownSizeBytes: fileSize,
        );
        double peakBps = 0;
        for (int i = 0; i < 16; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 120));
          final cur = StreamProxy.instance.currentBytesPerSec;
          if (cur > peakBps) peakBps = cur;
        }
        // Real wire rate during burst is ~65 MB/s; must easily exceed 15 MB/s (not diluted by TTFB!)
        expect(peakBps, greaterThan(15 * 1024 * 1024));
        StreamProxy.instance.closeSession(handle.id);
      } finally {
        await upstream.close(force: true);
      }
    });

    test('spills cold prefetched 8MB chunks to temp disk cache and cleans up on closeSession', () async {
      final tmpCache = await Directory.systemTemp.createTemp('dw_proxy_disk_');
      const fileSize = 48 * 1024 * 1024; // 6 × 8MB chunks (chunks 3..5 spill to disk!)
      final upstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      upstream.listen((req) async {
        final rng = req.headers.value(HttpHeaders.rangeHeader);
        int start = 0;
        int end = fileSize - 1;
        if (rng != null) {
          final m = RegExp(r'^bytes=(\d+)-(\d*)$').firstMatch(rng);
          if (m != null) {
            start = int.parse(m.group(1)!);
            if (m.group(2)!.isNotEmpty) {
              end = int.parse(m.group(2)!);
            }
          }
        }
        final len = end - start + 1;
        final buf = Uint8List(len);
        for (int i = 0; i < len; i += 4096) {
          buf[i] = ((start + i) ~/ 4096 * 13 + 7) & 0xFF;
        }
        req.response.statusCode = HttpStatus.partialContent;
        req.response.headers.set(HttpHeaders.contentTypeHeader, 'video/x-matroska');
        req.response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
        req.response.headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes $start-$end/$fileSize',
        );
        req.response.headers.contentLength = len;
        req.response.add(buf);
        await req.response.close();
      });

      final client = HttpClient();
      try {
        final handle = await StreamProxy.instance.openSession(
          upstreamUrl: 'http://127.0.0.1:${upstream.port}/remux_48mb.mkv',
          headers: const {},
          container: 'mkv',
          knownSizeBytes: fileSize,
          cacheDirPath: tmpCache.path,
          diskCacheMb: 256,
        );

        // Wait briefly for 8-way prefetch + cold chunk disk spill (chunks 3, 4, 5)
        final sessionDir = Directory(
          '${tmpCache.path}${Platform.pathSeparator}dw_stream_cache${Platform.pathSeparator}${handle.id}',
        );
        for (int i = 0; i < 40; i++) {
          if (await sessionDir.exists() && sessionDir.listSync().isNotEmpty) {
            break;
          }
          await Future<void>.delayed(const Duration(milliseconds: 50));
        }
        expect(await sessionDir.exists(), isTrue);
        expect(sessionDir.listSync().isNotEmpty, isTrue);

        // Read back from spilled chunk #4 (32MB..40MB) and verify exact bytes
        const off = 32 * 1024 * 1024;
        final req = await client.getUrl(Uri.parse(handle.localUrl));
        req.headers.set(HttpHeaders.rangeHeader, 'bytes=$off-${off + 16383}');
        final resp = await req.close();
        expect(resp.statusCode, HttpStatus.partialContent);
        final b = BytesBuilder(copy: false);
        await for (final c in resp) {
          b.add(c);
        }
        final data = b.toBytes();
        expect(data.length, 16384);
        expect(data[0], equals(((off ~/ 4096) * 13 + 7) & 0xFF));

        // Closing session must automatically delete all temp cache files!
        StreamProxy.instance.closeSession(handle.id);
        for (int i = 0; i < 30 && await sessionDir.exists(); i++) {
          await Future<void>.delayed(const Duration(milliseconds: 50));
        }
        expect(await sessionDir.exists(), isFalse);
      } finally {
        client.close(force: true);
        await upstream.close(force: true);
        if (await tmpCache.exists()) {
          await tmpCache.delete(recursive: true);
        }
      }
    });

    test('never deadlocks on overlapping MKV head probes + repeated unaligned seeks and reports cached ahead bytes', () async {
      const fileSize = 128 * 1024 * 1024; // 128 MB virtual 4K MKV
      final upstreamRanges = <String>[];
      final upstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      upstream.listen((req) async {
        final rng = req.headers.value(HttpHeaders.rangeHeader) ?? 'bytes=0-';
        upstreamRanges.add(rng);
        int start = 0;
        int end = fileSize - 1;
        final m = RegExp(r'^bytes=(\d+)-(\d*)$').firstMatch(rng);
        if (m != null) {
          start = int.parse(m.group(1)!);
          if (m.group(2)!.isNotEmpty) end = int.parse(m.group(2)!);
        }
        req.response.statusCode = HttpStatus.partialContent;
        req.response.headers.set(HttpHeaders.contentTypeHeader, 'video/x-matroska');
        req.response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
        req.response.headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes $start-$end/$fileSize',
        );
        req.response.headers.contentLength = end - start + 1;
        try {
          int pos = start;
          while (pos <= end) {
            final take = (end - pos + 1) < (256 * 1024) ? (end - pos + 1) : (256 * 1024);
            final buf = Uint8List(take);
            for (int i = 0; i < take; i++) {
              buf[i] = ((pos + i) * 17 + 3) & 0xFF;
            }
            req.response.add(buf);
            await req.response.flush();
            pos += take;
            await Future<void>.delayed(const Duration(milliseconds: 1));
          }
          await req.response.close();
        } catch (_) {}
      });

      final client = HttpClient();
      try {
        // Mid-resume at 20 MB while FFmpeg opens multiple overlapping open-ended head probes
        final handle = await StreamProxy.instance.openSession(
          upstreamUrl: 'http://127.0.0.1:${upstream.port}/cat_4k.mkv',
          headers: const {},
          container: 'mkv',
          knownSizeBytes: fileSize,
          estimatedStartByte: 20 * 1024 * 1024,
        );

        // Open 2 open-ended head probes (like FFmpeg bytes=0- & bytes=31943-) and leave them open briefly
        final p1Req = await client.getUrl(Uri.parse(handle.localUrl));
        p1Req.headers.set(HttpHeaders.rangeHeader, 'bytes=0-');
        final p1Resp = await p1Req.close();
        final p1Sub = p1Resp.listen((_) {});

        final p2Req = await client.getUrl(Uri.parse(handle.localUrl));
        p2Req.headers.set(HttpHeaders.rangeHeader, 'bytes=31943-');
        final p2Resp = await p2Req.close();
        final p2Sub = p2Resp.listen((_) {});

        Future<Uint8List> openAndRead(int exactStart, int wantBytes) async {
          final r = await client.getUrl(Uri.parse(handle.localUrl));
          r.headers.set(HttpHeaders.rangeHeader, 'bytes=$exactStart-');
          final resp = await r.close().timeout(const Duration(seconds: 4));
          expect(resp.statusCode, HttpStatus.partialContent);
          final b = BytesBuilder(copy: false);
          await for (final c in resp.timeout(const Duration(seconds: 4))) {
            b.add(c);
            if (b.length >= wantBytes) break;
          }
          return Uint8List.sublistView(b.toBytes(), 0, wantBytes);
        }

        // Jump #1: unaligned exact Cue byte near 21.5 MB (must NOT hang!)
        const seek1 = 21 * 1024 * 1024 + 123456;
        final d1 = await openAndRead(seek1, 256 * 1024);
        expect(d1[0], equals((seek1 * 17 + 3) & 0xFF));
        expect(d1[65535], equals(((seek1 + 65535) * 17 + 3) & 0xFF));

        // Jump #2: prepareForSeek with rough estimate 68 MB, then real Cue at unaligned 65.7 MB!
        StreamProxy.instance.prepareForSeek(
          handle.id,
          estimatedTargetByte: 68 * 1024 * 1024,
        );
        const seek2 = 65 * 1024 * 1024 + 777777;
        final d2 = await openAndRead(seek2, 512 * 1024);
        expect(d2[0], equals((seek2 * 17 + 3) & 0xFF));
        expect(d2[512 * 1024 - 1], equals(((seek2 + 512 * 1024 - 1) * 17 + 3) & 0xFF));

        // Jump #3: unaligned cold seek beyond the 64MB RAM prewarm window (101.3 MB)
        StreamProxy.instance.prepareForSeek(
          handle.id,
          estimatedTargetByte: 105 * 1024 * 1024,
        );
        const seek3 = 101 * 1024 * 1024 + 333333;
        final d3 = await openAndRead(seek3, 256 * 1024);
        expect(d3[0], equals((seek3 * 17 + 3) & 0xFF));
        // Prove exact-byte upstream Range was issued for the cold unaligned seek (zero wasted prefix!)
        expect(upstreamRanges, contains('bytes=$seek3-'));

        // Wait briefly for 300ms cache progress sync and confirm UI buffer bar receives > 0 cached bytes!
        await Future<void>.delayed(const Duration(milliseconds: 450));
        expect(StreamProxy.instance.cachedAheadBytesForSession(handle.id), greaterThan(0));

        await p1Sub.cancel();
        await p2Sub.cancel();
        StreamProxy.instance.closeSession(handle.id);
      } finally {
        client.close(force: true);
        await upstream.close(force: true);
      }
    });

    test('stale pre-seek reader cannot hijack primary pump after prepareForSeek and MP4 intra-chunk backward seek reuses primary pump', () async {
      const fileSize = 128 * 1024 * 1024;
      final upstreamRanges = <String>[];
      final upstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      upstream.listen((req) async {
        final rng = req.headers.value(HttpHeaders.rangeHeader) ?? 'bytes=0-';
        upstreamRanges.add(rng);
        int start = 0;
        int end = fileSize - 1;
        final m = RegExp(r'^bytes=(\d+)-(\d*)$').firstMatch(rng);
        if (m != null) {
          start = int.parse(m.group(1)!);
          if (m.group(2)!.isNotEmpty) end = int.parse(m.group(2)!);
        }
        req.response.statusCode = HttpStatus.partialContent;
        req.response.headers.set(HttpHeaders.contentTypeHeader, 'video/mp4');
        req.response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
        req.response.headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes $start-$end/$fileSize',
        );
        req.response.headers.contentLength = end - start + 1;
        try {
          int pos = start;
          while (pos <= end) {
            final take = (end - pos + 1) < (256 * 1024) ? (end - pos + 1) : (256 * 1024);
            final buf = Uint8List(take);
            for (int i = 0; i < take; i++) {
              buf[i] = ((pos + i) * 13 + 7) & 0xFF;
            }
            req.response.add(buf);
            await req.response.flush();
            pos += take;
            await Future<void>.delayed(const Duration(milliseconds: 2));
          }
          await req.response.close();
        } catch (_) {}
      });

      final client = HttpClient();
      try {
        final handle = await StreamProxy.instance.openSession(
          upstreamUrl: 'http://127.0.0.1:${upstream.port}/xuebaba_seek.mp4',
          headers: const {},
          container: 'mp4',
          knownSizeBytes: fileSize,
        );

        // 1. Open active playback stream at ~16 MB (simulating playing at 11:59)
        const oldPos = 16 * 1024 * 1024;
        final oldReq = await client.getUrl(Uri.parse(handle.localUrl));
        oldReq.headers.set(HttpHeaders.rangeHeader, 'bytes=$oldPos-');
        final oldResp = await oldReq.close();
        final oldSub = oldResp.listen((_) {});
        await Future<void>.delayed(const Duration(milliseconds: 60));

        final rangesBeforeSeek = upstreamRanges.length;

        // 2. User drags to ~64 MB (mid-file, outside 48 MB tail index window): prepareForSeek sets seek barrier
        const seekChunkBase = 64 * 1024 * 1024; // chunk 16
        const videoKeyframeOff = seekChunkBase + 2 * 1024 * 1024 + 512 * 1024; // +2.5 MB inside chunk 24
        StreamProxy.instance.prepareForSeek(
          handle.id,
          estimatedTargetByte: seekChunkBase + 1024 * 1024,
        );

        // 3. Player issues exact video keyframe seek Range at +2.5 MB inside chunk 24
        final vReq = await client.getUrl(Uri.parse(handle.localUrl));
        vReq.headers.set(HttpHeaders.rangeHeader, 'bytes=$videoKeyframeOff-');
        final vResp = await vReq.close().timeout(const Duration(seconds: 4));
        expect(vResp.statusCode, HttpStatus.partialContent);
        final vBytes = BytesBuilder(copy: false);
        await for (final c in vResp.timeout(const Duration(seconds: 4))) {
          vBytes.add(c);
          if (vBytes.length >= 512 * 1024) break;
        }
        final vData = vBytes.toBytes();
        expect(vData[0], equals((videoKeyframeOff * 13 + 7) & 0xFF));

        // Ensure stale reader at 16 MB did NOT re-trigger an upstream request after prepareForSeek
        final postSeekRanges = upstreamRanges.sublist(rangesBeforeSeek);
        expect(
          postSeekRanges.where((r) => r.startsWith('bytes=$oldPos-')),
          isEmpty,
        );

        // 4. MP4 demuxer immediately reads interleaved audio/subtitle sample 1 MB earlier
        //    in the SAME 4 MB chunk (+1.5 MB inside chunk 24) — must NOT kill/restart primary open-ended stream!
        const audioSampleOff = seekChunkBase + 1 * 1024 * 1024 + 512 * 1024; // +1.5 MB inside chunk 24
        final openEndedBefore = upstreamRanges.where((r) => r.endsWith('-')).length;

        final aReq = await client.getUrl(Uri.parse(handle.localUrl));
        aReq.headers.set(HttpHeaders.rangeHeader, 'bytes=$audioSampleOff-');
        final aResp = await aReq.close().timeout(const Duration(seconds: 4));
        expect(aResp.statusCode, HttpStatus.partialContent);
        final aBytes = BytesBuilder(copy: false);
        await for (final c in aResp.timeout(const Duration(seconds: 4))) {
          aBytes.add(c);
          // Read across the +2.5 MB boundary (1 MB prefix + 512 KB from cached primary slot)
          if (aBytes.length >= 1536 * 1024) break;
        }
        final aData = aBytes.toBytes();
        expect(aData[0], equals((audioSampleOff * 13 + 7) & 0xFF));
        expect(
          aData[1024 * 1024],
          equals(((audioSampleOff + 1024 * 1024) * 13 + 7) & 0xFF),
        );
        expect(
          aData[1536 * 1024 - 1],
          equals(((audioSampleOff + 1536 * 1024 - 1) * 13 + 7) & 0xFF),
        );

        // Bounded prefix range was used instead of killing & restarting open-ended primary pump!
        final openEndedAfter = upstreamRanges.where((r) => r.endsWith('-')).length;
        expect(openEndedAfter, equals(openEndedBefore));
        expect(
          upstreamRanges,
          contains('bytes=$audioSampleOff-${videoKeyframeOff - 1}'),
        );

        await oldSub.cancel();
        StreamProxy.instance.closeSession(handle.id);
      } finally {
        client.close(force: true);
        await upstream.close(force: true);
      }
    });
  });

  group('DownloadService tier policy & resumable Range downloader', () {
    ServerProfile makeProfile({
      required ServerType type,
      String? planTier,
      bool isAdmin = false,
      String url = 'http://127.0.0.1:8096',
    }) {
      return ServerProfile(
        id: 'p_${type.name}_${planTier ?? 'none'}',
        name: 'Test',
        type: type,
        serverUrl: url,
        accessToken: 'tok123',
        userId: 'u1',
        username: 'tester',
        dongwen: type == ServerType.dongwen
            ? DongwenAccountMeta(
                portalToken: 'ptok',
                username: 'tester',
                planTier: planTier,
                isAdmin: isAdmin,
              )
            : null,
      );
    }

    test('enforces Basic (phoenix) tier download block while allowing Lite/Premium/Admin/third-party', () {
      expect(
        DownloadService.canDownloadForProfile(
          makeProfile(type: ServerType.dongwen, planTier: 'phoenix'),
        ),
        isFalse,
      );
      expect(
        DownloadService.canDownloadForProfile(
          makeProfile(type: ServerType.dongwen, planTier: 'basic'),
        ),
        isFalse,
      );
      expect(
        DownloadService.canDownloadForProfile(
          makeProfile(type: ServerType.dongwen, planTier: 'phoenix', isAdmin: true),
        ),
        isTrue,
      );
      expect(
        DownloadService.canDownloadForProfile(
          makeProfile(type: ServerType.dongwen, planTier: 'lite'),
        ),
        isTrue,
      );
      expect(
        DownloadService.canDownloadForProfile(
          makeProfile(type: ServerType.dongwen, planTier: 'premium'),
        ),
        isTrue,
      );
      expect(
        DownloadService.canDownloadForProfile(
          makeProfile(type: ServerType.emby),
        ),
        isTrue,
      );
      expect(
        DownloadService.canDownloadForProfile(
          makeProfile(type: ServerType.jellyfin),
        ),
        isTrue,
      );
      expect(
        DownloadService.canDownloadForProfile(
          makeProfile(type: ServerType.plex),
        ),
        isTrue,
      );
    });

    test('supports resumable HTTP Range download with 302 auth strip and honors server 403 block', () async {
      final tmpDir = await Directory.systemTemp.createTemp('dw_dl_test_');
      const totalSize = 512 * 1024;
      final payload = Uint8List(totalSize);
      for (int i = 0; i < totalSize; i++) {
        payload[i] = (i * 19 + 9) & 0xFF;
      }

      bool authLeaked = false;
      final rangesSeen = <String>[];
      final storage = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      storage.listen((req) async {
        if (req.headers.value('authorization') != null ||
            req.headers.value('x-emby-token') != null) {
          authLeaked = true;
          req.response.statusCode = HttpStatus.forbidden;
          await req.response.close();
          return;
        }
        final rng = req.headers.value(HttpHeaders.rangeHeader);
        if (rng != null) rangesSeen.add(rng);
        int start = 0;
        if (rng != null) {
          final m = RegExp(r'^bytes=(\d+)-').firstMatch(rng);
          if (m != null) start = int.parse(m.group(1)!);
        }
        req.response.statusCode =
            start > 0 ? HttpStatus.partialContent : HttpStatus.ok;
        if (start > 0) {
          req.response.headers.set(
            HttpHeaders.contentRangeHeader,
            'bytes $start-${totalSize - 1}/$totalSize',
          );
        }
        req.response.headers.contentLength = totalSize - start;
        req.response.add(Uint8List.sublistView(payload, start, totalSize));
        await req.response.close();
      });

      final origin = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      origin.listen((req) async {
        if (req.uri.path.contains('blocked_item')) {
          req.response.statusCode = HttpStatus.forbidden;
          await req.response.close();
          return;
        }
        req.response.statusCode = HttpStatus.found;
        req.response.headers.set(
          HttpHeaders.locationHeader,
          'http://127.0.0.1:${storage.port}/file.mkv',
        );
        await req.response.close();
      });

      try {
        final svc = DownloadService.forTest(baseDir: tmpDir);
        await svc.init();

        final profile = makeProfile(
          type: ServerType.dongwen,
          planTier: 'premium',
          url: 'http://127.0.0.1:${origin.port}',
        );

        // Pre-seed first 200 KB into .part to verify Range resume!
        final partFile = File('${tmpDir.path}${Platform.pathSeparator}item1_ms1.mkv.part');
        await partFile.writeAsBytes(Uint8List.sublistView(payload, 0, 200 * 1024));

        const item = MediaItem(
          id: 'item1',
          name: 'Test Movie',
          type: MediaItemType.movie,
        );
        final source = MediaSourceInfo(
          id: 'ms1',
          name: 'Test.Movie.4K.mkv',
          container: 'mkv',
          streamUrl: 'http://127.0.0.1:${origin.port}/stream.mkv',
          sizeBytes: totalSize,
          headers: const {
            'Authorization': 'MediaBrowser Token="secret"',
            'X-Emby-Token': 'secret',
          },
        );

        final task = await svc.enqueue(
          profile: profile,
          item: item,
          source: source,
        );

        // Wait up to 3 seconds for completion
        for (int i = 0; i < 60 && task.status != DownloadStatus.completed; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 50));
        }

        expect(task.status, DownloadStatus.completed);
        expect(authLeaked, isFalse);
        expect(rangesSeen, contains('bytes=${200 * 1024}-'));
        final saved = await File(task.localPath).readAsBytes();
        expect(saved, equals(payload));

        final offlineItem = svc.toOfflineMediaItem(task);
        expect(offlineItem.mediaSources.first.streamUrl, equals(task.localPath));

        // Server 403 block must fail cleanly without falling back to streamUrl
        const blockedItem = MediaItem(
          id: 'blocked_item',
          name: 'Blocked Movie',
          type: MediaItemType.movie,
        );
        final blockedTask = await svc.enqueue(
          profile: profile,
          item: blockedItem,
          source: MediaSourceInfo(
            id: 'ms2',
            name: 'Blocked.mkv',
            container: 'mkv',
            streamUrl: 'http://127.0.0.1:${storage.port}/file.mkv',
          ),
        );
        for (int i = 0; i < 60 && blockedTask.status != DownloadStatus.failed; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 50));
        }
        expect(blockedTask.status, DownloadStatus.failed);
        expect(blockedTask.errorMessage, contains('Basic'));
      } finally {
        await origin.close(force: true);
        await storage.close(force: true);
        if (await tmpDir.exists()) {
          await tmpDir.delete(recursive: true);
        }
      }
    });

    test('downloads large files with multi-segment 8MB parallel Range workers and resumes cleanly', () async {
      final tmpDir = await Directory.systemTemp.createTemp('dw_dl_par_');
      const totalSize = 18 * 1024 * 1024; // 18 MB -> 3 segments (8+8+2 MB)
      final payload = Uint8List(totalSize);
      for (int i = 0; i < totalSize; i += 4096) {
        payload[i] = ((i ~/ 4096) * 29 + 3) & 0xFF;
      }

      int rangeHits = 0;
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((req) async {
        final rng = req.headers.value(HttpHeaders.rangeHeader);
        int start = 0;
        int end = totalSize - 1;
        if (rng != null) {
          rangeHits++;
          final m = RegExp(r'^bytes=(\d+)-(\d*)$').firstMatch(rng);
          if (m != null) {
            start = int.parse(m.group(1)!);
            if (m.group(2)!.isNotEmpty) {
              end = int.parse(m.group(2)!);
            }
          }
        }
        final len = end - start + 1;
        req.response.statusCode = HttpStatus.partialContent;
        req.response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
        req.response.headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes $start-$end/$totalSize',
        );
        req.response.headers.contentLength = len;
        req.response.add(Uint8List.sublistView(payload, start, end + 1));
        await req.response.close();
      });

      try {
        final svc = DownloadService.forTest(baseDir: tmpDir);
        await svc.init();
        final profile = makeProfile(
          type: ServerType.dongwen,
          planTier: 'premium',
          url: 'http://127.0.0.1:${server.port}',
        );

        // Pre-seed 2 MB prefix to verify parallel segmented resume from arbitrary offset
        const seedLen = 2 * 1024 * 1024;
        final partFile = File('${tmpDir.path}${Platform.pathSeparator}big1_msbig.mkv.part');
        await partFile.writeAsBytes(Uint8List.sublistView(payload, 0, seedLen));

        const item = MediaItem(
          id: 'big1',
          name: 'Big 4K Movie',
          type: MediaItemType.movie,
        );
        final source = MediaSourceInfo(
          id: 'msbig',
          name: 'Big.4K.mkv',
          container: 'mkv',
          streamUrl: 'http://127.0.0.1:${server.port}/big.mkv',
          sizeBytes: totalSize,
        );

        final task = await svc.enqueue(
          profile: profile,
          item: item,
          source: source,
        );

        for (int i = 0; i < 120 && task.status != DownloadStatus.completed; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 50));
        }

        expect(task.status, DownloadStatus.completed);
        expect(rangeHits, greaterThanOrEqualTo(3)); // 1-byte probe + 2×8MB parallel segments
        final saved = await File(task.localPath).readAsBytes();
        expect(saved.length, equals(totalSize));
        for (int i = 0; i < totalSize; i += 4096) {
          expect(saved[i], equals(payload[i]));
        }
      } finally {
        await server.close(force: true);
        if (await tmpDir.exists()) {
          await tmpDir.delete(recursive: true);
        }
      }
    });
  });

  group('AiSubtitleService.fetchExternalSubtitleSafe', () {
    test('caches valid external SRT to disk and silently returns null on HTTP 503', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final tmpDir = await Directory.systemTemp.createTemp('dw_sub_test_');
      server.listen((req) async {
        if (req.uri.path == '/ok.srt') {
          req.response.statusCode = HttpStatus.ok;
          req.response.write(
            '1\n00:00:01,000 --> 00:00:04,000\n别这样了，你看起来已经很好了\n',
          );
        } else {
          req.response.statusCode = HttpStatus.serviceUnavailable;
          req.response.write('503 subtitle extraction failed');
        }
        await req.response.close();
      });

      try {
        final okFile = await AiSubtitleService.instance.fetchExternalSubtitleSafe(
          deliveryUrl: 'http://127.0.0.1:${server.port}/ok.srt',
          headers: const {},
          cacheBaseDir: tmpDir,
        );
        expect(okFile, isNotNull);
        expect(await okFile!.exists(), isTrue);
        expect(await okFile.readAsString(), contains('别这样了'));

        final failFile = await AiSubtitleService.instance.fetchExternalSubtitleSafe(
          deliveryUrl: 'http://127.0.0.1:${server.port}/503.srt',
          headers: const {},
          cacheBaseDir: tmpDir,
        );
        expect(failFile, isNull);
      } finally {
        await server.close(force: true);
        if (await tmpDir.exists()) {
          await tmpDir.delete(recursive: true);
        }
      }
    });
  });

  group('DongwenQpApi resilient retry & 401 silent token refresh', () {
    test('retries after abrupt socket drop and silently refreshes expired token on 401', () async {
      int statsHits = 0;
      int refreshCalls = 0;
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((req) async {
        if (req.uri.path == '/api/qp/stats') {
          statsHits++;
          if (statsHits == 1) {
            // Simulate stale Keep-Alive socket abruptly reset by middlebox/server
            final sock = await req.response.detachSocket(writeHeaders: false);
            sock.destroy();
            return;
          }
          final auth = req.headers.value(HttpHeaders.authorizationHeader) ?? '';
          if (auth != 'Bearer fresh-token') {
            req.response.statusCode = HttpStatus.unauthorized;
            req.response.headers.contentType = ContentType.json;
            req.response.write('{"detail":"token expired"}');
            await req.response.close();
            return;
          }
          req.response.statusCode = HttpStatus.ok;
          req.response.headers.contentType = ContentType.json;
          req.response.write('{"in_progress":12,"done_this_month":98}');
          await req.response.close();
        } else {
          req.response.statusCode = HttpStatus.notFound;
          await req.response.close();
        }
      });

      try {
        final api = DongwenQpApi(
          portalToken: 'expired-token',
          baseUrl: 'http://127.0.0.1:${server.port}',
          onRefreshToken: () async {
            refreshCalls++;
            return 'fresh-token';
          },
        );
        final stats = await api.getStats();
        expect(stats.inProgress, 12);
        expect(stats.doneThisMonth, 98);
        expect(statsHits, 3); // 1: abrupt drop -> 2: 401 expired -> 3: 200 fresh
        expect(refreshCalls, 1);
        expect(api.portalToken, 'fresh-token');
      } finally {
        await server.close(force: true);
      }
    });
  });
}
