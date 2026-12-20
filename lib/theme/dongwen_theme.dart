import 'dart:ui';

import 'package:flutter/cupertino.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

/// Dongwen · Apple TV / Infuse 8 极简原生视觉令牌
/// 严格遵循 Apple OLED Dark Mode 灰阶体系（#000000 / #1C1C1E / #2C2C2E），
/// 彻底告别网页感边框、厚重卡片与廉价高饱和色。
class DongwenColors {
  // Apple System OLED Dark Palette
  static const Color bgDark = Color(0xFF000000);
  static const Color bgElevatedDark = Color(0xFF141416);
  static const Color bgGroupedDark = Color(0xFF1C1C1E);
  static const Color bgCardDark = Color(0xFF1C1C1E);
  static const Color bgTertiaryDark = Color(0xFF2C2C2E);
  static const Color bgInputDark = Color(0xFF1C1C1E);
  static const Color bgGlassDark = Color(0xCC161618);
  static const Color bgGlassHeavyDark = Color(0xEA121214);

  // Apple System Label Hierarchy
  static const Color textDark = Color(0xFFFFFFFF);
  static const Color textSecondaryDark = Color(0xB8EBEBF5); // ~72%
  static const Color textMutedDark = Color(0x99EBEBF5); // 60%
  static const Color textFaintDark = Color(0x52EBEBF5); // 32%

  // Apple System Accents
  static const Color accent = Color(0xFF0A84FF); // Apple iOS/macOS System Blue
  static const Color accentSoft = Color(0xFF64D2FF); // Apple System Cyan
  static const Color accentDeep = Color(0xFF0066CC);
  static const Color accentInk = Color(0xFFFFFFFF);

  // Brushed Champagne Gold (REMUX & Ratings only)
  static const Color remuxGold = Color(0xFFE5C07B);
  static const Color remuxGoldDeep = Color(0xFFB5893D);
  static const Color ratingAmber = Color(0xFFFFD60A);

  // Apple Semantic Colors
  static const Color success = Color(0xFF30D158);
  static const Color warning = Color(0xFFFF9F0A);
  static const Color danger = Color(0xFFFF453A);

  // Hairline Separators (0.5px feel)
  static const Color hairline = Color(0x1FFFFFFF);
  static const Color hairlineStrong = Color(0x33FFFFFF);
  static const Color separator = Color(0x28545458);

  // Apple Light Mode (Optional)
  static const Color bgLight = Color(0xFFF2F2F7);
  static const Color bgCardLight = Color(0xFFFFFFFF);
  static const Color textLight = Color(0xFF000000);
  static const Color textMutedLight = Color(0x993C3C43);
  static const Color accentLight = Color(0xFF007AFF);

  static const LinearGradient accentGradient = LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: [Color(0xFF64D2FF), Color(0xFF0A84FF)],
  );

  static const LinearGradient remuxGradient = LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: [Color(0xFFF2D694), Color(0xFFC79B44)],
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

/// 原生级半透明磨砂材质（在 Linux 软件 OpenGLES 下自动降级为通透分层暗玻璃，避免 Impeller SaveLayer 黑块 Bug）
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
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final bg = tint ??
        (isDark
            ? DongwenColors.bgGlassDark
            : Colors.white.withValues(alpha: 0.84));
    final border = borderColor ??
        (isDark
            ? DongwenColors.hairline
            : Colors.black.withValues(alpha: 0.08));

    final useRealBlur =
        !kIsWeb && defaultTargetPlatform != TargetPlatform.linux && blur > 0;

    final inner = Container(
      padding: padding,
      decoration: BoxDecoration(
        color: useRealBlur
            ? bg
            : bg.withValues(alpha: (bg.a * 1.15).clamp(0.76, 0.95)),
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

/// Apple TV 风格单色极细规格徽标（4K / DV / HDR / Atmos / HEVC）
class AppleSpecGlyph extends StatelessWidget {
  const AppleSpecGlyph({
    super.key,
    required this.text,
    this.gold = false,
  });

  final String text;
  final bool gold;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: gold ? DongwenColors.remuxGold.withValues(alpha: 0.16) : null,
        borderRadius: BorderRadius.circular(4),
        border: Border.all(
          color: gold
              ? DongwenColors.remuxGold.withValues(alpha: 0.85)
              : Colors.white.withValues(alpha: 0.42),
          width: 0.85,
        ),
      ),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 10,
          fontWeight: FontWeight.w700,
          letterSpacing: 0.4,
          color: gold ? DongwenColors.remuxGold : Colors.white.withValues(alpha: 0.92),
          height: 1.1,
        ),
      ),
    );
  }
}

/// 极简 Squircle 品牌标（对齐 iOS App Icon 几何比例）
class DongwenLogoMark extends StatelessWidget {
  const DongwenLogoMark({super.key, this.size = 32});

  final double size;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: size,
      height: size,
      child: CustomPaint(painter: _DongwenSquirclePainter()),
    );
  }
}

class _DongwenSquirclePainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final rrect = RRect.fromRectAndRadius(
      rect,
      Radius.circular(size.width * 0.24),
    );

    final bgPaint = Paint()
      ..shader = const LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [Color(0xFF282A30), Color(0xFF141519)],
      ).createShader(rect);
    canvas.drawRRect(rrect, bgPaint);

    final rimPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = size.width * 0.028
      ..color = Colors.white.withValues(alpha: 0.18);
    canvas.drawRRect(rrect.deflate(size.width * 0.015), rimPaint);

    final cx = size.width * 0.53;
    final cy = size.height * 0.50;
    final r = size.width * 0.22;
    final path = Path()
      ..moveTo(cx - r * 0.62, cy - r * 0.86)
      ..lineTo(cx + r * 0.92, cy)
      ..lineTo(cx - r * 0.62, cy + r * 0.86)
      ..close();

    final playPaint = Paint()
      ..color = Colors.white
      ..style = PaintingStyle.fill;
    canvas.drawPath(path, playPaint);
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

/// 极简静谧骨架屏（深灰微光扫过）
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
                colors: const [
                  Color(0xFF141416),
                  Color(0xFF222226),
                  Color(0xFF141416),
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
      // 彻底去除网页感粗框 OutlineInputBorder，采用 Apple 原生无边框输入样式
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
      secondary: Colors.black,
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
      cardColor: DongwenColors.bgCardLight,
      dividerColor: const Color(0x1F3C3C43),
      cupertinoOverrideTheme: const CupertinoThemeData(
        brightness: Brightness.light,
        primaryColor: DongwenColors.accentLight,
        scaffoldBackgroundColor: DongwenColors.bgLight,
      ),
      textTheme: _buildTextTheme(base.textTheme, DongwenColors.textLight),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: Colors.white,
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide.none,
        ),
        contentPadding:
            const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      ),
      elevatedButtonTheme: ElevatedButtonThemeData(
        style: ElevatedButton.styleFrom(
          backgroundColor: Colors.black,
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
    );
  }
}
