import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import '../models/server_profile.dart';
import '../providers/app_state.dart';
import '../theme/dongwen_theme.dart';

/// 线路胶囊按钮：一眼看到当前线路与延迟，点击弹出 iOS 原生分组切线面板
class LinePillButton extends StatelessWidget {
  const LinePillButton({
    super.key,
    required this.appState,
    this.onSwitched,
  });

  final AppState appState;
  final VoidCallback? onSwitched;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: appState,
      builder: (context, _) {
        final profile = appState.activeProfile;
        if (profile == null) return const SizedBox.shrink();

        final isDongwen = profile.type == ServerType.dongwen;
        final activeLine = profile.dongwen?.activeLine;
        final latency =
            activeLine != null ? appState.lineLatencies[activeLine.key] : null;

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

        return Material(
          color: Colors.transparent,
          child: InkWell(
            borderRadius: BorderRadius.circular(999),
            onTap: () => showLineSwitcherSheet(
              context,
              appState: appState,
              onSwitched: onSwitched,
            ),
            child: GlassSurface(
              borderRadius: BorderRadius.circular(999),
              blur: 20,
              tint: const Color(0xCC1C1C1E),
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
  await showModalBottomSheet<void>(
    context: context,
    backgroundColor: Colors.transparent,
    isScrollControlled: true,
    builder: (ctx) => _LineSwitcherSheet(
      appState: appState,
      onSwitched: onSwitched,
    ),
  );
}

class _LineSwitcherSheet extends StatefulWidget {
  const _LineSwitcherSheet({
    required this.appState,
    this.onSwitched,
  });

  final AppState appState;
  final VoidCallback? onSwitched;

  @override
  State<_LineSwitcherSheet> createState() => _LineSwitcherSheetState();
}

class _LineSwitcherSheetState extends State<_LineSwitcherSheet> {
  String? _switchingKey;
  String? _error;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: widget.appState,
      builder: (context, _) {
        final profile = widget.appState.activeProfile;
        final lines = profile?.dongwen?.lines ?? const <DongwenLine>[];
        final activeKey = profile?.dongwen?.activeLineKey;
        final profiles = widget.appState.profiles;

        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 0, 14, 14),
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 480),
                child: Container(
                  decoration: BoxDecoration(
                    color: const Color(0xFF141416),
                    borderRadius: BorderRadius.circular(22),
                    border: Border.all(
                      color: Colors.white.withValues(alpha: 0.12),
                      width: 0.5,
                    ),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withValues(alpha: 0.7),
                        blurRadius: 36,
                        offset: const Offset(0, 12),
                      ),
                    ],
                  ),
                  padding: const EdgeInsets.fromLTRB(18, 12, 18, 18),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Center(
                        child: Container(
                          width: 36,
                          height: 4,
                          decoration: BoxDecoration(
                            color: Colors.white.withValues(alpha: 0.24),
                            borderRadius: BorderRadius.circular(99),
                          ),
                        ),
                      ),
                      const SizedBox(height: 16),
                      if (profile?.type == ServerType.dongwen &&
                          lines.isNotEmpty) ...[
                        Row(
                          children: [
                            const Text(
                              '冬温播放线路',
                              style: TextStyle(
                                fontSize: 17,
                                fontWeight: FontWeight.w700,
                                letterSpacing: -0.2,
                                color: Colors.white,
                              ),
                            ),
                            const Spacer(),
                            CupertinoButton(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 4,
                              ),
                              minimumSize: Size.zero,
                              onPressed: widget.appState.pingingLines
                                  ? null
                                  : () =>
                                      widget.appState.pingAllDongwenLines(),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  if (widget.appState.pingingLines)
                                    const CupertinoActivityIndicator(radius: 7)
                                  else
                                    const Icon(
                                      CupertinoIcons.gauge,
                                      size: 15,
                                      color: DongwenColors.accent,
                                    ),
                                  const SizedBox(width: 5),
                                  const Text(
                                    '测速',
                                    style: TextStyle(
                                      fontSize: 14,
                                      fontWeight: FontWeight.w500,
                                      color: DongwenColors.accent,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 12),
                        // iOS 分组列表容器
                        Container(
                          decoration: BoxDecoration(
                            color: DongwenColors.bgGroupedDark,
                            borderRadius: BorderRadius.circular(14),
                          ),
                          child: Column(
                            children: [
                              for (int i = 0; i < lines.length; i++) ...[
                                _buildLineRow(
                                  lines[i],
                                  activeKey == lines[i].key,
                                  isFirst: i == 0,
                                  isLast: i == lines.length - 1,
                                ),
                                if (i < lines.length - 1)
                                  const Divider(
                                    height: 0.5,
                                    thickness: 0.5,
                                    indent: 16,
                                    color: DongwenColors.separator,
                                  ),
                              ],
                            ],
                          ),
                        ),
                      ],
                      if (profiles.length > 1) ...[
                        const SizedBox(height: 18),
                        const Padding(
                          padding: EdgeInsets.only(left: 4, bottom: 8),
                          child: Text(
                            '媒体服务器',
                            style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w600,
                              color: DongwenColors.textMutedDark,
                            ),
                          ),
                        ),
                        Container(
                          decoration: BoxDecoration(
                            color: DongwenColors.bgGroupedDark,
                            borderRadius: BorderRadius.circular(14),
                          ),
                          child: Column(
                            children: [
                              for (int i = 0; i < profiles.length; i++) ...[
                                _buildProfileRow(
                                  profiles[i],
                                  profiles[i].id == profile?.id,
                                  isFirst: i == 0,
                                  isLast: i == profiles.length - 1,
                                ),
                                if (i < profiles.length - 1)
                                  const Divider(
                                    height: 0.5,
                                    thickness: 0.5,
                                    indent: 48,
                                    color: DongwenColors.separator,
                                  ),
                              ],
                            ],
                          ),
                        ),
                      ],
                      if (_error != null) ...[
                        const SizedBox(height: 12),
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 4),
                          child: Text(
                            _error!,
                            style: const TextStyle(
                              color: DongwenColors.danger,
                              fontSize: 12.5,
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildLineRow(
    DongwenLine line,
    bool selected, {
    required bool isFirst,
    required bool isLast,
  }) {
    final ms = widget.appState.lineLatencies[line.key];
    final isSwitching = _switchingKey == line.key;

    Color badgeColor = DongwenColors.textMutedDark;
    String badgeText = '待测速';
    if (ms != null) {
      if (ms < 0) {
        badgeColor = DongwenColors.danger;
        badgeText = '不可达';
      } else if (ms <= 260) {
        badgeColor = DongwenColors.success;
        badgeText = '${ms}ms';
      } else if (ms <= 550) {
        badgeColor = DongwenColors.accentSoft;
        badgeText = '${ms}ms';
      } else {
        badgeColor = DongwenColors.warning;
        badgeText = '${ms}ms';
      }
    }

    final radius = BorderRadius.vertical(
      top: isFirst ? const Radius.circular(14) : Radius.zero,
      bottom: isLast ? const Radius.circular(14) : Radius.zero,
    );

    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: radius,
        onTap: isSwitching
            ? null
            : () async {
                setState(() {
                  _switchingKey = line.key;
                  _error = null;
                });
                try {
                  await widget.appState.switchDongwenLine(line);
                  widget.onSwitched?.call();
                  if (mounted) Navigator.of(context).pop();
                } catch (e) {
                  if (mounted) {
                    setState(() {
                      _error = e.toString();
                      _switchingKey = null;
                    });
                  }
                }
              },
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      line.name,
                      style: const TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w500,
                        color: Colors.white,
                      ),
                    ),
                    if (line.hint.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: Text(
                          line.hint,
                          style: const TextStyle(
                            fontSize: 12,
                            color: DongwenColors.textMutedDark,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(width: 10),
              if (isSwitching)
                const CupertinoActivityIndicator(radius: 8)
              else ...[
                Text(
                  badgeText,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: badgeColor,
                  ),
                ),
                const SizedBox(width: 10),
                SizedBox(
                  width: 18,
                  child: selected
                      ? const Icon(
                          CupertinoIcons.checkmark_alt,
                          color: DongwenColors.accent,
                          size: 18,
                        )
                      : null,
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildProfileRow(
    ServerProfile p,
    bool selected, {
    required bool isFirst,
    required bool isLast,
  }) {
    final radius = BorderRadius.vertical(
      top: isFirst ? const Radius.circular(14) : Radius.zero,
      bottom: isLast ? const Radius.circular(14) : Radius.zero,
    );
    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: radius,
        onTap: () async {
          await widget.appState.selectProfile(p.id);
          widget.onSwitched?.call();
          if (mounted) Navigator.of(context).pop();
        },
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 11),
          child: Row(
            children: [
              Icon(
                p.type == ServerType.dongwen
                    ? CupertinoIcons.play_rectangle_fill
                    : CupertinoIcons.globe,
                color: selected
                    ? DongwenColors.accent
                    : DongwenColors.textMutedDark,
                size: 19,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      p.name,
                      style: const TextStyle(
                        fontSize: 14.5,
                        fontWeight: FontWeight.w500,
                        color: Colors.white,
                      ),
                    ),
                    Text(
                      '${p.type.label} · ${p.subtitle}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 12,
                        color: DongwenColors.textMutedDark,
                      ),
                    ),
                  ],
                ),
              ),
              if (selected)
                const Icon(
                  CupertinoIcons.checkmark_alt,
                  color: DongwenColors.accent,
                  size: 18,
                ),
            ],
          ),
        ),
      ),
    );
  }
}
