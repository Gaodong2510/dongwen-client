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
  });

  final String id;
  final String title;
  final String language;
  final String codec;
  final bool isExternal;
  final String? deliveryUrl;
  final bool isAiTranslation;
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

  // MKV S_TEXT/ASS 裸包头：ReadOrder,Layer,Style,Name,MarginL,MarginR,MarginV,Effect,Text
  static final RegExp _mkvAssPacketPrefix = RegExp(
    r'^\s*\d+\s*,\s*\d*\s*,[^,]*,[^,]*,\s*-?\d*\s*,\s*-?\d*\s*,\s*-?\d*\s*,[^,]*,',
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
        if (clean.isNotEmpty && !out.contains(clean)) {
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

/// 影院级精确时间轴字幕调度器（彻底修复 libmdk `onSubtitleText` 在解复用预读阶段提前 3–16s 推送导致的字幕抢跑不同步）：
/// - `libmdk` 会在后台缓冲解复用时提前数秒至数十秒通过 `onSubtitleText(start, end, lines)` 回调吐出字幕；
/// - 本调度器按真实时间戳 `(startSec, endSec)` 缓存排队，按当前播放时钟 `posSec - delaySec` 精确到 50ms 级按时呈现与清除，
///   同时天然支持双人重叠字幕与手动正负偏移微调（如 ±0.5s）。
class TimedSubtitleScheduler {
  static const int _maxQueuedCues = 512;
  final List<TimedSubtitleCue> _cues = [];

  bool get isNotEmpty => _cues.isNotEmpty;
  int get length => _cues.length;

  void clear() => _cues.clear();

  void addCue({
    required double startSec,
    required double endSec,
    required List<String> rawLines,
    required double currentPosSec,
  }) {
    final cleaned = SubtitleHelper.cleanCueLines(rawLines);
    if (cleaned.isEmpty) return;

    final double safeStart =
        (startSec.isFinite && startSec >= 0) ? startSec : (currentPosSec >= 0 ? currentPosSec : 0.0);
    final double safeEnd =
        (endSec.isFinite && endSec > safeStart) ? endSec : (safeStart + 4.0);

    // 清理已经过期的陈旧字幕（保留最近 15s 以支持向后微调偏移）
    if (currentPosSec > 0) {
      _cues.removeWhere((c) => c.endSec < currentPosSec - 15.0);
    }

    // 去重（防止短拖或重放同一包导致重复叠行）
    for (final existing in _cues) {
      if ((existing.startSec - safeStart).abs() < 0.02 &&
          (existing.endSec - safeEnd).abs() < 0.02 &&
          _sameLines(existing.lines, cleaned)) {
        return;
      }
    }

    final cue = TimedSubtitleCue(
      startSec: safeStart,
      endSec: safeEnd,
      lines: List<String>.unmodifiable(cleaned),
    );

    // 保持按 startSec 有序插入
    int insertAt = _cues.length;
    while (insertAt > 0 && _cues[insertAt - 1].startSec > safeStart) {
      insertAt--;
    }
    _cues.insert(insertAt, cue);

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
    final out = <String>[];
    for (final c in _cues) {
      if (c.startSec > t + 0.04) break; // 有序列表，后续全部在未来
      if (t <= c.endSec) {
        for (final line in c.lines) {
          if (!out.contains(line)) out.add(line);
        }
      }
    }
    return out;
  }

  void pruneAroundSeek(double targetSec) {
    if (!targetSec.isFinite || targetSec < 0) {
      _cues.clear();
      return;
    }
    _cues.removeWhere(
      (c) => c.endSec < targetSec - 15.0 || c.startSec > targetSec + 120.0,
    );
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
