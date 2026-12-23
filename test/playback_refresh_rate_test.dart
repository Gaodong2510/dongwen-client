import 'package:dongwen/services/playback_refresh_rate.dart';
import 'package:flutter_test/flutter_test.dart';

List<DisplayModeOption> _modes(List<double> rates) => [
  for (var i = 0; i < rates.length; i++)
    DisplayModeOption(modeId: i + 1, refreshRate: rates[i]),
];

double? _pick(List<double> rates, double? fps) =>
    PlaybackRefreshRate.choosePlaybackMode(
      _modes(rates),
      videoFps: fps,
    )?.refreshRate;

void main() {
  group('PlaybackRefreshRate.choosePlaybackMode', () {
    test('unknown fps is treated as 23.976fps, not 60fps', () {
      expect(PlaybackRefreshRate.fallbackFps, 23.976);
      expect(_pick([60, 90, 120], null), 120);
      expect(_pick([60, 120], 0), 120);
      expect(_pick([59.94, 119.88], null), 119.88);
      expect(_pick([24, 60, 120], null), 24);
    });

    test('23.976 / 24 fps prefers 24 then 48 multiples', () {
      expect(_pick([24, 30, 60, 120], 23.976), 24);
      expect(_pick([23.976, 59.94, 119.88], 23.976), 23.976);
      expect(_pick([48, 60, 120], 24), 48);
      expect(_pick([47.952, 60, 120], 23.976), 47.952);
    });

    test('23.976 / 24 fps on 60/90/120 screens picks 120, not 60', () {
      expect(_pick([60, 90, 120], 23.976), 120);
      expect(_pick([60, 120], 24), 120);
      expect(_pick([60, 90, 120], 24), 120);
      expect(_pick([59.94, 119.88], 23.976), 119.88);
      expect(_pick([60], 23.976), 60);
    });

    test('no integer multiple: pick ratio closest to an integer', () {
      // 25fps: 50 是整数倍
      expect(_pick([50, 60, 120], 25), 50);
      // 25fps: 120/25=4.8 比 60/25=2.4、90/25=3.6 更接近整数
      expect(_pick([60, 90, 120], 25), 120);
      // 50fps: 100 是整数倍；只有 60/120 时 60/50=1.2 比 120/50=2.4 更接近
      expect(_pick([50, 60, 100, 120], 50), 50);
      expect(_pick([60, 120], 50), 60);
    });

    test('30 / 60 fps', () {
      expect(_pick([60, 120], 30), 60);
      expect(_pick([30, 60, 120], 30), 30);
      expect(_pick([60, 90, 120], 60), 60);
      expect(_pick([59.94, 119.88], 59.94), 59.94);
    });

    test('only high modes available', () {
      // 90/24=3.75，120/24=5：选 120
      expect(_pick([90, 120], 24), 120);
      expect(_pick([120], 24), 120);
    });

    test('no mode reaches fps: use highest available', () {
      expect(_pick([50, 60], 120), 60);
    });

    test('empty modes returns null', () {
      expect(_pick([], 24), isNull);
    });
  });
}
