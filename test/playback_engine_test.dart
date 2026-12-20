import 'dart:io';
import 'dart:typed_data';

import 'package:dongwen/models/media_models.dart';
import 'package:dongwen/services/storage_service.dart';
import 'package:dongwen/services/stream_proxy.dart';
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

  group('PlayerSettings serialization', () {
    test('loads legacy v1.2.0 settings with safe defaults', () {
      final s = PlayerSettings.fromJson({
        'hardwareDecode': true,
        'bufferSizeMb': 128,
        'darkTheme': false,
        'subtitleFontSize': 40,
      });
      expect(s.hardwareDecode, isTrue);
      expect(s.bufferSizeMb, 128);
      expect(s.darkTheme, isFalse);
      expect(s.subtitleFontSize, 40);
      expect(s.dolbyVisionMode, 'auto');
      expect(s.toneMapping, 'auto');
      expect(s.fastStartProxy, isTrue);
      expect(s.showPlaybackStats, isFalse);
    });

    test('round-trips new v1.3.0 fields', () {
      const s = PlayerSettings(
        hardwareDecode: true,
        bufferSizeMb: 64,
        darkTheme: true,
        subtitleFontSize: 34,
        dolbyVisionMode: 'software',
        toneMapping: 'bt.2446a',
        fastStartProxy: false,
        showPlaybackStats: true,
      );
      final back = PlayerSettings.fromJson(s.toJson());
      expect(back.dolbyVisionMode, 'software');
      expect(back.toneMapping, 'bt.2446a');
      expect(back.fastStartProxy, isFalse);
      expect(back.showPlaybackStats, isTrue);
    });
  });

  group('StreamProxy parallel prewarm & Range serving', () {
    test('serves Head, Tail (Cues), continuation, and mid-file Range accurately', () async {
      // 7 MB deterministic synthetic media file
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

        // 1. Head read
        final head = await getRange(0, 16383);
        expect(head, equals(Uint8List.sublistView(content, 0, 16384)));

        // 2. Tail Cues read (last 64KB) -> should hit prewarmed Tail RAM cache
        const tailOff = fileSize - 65536;
        final tail1 = await getRange(tailOff, fileSize - 1);
        expect(tail1, equals(Uint8List.sublistView(content, tailOff, fileSize)));
        final hitsAfterTail1 = upstreamHits;

        // 3. Second Tail read -> zero extra upstream hits
        final tail2 = await getRange(tailOff + 100, tailOff + 2099);
        expect(
          tail2,
          equals(Uint8List.sublistView(content, tailOff + 100, tailOff + 2100)),
        );
        expect(upstreamHits, equals(hitsAfterTail1));

        // 4. Read spanning past 3MB Head boundary into upstream continuation
        const spanStart = 3 * 1024 * 1024 - 4096;
        const spanEnd = 3 * 1024 * 1024 + 8191;
        final span = await getRange(spanStart, spanEnd);
        expect(
          span,
          equals(Uint8List.sublistView(content, spanStart, spanEnd + 1)),
        );

        // 5. Mid-file seek passthrough
        const midStart = 4 * 1024 * 1024;
        const midEnd = midStart + 32767;
        final mid = await getRange(midStart, midEnd);
        expect(mid, equals(Uint8List.sublistView(content, midStart, midEnd + 1)));

        // 6. Session close -> 410 Gone
        StreamProxy.instance.closeSession(handle.id);
        final goneReq = await client.getUrl(Uri.parse(handle.localUrl));
        final goneResp = await goneReq.close();
        expect(goneResp.statusCode, HttpStatus.gone);
        await goneResp.drain<void>();
      } finally {
        client.close(force: true);
        await upstream.close(force: true);
      }
    });
  });
}
