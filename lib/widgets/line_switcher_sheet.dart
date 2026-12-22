import 'dart:math' as math;

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import 'package:flutter/services.dart';

import '../models/server_profile.dart';
import '../providers/app_state.dart';
import '../theme/dongwen_theme.dart';
import 'cinema_motion.dart';

/// 线路切换入口：支持默认胶囊态与极简隐蔽磨砂圆钮态（不遮挡首屏海报）
class LinePillButton extends StatelessWidget {
  const LinePillButton({
    super.key,
    required this.appState,
    this.onSwitched,
    this.compact = false,
  });

  final AppState appState;
  final VoidCallback? onSwitched;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: appState,
      builder: (context, _) {
        final profile = appState.activeProfile;
        if (profile == null) return const SizedBox.shrink();

        final isDongwen = profile.type == ServerType.dongwen;
        final activeLine = profile.dongwen?.activeLine;
        final latency = activeLine != null
            ? appState.lineLatencies[activeLine.key]
            : null;

        final label = isDongwen
            ? (activeLine?.name ?? '冬温线路')
            : '${profile.type.label} · ${profile.name}';

        Color dotColor = DongwenColors.accent;
        String? msText;
        if (latency != null) {
          if (latency < 0) {
            dotColor = DongwenColors.danger;
            msText = '超时';
          } else if (latency <= 260) {
            dotColor = DongwenColors.success;
            msText = '${latency}ms';
          } else if (latency <= 550) {
            dotColor = DongwenColors.accentSoft;
            msText = '${latency}ms';
          } else {
            dotColor = DongwenColors.warning;
            msText = '${latency}ms';
          }
        }

        if (compact) {
          return Tooltip(
            message: '$label${msText != null ? " ($msText)" : ""}',
            child: CinemaPressScale(
              pressedScale: 0.9,
              onTap: () => showLineSwitcherSheet(
                context,
                appState: appState,
                onSwitched: onSwitched,
              ),
              child: GlassSurface(
                borderRadius: BorderRadius.circular(999),
                blur: 18,
                tint: const Color(0x6E0E1528),
                borderColor: Colors.white.withValues(alpha: 0.18),
                padding: const EdgeInsets.all(7.5),
                child: Stack(
                  clipBehavior: Clip.none,
                  children: [
                    const Icon(
                      CupertinoIcons.antenna_radiowaves_left_right,
                      size: 16,
                      color: Colors.white,
                    ),
                    Positioned(
                      right: -2,
                      top: -2,
                      child: Container(
                        width: 7,
                        height: 7,
                        decoration: BoxDecoration(
                          color: dotColor,
                          shape: BoxShape.circle,
                          border: Border.all(
                            color: const Color(0xFF0A0F1E),
                            width: 1.2,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
        }

        return CinemaPressScale(
          pressedScale: 0.94,
          onTap: () => showLineSwitcherSheet(
            context,
            appState: appState,
            onSwitched: onSwitched,
          ),
          child: GlassSurface(
            borderRadius: BorderRadius.circular(999),
            blur: 20,
            tint: const Color(0xCC18181B),
            borderColor: Colors.white.withValues(alpha: 0.16),
            padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 7),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 7,
                  height: 7,
                  decoration: BoxDecoration(
                    color: dotColor,
                    shape: BoxShape.circle,
                  ),
                ),
                const SizedBox(width: 7),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 155),
                  child: Text(
                    label,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      color: Colors.white,
                    ),
                  ),
                ),
                if (msText != null) ...[
                  const SizedBox(width: 6),
                  Text(
                    msText,
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                      color: dotColor,
                    ),
                  ),
                ],
                const SizedBox(width: 4),
                const Icon(
                  CupertinoIcons.chevron_down,
                  size: 12,
                  color: DongwenColors.textMutedDark,
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

Future<void> showLineSwitcherSheet(
  BuildContext context, {
  required AppState appState,
  VoidCallback? onSwitched,
}) async {
  if (appState.activeProfile?.type == ServerType.dongwen) {
    appState.pingAllDongwenLines();
  }

  // 以被点击的入口为锚点：上半屏（手机右上角）向下弹出，下半屏（宽屏/电视左下角侧边栏）向上弹出
  Rect? anchor;
  final box = context.findRenderObject();
  if (box is RenderBox && box.hasSize && box.attached) {
    anchor = box.localToGlobal(Offset.zero) & box.size;
  }

  await Navigator.of(context, rootNavigator: true).push<void>(
    _LineMenuRoute(
      appState: appState,
      onSwitched: onSwitched,
      anchor: anchor,
      barrierLabel: '关闭线路菜单',
    ),
  );
}

/// 打开 280ms、关闭 200ms 的轻量菜单路由
class _LineMenuRoute extends RawDialogRoute<void> {
  _LineMenuRoute({
    required AppState appState,
    required String barrierLabel,
    VoidCallback? onSwitched,
    Rect? anchor,
  }) : super(
         pageBuilder: (ctx, anim, secondary) => _LineAnchorMenu(
           appState: appState,
           onSwitched: onSwitched,
           anchor: anchor,
           animation: anim,
         ),
         barrierDismissible: true,
         barrierLabel: barrierLabel,
         barrierColor: Colors.black.withValues(alpha: 0.16),
         transitionDuration: const Duration(milliseconds: 280),
       );

  @override
  Duration get reverseTransitionDuration => const Duration(milliseconds: 200);
}

/// 根据锚点与菜单实际尺寸计算弹出位置与缩放原点
class _AnchorMenuLayout extends SingleChildLayoutDelegate {
  _AnchorMenuLayout({
    required this.anchor,
    required this.padding,
    required this.openUp,
  });

  final Rect? anchor;
  final EdgeInsets padding;
  final bool openUp;

  static const double _gap = 8;
  static const double _margin = 8;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) {
    return BoxConstraints.loose(constraints.biggest).deflate(
      EdgeInsets.fromLTRB(
        padding.left + _margin,
        padding.top + _margin,
        padding.right + _margin,
        padding.bottom + _margin,
      ),
    );
  }

  @override
  Offset getPositionForChild(Size size, Size childSize) {
    final minX = padding.left + _margin;
    final maxX = size.width - padding.right - _margin - childSize.width;
    final minY = padding.top + _margin;
    final maxY = size.height - padding.bottom - _margin - childSize.height;

    double x;
    double y;
    final a = anchor;
    if (a == null) {
      x = maxX;
      y = padding.top + 52;
    } else if (openUp) {
      // 按钮正上方，左缘对齐按钮左缘
      x = a.left;
      y = a.top - _gap - childSize.height;
    } else {
      // 按钮正下方，右缘对齐按钮右缘
      x = a.right - childSize.width;
      y = a.bottom + _gap;
    }
    x = x.clamp(minX, math.max(minX, maxX)).toDouble();
    y = y.clamp(minY, math.max(minY, maxY)).toDouble();
    return Offset(x, y);
  }

  @override
  bool shouldRelayout(covariant _AnchorMenuLayout oldDelegate) {
    return anchor != oldDelegate.anchor ||
        padding != oldDelegate.padding ||
        openUp != oldDelegate.openUp;
  }
}

class _LineAnchorMenu extends StatefulWidget {
  const _LineAnchorMenu({
    required this.appState,
    required this.animation,
    this.onSwitched,
    this.anchor,
  });

  final AppState appState;
  final Animation<double> animation;
  final VoidCallback? onSwitched;
  final Rect? anchor;

  @override
  State<_LineAnchorMenu> createState() => _LineAnchorMenuState();
}

class _LineAnchorMenuState extends State<_LineAnchorMenu> {
  static const double _menuWidth = 192;
  static const double _rowHeight = 38;
  static const double _profileRowHeight = 34;
  static const double _inset = 6;
  static const double _swipeStep = 30;

  String? _switchingKey;
  String? _error;
  int? _highlight;
  int? _hover;
  double _dragAccum = 0;
  bool _dragMoved = false;

  List<DongwenLine> get _lines {
    final p = widget.appState.activeProfile;
    if (p?.type != ServerType.dongwen) return const <DongwenLine>[];
    return p?.dongwen?.lines ?? const <DongwenLine>[];
  }

  int _activeIndex(List<DongwenLine> lines) {
    final key = widget.appState.activeProfile?.dongwen?.activeLineKey;
    final i = lines.indexWhere((l) => l.key == key);
    return i < 0 ? 0 : i;
  }

  Future<void> _switchLine(DongwenLine line, {bool close = true}) async {
    if (_switchingKey != null) return;
    final activeKey = widget.appState.activeProfile?.dongwen?.activeLineKey;
    if (line.key == activeKey) {
      if (close && mounted) Navigator.of(context).pop();
      return;
    }
    setState(() {
      _switchingKey = line.key;
      _error = null;
    });
    try {
      await widget.appState.switchDongwenLine(line);
      widget.onSwitched?.call();
      if (mounted && close) Navigator.of(context).pop();
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = e.toString().replaceFirst('Exception: ', '');
          _switchingKey = null;
        });
      }
    } finally {
      if (mounted && _switchingKey != null) {
        setState(() => _switchingKey = null);
      }
    }
  }

  void _onDragStart(DragStartDetails _) {
    _dragAccum = 0;
    _dragMoved = false;
    _highlight ??= _activeIndex(_lines);
  }

  void _onDragUpdate(DragUpdateDetails d) {
    final lines = _lines;
    if (lines.length < 2 || _switchingKey != null) return;
    _dragAccum += d.delta.dy;
    var h = _highlight ?? _activeIndex(lines);
    var changed = false;
    // 手指上滑看下一条，下滑看上一条，像拨轮一样逐格吸附
    while (_dragAccum <= -_swipeStep && h < lines.length - 1) {
      h++;
      _dragAccum += _swipeStep;
      changed = true;
    }
    while (_dragAccum >= _swipeStep && h > 0) {
      h--;
      _dragAccum -= _swipeStep;
      changed = true;
    }
    if (h == 0 && _dragAccum > 0) _dragAccum = 0;
    if (h == lines.length - 1 && _dragAccum < 0) _dragAccum = 0;
    if (changed) {
      HapticFeedback.selectionClick();
      setState(() {
        _highlight = h;
        _dragMoved = true;
      });
    }
  }

  Future<void> _onDragEnd(DragEndDetails _) async {
    final lines = _lines;
    final h = _highlight;
    _dragAccum = 0;
    if (!_dragMoved || h == null || lines.isEmpty) {
      if (mounted) setState(() => _highlight = null);
      return;
    }
    _dragMoved = false;
    await _switchLine(lines[h.clamp(0, lines.length - 1)]);
    if (mounted) setState(() => _highlight = null);
  }

  void _onDragCancel() {
    _dragAccum = 0;
    _dragMoved = false;
    if (mounted) setState(() => _highlight = null);
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: Listenable.merge([widget.appState, widget.animation]),
      builder: (context, _) {
        final dw = context.dw;
        final size = MediaQuery.sizeOf(context);
        final pad = MediaQuery.paddingOf(context);
        final profile = widget.appState.activeProfile;
        final lines = _lines;
        final activeKey = profile?.dongwen?.activeLineKey;
        final profiles = widget.appState.profiles;

        final anchor = widget.anchor;
        final openUp = anchor != null && anchor.center.dy > size.height / 2;

        final t = widget.animation.value.clamp(0.0, 1.0);
        final closing = widget.animation.status == AnimationStatus.reverse;
        final curved = closing
            ? Curves.easeInCubic.transform(t)
            : Curves.easeOutCubic.transform(t);
        final scale = 0.86 + 0.14 * curved;
        final glide = (openUp ? 6.0 : -6.0) * (1 - curved);
        final origin = openUp ? Alignment.bottomLeft : Alignment.topRight;

        // 滑动高亮胶囊所在行：拖动 > 悬停 > 当前线路
        int? pillIndex;
        if (lines.isNotEmpty) {
          if (_highlight != null && (_dragMoved || _switchingKey != null)) {
            pillIndex = _highlight;
          } else if (_hover != null) {
            pillIndex = _hover;
          } else {
            pillIndex = _activeIndex(lines);
          }
          pillIndex = (pillIndex ?? 0).clamp(0, lines.length - 1).toInt();
        }

        final showProfiles = profiles.length > 1 || lines.isEmpty;

        final menu = SizedBox(
          width: _menuWidth,
          child: GlassSurface(
            borderRadius: BorderRadius.circular(14),
            blur: 28,
            tint: const Color(0xD2141720),
            borderColor: Colors.white.withValues(alpha: 0.14),
            shadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.42),
                blurRadius: 24,
                offset: const Offset(0, 10),
              ),
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.18),
                blurRadius: 4,
                offset: const Offset(0, 1),
              ),
            ],
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (lines.isNotEmpty)
                  GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onVerticalDragStart: _onDragStart,
                    onVerticalDragUpdate: _onDragUpdate,
                    onVerticalDragEnd: _onDragEnd,
                    onVerticalDragCancel: _onDragCancel,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: _inset),
                      child: Stack(
                        children: [
                          if (pillIndex != null)
                            AnimatedPositioned(
                              duration: const Duration(milliseconds: 160),
                              curve: Curves.easeOutCubic,
                              top: pillIndex * _rowHeight,
                              left: _inset,
                              right: _inset,
                              height: _rowHeight,
                              child: IgnorePointer(
                                child: DecoratedBox(
                                  decoration: BoxDecoration(
                                    color: Colors.white.withValues(alpha: 0.09),
                                    borderRadius: BorderRadius.circular(9),
                                    border: Border.all(
                                      color: Colors.white.withValues(
                                        alpha: 0.07,
                                      ),
                                      width: 0.5,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              for (int i = 0; i < lines.length; i++)
                                _buildLineRow(
                                  dw,
                                  lines[i],
                                  index: i,
                                  selected: activeKey == lines[i].key,
                                  focused: pillIndex == i,
                                ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                if (showProfiles && profiles.isNotEmpty) ...[
                  if (lines.isNotEmpty)
                    Divider(
                      height: 0.5,
                      thickness: 0.5,
                      indent: 12,
                      endIndent: 12,
                      color: Colors.white.withValues(alpha: 0.10),
                    ),
                  Padding(
                    padding: EdgeInsets.only(
                      top: lines.isEmpty ? _inset : 4,
                      bottom: _inset,
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        for (final p in profiles)
                          _buildProfileRow(dw, p, p.id == profile?.id),
                      ],
                    ),
                  ),
                ],
                if (_error != null)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
                    child: Text(
                      _error!,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: DongwenColors.danger,
                        fontSize: 11,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        );

        return Material(
          type: MaterialType.transparency,
          child: CustomSingleChildLayout(
            delegate: _AnchorMenuLayout(
              anchor: anchor,
              padding: pad,
              openUp: openUp,
            ),
            child: Opacity(
              opacity: curved,
              child: Transform.translate(
                offset: Offset(0, glide),
                child: Transform.scale(
                  scale: scale,
                  alignment: origin,
                  child: menu,
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  Color _latencyColor(DongwenPalette dw, int? ms) {
    if (ms == null) return dw.textMuted;
    if (ms < 0) return DongwenColors.danger;
    if (ms <= 260) return DongwenColors.success;
    if (ms <= 550) {
      return dw.isDark ? DongwenColors.accentSoft : dw.accent;
    }
    return DongwenColors.warning;
  }

  Widget _buildLineRow(
    DongwenPalette dw,
    DongwenLine line, {
    required int index,
    required bool selected,
    required bool focused,
  }) {
    final ms = widget.appState.lineLatencies[line.key];
    final switching = _switchingKey == line.key;
    final dotColor = _latencyColor(dw, ms);

    String latencyText = '—';
    if (ms != null) {
      latencyText = ms < 0 ? '超时' : '${ms}ms';
    }

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) {
        if (_hover != index) setState(() => _hover = index);
      },
      onExit: (_) {
        if (_hover == index) setState(() => _hover = null);
      },
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: switching ? null : () => _switchLine(line),
        child: SizedBox(
          height: _rowHeight,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: _inset + 10),
            child: Row(
              children: [
                Container(
                  width: 6,
                  height: 6,
                  decoration: BoxDecoration(
                    color: ms == null
                        ? dotColor.withValues(alpha: 0.45)
                        : dotColor,
                    shape: BoxShape.circle,
                    boxShadow: ms == null
                        ? null
                        : [
                            BoxShadow(
                              color: dotColor.withValues(alpha: 0.55),
                              blurRadius: 5,
                            ),
                          ],
                  ),
                ),
                const SizedBox(width: 9),
                Expanded(
                  child: AnimatedDefaultTextStyle(
                    duration: const Duration(milliseconds: 160),
                    curve: Curves.easeOutCubic,
                    style: TextStyle(
                      fontSize: 13,
                      height: 1.1,
                      letterSpacing: -0.1,
                      fontWeight: selected || focused
                          ? FontWeight.w600
                          : FontWeight.w500,
                      color: selected || focused
                          ? Colors.white
                          : Colors.white.withValues(alpha: 0.78),
                    ),
                    child: Text(
                      line.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                if (switching)
                  const SizedBox(
                    width: 12,
                    height: 12,
                    child: CircularProgressIndicator(
                      strokeWidth: 1.4,
                      color: Colors.white70,
                    ),
                  )
                else
                  Text(
                    latencyText,
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w500,
                      letterSpacing: -0.1,
                      fontFeatures: const [FontFeature.tabularFigures()],
                      color: dotColor.withValues(alpha: ms == null ? 0.6 : 0.9),
                    ),
                  ),
                const SizedBox(width: 6),
                SizedBox(
                  width: 12,
                  child: AnimatedOpacity(
                    duration: const Duration(milliseconds: 160),
                    opacity: selected ? 1 : 0,
                    child: Icon(
                      CupertinoIcons.checkmark_alt,
                      color: dw.accent,
                      size: 13,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildProfileRow(DongwenPalette dw, ServerProfile p, bool selected) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () async {
        await widget.appState.selectProfile(p.id);
        widget.onSwitched?.call();
        if (mounted) Navigator.of(context).pop();
      },
      child: SizedBox(
        height: _profileRowHeight,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: _inset + 10),
          child: Row(
            children: [
              Icon(
                p.type == ServerType.dongwen
                    ? CupertinoIcons.play_rectangle_fill
                    : CupertinoIcons.globe,
                color: selected ? dw.accent : dw.textMuted,
                size: 13,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  p.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                    color: selected
                        ? Colors.white
                        : Colors.white.withValues(alpha: 0.78),
                  ),
                ),
              ),
              if (selected)
                Icon(CupertinoIcons.checkmark_alt, color: dw.accent, size: 13),
            ],
          ),
        ),
      ),
    );
  }
}
