/// MDK 自动连播切集后的起播看门狗：判断下一集是否真正开始推进。
///
/// 现象：上一集自然播完后复用同一个 MDK 播放器打开下一集，界面显示“正在播放”、
/// 网络持续下载，但进度长时间停在 00:00（或只走到 00:01 就再次停住），画面黑屏。
/// 只要在观察窗口内进度相对起点推进不足 [minAdvance]，就判定为未起播。
library;

class AutoNextStartWatchdog {
  AutoNextStartWatchdog({
    this.window = const Duration(seconds: 8),
    this.minAdvance = const Duration(milliseconds: 2000),
    this.maxRecoveries = 1,
  });

  /// 切集打开完成后，等待进度推进的观察窗口。
  final Duration window;

  /// 窗口内至少要推进的媒体时间，低于此值视为卡住。
  final Duration minAdvance;

  /// 同一次自动连播最多恢复次数，防止循环重载。
  final int maxRecoveries;

  int _recoveries = 0;
  int get recoveries => _recoveries;

  bool get canRecover => _recoveries < maxRecoveries;

  void markRecovery() => _recoveries++;

  /// 新的一次自动连播开始时重置恢复计数。
  void resetForNewAutoNext() => _recoveries = 0;

  /// [startPos] 为打开完成时的进度，[maxPos] 为观察期间看到的最大进度，
  /// [playing] 为界面/引擎认为正在播放，[userPaused] 为用户主动暂停。
  /// 用户暂停或未处于播放态时不判定为故障。
  bool isStalled({
    required Duration startPos,
    required Duration maxPos,
    required bool playing,
    required bool userPaused,
  }) {
    if (userPaused || !playing) return false;
    return (maxPos - startPos) < minAdvance;
  }
}

/// 按剧集编号在播放列表中找“下一集”，避免列表顺序异常或编号重复时选错。
///
/// 规则：当前集有编号时，取整个列表中编号（季、集）最接近且大于当前集的一集，
/// 因此列表乱序或出现重复编号时也不会选错；没有更大编号则返回 null（不再连播）。
/// 当前集没有编号时沿用列表顺序的下一项。
int? resolveNextEpisodeIndex({
  required String currentId,
  required List<({String id, int? season, int? episode})> episodes,
}) {
  if (episodes.length <= 1) return null;
  final idx = episodes.indexWhere((e) => e.id == currentId);
  if (idx < 0) return null;
  final cur = episodes[idx];

  bool numbered(({String id, int? season, int? episode}) e) =>
      e.episode != null;

  int cmp(({String id, int? season, int? episode}) a,
      ({String id, int? season, int? episode}) b) {
    final sa = a.season ?? 0;
    final sb = b.season ?? 0;
    if (sa != sb) return sa.compareTo(sb);
    return (a.episode ?? 0).compareTo(b.episode ?? 0);
  }

  if (numbered(cur)) {
    int? best;
    for (var i = 0; i < episodes.length; i++) {
      if (i == idx) continue;
      final e = episodes[i];
      if (e.id == cur.id || !numbered(e)) continue;
      if (cmp(e, cur) <= 0) continue;
      if (best == null || cmp(e, episodes[best]) < 0) best = i;
    }
    // 编号更大的不存在：已是最后一集（重复编号的同一集也不再连播）
    return best;
  }
  return idx + 1 < episodes.length ? idx + 1 : null;
}
