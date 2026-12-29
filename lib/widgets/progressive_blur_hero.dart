import 'dart:ui';

import 'package:flutter/material.dart';

/// Apple TV+ 风格渐进式羽化模糊主视觉容器：
/// - 上半区（[startFraction] 之前）保持 100% 原始高清锐度，完整呈现人物面部与主体细节
/// - 中下半区（[startFraction] → [fullBlurFraction]）平滑叠加渐进式高斯虚化，
///   既营造自然柔美的雾化过渡，又能将部分海报下半区自带印刷字柔和融化为氛围色底，
///   让前景 ClearLogo、评分与操作按钮干净悬浮无重影
class ProgressiveBlurHeroArtwork extends StatelessWidget {
  const ProgressiveBlurHeroArtwork({
    super.key,
    required this.artwork,
    this.blurSigma = 24.0,
    this.startFraction = 0.40,
    this.fullBlurFraction = 0.72,
    this.enableBlur = true,
  });

  final Widget artwork;
  final double blurSigma;
  final double startFraction;
  final double fullBlurFraction;
  final bool enableBlur;

  @override
  Widget build(BuildContext context) {
    if (!enableBlur || blurSigma <= 0.1) {
      return artwork;
    }
    final start = startFraction.clamp(0.05, 0.85);
    final end = fullBlurFraction.clamp(start + 0.08, 1.0);
    final mid = start + (end - start) * 0.52;

    return RepaintBoundary(
      child: Stack(
        fit: StackFit.expand,
        children: [
          artwork,
          Positioned.fill(
            child: IgnorePointer(
              child: ShaderMask(
                key: const ValueKey('hero_progressive_blur_mask'),
                blendMode: BlendMode.dstIn,
                shaderCallback: (rect) => LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: const [
                    Colors.transparent,
                    Color(0x00FFFFFF),
                    Color(0xBAFFFFFF),
                    Colors.white,
                  ],
                  stops: [0.0, start, mid, end],
                ).createShader(rect),
                child: ImageFiltered(
                  imageFilter: ImageFilter.blur(
                    sigmaX: blurSigma,
                    sigmaY: blurSigma,
                    tileMode: TileMode.clamp,
                  ),
                  child: artwork,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
