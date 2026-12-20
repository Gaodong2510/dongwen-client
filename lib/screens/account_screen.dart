import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import '../models/server_profile.dart';
import '../providers/app_state.dart';
import '../theme/dongwen_theme.dart';
import '../widgets/line_switcher_sheet.dart';
import 'login_screen.dart';

/// iOS / Infuse 8 风格原生设置与多服管理页（Grouped Inset 列表 + Cupertino 控件）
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
        final groupBg = isDark ? DongwenColors.bgGroupedDark : Colors.white;

        return SafeArea(
          bottom: false,
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 740),
              child: ListView(
                physics: const BouncingScrollPhysics(),
                padding: EdgeInsets.fromLTRB(
                  isWide ? 40 : 18,
                  isWide ? 28 : 16,
                  isWide ? 40 : 18,
                  100,
                ),
                children: [
                  const Text(
                    '设置',
                    style: TextStyle(
                      fontSize: 32,
                      fontWeight: FontWeight.w700,
                      letterSpacing: -0.6,
                    ),
                  ),
                  const SizedBox(height: 20),

                  if (profile != null && profile.type == ServerType.dongwen) ...[
                    _buildDongwenPassCard(context, profile),
                    const SizedBox(height: 26),
                  ],

                  _sectionHeader('媒体库连接'),
                  const SizedBox(height: 8),
                  Container(
                    decoration: BoxDecoration(
                      color: groupBg,
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: Column(
                      children: [
                        for (int i = 0; i < appState.profiles.length; i++) ...[
                          _buildProfileRow(
                            context,
                            appState.profiles[i],
                            appState.profiles[i].id == profile?.id,
                          ),
                          const Divider(
                            height: 0.5,
                            thickness: 0.5,
                            indent: 56,
                            color: DongwenColors.separator,
                          ),
                        ],
                        InkWell(
                          borderRadius: const BorderRadius.vertical(
                            bottom: Radius.circular(14),
                          ),
                          onTap: () {
                            Navigator.of(context).push(
                              CupertinoPageRoute<void>(
                                builder: (_) => LoginScreen(
                                  appState: appState,
                                  isModalAdd: true,
                                ),
                              ),
                            );
                          },
                          child: const Padding(
                            padding: EdgeInsets.symmetric(
                              horizontal: 16,
                              vertical: 14,
                            ),
                            child: Row(
                              children: [
                                Icon(
                                  CupertinoIcons.plus_circle_fill,
                                  color: DongwenColors.accent,
                                  size: 22,
                                ),
                                SizedBox(width: 14),
                                Text(
                                  '添加冬温或 Emby / Jellyfin / Plex',
                                  style: TextStyle(
                                    fontSize: 15,
                                    fontWeight: FontWeight.w500,
                                    color: DongwenColors.accent,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),

                  const SizedBox(height: 26),
                  _sectionHeader('播放与画质（libmpv）'),
                  const SizedBox(height: 8),
                  Container(
                    decoration: BoxDecoration(
                      color: groupBg,
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: Column(
                      children: [
                        _switchRow(
                          icon: CupertinoIcons.bolt_fill,
                          iconColor: DongwenColors.accent,
                          title: '硬件解码加速',
                          subtitle: '4K HEVC / HDR / 杜比视界优先走显卡硬解',
                          value: settings.hardwareDecode,
                          onChanged: (v) => appState.updateSettings(
                            settings.copyWith(hardwareDecode: v),
                          ),
                        ),
                        const Divider(
                          height: 0.5,
                          thickness: 0.5,
                          indent: 56,
                          color: DongwenColors.separator,
                        ),
                        Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 16,
                            vertical: 10,
                          ),
                          child: Row(
                            children: [
                              const Icon(
                                CupertinoIcons.arrow_down_circle_fill,
                                color: DongwenColors.success,
                                size: 22,
                              ),
                              const SizedBox(width: 14),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    const Text(
                                      '预读缓冲上限',
                                      style: TextStyle(
                                        fontSize: 15,
                                        fontWeight: FontWeight.w500,
                                      ),
                                    ),
                                    Text(
                                      'REMUX 原盘建议 64–128 MB',
                                      style: TextStyle(
                                        fontSize: 12,
                                        color: DongwenColors.textMutedDark
                                            .withValues(alpha: 0.8),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              DropdownButtonHideUnderline(
                                child: DropdownButton<int>(
                                  value: settings.bufferSizeMb,
                                  dropdownColor: DongwenColors.bgTertiaryDark,
                                  style: const TextStyle(
                                    fontSize: 14.5,
                                    color: DongwenColors.textSecondaryDark,
                                  ),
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
                            ],
                          ),
                        ),
                        const Divider(
                          height: 0.5,
                          thickness: 0.5,
                          indent: 56,
                          color: DongwenColors.separator,
                        ),
                        Padding(
                          padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
                          child: Row(
                            children: [
                              const Icon(
                                CupertinoIcons.captions_bubble_fill,
                                color: DongwenColors.warning,
                                size: 22,
                              ),
                              const SizedBox(width: 14),
                              const Text(
                                '字幕字号',
                                style: TextStyle(
                                  fontSize: 15,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                              Expanded(
                                child: CupertinoSlider(
                                  value: settings.subtitleFontSize,
                                  min: 22,
                                  max: 56,
                                  divisions: 17,
                                  onChanged: (v) => appState.updateSettings(
                                    settings.copyWith(subtitleFontSize: v),
                                  ),
                                ),
                              ),
                              SizedBox(
                                width: 32,
                                child: Text(
                                  '${settings.subtitleFontSize.round()}',
                                  textAlign: TextAlign.right,
                                  style: const TextStyle(
                                    fontSize: 14,
                                    color: DongwenColors.textMutedDark,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                        const Divider(
                          height: 0.5,
                          thickness: 0.5,
                          indent: 56,
                          color: DongwenColors.separator,
                        ),
                        _switchRow(
                          icon: CupertinoIcons.moon_fill,
                          iconColor: const Color(0xFFBF5AF2),
                          title: '纯黑影院暗夜外观',
                          subtitle: '关闭后切换为浅色外观',
                          value: settings.darkTheme,
                          onChanged: (v) => appState.updateSettings(
                            settings.copyWith(darkTheme: v),
                          ),
                        ),
                      ],
                    ),
                  ),

                  const SizedBox(height: 28),
                  Center(
                    child: Text(
                      'Dongwen 1.0.0 · libmpv Cinema Engine',
                      style: TextStyle(
                        fontSize: 12,
                        color: DongwenColors.textFaintDark
                            .withValues(alpha: 0.9),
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
      _ => dw?.isAdmin == true ? 'ADMIN' : '冬温会员',
    };

    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: DongwenColors.bgGroupedDark,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: DongwenColors.hairline, width: 0.5),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const DongwenLogoMark(size: 40),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      dw?.displayName?.isNotEmpty == true
                          ? dw!.displayName!
                          : profile.username,
                      style: const TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '$tierLabel${dw?.daysLeft != null ? ' · 剩余 ${dw!.daysLeft} 天' : ''}',
                      style: const TextStyle(
                        fontSize: 12.5,
                        color: DongwenColors.textMutedDark,
                      ),
                    ),
                  ],
                ),
              ),
              CupertinoButton(
                padding: const EdgeInsets.all(6),
                onPressed: () => appState.refreshDongwenAccount(),
                child: const Icon(
                  CupertinoIcons.refresh,
                  size: 19,
                  color: DongwenColors.textMutedDark,
                ),
              ),
            ],
          ),
          if (traffic != null) ...[
            const SizedBox(height: 16),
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
                  ),
                ),
              ],
            ),
            const SizedBox(height: 7),
            ClipRRect(
              borderRadius: BorderRadius.circular(99),
              child: LinearProgressIndicator(
                value: traffic.ratio,
                minHeight: 4,
                backgroundColor: Colors.white12,
                valueColor: const AlwaysStoppedAnimation(DongwenColors.accent),
              ),
            ),
          ],
          const SizedBox(height: 16),
          SizedBox(
            width: double.infinity,
            child: CupertinoButton(
              padding: const EdgeInsets.symmetric(vertical: 11),
              borderRadius: BorderRadius.circular(11),
              color: DongwenColors.bgTertiaryDark,
              onPressed: () =>
                  showLineSwitcherSheet(context, appState: appState),
              child: Text(
                '当前线路：${dw?.activeLine?.name ?? '默认'}  ·  测速与切换',
                style: const TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w600,
                  color: Colors.white,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildProfileRow(BuildContext context, ServerProfile p, bool active) {
    return InkWell(
      onTap: () => appState.selectProfile(p.id),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        child: Row(
          children: [
            Icon(
              p.type == ServerType.dongwen
                  ? CupertinoIcons.sparkles
                  : CupertinoIcons.layers_alt_fill,
              size: 22,
              color: active ? DongwenColors.accent : DongwenColors.textMutedDark,
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    p.name,
                    style: const TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                  Text(
                    '${p.type.label} · ${p.subtitle}',
                    style: const TextStyle(
                      fontSize: 12,
                      color: DongwenColors.textMutedDark,
                    ),
                  ),
                ],
              ),
            ),
            if (active)
              const Padding(
                padding: EdgeInsets.only(right: 6),
                child: Icon(
                  CupertinoIcons.checkmark_alt,
                  color: DongwenColors.accent,
                  size: 19,
                ),
              ),
            CupertinoButton(
              padding: const EdgeInsets.all(4),
              minimumSize: Size.zero,
              onPressed: () => appState.removeProfile(p.id),
              child: const Icon(
                CupertinoIcons.trash,
                size: 17,
                color: DongwenColors.textMutedDark,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _switchRow({
    required IconData icon,
    required Color iconColor,
    required String title,
    required String subtitle,
    required bool value,
    required ValueChanged<bool> onChanged,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      child: Row(
        children: [
          Icon(icon, color: iconColor, size: 22),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: const TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w500,
                  ),
                ),
                Text(
                  subtitle,
                  style: TextStyle(
                    fontSize: 12,
                    color: DongwenColors.textMutedDark.withValues(alpha: 0.8),
                  ),
                ),
              ],
            ),
          ),
          CupertinoSwitch(
            value: value,
            activeTrackColor: DongwenColors.success,
            onChanged: onChanged,
          ),
        ],
      ),
    );
  }

  Widget _sectionHeader(String title) {
    return Padding(
      padding: const EdgeInsets.only(left: 12),
      child: Text(
        title,
        style: const TextStyle(
          fontSize: 12.5,
          fontWeight: FontWeight.w600,
          color: DongwenColors.textMutedDark,
          letterSpacing: 0.3,
        ),
      ),
    );
  }
}
