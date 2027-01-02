import 'dart:io';

import 'package:dongwen_core/dongwen_core.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final libPath = Platform.environment['DONGWEN_CORE_LIB'] ??
      '/home/honor/.cache/dongwen_core_build/libdongwen_core.so';
  final samplePath = Platform.environment['DONGWEN_TEST_MEDIA'] ??
      '/mnt/c/Users/honor/.gemini/antigravity/brain/2b483a04-7f30-4733-9516-23d4bd509657/scratch/sample_multi.mkv';

  test('Dongwen Core v3 Dart FFI probes tracks/HDR telemetry, decodes frame, and captures AI mask', () async {
    expect(File(libPath).existsSync(), isTrue, reason: 'Built libdongwen_core.so missing at $libPath');
    expect(File(samplePath).existsSync(), isTrue, reason: 'Sample media missing at $samplePath');

    final core = DongwenCoreController(
      libraryPath: libPath,
      hwMode: DwHwMode.forceSw,
      hdrOutputMode: DwHdrOutputMode.autoPassthrough,
      toneMapCurve: DwToneMapCurve.spline,
      maxOutputWidth: 640,
      maxOutputHeight: 360,
    );
    addTearDown(core.dispose);

    expect(core.version, contains('Dongwen Core 3.'));
    expect(core.setHdrOutputMode(DwHdrOutputMode.autoPassthrough), equals(0));
    expect(core.setToneMapCurve(DwToneMapCurve.bt2446a), equals(0));

    expect(core.open(samplePath, autoPlay: false), equals(0));
    expect(core.duration.inMilliseconds, greaterThanOrEqualTo(1500));

    final tracks = core.getTracks();
    expect(tracks.where((t) => t.type == DwTrackType.video).length, greaterThanOrEqualTo(1));
    expect(tracks.where((t) => t.type == DwTrackType.audio).length, equals(2));
    expect(tracks.where((t) => t.type == DwTrackType.subtitle).length, equals(1));
    expect(core.getTitles(), isEmpty);

    CoreFrameSnapshot? frame;
    for (var i = 0; i < 40 && frame == null; i++) {
      frame = core.copyVideoFrame(maxBytes: 640 * 360 * 4);
      if (frame == null) {
        await Future<void>.delayed(const Duration(milliseconds: 25));
      }
    }
    expect(frame, isNotNull);
    expect(frame!.width, equals(640));
    expect(frame.height, equals(360));
    expect(frame.rgba.length, equals(640 * 360 * 4));

    final vi = core.getVideoInfo();
    expect(vi.pipelineLabel, contains('Dongwen Core 3.0'));
    expect(vi.isIsoDisc, isFalse);

    final mask = core.captureLowResRgba(width: 128, height: 72);
    expect(mask, isNotNull);
    expect(mask!.length, equals(128 * 72 * 4));

    expect(core.seek(const Duration(milliseconds: 1500)), equals(0));
    expect(core.setSubtitleDelay(0.1), equals(0));
    expect(core.selectTrack(DwTrackType.subtitle, -1), equals(0));
    core.close();
    expect(core.state, equals(DwState.idle));
  });
}
