import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

/// Dongwen · 商业级纯黑影院视觉系统（Apple TV+ × Infuse × Forward 质感）
/// 纯粹黑曜石画布 + 清晰中文字体排印 + 极克制光影层级 + 液态磨砂浮岛
class DongwenColors {
  // True OLED Obsidian
  static const Color bgDark = Color(0xFF06070A);
  static const Color bgElevatedDark = Color(0xFF0E1016);
  static const Color bgCardDark = Color(0xFF13161F);
  static const Color bgInputDark = Color(0xFF171B26);
  static const Color bgGlassDark = Color(0xBD10131C);
  static const Color bgGlassHeavyDark = Color(0xE80C0F16);

  // Typography Hierarchy
  static const Color textDark = Color(0xFFF4F6FA);
  static const Color textSecondaryDark = Color(0xFFA7B0C0);
  static const Color textMutedDark = Color(0xFF6F7888);
  static const Color textFaintDark = Color(0xFF474F5E);

  // Refined Accents
  static const Color accent = Color(0xFF5AC8FA);
  static const Color accentSoft = Color(0xFFB3E5FF);
  static const Color accentDeep = Color(0xFF1E7BC4);
  static const Color accentInk = Color(0xFF040911);

  // Brushed Champagne Gold (strictly for REMUX & Ratings)
  static const Color remuxGold = Color(0xFFE2BE73);
  static const Color remuxGoldDeep = Color(0xFFA67C32);
  static const Color ratingAmber = Color(0xFFF3C259);

  // Semantic
  static const Color success = Color(0xFF34D399);
  static const Color warning = Color(0xFFFBBF24);
  static const Color danger = Color(0xFFFF6B81);

  // Ultra-subtle specular borders
  static const Color hairline = Color(0x14FFFFFF);
  static const Color hairlineStrong = Color(0x28FFFFFF);

  // Optional Light Theme
  static const Color bgLight = Color(0xFFF3F5F8);
  static const Color bgCardLight = Color(0xFFFFFFFF);
  static const Color textLight = Color(0xFF0D131E);
  static const Color textMutedLight = Color(0xFF5C677A);
  static const Color accentLight = Color(0xFF007AFF);

  static const LinearGradient accentGradient = LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: [Color(0xFF9EE6FF), Color(0xFF5AC8FA), Color(0xFF2882D6)],
  );

  static const LinearGradient remuxGradient = LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: [Color(0xFFF3D89A), Color(0xFFC5963E)],
  );

  static const List<String> fontFallback = [
    'PingFang SC',
    'Noto Sans CJK SC',
    'Noto Sans SC',
    'Microsoft YaHei UI',
    'Microsoft YaHei',
    'Hiragino Sans GB',
    'SF Pro Display',
    'Segoe UI',
    'sans-serif',
  ];
}

/// 液态磨砂玻璃容器（带极细顶部镜面高光）
class GlassSurface extends StatelessWidget {
  const GlassSurface({
    super.key,
    required this.child,
    this.borderRadius = const BorderRadius.all(Radius.circular(18)),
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
            : Colors.white.withValues(alpha: 0.86));
    final border = borderColor ??
        (isDark
            ? DongwenColors.hairlineStrong
            : Colors.black.withValues(alpha: 0.08));

    // Flutter 3.50 Linux Impeller OpenGLESSDF (llvmpipe/WSLg) has a SaveLayer
    // readback bug where BackdropFilter inside Stacks wipes sibling imagery
    // outside its bounds to black. Use crisp layered translucent glass on Linux.
    final useRealBlur =
        !kIsWeb && defaultTargetPlatform != TargetPlatform.linux && blur > 0;

    final inner = Container(
      padding: padding,
      decoration: BoxDecoration(
        color: useRealBlur
            ? bg
            : bg.withValues(alpha: (bg.a * 1.18).clamp(0.72, 0.94)),
        borderRadius: borderRadius,
        border: Border.all(color: border, width: 0.75),
        gradient: isDark
            ? LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [
                  Colors.white.withValues(alpha: 0.06),
                  Colors.transparent,
                ],
              )
            : null,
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

/// 极简建筑感冬温光圈标识（CustomPainter，取代普通 Material 图标）
class DongwenLogoMark extends StatelessWidget {
  const DongwenLogoMark({super.key, this.size = 34});

  final double size;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: size,
      height: size,
      child: CustomPaint(painter: _DongwenMarkPainter()),
    );
  }
}

class _DongwenMarkPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final rrect = RRect.fromRectAndRadius(
      rect,
      Radius.circular(size.width * 0.28),
    );

    // 暗金属底座
    final bgPaint = Paint()
      ..shader = const LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [Color(0xFF212B3E), Color(0xFF0D1119)],
      ).createShader(rect);
    canvas.drawRRect(rrect, bgPaint);

    // 极细镜面外描边
    final rimPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = size.width * 0.032
      ..shader = const LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [Color(0x99A5E6FF), Color(0x22FFFFFF), Color(0x555AC8FA)],
      ).createShader(rect);
    canvas.drawRRect(rrect.deflate(size.width * 0.02), rimPaint);

    // 柔和内部冰蓝光晕
    final glowPaint = Paint()
      ..shader = RadialGradient(
        center: const Alignment(-0.25, -0.3),
        radius: 0.9,
        colors: [
          DongwenColors.accent.withValues(alpha: 0.26),
          Colors.transparent,
        ],
      ).createShader(rect);
    canvas.drawRRect(rrect, glowPaint);

    // 极简影院光束三角形（圆角路径）
    final cx = size.width * 0.53;
    final cy = size.height * 0.50;
    final r = size.width * 0.23;
    final path = Path()
      ..moveTo(cx - r * 0.65, cy - r * 0.88)
      ..lineTo(cx + r * 0.95, cy)
      ..lineTo(cx - r * 0.65, cy + r * 0.88)
      ..close();

    final playPaint = Paint()
      ..shader = DongwenColors.accentGradient.createShader(rect)
      ..style = PaintingStyle.fill
      ..strokeJoin = StrokeJoin.round;
    canvas.drawPath(path, playPaint);
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

/// 商业级深色金属扫光骨架屏（加载海报/剧照时零灰块）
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
      duration: const Duration(milliseconds: 1450),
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
                begin: Alignment(v - 0.8, -0.3),
                end: Alignment(v + 0.8, 0.3),
                colors: const [
                  Color(0xFF10131B),
                  Color(0xFF1B202E),
                  Color(0xFF10131B),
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
    return base
        .apply(
          fontFamily: 'Noto Sans CJK SC',
          fontFamilyFallback: DongwenColors.fontFallback,
          bodyColor: textColor,
          displayColor: textColor,
        )
        .copyWith(
          headlineLarge: TextStyle(
            fontFamily: 'Noto Sans CJK SC',
            fontFamilyFallback: DongwenColors.fontFallback,
            fontSize: 32,
            fontWeight: FontWeight.w700,
            letterSpacing: -0.6,
            color: textColor,
          ),
          titleLarge: TextStyle(
            fontFamily: 'Noto Sans CJK SC',
            fontFamilyFallback: DongwenColors.fontFallback,
            fontSize: 20,
            fontWeight: FontWeight.w700,
            letterSpacing: -0.3,
            color: textColor,
          ),
        );
  }

  static ThemeData dark() {
    const scheme = ColorScheme.dark(
      primary: DongwenColors.accent,
      onPrimary: DongwenColors.accentInk,
      secondary: Colors.white,
      onSecondary: DongwenColors.bgDark,
      surface: DongwenColors.bgElevatedDark,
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
      cardColor: DongwenColors.bgCardDark,
      dividerColor: DongwenColors.hairline,
      textTheme: _buildTextTheme(base.textTheme, DongwenColors.textDark),
      primaryTextTheme:
          _buildTextTheme(base.primaryTextTheme, DongwenColors.textDark),
      appBarTheme: const AppBarTheme(
        backgroundColor: Colors.transparent,
        foregroundColor: DongwenColors.textDark,
        elevation: 0,
        scrolledUnderElevation: 0,
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: DongwenColors.bgInputDark,
        hintStyle: const TextStyle(
          color: DongwenColors.textFaintDark,
          fontSize: 14,
        ),
        labelStyle: const TextStyle(
          color: DongwenColors.textMutedDark,
          fontSize: 13.5,
        ),
        contentPadding:
            const EdgeInsets.symmetric(horizontal: 18, vertical: 16),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: const BorderSide(color: DongwenColors.hairline),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: const BorderSide(color: DongwenColors.hairline),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: const BorderSide(color: DongwenColors.accent, width: 1.3),
        ),
      ),
      elevatedButtonTheme: ElevatedButtonThemeData(
        style: ElevatedButton.styleFrom(
          backgroundColor: Colors.white,
          foregroundColor: DongwenColors.bgDark,
          textStyle: const TextStyle(
            fontFamily: 'Noto Sans CJK SC',
            fontFamilyFallback: DongwenColors.fontFallback,
            fontWeight: FontWeight.w700,
            fontSize: 14.5,
            letterSpacing: 0.2,
          ),
          padding: const EdgeInsets.symmetric(horizontal: 26, vertical: 15),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(999),
          ),
          elevation: 0,
        ),
      ),
      snackBarTheme: SnackBarThemeData(
        backgroundColor: DongwenColors.bgCardDark,
        contentTextStyle: const TextStyle(
          color: DongwenColors.textDark,
          fontFamily: 'Noto Sans CJK SC',
          fontFamilyFallback: DongwenColors.fontFallback,
        ),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: const BorderSide(color: DongwenColors.hairlineStrong),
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
      error: Color(0xFFDC2626),
      onError: Colors.white,
    );

    final base = ThemeData.light(useMaterial3: true);
    return base.copyWith(
      brightness: Brightness.light,
      colorScheme: scheme,
      scaffoldBackgroundColor: DongwenColors.bgLight,
      cardColor: DongwenColors.bgCardLight,
      dividerColor: const Color(0x140D131E),
      textTheme: _buildTextTheme(base.textTheme, DongwenColors.textLight),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: Colors.white,
        contentPadding:
            const EdgeInsets.symmetric(horizontal: 18, vertical: 16),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: const BorderSide(color: Color(0x1A0D131E)),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: const BorderSide(color: Color(0x1A0D131E)),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide:
              const BorderSide(color: DongwenColors.accentLight, width: 1.3),
        ),
      ),
      elevatedButtonTheme: ElevatedButtonThemeData(
        style: ElevatedButton.styleFrom(
          backgroundColor: DongwenColors.textLight,
          foregroundColor: Colors.white,
          textStyle: const TextStyle(
            fontFamily: 'Noto Sans CJK SC',
            fontFamilyFallback: DongwenColors.fontFallback,
            fontWeight: FontWeight.w700,
            fontSize: 14.5,
          ),
          padding: const EdgeInsets.symmetric(horizontal: 26, vertical: 15),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(999),
          ),
          elevation: 0,
        ),
      ),
    );
  }
}
