import 'package:flutter_test/flutter_test.dart';
import 'package:dongwen/player/auto_next_watchdog.dart';

void main() {
  group('AutoNextStartWatchdog', () {
    test('进度停在 00:00 且界面认为在播放 -> 判定卡住', () {
      final w = AutoNextStartWatchdog();
      expect(
        w.isStalled(
          startPos: Duration.zero,
          maxPos: Duration.zero,
          playing: true,
          userPaused: false,
        ),
        isTrue,
      );
    });

    test('只走到 00:01 再停住 -> 仍判定卡住', () {
      final w = AutoNextStartWatchdog();
      expect(
        w.isStalled(
          startPos: Duration.zero,
          maxPos: const Duration(seconds: 1),
          playing: true,
          userPaused: false,
        ),
        isTrue,
      );
    });

    test('正常推进超过 2 秒 -> 不判定卡住', () {
      final w = AutoNextStartWatchdog();
      expect(
        w.isStalled(
          startPos: Duration.zero,
          maxPos: const Duration(seconds: 5),
          playing: true,
          userPaused: false,
        ),
        isFalse,
      );
    });

    test('续播起点之后正常推进 -> 以起点为基准', () {
      final w = AutoNextStartWatchdog();
      expect(
        w.isStalled(
          startPos: const Duration(minutes: 10),
          maxPos: const Duration(minutes: 10, seconds: 4),
          playing: true,
          userPaused: false,
        ),
        isFalse,
      );
    });

    test('用户暂停时不恢复', () {
      final w = AutoNextStartWatchdog();
      expect(
        w.isStalled(
          startPos: Duration.zero,
          maxPos: Duration.zero,
          playing: false,
          userPaused: true,
        ),
        isFalse,
      );
    });

    test('每次自动连播最多恢复一次', () {
      final w = AutoNextStartWatchdog();
      expect(w.canRecover, isTrue);
      w.markRecovery();
      expect(w.canRecover, isFalse);
      w.resetForNewAutoNext();
      expect(w.canRecover, isTrue);
    });
  });

  group('resolveNextEpisodeIndex', () {
    final signal = [
      for (var i = 1; i <= 16; i++) (id: 'e$i', season: 1, episode: i),
    ];

    test('信號 S01E09 播完选 S01E10', () {
      expect(
        resolveNextEpisodeIndex(currentId: 'e9', episodes: signal),
        9,
      );
    });

    test('最后一集没有下一集', () {
      expect(
        resolveNextEpisodeIndex(currentId: 'e16', episodes: signal),
        isNull,
      );
    });

    test('相邻项编号重复时跳过重复项', () {
      final eps = [
        (id: 'a', season: 1, episode: 9),
        (id: 'b', season: 1, episode: 9),
        (id: 'c', season: 1, episode: 10),
      ];
      expect(resolveNextEpisodeIndex(currentId: 'a', episodes: eps), 2);
    });

    test('列表乱序时按编号找下一集', () {
      final eps = [
        (id: 'c', season: 1, episode: 3),
        (id: 'a', season: 1, episode: 1),
        (id: 'd', season: 1, episode: 4),
        (id: 'b', season: 1, episode: 2),
      ];
      expect(resolveNextEpisodeIndex(currentId: 'a', episodes: eps), 3);
    });

    test('跨季：本季最后一集之后进入下一季第一集', () {
      final eps = [
        (id: 's1e2', season: 1, episode: 2),
        (id: 's2e1', season: 2, episode: 1),
      ];
      expect(resolveNextEpisodeIndex(currentId: 's1e2', episodes: eps), 1);
    });

    test('没有编号时沿用列表顺序', () {
      final eps = [
        (id: 'x', season: null, episode: null),
        (id: 'y', season: null, episode: null),
      ];
      expect(resolveNextEpisodeIndex(currentId: 'x', episodes: eps), 1);
      expect(resolveNextEpisodeIndex(currentId: 'y', episodes: eps), isNull);
    });
  });
}
