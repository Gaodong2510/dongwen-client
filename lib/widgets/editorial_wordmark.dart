import 'package:flutter/material.dart';

import '../theme/dongwen_theme.dart';

/// 原创克制系「艺术字」排版组件（杜绝图标堆砌与彩虹审美疲劳）：
/// - 90% 常规片库保持极简干净排版（无花哨底框与五颜六色图标）
/// - 仅对少数特色旗舰频道（REMUX 原盘 / 动画日番）赋予原创雕塑感艺术字标，
///   让整个导航栏既有精致呼吸感，又具备一眼难忘的商业设计识别度。
class EditorialLibraryWordmark extends StatelessWidget {
  const EditorialLibraryWordmark({
    super.key,
    required this.name,
    this.isRemux = false,
    this.active = true,
    this.fontSize = 15,
    this.forceDark = false,
  });

  final String name;
  final bool isRemux;
  final bool active;
  final double fontSize;
  final bool forceDark;

  bool get _isRemux =>
      isRemux ||
      name.toUpperCase().contains('REMUX') ||
      name.contains('原盘');

  bool get _isDiy => name.toUpperCase().contains('DIY');

  bool get _isAnime =>
      name.contains('动画') || name.contains('动漫') || name.contains('日番');

  @override
  Widget build(BuildContext context) {
    final dw = context.dw;
    final isDark = forceDark || dw.isDark;

    if (_isRemux || _isDiy) {
      return _RemuxSculptedWordmark(
        label: name,
        fontSize: fontSize,
        active: active,
        isDark: isDark,
      );
    }

    if (_isAnime) {
      return _AnimePrismWordmark(
        label: name,
        fontSize: fontSize,
        active: active,
        isDark: isDark,
      );
    }

    // 常规分类：极致克制、干净通透的 Apple 杂志级排印
    final color = forceDark
        ? (active ? Colors.white : Colors.white.withValues(alpha: 0.62))
        : (active ? dw.textPrimary : dw.textMuted);

    return Text(
      name,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        fontSize: fontSize,
        fontWeight: active ? FontWeight.w700 : FontWeight.w500,
        letterSpacing: fontSize >= 24 ? -0.6 : -0.15,
        color: color,
        height: 1.15,
      ),
    );
  }
}

/// 原创 REMUX / 原盘 香槟金地平线艺术字：
/// 灵感源自冬温官网暖阳地平线，纯字体雕塑感 + 极细拉丝香槟金流光与左上微型星芒，零多余底框。
class _RemuxSculptedWordmark extends StatelessWidget {
  const _RemuxSculptedWordmark({
    required this.label,
    required this.fontSize,
    required this.active,
    required this.isDark,
  });

  final String label;
  final double fontSize;
  final bool active;
  final bool isDark;

  @override
  Widget build(BuildContext context) {
    final gradient = isDark
        ? const LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [
              Color(0xFFFFF4CC),
              Color(0xFFE6BE6B),
              Color(0xFFB88832),
            ],
            stops: [0.0, 0.52, 1.0],
          )
        : const LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [
              Color(0xFFC98B1C),
              Color(0xFF9C660C),
              Color(0xFF7A4B06),
            ],
          );

    return Opacity(
      opacity: active ? 1.0 : 0.72,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          // 极细原生冬温日出弧线星芒笔画（纯字体装饰，非厚重图标）
          CustomPaint(
            size: Size(fontSize * 0.72, fontSize * 0.72),
            painter: _HorizonGleamPainter(isDark: isDark),
          ),
          SizedBox(width: fontSize * 0.22),
          ShaderMask(
            blendMode: BlendMode.srcIn,
            shaderCallback: (bounds) => gradient.createShader(
              Rect.fromLTWH(0, 0, bounds.width, bounds.height),
            ),
            child: Padding(
              padding: EdgeInsets.only(right: fontSize >= 24 ? 5 : 2.5),
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: fontSize,
                  fontWeight: FontWeight.w800,
                  fontStyle: FontStyle.italic,
                  letterSpacing: fontSize >= 24 ? 0.5 : 0.3,
                  color: Colors.white,
                  height: 1.15,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 原创动画/日番 轻盈星棱艺术字：
/// 首字采用柔和极光银紫渐变，其余字回归纯净主色，保留呼吸感不喧宾夺主。
class _AnimePrismWordmark extends StatelessWidget {
  const _AnimePrismWordmark({
    required this.label,
    required this.fontSize,
    required this.active,
    required this.isDark,
  });

  final String label;
  final double fontSize;
  final bool active;
  final bool isDark;

  @override
  Widget build(BuildContext context) {
    final lead = label.isNotEmpty ? label.substring(0, 1) : '';
    final rest = label.length > 1 ? label.substring(1) : '';
    final restColor = isDark
        ? (active ? Colors.white : Colors.white.withValues(alpha: 0.62))
        : (active ? DongwenColors.textLight : DongwenColors.textMutedLight);

    final leadGradient = isDark
        ? const LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [Color(0xFFFFA8D5), Color(0xFFA78BFA), Color(0xFF7DD3FC)],
          )
        : const LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [Color(0xFFDB2777), Color(0xFF7C3AED), Color(0xFF0284C7)],
          );

    return Opacity(
      opacity: active ? 1.0 : 0.78,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.baseline,
        textBaseline: TextBaseline.alphabetic,
        children: [
          ShaderMask(
            blendMode: BlendMode.srcIn,
            shaderCallback: (bounds) => leadGradient.createShader(
              Rect.fromLTWH(0, 0, bounds.width, bounds.height),
            ),
            child: Text(
              lead,
              style: TextStyle(
                fontSize: fontSize * 1.05,
                fontWeight: FontWeight.w900,
                color: Colors.white,
                height: 1.15,
              ),
            ),
          ),
          if (rest.isNotEmpty)
            Text(
              rest,
              style: TextStyle(
                fontSize: fontSize,
                fontWeight: active ? FontWeight.w700 : FontWeight.w500,
                letterSpacing: fontSize >= 24 ? -0.5 : -0.1,
                color: restColor,
                height: 1.15,
              ),
            ),
        ],
      ),
    );
  }
}

class _HorizonGleamPainter extends CustomPainter {
  const _HorizonGleamPainter({required this.isDark});

  final bool isDark;

  @override
  void paint(Canvas canvas, Size size) {
    final shader = LinearGradient(
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
      colors: isDark
          ? const [Color(0xFFFFF4CC), Color(0xFFD9A84E)]
          : const [Color(0xFFD4921A), Color(0xFF8C5308)],
    ).createShader(Offset.zero & size);

    final stroke = Paint()
      ..shader = shader
      ..style = PaintingStyle.stroke
      ..strokeWidth = (size.width * 0.11).clamp(1.2, 2.4)
      ..strokeCap = StrokeCap.round;

    // 极简半弧 + 地平线折线（致敬冬温暖阳光盘折射，纯原创几何线）
    final cx = size.width * 0.5;
    final cy = size.height * 0.54;
    final r = size.width * 0.36;
    canvas.drawArc(
      Rect.fromCircle(center: Offset(cx, cy), radius: r),
      3.14159,
      3.14159,
      false,
      stroke,
    );
    canvas.drawLine(
      Offset(size.width * 0.08, cy + size.height * 0.12),
      Offset(size.width * 0.92, cy + size.height * 0.12),
      stroke,
    );
    // 右上极小星点
    final dot = Paint()..shader = shader;
    canvas.drawCircle(
      Offset(size.width * 0.84, size.height * 0.22),
      (size.width * 0.09).clamp(1.1, 2.5),
      dot,
    );
  }

  @override
  bool shouldRepaint(covariant _HorizonGleamPainter oldDelegate) =>
      oldDelegate.isDark != isDark;
}
