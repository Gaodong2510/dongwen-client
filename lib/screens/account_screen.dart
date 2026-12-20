import 'package:flutter/material.dart';

import '../models/server_profile.dart';
import '../providers/app_state.dart';
import '../theme/dongwen_theme.dart';
import '../widgets/line_switcher_sheet.dart';
import 'login_screen.dart';

class AccountScreen extends StatelessWidget {
  const AccountScreen({super.key, required this.appState});

  final AppState appState;

  @override
  Widget build(BuildContext context) {
    final isWide = MediaQuery.sizeOf(context).width >= 760;

    return AnimatedBuilder(
      animation: appState,
      builder: (context, _) {
        final profile = appState.activeProfile;
        final settings = appState.settings;
        final isDark = Theme.of(context).brightness == Brightness.dark;

        return SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 820),
              child: ListView(
                padding: EdgeInsets.fromLTRB(
                  isWide ? 44 : 20,
                  isWide ? 82 : 20,
                  isWide ? 44 : 20,
                  110,
                ),
                children: [
                  const Text(
                    '我的与偏好',
                    style: TextStyle(
                      fontSize: 30,
                      fontWeight: FontWeight.w800,
                      letterSpacing: -0.6,
                    ),
                  ),
                  const SizedBox(height: 24),
                  if (profile != null && profile.type == ServerType.dongwen) ...[
                    _buildDongwenPassCard(context, profile),
                    const SizedBox(height: 28),
                  ],
                  _sectionTitle('已连接的媒体服务器'),
                  const SizedBox(height: 12),
                  GlassSurface(
                    borderRadius: BorderRadius.circular(20),
                    blur: 20,
                    tint: isDark ? DongwenColors.bgElevatedDark : Colors.white,
                    child: Column(
                      children: [
                        for (int i = 0; i < appState.profiles.length; i++) ...[
                          _buildProfileTile(
                            context,
                            appState.profiles[i],
                            appState.profiles[i].id == profile?.id,
                          ),
                          if (i < appState.profiles.length - 1)
                            const Divider(height: 1, indent: 64),
                        ],
                        const Divider(height: 1),
                        ListTile(
                          leading: const Icon(
                            Icons.add_circle_outline_rounded,
                            color: DongwenColors.accent,
                          ),
                          title: const Text(
                            '添加冬温账号或 Emby / Jellyfin / Plex',
                            style: TextStyle(
                              fontWeight: FontWeight.w600,
                              color: DongwenColors.accent,
                            ),
                          ),
                          onTap: () {
                            Navigator.of(context).push(
                              MaterialPageRoute<void>(
                                builder: (_) => LoginScreen(
                                  appState: appState,
                                  isModalAdd: true,
                                ),
                              ),
                            );
                          },
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 28),
                  _sectionTitle('播放内核与视觉偏好（libmpv）'),
                  const SizedBox(height: 12),
                  GlassSurface(
                    borderRadius: BorderRadius.circular(20),
                    blur: 20,
                    tint: isDark ? DongwenColors.bgElevatedDark : Colors.white,
                    child: Column(
                      children: [
                        SwitchListTile(
                          value: settings.hardwareDecode,
                          onChanged: (v) => appState.updateSettings(
                            settings.copyWith(hardwareDecode: v),
                          ),
                          title: const Text('优先启用硬件解码'),
                          subtitle: const Text(
                            '4K HEVC / HDR / 杜比视界低功耗满帧硬解',
                            style: TextStyle(
                              fontSize: 12.5,
                              color: DongwenColors.textMutedDark,
                            ),
                          ),
                        ),
                        const Divider(height: 1, indent: 16),
                        ListTile(
                          title: const Text('网络缓冲大小'),
                          subtitle: Text(
                            '当前 ${settings.bufferSizeMb} MB（REMUX 原盘建议 64–128 MB）',
                            style: const TextStyle(
                              fontSize: 12.5,
                              color: DongwenColors.textMutedDark,
                            ),
                          ),
                          trailing: DropdownButton<int>(
                            value: settings.bufferSizeMb,
                            underline: const SizedBox.shrink(),
                            dropdownColor: DongwenColors.bgCardDark,
                            items: const [32, 64, 128, 256]
                                .map(
                                  (mb) => DropdownMenuItem(
                                    value: mb,
                                    child: Text('$mb MB'),
                                  ),
                                )
                                .toList(),
                            onChanged: (v) {
                              if (v != null) {
                                appState.updateSettings(
                                  settings.copyWith(bufferSizeMb: v),
                                );
                              }
                            },
                          ),
                        ),
                        const Divider(height: 1, indent: 16),
                        ListTile(
                          title: const Text('字幕字号'),
                          subtitle: Slider(
                            value: settings.subtitleFontSize,
                            min: 22,
                            max: 56,
                            divisions: 17,
                            label: '${settings.subtitleFontSize.round()}',
                            onChanged: (v) => appState.updateSettings(
                              settings.copyWith(subtitleFontSize: v),
                            ),
                          ),
                          trailing: Text(
                            '${settings.subtitleFontSize.round()}',
                            style: const TextStyle(fontWeight: FontWeight.w700),
                          ),
                        ),
                        const Divider(height: 1, indent: 16),
                        SwitchListTile(
                          value: settings.darkTheme,
                          onChanged: (v) => appState.updateSettings(
                            settings.copyWith(darkTheme: v),
                          ),
                          title: const Text('纯黑影院暗夜主题'),
                          subtitle: const Text(
                            '关闭后切换为雪晨浅色主题',
                            style: TextStyle(
                              fontSize: 12.5,
                              color: DongwenColors.textMutedDark,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 28),
                  Center(
                    child: Text(
                      'Dongwen v1.0.0 · Obsidian Cinema Engine',
                      style: TextStyle(
                        fontSize: 12,
                        color: DongwenColors.textMutedDark
                            .withValues(alpha: 0.7),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildDongwenPassCard(BuildContext context, ServerProfile profile) {
    final dw = profile.dongwen;
    final traffic = appState.traffic;
    final tierLabel = switch ((dw?.planTier ?? '').toLowerCase()) {
      'premium' => 'PREMIUM · 三网优化',
      'lite' => 'LITE · 双线直连',
      'phoenix' => 'BASIC · 德国直连',
      _ => dw?.isAdmin == true ? 'ADMIN · 管理员' : '冬温会员',
    };

    return Container(
      padding: const EdgeInsets.all(24),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(24),
        gradient: const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            Color(0xFF171E2E),
            Color(0xFF0E111A),
            Color(0xFF090B10),
          ],
        ),
        border: Border.all(color: DongwenColors.hairlineStrong),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.5),
            blurRadius: 28,
            offset: const Offset(0, 14),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 11, vertical: 4),
                decoration: BoxDecoration(
                  gradient: DongwenColors.accentGradient,
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Text(
                  tierLabel,
                  style: const TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w800,
                    color: DongwenColors.accentInk,
                    letterSpacing: 0.5,
                  ),
                ),
              ),
              const Spacer(),
              if (dw?.daysLeft != null)
                Text(
                  '剩余 ${dw!.daysLeft} 天',
                  style: const TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w600,
                    color: DongwenColors.accentSoft,
                  ),
                ),
            ],
          ),
          const SizedBox(height: 18),
          Text(
            dw?.displayName?.isNotEmpty == true
                ? dw!.displayName!
                : profile.username,
            style: const TextStyle(
              fontSize: 24,
              fontWeight: FontWeight.w800,
              color: Colors.white,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            '当前线路：${dw?.activeLine?.name ?? '默认'}',
            style: const TextStyle(
              fontSize: 13,
              color: DongwenColors.textSecondaryDark,
            ),
          ),
          if (traffic != null) ...[
            const SizedBox(height: 20),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                const Text(
                  '本月流量',
                  style: TextStyle(
                    fontSize: 12.5,
                    color: DongwenColors.textMutedDark,
                  ),
                ),
                Text(
                  '${traffic.usedFormatted} / ${traffic.limitFormatted}',
                  style: const TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: DongwenColors.textDark,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            ClipRRect(
              borderRadius: BorderRadius.circular(999),
              child: LinearProgressIndicator(
                value: traffic.ratio,
                minHeight: 4.5,
                backgroundColor: Colors.white12,
                valueColor: const AlwaysStoppedAnimation(DongwenColors.accent),
              ),
            ),
          ],
          const SizedBox(height: 20),
          Row(
            children: [
              ElevatedButton.icon(
                onPressed: () => showLineSwitcherSheet(
                  context,
                  appState: appState,
                ),
                icon: const Icon(Icons.swap_horiz_rounded, size: 18),
                label: const Text('测速与切换线路'),
              ),
              const SizedBox(width: 10),
              IconButton.filledTonal(
                tooltip: '刷新账号与流量',
                onPressed: () => appState.refreshDongwenAccount(),
                icon: const Icon(Icons.refresh_rounded, size: 19),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildProfileTile(
    BuildContext context,
    ServerProfile p,
    bool active,
  ) {
    return ListTile(
      leading: CircleAvatar(
        backgroundColor: active
            ? Colors.white.withValues(alpha: 0.14)
            : Colors.white.withValues(alpha: 0.06),
        child: Icon(
          p.type == ServerType.dongwen
              ? Icons.ac_unit_rounded
              : Icons.dns_rounded,
          size: 18,
          color: active ? DongwenColors.accent : DongwenColors.textMutedDark,
        ),
      ),
      title: Text(
        p.name,
        style: const TextStyle(fontWeight: FontWeight.w600),
      ),
      subtitle: Text(
        '${p.type.label} · ${p.subtitle}',
        style: const TextStyle(
          fontSize: 12,
          color: DongwenColors.textMutedDark,
        ),
      ),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (active)
            const Icon(
              Icons.check_circle_rounded,
              color: DongwenColors.accent,
              size: 19,
            ),
          IconButton(
            tooltip: '移除服务器',
            icon: const Icon(
              Icons.delete_outline_rounded,
              size: 19,
              color: DongwenColors.textMutedDark,
            ),
            onPressed: () => appState.removeProfile(p.id),
          ),
        ],
      ),
      onTap: () => appState.selectProfile(p.id),
    );
  }

  Widget _sectionTitle(String title) {
    return Text(
      title,
      style: const TextStyle(
        fontSize: 13,
        fontWeight: FontWeight.w700,
        color: DongwenColors.textMutedDark,
        letterSpacing: 0.5,
      ),
    );
  }
}
