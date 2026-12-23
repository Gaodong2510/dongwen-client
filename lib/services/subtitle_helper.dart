import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:path_provider/path_provider.dart';

import '../models/media_models.dart';

/// 字幕智能匹配与冬温 AI 翻译字幕下载管理
class SubtitleCandidate {
  const SubtitleCandidate({
    required this.id,
    required this.title,
    required this.language,
    required this.codec,
    required this.isExternal,
    this.deliveryUrl,
    this.isAiTranslation = false,
    this.isBitmap = false,
  });

  final String id;
  final String title;
  final String language;
  final String codec;
  final bool isExternal;
  final String? deliveryUrl;
  final bool isAiTranslation;
  final bool isBitmap;
}

class SubtitleHelper {
  static const int aiSubIndexOffset = 9000;

  static bool isAiTrack(MediaTrack track) {
    if (track.index >= aiSubIndexOffset) return true;
    final t = track.title.toUpperCase();
    return t.contains('AI 翻译') ||
        t.contains('AI 双语') ||
        t.contains('AI翻译') ||
        t.contains('AI双语');
  }

  /// 对单条字幕按用户语言偏好打分：
  /// - `pref == 'chs'`：简体中文 > 通用中文 > 繁体中文
  /// - `pref == 'cht'`：繁体中文 > 通用中文 > 简体中文
  /// - 返回 <= 0 表示非中文或不应自动选中（AI 翻译永不自动触发以免消耗配额）
  static int scoreTrack({
    required String title,
    required String language,
    required String codec,
    bool isAi = false,
    String pref = 'chs',
  }) {
    if (pref == 'off' || isAi) return -1;
    final lang = language.toLowerCase().trim();
    final t = title.toLowerCase().trim();
    final comb = '$lang $t';

    if (comb.contains('ai 翻译') || comb.contains('ai 双语')) return -1;

    final isSimplified = lang == 'chs' ||
        lang == 'zhs' ||
        lang == 'zh-cn' ||
        lang == 'zh_cn' ||
        lang == 'zh-hans' ||
        lang == 'zh-sg' ||
        lang == 'sc' ||
        t.contains('简') ||
        t.contains('chs') ||
        t.contains('hans') ||
        t.contains('simplified') ||
        RegExp(r'(^|[^a-z])sc([^a-z]|$)').hasMatch(t);

    final isTraditional = lang == 'cht' ||
        lang == 'zht' ||
        lang == 'zh-tw' ||
        lang == 'zh_tw' ||
        lang == 'zh-hk' ||
        lang == 'zh-hant' ||
        lang == 'tc' ||
        t.contains('繁') ||
        t.contains('cht') ||
        t.contains('hant') ||
        t.contains('traditional') ||
        RegExp(r'(^|[^a-z])tc([^a-z]|$)').hasMatch(t);

    final isGenericZh = lang == 'zh' ||
        lang == 'chi' ||
        lang == 'zho' ||
        lang == 'cmn' ||
        lang.startsWith('zh-') ||
        lang.startsWith('zh_') ||
        t.contains('中文') ||
        t.contains('中字') ||
        t.contains('中英') ||
        t.contains('双语') ||
        t.contains('国语') ||
        t.contains('chinese');

    int base = 0;
    if (pref == 'cht') {
      if (isTraditional && !isSimplified) {
        base = 100;
      } else if (isGenericZh && !isSimplified) {
        base = 78;
      } else if (isSimplified) {
        base = 60;
      }
    } else {
      if (isSimplified && !isTraditional) {
        base = 100;
      } else if (isSimplified && isTraditional) {
        // 简繁双语或标注含简
        base = 92;
      } else if (isGenericZh && !isTraditional) {
        base = 80;
      } else if (isTraditional) {
        base = 58;
      }
    }

    if (base <= 0) return 0;

    // 文本字幕优先于图形字幕，中英双语微加分
    final c = codec.toLowerCase();
    final isBitmap = c.contains('pgs') ||
        c.contains('dvd') ||
        c.contains('vob') ||
        c.contains('dvb');
    if (!isBitmap) base += 8;
    if (t.contains('双语') || t.contains('中英')) base += 4;
    if (t.contains('特效') || c.contains('ass') || c.contains('ssa')) base += 2;
    return base;
  }

  /// 从候选字幕列表中挑出最高分的默认中文字幕；若无中文字幕返回 null
  static SubtitleCandidate? pickPreferredSubtitle(
    List<SubtitleCandidate> candidates, {
    String pref = 'chs',
  }) {
    if (pref == 'off' || candidates.isEmpty) return null;
    SubtitleCandidate? best;
    int bestScore = 0;
    for (final c in candidates) {
      final s = scoreTrack(
        title: c.title,
        language: c.language,
        codec: c.codec,
        isAi: c.isAiTranslation,
        pref: pref,
      );
      if (s > bestScore) {
        bestScore = s;
        best = c;
      }
    }
    return best;
  }

  /// 查找服务端注入的冬温 AI 翻译字幕轨（lumen-server Index >= 9000）
  static MediaTrack? findServerAiTrack(MediaSourceInfo? source) {
    if (source == null) return null;
    for (final t in source.subtitleTracks) {
      if (isAiTrack(t) && t.deliveryUrl != null && t.deliveryUrl!.isNotEmpty) {
        return t;
      }
    }
    return null;
  }

  static bool isBitmapCodec(String codec) {
    final c = codec.toLowerCase().trim();
    return c.contains('pgs') ||
        c.contains('dvd') ||
        c.contains('vob') ||
        c.contains('dvb') ||
        c.contains('xsub') ||
        c.contains('bitmap');
  }

  static int _aiSourceLangRank(String language, String title) {
    final l = language.toLowerCase().trim();
    final t = title.toLowerCase().trim();
    if (l == 'en' ||
        l == 'eng' ||
        l.startsWith('en-') ||
        l.startsWith('en_') ||
        t.contains('english')) {
      return 0;
    }
    if (l == 'ja' ||
        l == 'jpn' ||
        l.startsWith('ja-') ||
        t.contains('japanese') ||
        t.contains('日')) {
      return 1;
    }
    if (l == 'ko' ||
        l == 'kor' ||
        l.startsWith('ko-') ||
        t.contains('korean') ||
        t.contains('韩')) {
      return 2;
    }
    return 3;
  }

  /// 为未在服务端预探测 MediaStreams 的冬温影片构造 AI 翻译字幕轨（对齐网页端 Play.vue + lumen-server `?ord=<n>`）。
  /// 仅在冬温官方服务器、非离线播放、当前无中文字幕且内核已探测到可提取的内封文本字幕时返回。
  static MediaTrack? buildClientFallbackAiTrack({
    required bool isDongwen,
    required bool isOffline,
    required String serverBaseUrl,
    required String accessToken,
    required String itemId,
    required MediaSourceInfo? source,
    required List<SubtitleCandidate> engineSubtitles,
  }) {
    if (!isDongwen || isOffline || source == null) return null;
    final base = serverBaseUrl.trim().replaceAll(RegExp(r'/+$'), '');
    if (base.isEmpty || itemId.trim().isEmpty) return null;

    // 服务端或内核任一侧已存在中文字幕，则不注入 AI 翻译轨
    for (final s in source.subtitleTracks) {
      if (isAiTrack(s)) continue;
      if (scoreTrack(
            title: s.title,
            language: s.language,
            codec: s.codec,
            isAi: false,
          ) >
          0) {
        return null;
      }
    }

    int embeddedOrd = 0;
    int? bestOrd;
    int bestRank = 99;
    for (final t in engineSubtitles) {
      if (t.isAiTranslation) continue;
      if (scoreTrack(
            title: t.title,
            language: t.language,
            codec: t.codec,
            isAi: false,
          ) >
          0) {
        return null;
      }
      final id = t.id.trim().toLowerCase();
      if (t.isExternal || id == 'no' || id == 'auto' || id.startsWith('ext:')) {
        continue;
      }
      final ord = embeddedOrd++;
      if (t.isBitmap || isBitmapCodec(t.codec)) continue;
      final rank = _aiSourceLangRank(t.language, t.title);
      if (bestOrd == null || rank < bestRank) {
        bestOrd = ord;
        bestRank = rank;
      }
    }

    if (bestOrd == null) return null;
    final sid = source.id.trim().isNotEmpty ? source.id.trim() : itemId.trim();
    final vIdx = aiSubIndexOffset + bestOrd;
    final query = StringBuffer('ord=$bestOrd');
    if (accessToken.trim().isNotEmpty) {
      query.write('&api_key=${Uri.encodeQueryComponent(accessToken.trim())}');
    }
    final deliveryUrl =
        '$base/emby/Videos/${Uri.encodeComponent(itemId.trim())}/${Uri.encodeComponent(sid)}/Subtitles/$vIdx/0/Stream.vtt?$query';
    return MediaTrack(
      index: vIdx,
      type: 'subtitle',
      title: 'AI 双语翻译 (点击生成)',
      language: 'und',
      codec: 'vtt',
      isExternal: true,
      deliveryUrl: deliveryUrl,
    );
  }

  // MKV S_TEXT/ASS 裸包头：ReadOrder,Layer,Style,Name,MarginL,MarginR,MarginV,Effect,Text
  static final RegExp _mkvAssPacketPrefix = RegExp(
    r'^\s*\d+\s*,\s*-?\d*\s*,[^,]*,[^,]*,\s*-?\d*\s*,\s*-?\d*\s*,\s*-?\d*\s*,[^,]*,',
  );

  // 标准 ASS/SSA Dialogue 行头：Dialogue: Layer,Start,End,Style,Name,MarginL,MarginR,MarginV,Effect,Text
  static final RegExp _assDialoguePrefix = RegExp(
    r'^\s*Dialogue\s*:\s*[^,]*,[^,]*,[^,]*,[^,]*,[^,]*,[^,]*,[^,]*,[^,]*,[^,]*,',
    caseSensitive: false,
  );

  // ASS 特效控制标签 {\an8} / {\pos(x,y)} / {\fn...} / {\p1} 等
  static final RegExp _assOverrideTag = RegExp(r'\{[^}]*\}');

  // ASS 矢量绘图指令判断（如 {\p1}m 0 0 l 100 0 ...）
  static final RegExp _assDrawingTag = RegExp(r'\{[^}]*\\p[1-9][^}]*\}');

  // libmdk plainText=true 剥离 {\p1} 后可能残留的纯 ASS 矢量绘图路径（如 m 0 0 l 1920 0 1920 1080 0 1080）
  static final RegExp _bareAssDrawingPath = RegExp(
    r'^\s*m\s+-?\d+(?:\.\d+)?\s+-?\d+(?:\.\d+)?(?:\s+[mlbscnp](?:\s+-?\d+(?:\.\d+)?)+)+\s*$',
    caseSensitive: false,
  );

  // HTML / WebVTT 标签
  static final RegExp _htmlTag = RegExp(r'<[^>]+>');

  /// 清洗 MDK / EXO / MPV 上报的字幕行：
  /// 彻底剔除 MKV 内封 ASS 裸包元数据（如 `3,0,Default,,0,0,0,,`）、特效标签与绘图指令
  static List<String> cleanCueLines(List<String> rawLines) {
    final out = <String>[];
    for (final raw in rawLines) {
      if (raw.trim().isEmpty) continue;
      // 跳过纯 ASS 矢量绘图命令（避免屏幕上出现 `m 0 0 l 120 0 ...`）
      if (_assDrawingTag.hasMatch(raw)) {
        final stripped = raw.replaceAll(_assOverrideTag, '').trim();
        if (RegExp(r'^[mlbsncp0-9.\s-]+$', caseSensitive: false)
            .hasMatch(stripped)) {
          continue;
        }
      }
      var s = raw.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
      s = s.replaceFirst(_assDialoguePrefix, '');
      s = s.replaceFirst(_mkvAssPacketPrefix, '');
      s = s.replaceAll(_assOverrideTag, '');
      s = s.replaceAll(_htmlTag, '');
      s = s
          .replaceAll(r'\N', '\n')
          .replaceAll(r'\n', '\n')
          .replaceAll(r'\h', ' ');
      for (final part in s.split('\n')) {
        final clean = part.trim();
        if (clean.isEmpty) continue;
        if (_bareAssDrawingPath.hasMatch(clean)) continue;
        if (!out.contains(clean)) {
          out.add(clean);
        }
      }
    }
    return out;
  }
}

class TimedSubtitleCue {
  const TimedSubtitleCue({
    required this.startSec,
    required this.endSec,
    required this.lines,
  });

  final double startSec;
  final double endSec;
  final List<String> lines;
}

/// 影院级精确时间轴字幕调度器（彻底修复 libmdk `onSubtitleText` 在解复用预读与外挂整文件瞬时读入导致的抢跑/截断）：
/// - 内封 SRT/ASS 字幕：libmdk 会在缓冲预读阶段提前 3–16s 吐出回调；
/// - 外挂 SRT/ASS/VTT 及 AI 双语字幕：libmdk 会在 `pos=0s` 一口气读完整个文件（1500–2500 条）并立即 EOF；
/// - 本调度器完整保留当前轨全片时间轴（上限 20000 条，~1MB 内存），采用二分窗口按当前播放时钟 `posSec - delaySec`
///   精确到 ±30ms 呈现与清除，天然兼容双人重叠对白、长屏幕注解、任意前进/后退拖拽与手动 ±0.5s 偏移微调。
class TimedSubtitleScheduler {
  static const int _maxQueuedCues = 20000;
  final List<TimedSubtitleCue> _cues = [];
  double _maxCueDuration = 0.0;

  bool get isNotEmpty => _cues.isNotEmpty;
  int get length => _cues.length;

  void clear() {
    _cues.clear();
    _maxCueDuration = 0.0;
  }

  void addCue({
    required double startSec,
    required double endSec,
    required List<String> rawLines,
    required double currentPosSec,
  }) {
    final cleaned = SubtitleHelper.cleanCueLines(rawLines);
    if (cleaned.isEmpty) return;

    final double safeStart = (startSec.isFinite && startSec >= 0)
        ? startSec
        : (currentPosSec >= 0 ? currentPosSec : 0.0);
    final double safeEnd =
        (endSec.isFinite && endSec > safeStart) ? endSec : (safeStart + 4.0);

    // 定位按 startSec 有序插入点（顺序追加走 O(1) 快路径，乱序/重读走 O(log N) 二分）
    int insertAt;
    if (_cues.isEmpty || _cues.last.startSec <= safeStart) {
      insertAt = _cues.length;
    } else {
      int lo = 0;
      int hi = _cues.length;
      while (lo < hi) {
        final mid = (lo + hi) >> 1;
        if (_cues[mid].startSec <= safeStart) {
          lo = mid + 1;
        } else {
          hi = mid;
        }
      }
      insertAt = lo;
    }

    // 局部窗口去重（防止拖拽或重放同一包导致重复叠行，时间复杂度 O(1)）
    for (int j = insertAt - 1;
        j >= 0 && (safeStart - _cues[j].startSec).abs() < 0.02;
        j--) {
      if ((_cues[j].endSec - safeEnd).abs() < 0.02 &&
          _sameLines(_cues[j].lines, cleaned)) {
        return;
      }
    }
    for (int k = insertAt;
        k < _cues.length && (_cues[k].startSec - safeStart).abs() < 0.02;
        k++) {
      if ((_cues[k].endSec - safeEnd).abs() < 0.02 &&
          _sameLines(_cues[k].lines, cleaned)) {
        return;
      }
    }

    final cue = TimedSubtitleCue(
      startSec: safeStart,
      endSec: safeEnd,
      lines: List<String>.unmodifiable(cleaned),
    );
    _cues.insert(insertAt, cue);

    final dur = safeEnd - safeStart;
    if (dur > _maxCueDuration) {
      _maxCueDuration = dur;
    }

    if (_cues.length > _maxQueuedCues) {
      _cues.removeRange(0, _cues.length - _maxQueuedCues);
    }
  }

  /// 查询播放时钟在 [posSec]（叠加用户手动偏移 [delaySec]，正数表示延后显示）时应显示的字幕行
  List<String> activeLinesAt(double posSec, {double delaySec = 0.0}) {
    if (_cues.isEmpty || !posSec.isFinite || posSec < 0) {
      return const [];
    }
    final t = posSec - delaySec;
    int startIdx = 0;
    if (_cues.length > 32) {
      final minStart = t - _maxCueDuration - 0.1;
      int lo = 0;
      int hi = _cues.length;
      while (lo < hi) {
        final mid = (lo + hi) >> 1;
        if (_cues[mid].startSec < minStart) {
          lo = mid + 1;
        } else {
          hi = mid;
        }
      }
      startIdx = lo;
    }
    final out = <String>[];
    for (int i = startIdx; i < _cues.length; i++) {
      final c = _cues[i];
      if (c.startSec > t + 0.04) break; // 有序列表，后续全部在未来
      if (t <= c.endSec) {
        for (final line in c.lines) {
          if (!out.contains(line)) out.add(line);
        }
      }
    }
    return out;
  }

  static bool _sameLines(List<String> a, List<String> b) {
    if (a.length != b.length) return false;
    for (int i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }
}

/// 负责触发并下载冬温服务端 DeepSeek AI 双语翻译字幕，落盘到本地缓存文件供 MDK / EXO / MPV 统一加载。
/// （服务端首次翻译需要 10–45 秒，必须使用长超时下载，避免播放器直接请求 URL 在 15 秒超时失败。）
class AiSubtitleService {
  AiSubtitleService._();
  static final AiSubtitleService instance = AiSubtitleService._();

  final Dio _dio = Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 20),
      receiveTimeout: const Duration(seconds: 240),
      responseType: ResponseType.plain,
    ),
  );

  Future<File> fetchAndCache({
    required String deliveryUrl,
    required Map<String, String> headers,
    CancelToken? cancelToken,
  }) async {
    final dir = await getTemporaryDirectory();
    final cacheDir = Directory('${dir.path}${Platform.pathSeparator}dw_ai_subs');
    if (!await cacheDir.exists()) {
      await cacheDir.create(recursive: true);
    }
    final key = _fnv1aHex(deliveryUrl);
    final file = File('${cacheDir.path}${Platform.pathSeparator}ai_$key.vtt');
    if (await file.exists() && await file.length() > 64) {
      return file;
    }

    final resp = await _dio.get<String>(
      deliveryUrl,
      options: Options(
        headers: {
          ...headers,
          'Accept': 'text/vtt, text/plain, */*',
        },
        receiveTimeout: const Duration(seconds: 240),
      ),
      cancelToken: cancelToken,
    );
    final body = resp.data ?? '';
    if (body.trim().isEmpty ||
        (!body.contains('-->') && !body.toUpperCase().contains('WEBVTT'))) {
      throw Exception('AI 字幕返回内容无效，请稍后重试');
    }
    await file.writeAsString(body, flush: true);
    return file;
  }

  /// 安全异步下载普通外挂字幕（.srt / .ass / .vtt）到本地临时文件，
  /// 严禁把服务端 HTTP 字幕 URL 直接交给 MDK / EXO，避免服务端 503/超时拖死视频播放或触发致命弹窗！
  Future<File?> fetchExternalSubtitleSafe({
    required String deliveryUrl,
    required Map<String, String> headers,
    CancelToken? cancelToken,
    Directory? cacheBaseDir,
  }) async {
    try {
      final dir = cacheBaseDir ?? await getTemporaryDirectory();
      final cacheDir =
          Directory('${dir.path}${Platform.pathSeparator}dw_ext_subs');
      if (!await cacheDir.exists()) {
        await cacheDir.create(recursive: true);
      }
      final lower = deliveryUrl.toLowerCase().split('?').first;
      final ext = lower.endsWith('.ass') || lower.endsWith('.ssa')
          ? 'ass'
          : (lower.endsWith('.vtt') ? 'vtt' : 'srt');
      final key = _fnv1aHex(deliveryUrl);
      final file = File('${cacheDir.path}${Platform.pathSeparator}sub_$key.$ext');
      if (await file.exists() && await file.length() > 16) {
        return file;
      }

      final resp = await _dio.get<String>(
        deliveryUrl,
        options: Options(
          headers: headers,
          sendTimeout: const Duration(seconds: 6),
          receiveTimeout: const Duration(seconds: 8),
        ),
        cancelToken: cancelToken,
      );
      final body = resp.data ?? '';
      if (body.trim().length < 16) return null;
      await file.writeAsString(body, flush: true);
      return file;
    } catch (_) {
      return null;
    }
  }

  static String _fnv1aHex(String input) {
    int h1 = 0x811c9dc5;
    int h2 = 0x9e3779b9;
    for (final b in utf8.encode(input)) {
      h1 ^= b;
      h1 = (h1 * 0x01000193) & 0xFFFFFFFF;
      h2 ^= (b ^ 0x5A);
      h2 = (h2 * 0x01000193) & 0xFFFFFFFF;
    }
    return '${h1.toRadixString(16).padLeft(8, '0')}${h2.toRadixString(16).padLeft(8, '0')}';
  }
}
