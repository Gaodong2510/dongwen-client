import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import '../models/media_models.dart';
import '../theme/dongwen_theme.dart';

/// 商业级电影媒体规格图标组：
/// 定制矢量绘制 Dolby Vision 双D徽标、4K UHD 精铸标、REMUX 蓝光金碟标、
/// HDR/HDR10+ 高动态太阳标、Dolby Atmos/DTS 声波标与码率标。
class CinemaSpecBadges extends StatelessWidget {
  const CinemaSpecBadges({
    super.key,
    required this.source,
    this.isRemux = false,
    this.onDark = true,
    this.centered = false,
    this.showBitrate = true,
  });

  final MediaSourceInfo? source;
  final bool isRemux;
  final bool onDark;
  final bool showBitrate;
  final bool centered;

  @override
  Widget build(BuildContext context) {
    final s = source;
    final remux = isRemux || (s?.isRemux ?? false);
    final res = s?.resolutionTag ?? '';
    final dv = s?.hasDolbyVision ?? false;
    final hdr = s?.hdrTag ?? '';
    final atmos = s?.hasAtmos ?? false;
    final audio = s?.audioTag ?? '';
    final codec = s?.videoCodecTag ?? '';
    final bitrate = showBitrate ? (s?.bitrateLabel ?? '') : '';

    final badges = <Widget>[
      if (remux) RemuxDiscBadge(onDark: onDark),
      if (res == '4K')
        UltraHdBadge(onDark: onDark)
      else if (res.isNotEmpty)
        TechPillBadge(label: res, onDark: onDark),
      if (dv) DolbyVisionBadge(onDark: onDark),
      if (hdr.isNotEmpty) HdrBadge(label: hdr, onDark: onDark),
      if (atmos)
        AudioFormatBadge(label: 'ATMOS', isDolby: true, onDark: onDark)
      else if (audio.isNotEmpty)
        AudioFormatBadge(label: audio, isDolby: false, onDark: onDark),
      if (codec.isNotEmpty) TechPillBadge(label: codec, onDark: onDark),
      if (bitrate.isNotEmpty) BitrateBadge(label: bitrate, onDark: onDark),
    ];

    if (badges.isEmpty) return const SizedBox.shrink();

    return Wrap(
      alignment: centered ? WrapAlignment.center : WrapAlignment.start,
      spacing: 7,
      runSpacing: 7,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: badges,
    );
  }
}

/// 香槟金蓝光光碟 REMUX 原盘徽标
class RemuxDiscBadge extends StatelessWidget {
  const RemuxDiscBadge({super.key, this.onDark = true});

  final bool onDark;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3.5),
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFFF6DF9E), Color(0xFFD1A046)],
        ),
        borderRadius: BorderRadius.circular(6),
        boxShadow: onDark
            ? [
                BoxShadow(
                  color: const Color(0xFFE5C07B).withValues(alpha: 0.28),
                  blurRadius: 10,
                ),
              ]
            : null,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          CustomPaint(
            size: const Size(12, 12),
            painter: _DiscIconPainter(color: const Color(0xFF1A1205)),
          ),
          const SizedBox(width: 4.5),
          const Text(
            'REMUX 原盘',
            style: TextStyle(
              fontSize: 10,
              fontWeight: FontWeight.w900,
              letterSpacing: 0.4,
              color: Color(0xFF1A1205),
              height: 1.1,
            ),
          ),
        ],
      ),
    );
  }
}

/// 精铸 4K UHD 徽标
class UltraHdBadge extends StatelessWidget {
  const UltraHdBadge({super.key, this.onDark = true});

  final bool onDark;

  @override
  Widget build(BuildContext context) {
    final bg = onDark
        ? Colors.white.withValues(alpha: 0.14)
        : const Color(0xFF111113);
    final border = onDark
        ? Colors.white.withValues(alpha: 0.45)
        : const Color(0xFF111113);
    const fg = Colors.white;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: border, width: 0.9),
      ),
      child: const Row(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Text(
            '4K',
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w900,
              letterSpacing: -0.3,
              color: fg,
              height: 1.0,
            ),
          ),
          SizedBox(width: 3),
          Text(
            'UHD',
            style: TextStyle(
              fontSize: 8.5,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.4,
              color: Color(0xFF64D2FF),
              height: 1.0,
            ),
          ),
        ],
      ),
    );
  }
}

/// 杜比视界（Dolby Double-D 矢量标 + VISION）
class DolbyVisionBadge extends StatelessWidget {
  const DolbyVisionBadge({super.key, this.onDark = true});

  final bool onDark;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3.5),
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFF2B1D52), Color(0xFF111428)],
        ),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(
          color: const Color(0xFFA78BFA).withValues(alpha: 0.72),
          width: 0.9,
        ),
        boxShadow: onDark
            ? [
                BoxShadow(
                  color: const Color(0xFF8B5CF6).withValues(alpha: 0.25),
                  blurRadius: 10,
                ),
              ]
            : null,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          CustomPaint(
            size: const Size(14, 10),
            painter: _DolbyDoubleDPainter(color: Colors.white),
          ),
          const SizedBox(width: 5),
          const Text(
            'VISION',
            style: TextStyle(
              fontSize: 9.8,
              fontWeight: FontWeight.w800,
              letterSpacing: 0.9,
              color: Colors.white,
              height: 1.1,
            ),
          ),
        ],
      ),
    );
  }
}

/// HDR / HDR10 / HDR10+ / HLG 高动态范围光晕标
class HdrBadge extends StatelessWidget {
  const HdrBadge({super.key, required this.label, this.onDark = true});

  final String label;
  final bool onDark;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7.5, vertical: 3.5),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: onDark
              ? const [Color(0x38FF9F0A), Color(0x22FF5E3A)]
              : const [Color(0xFFFFF3E0), Color(0xFFFFE0B2)],
        ),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(
          color: onDark
              ? const Color(0xFFFFB340).withValues(alpha: 0.78)
              : const Color(0xFFE67E00).withValues(alpha: 0.65),
          width: 0.9,
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            CupertinoIcons.sun_max_fill,
            size: 11,
            color: onDark ? const Color(0xFFFFD166) : const Color(0xFFD97706),
          ),
          const SizedBox(width: 4),
          Text(
            label,
            style: TextStyle(
              fontSize: 10,
              fontWeight: FontWeight.w800,
              letterSpacing: 0.4,
              color: onDark ? const Color(0xFFFFDF8E) : const Color(0xFFB45309),
              height: 1.1,
            ),
          ),
        ],
      ),
    );
  }
}

/// Dolby Atmos / TrueHD / DTS-HD 音频徽标
class AudioFormatBadge extends StatelessWidget {
  const AudioFormatBadge({
    super.key,
    required this.label,
    required this.isDolby,
    this.onDark = true,
  });

  final String label;
  final bool isDolby;
  final bool onDark;

  @override
  Widget build(BuildContext context) {
    final fg = onDark ? Colors.white.withValues(alpha: 0.94) : DongwenColors.textLight;
    final bg = onDark
        ? Colors.white.withValues(alpha: 0.1)
        : Colors.black.withValues(alpha: 0.06);
    final border = onDark
        ? Colors.white.withValues(alpha: 0.28)
        : Colors.black.withValues(alpha: 0.18);

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3.5),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: border, width: 0.8),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (isDolby)
            CustomPaint(
              size: const Size(13, 9.5),
              painter: _DolbyDoubleDPainter(color: fg),
            )
          else
            Icon(CupertinoIcons.waveform, size: 11, color: fg),
          const SizedBox(width: 4.5),
          Text(
            label,
            style: TextStyle(
              fontSize: 9.8,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.4,
              color: fg,
              height: 1.1,
            ),
          ),
        ],
      ),
    );
  }
}

/// 码率胶囊（tabular figures 等宽数字）
class BitrateBadge extends StatelessWidget {
  const BitrateBadge({super.key, required this.label, this.onDark = true});

  final String label;
  final bool onDark;

  @override
  Widget build(BuildContext context) {
    final fg = onDark ? const Color(0xFF64D2FF) : const Color(0xFF007AFF);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3.5),
      decoration: BoxDecoration(
        color: fg.withValues(alpha: onDark ? 0.14 : 0.1),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: fg.withValues(alpha: 0.45), width: 0.8),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(CupertinoIcons.speedometer, size: 11, color: fg),
          const SizedBox(width: 4),
          Text(
            label,
            style: TextStyle(
              fontSize: 10,
              fontWeight: FontWeight.w700,
              fontFeatures: const [FontFeature.tabularFigures()],
              color: fg,
              height: 1.1,
            ),
          ),
        ],
      ),
    );
  }
}

/// 轻质编码 / 分辨率小标（HEVC / 1080P / AVC）
class TechPillBadge extends StatelessWidget {
  const TechPillBadge({super.key, required this.label, this.onDark = true});

  final String label;
  final bool onDark;

  @override
  Widget build(BuildContext context) {
    final fg = onDark
        ? Colors.white.withValues(alpha: 0.88)
        : DongwenColors.textSecondaryLight;
    final border = onDark
        ? Colors.white.withValues(alpha: 0.3)
        : Colors.black.withValues(alpha: 0.18);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6.5, vertical: 3.5),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: border, width: 0.8),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 9.8,
          fontWeight: FontWeight.w700,
          letterSpacing: 0.35,
          color: fg,
          height: 1.1,
        ),
      ),
    );
  }
}

class _DolbyDoubleDPainter extends CustomPainter {
  const _DolbyDoubleDPainter({required this.color});

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.fill;
    final h = size.height;
    final halfW = size.width * 0.46;

    // 左侧向右半圆（左 D）
    final leftPath = Path()
      ..moveTo(0, 0)
      ..lineTo(halfW * 0.42, 0)
      ..arcToPoint(
        Offset(halfW * 0.42, h),
        radius: Radius.circular(h * 0.5),
        clockwise: true,
      )
      ..lineTo(0, h)
      ..close();
    canvas.drawPath(leftPath, paint);

    // 右侧向左半圆（右反向 D）
    final w = size.width;
    final rightPath = Path()
      ..moveTo(w, 0)
      ..lineTo(w - halfW * 0.42, 0)
      ..arcToPoint(
        Offset(w - halfW * 0.42, h),
        radius: Radius.circular(h * 0.5),
        clockwise: false,
      )
      ..lineTo(w, h)
      ..close();
    canvas.drawPath(rightPath, paint);
  }

  @override
  bool shouldRepaint(covariant _DolbyDoubleDPainter oldDelegate) =>
      oldDelegate.color != color;
}

class _DiscIconPainter extends CustomPainter {
  const _DiscIconPainter({required this.color});

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final r = size.width / 2;
    final outer = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5;
    canvas.drawCircle(center, r - 0.8, outer);
    canvas.drawCircle(center, r * 0.3, outer);
    canvas.drawArc(
      Rect.fromCircle(center: center, radius: r * 0.65),
      -0.8,
      1.1,
      false,
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.1
        ..strokeCap = StrokeCap.round,
    );
  }

  @override
  bool shouldRepaint(covariant _DiscIconPainter oldDelegate) =>
      oldDelegate.color != color;
}
