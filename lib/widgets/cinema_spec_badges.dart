import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import '../models/media_models.dart';
import '../theme/dongwen_theme.dart';

/// Apple TV+ / Infuse 8 极简精铸影院规格徽标条：
/// - 统一 20px 紧凑高度、克制单色磨砂微框（仅 REMUX 保留极淡拉丝香槟金），彻底告别五颜六色大框堆叠
/// - 全部保持单行优雅排布：REMUX · 4K UHD · DD VISION · HDR10 · DD ATMOS · 码率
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
      if (bitrate.isNotEmpty) BitrateBadge(label: bitrate, onDark: onDark),
    ];

    if (badges.isEmpty) return const SizedBox.shrink();

    return Wrap(
      alignment: centered ? WrapAlignment.center : WrapAlignment.start,
      spacing: 6,
      runSpacing: 6,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: badges,
    );
  }
}

/// 克制香槟金蓝光碟片 REMUX 原盘徽标（极细微框，高贵不刺眼）
class RemuxDiscBadge extends StatelessWidget {
  const RemuxDiscBadge({super.key, this.onDark = true});

  final bool onDark;

  @override
  Widget build(BuildContext context) {
    final gold =
        onDark ? const Color(0xFFE8C67A) : const Color(0xFF9C6912);
    return Container(
      height: 20,
      padding: const EdgeInsets.symmetric(horizontal: 6.5),
      decoration: BoxDecoration(
        color: gold.withValues(alpha: onDark ? 0.14 : 0.1),
        borderRadius: BorderRadius.circular(4.5),
        border: Border.all(
          color: gold.withValues(alpha: onDark ? 0.62 : 0.45),
          width: 0.75,
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          CustomPaint(
            size: const Size(10.5, 10.5),
            painter: _DiscIconPainter(color: gold),
          ),
          const SizedBox(width: 4),
          Text(
            'REMUX 原盘',
            style: TextStyle(
              fontSize: 9.5,
              fontWeight: FontWeight.w800,
              letterSpacing: 0.35,
              color: gold,
              height: 1.0,
            ),
          ),
        ],
      ),
    );
  }
}

/// Apple TV 极简精铸 4K UHD 徽标
class UltraHdBadge extends StatelessWidget {
  const UltraHdBadge({super.key, this.onDark = true});

  final bool onDark;

  @override
  Widget build(BuildContext context) {
    final fg =
        onDark ? Colors.white.withValues(alpha: 0.94) : DongwenColors.textLight;
    final border = onDark
        ? Colors.white.withValues(alpha: 0.38)
        : Colors.black.withValues(alpha: 0.24);
    final bg = onDark
        ? Colors.white.withValues(alpha: 0.08)
        : Colors.black.withValues(alpha: 0.04);

    return Container(
      height: 20,
      padding: const EdgeInsets.symmetric(horizontal: 6),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(4.5),
        border: Border.all(color: border, width: 0.75),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Text(
            '4K',
            style: TextStyle(
              fontSize: 10.5,
              fontWeight: FontWeight.w900,
              letterSpacing: -0.2,
              color: fg,
              height: 1.0,
            ),
          ),
          const SizedBox(width: 2.5),
          Text(
            'UHD',
            style: TextStyle(
              fontSize: 7.8,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.35,
              color: fg.withValues(alpha: 0.72),
              height: 1.0,
            ),
          ),
        ],
      ),
    );
  }
}

/// Apple TV 单色磨砂 杜比视界（双 D 矢量标 + VISION）
class DolbyVisionBadge extends StatelessWidget {
  const DolbyVisionBadge({super.key, this.onDark = true});

  final bool onDark;

  @override
  Widget build(BuildContext context) {
    final fg =
        onDark ? Colors.white.withValues(alpha: 0.95) : DongwenColors.textLight;
    final bg = onDark
        ? Colors.white.withValues(alpha: 0.1)
        : Colors.black.withValues(alpha: 0.05);
    final border = onDark
        ? Colors.white.withValues(alpha: 0.36)
        : Colors.black.withValues(alpha: 0.22);

    return Container(
      height: 20,
      padding: const EdgeInsets.symmetric(horizontal: 6.5),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(4.5),
        border: Border.all(color: border, width: 0.75),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          CustomPaint(
            size: const Size(12.5, 9),
            painter: _DolbyDoubleDPainter(color: fg),
          ),
          const SizedBox(width: 4),
          Text(
            'VISION',
            style: TextStyle(
              fontSize: 9.2,
              fontWeight: FontWeight.w800,
              letterSpacing: 0.8,
              color: fg,
              height: 1.0,
            ),
          ),
        ],
      ),
    );
  }
}

/// HDR / HDR10 / HDR10+ 极简精铸徽标
class HdrBadge extends StatelessWidget {
  const HdrBadge({super.key, required this.label, this.onDark = true});

  final String label;
  final bool onDark;

  @override
  Widget build(BuildContext context) {
    final fg =
        onDark ? Colors.white.withValues(alpha: 0.92) : DongwenColors.textLight;
    final bg = onDark
        ? Colors.white.withValues(alpha: 0.08)
        : Colors.black.withValues(alpha: 0.04);
    final border = onDark
        ? Colors.white.withValues(alpha: 0.34)
        : Colors.black.withValues(alpha: 0.22);

    return Container(
      height: 20,
      padding: const EdgeInsets.symmetric(horizontal: 6),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(4.5),
        border: Border.all(color: border, width: 0.75),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            CupertinoIcons.sun_max_fill,
            size: 9.5,
            color: fg.withValues(alpha: 0.85),
          ),
          const SizedBox(width: 3.5),
          Text(
            label,
            style: TextStyle(
              fontSize: 9.3,
              fontWeight: FontWeight.w800,
              letterSpacing: 0.35,
              color: fg,
              height: 1.0,
            ),
          ),
        ],
      ),
    );
  }
}

/// Dolby Atmos / TrueHD / DTS-HD 音频精铸徽标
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
    final fg = onDark
        ? Colors.white.withValues(alpha: 0.88)
        : DongwenColors.textSecondaryLight;
    final border = onDark
        ? Colors.white.withValues(alpha: 0.28)
        : Colors.black.withValues(alpha: 0.18);

    return Container(
      height: 20,
      padding: const EdgeInsets.symmetric(horizontal: 6),
      decoration: BoxDecoration(
        color: onDark
            ? Colors.white.withValues(alpha: 0.06)
            : Colors.black.withValues(alpha: 0.03),
        borderRadius: BorderRadius.circular(4.5),
        border: Border.all(color: border, width: 0.7),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (isDolby)
            CustomPaint(
              size: const Size(11.5, 8.5),
              painter: _DolbyDoubleDPainter(color: fg),
            )
          else
            Icon(CupertinoIcons.waveform, size: 10, color: fg),
          const SizedBox(width: 3.5),
          Text(
            label,
            style: TextStyle(
              fontSize: 9.2,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.3,
              color: fg,
              height: 1.0,
            ),
          ),
        ],
      ),
    );
  }
}

/// 码率极简等宽数字胶囊（自然融入同排，不再单独跳色成块）
class BitrateBadge extends StatelessWidget {
  const BitrateBadge({super.key, required this.label, this.onDark = true});

  final String label;
  final bool onDark;

  @override
  Widget build(BuildContext context) {
    final fg = onDark
        ? Colors.white.withValues(alpha: 0.84)
        : DongwenColors.textSecondaryLight;
    final border = onDark
        ? Colors.white.withValues(alpha: 0.26)
        : Colors.black.withValues(alpha: 0.18);
    return Container(
      height: 20,
      padding: const EdgeInsets.symmetric(horizontal: 6),
      decoration: BoxDecoration(
        color: onDark
            ? Colors.white.withValues(alpha: 0.05)
            : Colors.black.withValues(alpha: 0.03),
        borderRadius: BorderRadius.circular(4.5),
        border: Border.all(color: border, width: 0.7),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            label,
            style: TextStyle(
              fontSize: 9.2,
              fontWeight: FontWeight.w600,
              fontFeatures: const [FontFeature.tabularFigures()],
              color: fg,
              height: 1.0,
            ),
          ),
        ],
      ),
    );
  }
}

/// 分辨率 / 编码极细微标（1080P / HEVC / AVC）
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
        ? Colors.white.withValues(alpha: 0.28)
        : Colors.black.withValues(alpha: 0.18);
    return Container(
      height: 20,
      padding: const EdgeInsets.symmetric(horizontal: 6),
      decoration: BoxDecoration(
        color: onDark
            ? Colors.white.withValues(alpha: 0.06)
            : Colors.black.withValues(alpha: 0.03),
        borderRadius: BorderRadius.circular(4.5),
        border: Border.all(color: border, width: 0.7),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            label,
            style: TextStyle(
              fontSize: 9.2,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.3,
              color: fg,
              height: 1.0,
            ),
          ),
        ],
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
      ..strokeWidth = 1.3;
    canvas.drawCircle(center, r - 0.7, outer);
    canvas.drawCircle(center, r * 0.28, outer);
    canvas.drawArc(
      Rect.fromCircle(center: center, radius: r * 0.64),
      -0.8,
      1.1,
      false,
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.0
        ..strokeCap = StrokeCap.round,
    );
  }

  @override
  bool shouldRepaint(covariant _DiscIconPainter oldDelegate) =>
      oldDelegate.color != color;
}
