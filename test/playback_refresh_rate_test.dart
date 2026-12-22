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
    test('unknown fps falls back to 60Hz, never 90/120', () {
      expect(_pick([60, 90, 120], null), 60);
      expect(_pick([60, 120], 0), 60);
      expect(_pick([59.94, 119.88], null), 59.94);
    });

    test('24 / 23.976 fps prefers exact or lowest sufficient mode', () {
      expect(_pick([24, 30, 60, 120], 23.976), 24);
      expect(_pick([48, 60, 120], 24), 48);
      expect(_pick([60, 90, 120], 23.976), 60);
      expect(_pick([60, 120], 24), 60);
    });

    test('25 / 30 / 50 / 60 fps', () {
      expect(_pick([50, 60, 120], 25), 50);
      expect(_pick([60, 90, 120], 25), 60);
      expect(_pick([60, 120], 30), 60);
      expect(_pick([30, 60, 120], 30), 30);
      expect(_pick([50, 60, 100, 120], 50), 50);
      expect(_pick([60, 120], 50), 60);
      expect(_pick([60, 90, 120], 60), 60);
      expect(_pick([59.94, 119.88], 59.94), 59.94);
    });

    test('only high modes available: use the lowest available', () {
      expect(_pick([90, 120], 24), 90);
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
