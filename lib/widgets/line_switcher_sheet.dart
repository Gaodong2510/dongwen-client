import 'package:flutter/material.dart';

import '../models/server_profile.dart';
import '../providers/app_state.dart';
import '../theme/dongwen_theme.dart';

/// 右上角悬浮「线路药丸」：一眼看到当前线路与延迟，点击弹出毛玻璃测速切线面板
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
      } else if (latency <= 220) {
        dotColor = DongwenColors.success;
        msText = '${latency}ms';
      } else if (latency <= 550) {
        dotColor = DongwenColors.accent;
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
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 7,
                height: 7,
                decoration: BoxDecoration(
                  color: dotColor,
                  shape: BoxShape.circle,
                  boxShadow: [
                    BoxShadow(
                      color: dotColor.withValues(alpha: 0.65),
                      blurRadius: 8,
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 160),
                child: Text(
                  label,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: DongwenColors.textDark,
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
                Icons.keyboard_arrow_down_rounded,
                size: 16,
                color: DongwenColors.textMutedDark,
              ),
            ],
          ),
        ),
      ),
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
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 520),
                child: GlassSurface(
                  borderRadius: BorderRadius.circular(26),
                  blur: 32,
                  tint: const Color(0xE00C1018),
                  borderColor: DongwenColors.hairlineStrong,
                  padding: const EdgeInsets.fromLTRB(22, 16, 22, 22),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Center(
                        child: Container(
                          width: 38,
                          height: 4,
                          decoration: BoxDecoration(
                            color: Colors.white24,
                            borderRadius: BorderRadius.circular(99),
                          ),
                        ),
                      ),
                      const SizedBox(height: 18),
                      if (profile?.type == ServerType.dongwen &&
                          lines.isNotEmpty) ...[
                        Row(
                          children: [
                            const Text(
                              '冬温播放线路',
                              style: TextStyle(
                                fontSize: 17,
                                fontWeight: FontWeight.w700,
                                color: DongwenColors.textDark,
                              ),
                            ),
                            const Spacer(),
                            TextButton.icon(
                              onPressed: widget.appState.pingingLines
                                  ? null
                                  : () =>
                                      widget.appState.pingAllDongwenLines(),
                              icon: widget.appState.pingingLines
                                  ? const SizedBox(
                                      width: 14,
                                      height: 14,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                      ),
                                    )
                                  : const Icon(Icons.speed_rounded, size: 16),
                              label: const Text('测速'),
                              style: TextButton.styleFrom(
                                foregroundColor: DongwenColors.accent,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 10),
                        for (final line in lines) ...[
                          _buildLineTile(line, activeKey == line.key),
                          const SizedBox(height: 8),
                        ],
                      ],
                      if (profiles.length > 1) ...[
                        const SizedBox(height: 10),
                        const Text(
                          '切换媒体服务器',
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: DongwenColors.textMutedDark,
                          ),
                        ),
                        const SizedBox(height: 8),
                        for (final p in profiles)
                          ListTile(
                            dense: true,
                            contentPadding:
                                const EdgeInsets.symmetric(horizontal: 12),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(14),
                            ),
                            tileColor: p.id == profile?.id
                                ? DongwenColors.accent.withValues(alpha: 0.12)
                                : const Color(0x0DFFFFFF),
                            leading: Icon(
                              p.type == ServerType.dongwen
                                  ? Icons.ac_unit_rounded
                                  : Icons.dns_rounded,
                              color: p.id == profile?.id
                                  ? DongwenColors.accent
                                  : DongwenColors.textMutedDark,
                              size: 20,
                            ),
                            title: Text(
                              p.name,
                              style: const TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            subtitle: Text(
                              '${p.type.label} · ${p.subtitle}',
                              style: const TextStyle(
                                fontSize: 12,
                                color: DongwenColors.textMutedDark,
                              ),
                            ),
                            trailing: p.id == profile?.id
                                ? const Icon(
                                    Icons.check_circle_rounded,
                                    color: DongwenColors.accent,
                                    size: 18,
                                  )
                                : null,
                            onTap: () async {
                              await widget.appState.selectProfile(p.id);
                              widget.onSwitched?.call();
                              if (context.mounted) Navigator.of(context).pop();
                            },
                          ),
                      ],
                      if (_error != null) ...[
                        const SizedBox(height: 10),
                        Text(
                          _error!,
                          style: const TextStyle(
                            color: DongwenColors.danger,
                            fontSize: 12.5,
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

  Widget _buildLineTile(DongwenLine line, bool selected) {
    final ms = widget.appState.lineLatencies[line.key];
    final isSwitching = _switchingKey == line.key;

    Color badgeColor = DongwenColors.textMutedDark;
    String badgeText = '待测速';
    if (ms != null) {
      if (ms < 0) {
        badgeColor = DongwenColors.danger;
        badgeText = '不可达';
      } else {
        badgeColor = ms <= 120
            ? DongwenColors.success
            : (ms <= 260 ? DongwenColors.warning : DongwenColors.danger);
        badgeText = '${ms}ms';
      }
    }

    return InkWell(
      borderRadius: BorderRadius.circular(16),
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
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(16),
          color: selected
              ? DongwenColors.accent.withValues(alpha: 0.14)
              : const Color(0x0DFFFFFF),
          border: Border.all(
            color: selected
                ? DongwenColors.accent.withValues(alpha: 0.55)
                : DongwenColors.hairline,
          ),
        ),
        child: Row(
          children: [
            Icon(
              selected
                  ? Icons.radio_button_checked_rounded
                  : Icons.radio_button_off_rounded,
              color: selected
                  ? DongwenColors.accent
                  : DongwenColors.textMutedDark,
              size: 20,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    line.name,
                    style: const TextStyle(
                      fontSize: 14.5,
                      fontWeight: FontWeight.w600,
                      color: DongwenColors.textDark,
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
            if (isSwitching)
              const SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            else
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                decoration: BoxDecoration(
                  color: badgeColor.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Text(
                  badgeText,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: badgeColor,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
