import 'dart:ui';

import 'package:flutter/cupertino.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

/// Dongwen Player · 高级混合色磨砂深邃影院视觉令牌（午夜蓝曜石 × 烟紫极光 × 香槟流金）
class DongwenColors {
  // Deep Midnight Aurora & Frosted Obsidian Palette（告别单调纯黑，通透高级混合色）
  static const Color bgDark = Color(0xFF0A0F1E);
  static const Color bgElevatedDark = Color(0xFF131A2E);
  static const Color bgGroupedDark = Color(0xA8161E33);
  static const Color bgCardDark = Color(0xA8161E33);
  static const Color bgTertiaryDark = Color(0xC2212B45);
  static const Color bgInputDark = Color(0xB8172036);
  static const Color bgGlassDark = Color(0xB5141C30);
  static const Color bgGlassHeavyDark = Color(0xDE101627);

  // Apple System Label Hierarchy (Dark)
  static const Color textDark = Color(0xFFFFFFFF);
  static const Color textSecondaryDark = Color(0xB8EBEBF5); // ~72%
  static const Color textMutedDark = Color(0x99EBEBF5); // 60%
  static const Color textFaintDark = Color(0x52EBEBF5); // 32%

  // Apple System Accents
  static const Color accent = Color(0xFF0A84FF); // Apple Dark System Blue
  static const Color accentSoft = Color(0xFF64D2FF); // Apple System Cyan
  static const Color accentDeep = Color(0xFF0066CC);
  static const Color accentInk = Color(0xFFFFFFFF);

  // Brushed Champagne Gold (Brand, REMUX & Ratings)
  static const Color remuxGold = Color(0xFFE5C07B);
  static const Color remuxGoldLight = Color(0xFFB38222);
  static const Color remuxGoldDeep = Color(0xFFB5893D);
  static const Color ratingAmber = Color(0xFFFFD60A);

  // Apple Semantic Colors
  static const Color success = Color(0xFF30D158);
  static const Color warning = Color(0xFFFF9F0A);
  static const Color danger = Color(0xFFFF453A);

  // Hairline Separators
  static const Color hairline = Color(0x1FFFFFFF);
  static const Color hairlineStrong = Color(0x33FFFFFF);
  static const Color separator = Color(0x28545458);

  // Apple Light Mode Palette
  static const Color bgLight = Color(0xFFF2F2F7);
  static const Color bgElevatedLight = Color(0xFFFFFFFF);
  static const Color bgCardLight = Color(0xFFFFFFFF);
  static const Color bgTertiaryLight = Color(0xFFE5E5EA);
  static const Color textLight = Color(0xFF111113);
  static const Color textSecondaryLight = Color(0xFF4A4A52);
  static const Color textMutedLight = Color(0xFF74747E);
  static const Color textFaintLight = Color(0xFFA0A0AA);
  static const Color accentLight = Color(0xFF007AFF);

  static const LinearGradient accentGradient = LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: [Color(0xFF64D2FF), Color(0xFF0A84FF)],
  );

  static const LinearGradient remuxGradient = LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: [Color(0xFFF5DF9E), Color(0xFFC79B44)],
  );

  static const List<String> fontFallback = [
    '.SF Pro Display',
    '.SF Pro Text',
    'PingFang SC',
    'Noto Sans CJK SC',
    'Noto Sans SC',
    'Microsoft YaHei UI',
    'Microsoft YaHei',
    'Segoe UI',
    'sans-serif',
  ];
}

/// 语义化上下文色板：确保深色与浅色模式每一处文字、底色、分隔线与按钮均清晰自然
class DongwenPalette {
  const DongwenPalette._({
    required this.isDark,
    required this.canvas,
    required this.sidebar,
    required this.surface,
    required this.surfaceElevated,
    required this.glassTint,
    required this.tabBarBg,
    required this.textPrimary,
    required this.textSecondary,
    required this.textMuted,
    required this.textFaint,
    required this.accent,
    required this.separator,
    required this.hairline,
    required this.primaryBtnBg,
    required this.primaryBtnFg,
    required this.secondaryBtnBg,
    required this.secondaryBtnFg,
    required this.gold,
    required this.shimmerBase,
    required this.shimmerHighlight,
  });

  final bool isDark;
  final Color canvas;
  final Color sidebar;
  final Color surface;
  final Color surfaceElevated;
  final Color glassTint;
  final Color tabBarBg;
  final Color textPrimary;
  final Color textSecondary;
  final Color textMuted;
  final Color textFaint;
  final Color accent;
  final Color separator;
  final Color hairline;
  final Color primaryBtnBg;
  final Color primaryBtnFg;
  final Color secondaryBtnBg;
  final Color secondaryBtnFg;
  final Color gold;
  final Color shimmerBase;
  final Color shimmerHighlight;

  static const DongwenPalette dark = DongwenPalette._(
    isDark: true,
    canvas: DongwenColors.bgDark,
    sidebar: Color(0xC40D1324),
    surface: DongwenColors.bgGroupedDark,
    surfaceElevated: DongwenColors.bgTertiaryDark,
    glassTint: DongwenColors.bgGlassDark,
    tabBarBg: Color(0xBA0D1324),
    textPrimary: DongwenColors.textDark,
    textSecondary: DongwenColors.textSecondaryDark,
    textMuted: DongwenColors.textMutedDark,
    textFaint: DongwenColors.textFaintDark,
    accent: DongwenColors.accent,
    separator: Color(0x2894A3B8),
    hairline: Color(0x24FFFFFF),
    primaryBtnBg: Colors.white,
    primaryBtnFg: Colors.black,
    secondaryBtnBg: Color(0x99232D47),
    secondaryBtnFg: Colors.white,
    gold: DongwenColors.remuxGold,
    shimmerBase: Color(0xFF131B2E),
    shimmerHighlight: Color(0xFF222E4A),
  );

  static const DongwenPalette light = DongwenPalette._(
    isDark: false,
    canvas: DongwenColors.bgLight,
    sidebar: Color(0xFFF6F6FA),
    surface: DongwenColors.bgCardLight,
    surfaceElevated: DongwenColors.bgTertiaryLight,
    glassTint: Color(0xE8FFFFFF),
    tabBarBg: Color(0xE8F8F8FA),
    textPrimary: DongwenColors.textLight,
    textSecondary: DongwenColors.textSecondaryLight,
    textMuted: DongwenColors.textMutedLight,
    textFaint: DongwenColors.textFaintLight,
    accent: DongwenColors.accentLight,
    separator: Color(0x223C3C43),
    hairline: Color(0x14000000),
    primaryBtnBg: Color(0xFF111113),
    primaryBtnFg: Colors.white,
    secondaryBtnBg: Color(0xFFE5E5EA),
    secondaryBtnFg: Color(0xFF111113),
    gold: DongwenColors.remuxGoldLight,
    shimmerBase: Color(0xFFE4E4E9),
    shimmerHighlight: Color(0xFFF3F3F7),
  );

  static DongwenPalette of(BuildContext context) {
    return dark;
  }
}

/// 高级混合色磨砂影院画布：午夜深蓝 × 烟紫极光 × 极淡香槟暖光 × 柔雾磨砂光泽
class DongwenAtmosphericCanvas extends StatelessWidget {
  const DongwenAtmosphericCanvas({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.expand,
      children: [
        // 1. 底层多段冷暖深邃混合梯度（告别呆板纯黑）
        const DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [
                Color(0xFF0A0F1E), // 午夜曜石蓝
                Color(0xFF12182D), // 丝绒靛蓝
                Color(0xFF181429), // 烟紫灰韵
                Color(0xFF0B1422), // 深海青墨
              ],
              stops: [0.0, 0.36, 0.72, 1.0],
            ),
          ),
        ),
        // 2. 左上角极光宝石蓝柔光晕
        const DecoratedBox(
          decoration: BoxDecoration(
            gradient: RadialGradient(
              center: Alignment(-0.88, -0.78),
              radius: 1.05,
              colors: [
                Color(0x362563EB),
                Color(0x141D4ED8),
                Colors.transparent,
              ],
              stops: [0.0, 0.45, 1.0],
            ),
          ),
        ),
        // 3. 右中侧暮紫星云柔光晕
        const DecoratedBox(
          decoration: BoxDecoration(
            gradient: RadialGradient(
              center: Alignment(0.95, 0.08),
              radius: 0.95,
              colors: [
                Color(0x2E7C3AED),
                Color(0x126D28D9),
                Colors.transparent,
              ],
              stops: [0.0, 0.48, 1.0],
            ),
          ),
        ),
        // 4. 左下角微醺香槟金暖调氛围
        const DecoratedBox(
          decoration: BoxDecoration(
            gradient: RadialGradient(
              center: Alignment(-0.78, 0.92),
              radius: 0.9,
              colors: [
                Color(0x1FD97706),
                Color(0x0CB45309),
                Colors.transparent,
              ],
              stops: [0.0, 0.46, 1.0],
            ),
          ),
        ),
        // 5. 右下角微青幽蓝玻璃景深
        const DecoratedBox(
          decoration: BoxDecoration(
            gradient: RadialGradient(
              center: Alignment(0.82, 0.96),
              radius: 0.85,
              colors: [
                Color(0x220891B2),
                Colors.transparent,
              ],
              stops: [0.0, 1.0],
            ),
          ),
        ),
        // 6. 极细腻磨砂高光薄膜
        const DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [
                Color(0x0AFFFFFF),
                Color(0x03FFFFFF),
                Color(0x08FFFFFF),
              ],
            ),
          ),
        ),
        child,
      ],
    );
  }
}

extension DongwenContextPalette on BuildContext {
  DongwenPalette get dw => DongwenPalette.of(this);
}

/// 影视库分类专属彩色艺术字色板（兼顾深色流光与浅色宝石质感）
class CategoryArtStyle {
  const CategoryArtStyle({
    required this.darkGradient,
    required this.lightGradient,
    required this.glowColor,
    required this.icon,
    required this.subtitle,
  });

  final List<Color> darkGradient;
  final List<Color> lightGradient;
  final Color glowColor;
  final IconData icon;
  final String subtitle;

  List<Color> colorsFor(bool isDark) => isDark ? darkGradient : lightGradient;

  static CategoryArtStyle forName(String name, {bool isRemux = false}) {
    final u = name.toUpperCase();
    if (isRemux || u.contains('REMUX') || name.contains('原盘')) {
      return const CategoryArtStyle(
        darkGradient: [Color(0xFFFFF0B8), Color(0xFFE5B85C), Color(0xFFC48B2B)],
        lightGradient: [Color(0xFFD4921A), Color(0xFFA66B0B), Color(0xFF8C5308)],
        glowColor: Color(0xFFE5B85C),
        icon: CupertinoIcons.sparkles,
        subtitle: 'UHD 蓝光原盘',
      );
    }
    if (name.contains('收藏')) {
      return const CategoryArtStyle(
        darkGradient: [Color(0xFFFF8BA7), Color(0xFFFF4567), Color(0xFFFF8F6B)],
        lightGradient: [Color(0xFFE0245E), Color(0xFFC81D4E), Color(0xFFE85D3F)],
        glowColor: Color(0xFFFF4D6D),
        icon: CupertinoIcons.heart_fill,
        subtitle: '我的精选收藏',
      );
    }
    if (name.contains('华语')) {
      return const CategoryArtStyle(
        darkGradient: [Color(0xFFFF8A80), Color(0xFFFF5252), Color(0xFFFFB74D)],
        lightGradient: [Color(0xFFD92D20), Color(0xFFC2185B), Color(0xFFE65100)],
        glowColor: Color(0xFFFF5E62),
        icon: CupertinoIcons.film,
        subtitle: '精选华语佳作',
      );
    }
    if (name.contains('动画') || name.contains('动漫') || name.contains('日番')) {
      return const CategoryArtStyle(
        darkGradient: [Color(0xFFFF85C0), Color(0xFFBF5AF2), Color(0xFF64D2FF)],
        lightGradient: [Color(0xFFD81B60), Color(0xFF7C3AED), Color(0xFF0284C7)],
        glowColor: Color(0xFFBF5AF2),
        icon: CupertinoIcons.sparkles,
        subtitle: '动画与二次元',
      );
    }
    if (name.toUpperCase().contains('DIY')) {
      return const CategoryArtStyle(
        darkGradient: [Color(0xFFFFFFFF), Color(0xFFF3E2B8), Color(0xFFD6AE64)],
        lightGradient: [Color(0xFFB38222), Color(0xFF9C660C)],
        glowColor: DongwenColors.remuxGold,
        icon: CupertinoIcons.viewfinder,
        subtitle: 'DIY 典藏 · 4K 杜比视界',
      );
    }
    if (name.contains('外语') || name.contains('电影')) {
      return const CategoryArtStyle(
        darkGradient: [Color(0xFF70E1FF), Color(0xFF0A84FF), Color(0xFF7C6BFF)],
        lightGradient: [Color(0xFF0284C7), Color(0xFF1D4ED8), Color(0xFF4F46E5)],
        glowColor: Color(0xFF38BDF8),
        icon: CupertinoIcons.film,
        subtitle: '院线电影片库',
      );
    }
    if (name.contains('国产')) {
      return const CategoryArtStyle(
        darkGradient: [Color(0xFF64FFDA), Color(0xFF30D158), Color(0xFF00C7BE)],
        lightGradient: [Color(0xFF059669), Color(0xFF0D9488), Color(0xFF0284C7)],
        glowColor: Color(0xFF30D158),
        icon: CupertinoIcons.tv,
        subtitle: '热门国产剧集',
      );
    }
    if (name.contains('日韩')) {
      return const CategoryArtStyle(
        darkGradient: [Color(0xFFFFA6C9), Color(0xFFFF6B9D), Color(0xFFFFC371)],
        lightGradient: [Color(0xFFDB2777), Color(0xFFE11D48), Color(0xFFEA580C)],
        glowColor: Color(0xFFFF6B9D),
        icon: CupertinoIcons.tv,
        subtitle: '口碑日韩剧集',
      );
    }
    if (name.contains('欧美') || name.contains('剧')) {
      return const CategoryArtStyle(
        darkGradient: [Color(0xFFA5B4FC), Color(0xFF6366F1), Color(0xFF38BDF8)],
        lightGradient: [Color(0xFF4338CA), Color(0xFF6D28D9), Color(0xFF0369A1)],
        glowColor: Color(0xFF6366F1),
        icon: CupertinoIcons.tv,
        subtitle: '精选连续剧集',
      );
    }
    if (name.contains('综艺')) {
      return const CategoryArtStyle(
        darkGradient: [Color(0xFFFFE066), Color(0xFFFF9F0A), Color(0xFFFF5E7E)],
        lightGradient: [Color(0xFFD97706), Color(0xFFEA580C), Color(0xFFE11D48)],
        glowColor: Color(0xFFFF9F0A),
        icon: CupertinoIcons.mic,
        subtitle: '热门综艺节目',
      );
    }
    if (name.contains('纪录')) {
      return const CategoryArtStyle(
        darkGradient: [Color(0xFF6EE7B7), Color(0xFF10B981), Color(0xFF38BDF8)],
        lightGradient: [Color(0xFF047857), Color(0xFF0F766E), Color(0xFF0369A1)],
        glowColor: Color(0xFF10B981),
        icon: CupertinoIcons.globe,
        subtitle: '人文与自然纪实',
      );
    }
    if (name.contains('儿童')) {
      return const CategoryArtStyle(
        darkGradient: [Color(0xFFFFEC85), Color(0xFFFF9F43), Color(0xFF54A0FF)],
        lightGradient: [Color(0xFFEA580C), Color(0xFFD97706), Color(0xFF2563EB)],
        glowColor: Color(0xFFFFB142),
        icon: CupertinoIcons.smiley,
        subtitle: '合家欢少儿精选',
      );
    }
    return const CategoryArtStyle(
      darkGradient: [Color(0xFFFFFFFF), Color(0xFF9AD9FF), Color(0xFF64D2FF)],
      lightGradient: [Color(0xFF111827), Color(0xFF1D4ED8), Color(0xFF0284C7)],
      glowColor: Color(0xFF64D2FF),
      icon: CupertinoIcons.square_grid_2x2,
      subtitle: '精选媒体片库',
    );
  }
}

/// 彩色艺术字排印组件：高级多段渐变 + 微妙光泽，适配深浅双模式
class CategoryArtText extends StatelessWidget {
  const CategoryArtText(
    this.text, {
    super.key,
    this.styleName,
    this.isRemux = false,
    this.fontSize = 28,
    this.fontWeight = FontWeight.w800,
    this.letterSpacing = -0.3,
    this.maxLines = 1,
    this.forceDark = false,
    this.withGlow = true,
  });

  final String text;
  final String? styleName;
  final bool isRemux;
  final double fontSize;
  final FontWeight fontWeight;
  final double letterSpacing;
  final int maxLines;
  final bool forceDark;
  final bool withGlow;

  @override
  Widget build(BuildContext context) {
    final isDark = forceDark || context.dw.isDark;
    final art = CategoryArtStyle.forName(
      styleName ?? text,
      isRemux: isRemux,
    );
    final colors = art.colorsFor(isDark);

    return ShaderMask(
      blendMode: BlendMode.srcIn,
      shaderCallback: (bounds) => LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: colors,
      ).createShader(Rect.fromLTWH(0, 0, bounds.width, bounds.height)),
      child: Text(
        text,
        maxLines: maxLines,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          fontSize: fontSize,
          fontWeight: fontWeight,
          letterSpacing: letterSpacing,
          color: Colors.white,
          height: 1.15,
          shadows: withGlow && isDark
              ? [
                  Shadow(
                    color: art.glowColor.withValues(alpha: 0.34),
                    blurRadius: fontSize * 0.45,
                  ),
                ]
              : null,
        ),
      ),
    );
  }
}

/// 原生级半透明磨砂材质（Linux 自动降级防 Impeller SaveLayer 黑块 Bug）
class GlassSurface extends StatelessWidget {
  const GlassSurface({
    super.key,
    required this.child,
    this.borderRadius = const BorderRadius.all(Radius.circular(14)),
    this.padding,
    this.blur = 28,
    this.tint,
    this.borderColor,
    this.shadow,
  });

  final Widget child;
  final BorderRadius borderRadius;
  final EdgeInsetsGeometry? padding;
  final double blur;
  final Color? tint;
  final Color? borderColor;
  final List<BoxShadow>? shadow;

  @override
  Widget build(BuildContext context) {
    final dw = context.dw;
    final bg = tint ?? dw.glassTint;
    final border = borderColor ?? dw.hairline;

    final useRealBlur =
        !kIsWeb && defaultTargetPlatform != TargetPlatform.linux && blur > 0;

    final inner = Container(
      padding: padding,
      decoration: BoxDecoration(
        color: useRealBlur
            ? bg
            : bg.withValues(alpha: (bg.a * 1.15).clamp(0.82, 0.96)),
        borderRadius: borderRadius,
        border: Border.all(color: border, width: 0.5),
      ),
      child: child,
    );

    return Container(
      decoration: BoxDecoration(
        borderRadius: borderRadius,
        boxShadow: shadow,
      ),
      child: ClipRRect(
        borderRadius: borderRadius,
        child: useRealBlur
            ? BackdropFilter(
                filter: ImageFilter.blur(sigmaX: blur, sigmaY: blur),
                child: inner,
              )
            : inner,
      ),
    );
  }
}

/// Apple TV 风格单色极细规格徽标（保留供轻量场景复用）
class AppleSpecGlyph extends StatelessWidget {
  const AppleSpecGlyph({
    super.key,
    required this.text,
    this.gold = false,
    this.onDark = true,
  });

  final String text;
  final bool gold;
  final bool onDark;

  @override
  Widget build(BuildContext context) {
    final fg = gold
        ? (onDark ? DongwenColors.remuxGold : DongwenColors.remuxGoldLight)
        : (onDark
            ? Colors.white.withValues(alpha: 0.92)
            : DongwenColors.textLight);
    final border = gold
        ? fg.withValues(alpha: 0.8)
        : (onDark
            ? Colors.white.withValues(alpha: 0.42)
            : Colors.black.withValues(alpha: 0.25));
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: gold ? fg.withValues(alpha: 0.14) : null,
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: border, width: 0.85),
      ),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 10,
          fontWeight: FontWeight.w700,
          letterSpacing: 0.4,
          color: fg,
          height: 1.1,
        ),
      ),
    );
  }
}

/// 全新冬温播放器品牌图标（与冬温官网香槟金暖阳星芒 DNA 一脉相承，居中融入播放三角）
class DongwenLogoMark extends StatelessWidget {
  const DongwenLogoMark({super.key, this.size = 32});

  final double size;

  @override
  Widget build(BuildContext context) {
    final radius = BorderRadius.circular(size * 0.225);
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        borderRadius: radius,
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.35),
            blurRadius: size * 0.24,
            offset: Offset(0, size * 0.08),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: radius,
        child: Image.asset(
          'assets/dongwen_icon.png',
          width: size,
          height: size,
          fit: BoxFit.cover,
          filterQuality: FilterQuality.medium,
          errorBuilder: (_, __, ___) => CustomPaint(
            size: Size.square(size),
            painter: _DongwenPlayerMarkPainter(),
          ),
        ),
      ),
    );
  }
}

class _DongwenPlayerMarkPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final bgPaint = Paint()
      ..shader = const LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [Color(0xFF1C1B21), Color(0xFF0A0A0D)],
      ).createShader(rect);
    canvas.drawRect(rect, bgPaint);

    final goldShader = const LinearGradient(
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
      colors: [Color(0xFFF9E7B8), Color(0xFFD9AE64), Color(0xFFB38439)],
    ).createShader(rect);

    final center = Offset(size.width * 0.5, size.height * 0.5);
    final ringR = size.width * 0.32;

    // 香槟金圆环
    final ringPaint = Paint()
      ..shader = goldShader
      ..style = PaintingStyle.stroke
      ..strokeWidth = size.width * 0.032;
    canvas.drawCircle(center, ringR, ringPaint);

    // 右上角四角星芒
    final sx = center.dx + ringR * 0.72;
    final sy = center.dy - ringR * 0.68;
    final sr = size.width * 0.075;
    final starPath = Path()
      ..moveTo(sx, sy - sr)
      ..quadraticBezierTo(sx, sy, sx + sr, sy)
      ..quadraticBezierTo(sx, sy, sx, sy + sr)
      ..quadraticBezierTo(sx, sy, sx - sr, sy)
      ..quadraticBezierTo(sx, sy, sx, sy - sr)
      ..close();
    canvas.drawPath(starPath, Paint()..shader = goldShader);

    // 居中香槟金播放三角
    final px = center.dx + size.width * 0.015;
    final py = center.dy - size.height * 0.04;
    final pr = size.width * 0.12;
    final playPath = Path()
      ..moveTo(px - pr * 0.72, py - pr * 0.92)
      ..lineTo(px + pr * 0.95, py)
      ..lineTo(px - pr * 0.72, py + pr * 0.92)
      ..close();
    canvas.drawPath(playPath, Paint()..shader = goldShader);

    // 三道金色水面反光波纹
    final barPaint = Paint()
      ..shader = goldShader
      ..strokeCap = StrokeCap.round
      ..strokeWidth = size.width * 0.024;
    final widths = [0.34, 0.24, 0.14];
    for (int i = 0; i < 3; i++) {
      final y = center.dy + size.height * (0.14 + i * 0.052);
      final halfW = size.width * widths[i] * 0.5;
      canvas.drawLine(
        Offset(center.dx - halfW, y),
        Offset(center.dx + halfW, y),
        barPaint,
      );
    }
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

/// 极简静谧骨架屏（自动适配深浅双模式）
class CinemaShimmer extends StatefulWidget {
  const CinemaShimmer({
    super.key,
    this.borderRadius = BorderRadius.zero,
  });

  final BorderRadius borderRadius;

  @override
  State<CinemaShimmer> createState() => _CinemaShimmerState();
}

class _CinemaShimmerState extends State<CinemaShimmer>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl;

  @override
  void initState() {
    super.initState();
    _ctrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1400),
    )..repeat();
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final dw = context.dw;
    return AnimatedBuilder(
      animation: _ctrl,
      builder: (_, __) {
        final v = _ctrl.value * 2 - 1;
        return ClipRRect(
          borderRadius: widget.borderRadius,
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment(v - 0.8, -0.2),
                end: Alignment(v + 0.8, 0.2),
                colors: [
                  dw.shimmerBase,
                  dw.shimmerHighlight,
                  dw.shimmerBase,
                ],
                stops: const [0.0, 0.5, 1.0],
              ),
            ),
            child: const SizedBox.expand(),
          ),
        );
      },
    );
  }
}

class DongwenTheme {
  static TextTheme _buildTextTheme(TextTheme base, Color textColor) {
    return base.apply(
      fontFamily: 'Noto Sans CJK SC',
      fontFamilyFallback: DongwenColors.fontFallback,
      bodyColor: textColor,
      displayColor: textColor,
    );
  }

  static ThemeData dark() {
    const scheme = ColorScheme.dark(
      primary: DongwenColors.accent,
      onPrimary: Colors.white,
      secondary: Colors.white,
      onSecondary: Colors.black,
      surface: DongwenColors.bgGroupedDark,
      onSurface: DongwenColors.textDark,
      error: DongwenColors.danger,
      onError: Colors.white,
    );

    final base = ThemeData.dark(useMaterial3: true);
    return base.copyWith(
      brightness: Brightness.dark,
      colorScheme: scheme,
      scaffoldBackgroundColor: DongwenColors.bgDark,
      canvasColor: DongwenColors.bgDark,
      cardColor: DongwenColors.bgGroupedDark,
      dividerColor: DongwenColors.separator,
      cupertinoOverrideTheme: const CupertinoThemeData(
        brightness: Brightness.dark,
        primaryColor: DongwenColors.accent,
        scaffoldBackgroundColor: DongwenColors.bgDark,
        barBackgroundColor: Color(0xCC121214),
      ),
      textTheme: _buildTextTheme(base.textTheme, DongwenColors.textDark),
      primaryTextTheme:
          _buildTextTheme(base.primaryTextTheme, DongwenColors.textDark),
      appBarTheme: const AppBarTheme(
        backgroundColor: Colors.transparent,
        foregroundColor: Colors.white,
        elevation: 0,
        scrolledUnderElevation: 0,
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: DongwenColors.bgGroupedDark,
        hintStyle: const TextStyle(
          color: DongwenColors.textFaintDark,
          fontSize: 15,
        ),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide.none,
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide.none,
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(
            color: DongwenColors.accent.withValues(alpha: 0.6),
            width: 1.0,
          ),
        ),
        contentPadding:
            const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      ),
      elevatedButtonTheme: ElevatedButtonThemeData(
        style: ElevatedButton.styleFrom(
          backgroundColor: Colors.white,
          foregroundColor: Colors.black,
          textStyle: const TextStyle(
            fontFamily: 'Noto Sans CJK SC',
            fontFamilyFallback: DongwenColors.fontFallback,
            fontWeight: FontWeight.w600,
            fontSize: 15.5,
            letterSpacing: -0.1,
          ),
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 14),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
          elevation: 0,
        ),
      ),
      snackBarTheme: SnackBarThemeData(
        backgroundColor: DongwenColors.bgTertiaryDark,
        contentTextStyle: const TextStyle(
          color: Colors.white,
          fontFamily: 'Noto Sans CJK SC',
          fontFamilyFallback: DongwenColors.fontFallback,
        ),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
        ),
        behavior: SnackBarBehavior.floating,
      ),
      bottomSheetTheme: const BottomSheetThemeData(
        backgroundColor: Colors.transparent,
        surfaceTintColor: Colors.transparent,
      ),
    );
  }

  static ThemeData light() {
    const scheme = ColorScheme.light(
      primary: DongwenColors.accentLight,
      onPrimary: Colors.white,
      secondary: DongwenColors.textLight,
      onSecondary: Colors.white,
      surface: DongwenColors.bgCardLight,
      onSurface: DongwenColors.textLight,
      error: Color(0xFFFF3B30),
      onError: Colors.white,
    );

    final base = ThemeData.light(useMaterial3: true);
    return base.copyWith(
      brightness: Brightness.light,
      colorScheme: scheme,
      scaffoldBackgroundColor: DongwenColors.bgLight,
      canvasColor: DongwenColors.bgLight,
      cardColor: DongwenColors.bgCardLight,
      dividerColor: const Color(0x223C3C43),
      cupertinoOverrideTheme: const CupertinoThemeData(
        brightness: Brightness.light,
        primaryColor: DongwenColors.accentLight,
        scaffoldBackgroundColor: DongwenColors.bgLight,
        barBackgroundColor: Color(0xE8F8F8FA),
      ),
      textTheme: _buildTextTheme(base.textTheme, DongwenColors.textLight),
      primaryTextTheme:
          _buildTextTheme(base.primaryTextTheme, DongwenColors.textLight),
      appBarTheme: const AppBarTheme(
        backgroundColor: Colors.transparent,
        foregroundColor: DongwenColors.textLight,
        elevation: 0,
        scrolledUnderElevation: 0,
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: Colors.white,
        hintStyle: const TextStyle(
          color: DongwenColors.textFaintLight,
          fontSize: 15,
        ),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide.none,
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide.none,
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(
            color: DongwenColors.accentLight.withValues(alpha: 0.5),
            width: 1.0,
          ),
        ),
        contentPadding:
            const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      ),
      elevatedButtonTheme: ElevatedButtonThemeData(
        style: ElevatedButton.styleFrom(
          backgroundColor: DongwenColors.textLight,
          foregroundColor: Colors.white,
          textStyle: const TextStyle(
            fontFamily: 'Noto Sans CJK SC',
            fontFamilyFallback: DongwenColors.fontFallback,
            fontWeight: FontWeight.w600,
            fontSize: 15.5,
          ),
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 14),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
          elevation: 0,
        ),
      ),
      snackBarTheme: SnackBarThemeData(
        backgroundColor: const Color(0xFF1C1C1E),
        contentTextStyle: const TextStyle(
          color: Colors.white,
          fontFamily: 'Noto Sans CJK SC',
          fontFamilyFallback: DongwenColors.fontFallback,
        ),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
        ),
        behavior: SnackBarBehavior.floating,
      ),
      bottomSheetTheme: const BottomSheetThemeData(
        backgroundColor: Colors.transparent,
        surfaceTintColor: Colors.transparent,
      ),
    );
  }
}
