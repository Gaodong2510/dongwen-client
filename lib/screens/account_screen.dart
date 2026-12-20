import 'dart:io';

import 'package:flutter/cupertino.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../models/server_profile.dart';
import '../providers/app_state.dart';
import '../theme/dongwen_theme.dart';
import '../widgets/cinema_motion.dart';
import '../widgets/line_switcher_sheet.dart';
import 'login_screen.dart';

/// iOS / Infuse 8 风格原生设置与多服管理页（完整适配深色 OLED 与浅色 Apple 外观）
class AccountScreen extends StatelessWidget {
  const AccountScreen({super.key, required this.appState});

  final AppState appState;

  @override
  Widget build(BuildContext context) {
    final isWide = MediaQuery.sizeOf(context).width >= 760;
    final isAndroid = !kIsWeb && Platform.isAndroid;

    return AnimatedBuilder(
      animation: appState,
      builder: (context, _) {
        final dw = context.dw;
        final profile = appState.activeProfile;
        final settings = appState.settings;

        final validEngines = isAndroid
            ? const ['auto', 'mdk', 'exo', 'mpv']
            : const ['auto', 'mdk', 'mpv'];
        final currentEngine = validEngines.contains(settings.playerEngine)
            ? settings.playerEngine
            : 'auto';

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
                  108,
                ),
                children: [
                  Text(
                    '设置',
                    style: TextStyle(
                      fontSize: 32,
                      fontWeight: FontWeight.w800,
                      letterSpacing: -0.6,
                      color: dw.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 20),

                  if (profile != null && profile.type == ServerType.dongwen) ...[
                    _buildDongwenPassCard(context, profile, dw),
                    const SizedBox(height: 26),
                  ],

                  _sectionHeader('媒体库连接', dw),
                  const SizedBox(height: 8),
                  _groupedCard(
                    dw,
                    children: [
                      for (int i = 0; i < appState.profiles.length; i++) ...[
                        _buildProfileRow(
                          context,
                          appState.profiles[i],
                          appState.profiles[i].id == profile?.id,
                          dw,
                        ),
                        _sep(dw),
                      ],
                      InkWell(
                        borderRadius: const BorderRadius.vertical(
                          bottom: Radius.circular(15),
                        ),
                        onTap: () {
                          Navigator.of(context).push(
                            CinemaPageRoute<void>(
                              builder: (_) => LoginScreen(
                                appState: appState,
                                isModalAdd: true,
                              ),
                            ),
                          );
                        },
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 16,
                            vertical: 14,
                          ),
                          child: Row(
                            children: [
                              Icon(
                                CupertinoIcons.plus_circle_fill,
                                color: dw.accent,
                                size: 22,
                              ),
                              const SizedBox(width: 14),
                              Text(
                                '添加冬温或 Emby / Jellyfin / Plex',
                                style: TextStyle(
                                  fontSize: 15,
                                  fontWeight: FontWeight.w500,
                                  color: dw.accent,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),

                  const SizedBox(height: 26),
                  _sectionHeader('播放内核与画质（MDK / EXO / MPV）', dw),
                  const SizedBox(height: 8),
                  _groupedCard(
                    dw,
                    children: [
                      _dropdownRow<String>(
                        dw: dw,
                        icon: CupertinoIcons.play_rectangle_fill,
                        iconColor: dw.accent,
                        title: '播放内核',
                        subtitle: isAndroid
                            ? '安卓推荐 MDK（杜比 P5/P7 硬解零掉帧），亦可切 EXO / MPV'
                            : '桌面推荐 MPV（gpu-next 真 HDR），亦可切换 MDK',
                        value: currentEngine,
                        items: [
                          const DropdownMenuItem(
                            value: 'auto',
                            child: Text('智能推荐'),
                          ),
                          const DropdownMenuItem(
                            value: 'mdk',
                            child: Text('MDK 内核'),
                          ),
                          if (isAndroid)
                            const DropdownMenuItem(
                              value: 'exo',
                              child: Text('EXO 原生'),
                            ),
                          const DropdownMenuItem(
                            value: 'mpv',
                            child: Text('MPV 内核'),
                          ),
                        ],
                        onChanged: (v) {
                          if (v != null) {
                            appState.updateSettings(
                              settings.copyWith(playerEngine: v),
                            );
                          }
                        },
                      ),
                      _sep(dw),
                      _switchRow(
                        dw: dw,
                        icon: CupertinoIcons.bolt_fill,
                        iconColor: const Color(0xFF0A84FF),
                        title: '硬件解码加速',
                        subtitle: '4K HEVC / HDR / 杜比视界优先走显卡硬解',
                        value: settings.hardwareDecode,
                        onChanged: (v) => appState.updateSettings(
                          settings.copyWith(hardwareDecode: v),
                        ),
                      ),
                      _sep(dw),
                      _dropdownRow<String>(
                        dw: dw,
                        icon: CupertinoIcons.sparkles,
                        iconColor: const Color(0xFFFF9F0A),
                        title: '杜比视界色彩防偏色',
                        subtitle: '智能模式自动重塑杜比 P5 色彩，消除绿紫偏色',
                        value: settings.dolbyVisionMode,
                        items: const [
                          DropdownMenuItem(
                            value: 'auto',
                            child: Text('智能防偏色'),
                          ),
                          DropdownMenuItem(
                            value: 'hardware',
                            child: Text('始终硬解'),
                          ),
                          DropdownMenuItem(
                            value: 'software',
                            child: Text('始终软解'),
                          ),
                        ],
                        onChanged: (v) {
                          if (v != null) {
                            appState.updateSettings(
                              settings.copyWith(dolbyVisionMode: v),
                            );
                          }
                        },
                      ),
                      _sep(dw),
                      _dropdownRow<String>(
                        dw: dw,
                        icon: CupertinoIcons.sun_max_fill,
                        iconColor: const Color(0xFFFF375F),
                        title: 'HDR 色调映射',
                        subtitle: 'libplacebo 动态峰值映射，保持自然肤色与高光',
                        value: settings.toneMapping,
                        items: const [
                          DropdownMenuItem(value: 'auto', child: Text('自动')),
                          DropdownMenuItem(
                            value: 'bt.2446a',
                            child: Text('BT.2446a'),
                          ),
                          DropdownMenuItem(
                            value: 'spline',
                            child: Text('Spline'),
                          ),
                          DropdownMenuItem(value: 'hable', child: Text('Hable')),
                          DropdownMenuItem(
                            value: 'reinhard',
                            child: Text('Reinhard'),
                          ),
                        ],
                        onChanged: (v) {
                          if (v != null) {
                            appState.updateSettings(
                              settings.copyWith(toneMapping: v),
                            );
                          }
                        },
                      ),
                      _sep(dw),
                      _switchRow(
                        dw: dw,
                        icon: CupertinoIcons.rocket_fill,
                        iconColor: const Color(0xFF30D158),
                        title: '极速起播加速代理',
                        subtitle: '并发预热 MKV/MP4 索引并复用连接，大幅提速起播与拖拉',
                        value: settings.fastStartProxy,
                        onChanged: (v) => appState.updateSettings(
                          settings.copyWith(fastStartProxy: v),
                        ),
                      ),
                      _sep(dw),
                      _dropdownRow<int>(
                        dw: dw,
                        icon: CupertinoIcons.arrow_down_circle_fill,
                        iconColor: DongwenColors.success,
                        title: '预读缓冲上限',
                        subtitle: 'REMUX 原盘建议 64–128 MB（纯内存缓冲）',
                        value: settings.bufferSizeMb,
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
                      if (isAndroid) ...[
                        _sep(dw),
                        _switchRow(
                          dw: dw,
                          icon: CupertinoIcons.rectangle_on_rectangle_angled,
                          iconColor: const Color(0xFF5AC8FA),
                          title: '切后台自动画中画',
                          subtitle: '播放中划回桌面自动无感缩入小窗继续播放',
                          value: settings.autoPipOnBackground,
                          onChanged: (v) => appState.updateSettings(
                            settings.copyWith(autoPipOnBackground: v),
                          ),
                        ),
                      ],
                      _sep(dw),
                      _switchRow(
                        dw: dw,
                        icon: CupertinoIcons.gauge,
                        iconColor: const Color(0xFF64D2FF),
                        title: '显示实时播放参数',
                        subtitle: '在播放器左上角展示内核、解码器、色彩与实时速率',
                        value: settings.showPlaybackStats,
                        onChanged: (v) => appState.updateSettings(
                          settings.copyWith(showPlaybackStats: v),
                        ),
                      ),
                    ],
                  ),

                  const SizedBox(height: 26),
                  _sectionHeader('字幕、弹幕与外观', dw),
                  const SizedBox(height: 8),
                  _groupedCard(
                    dw,
                    children: [
                      _dropdownRow<String>(
                        dw: dw,
                        icon: CupertinoIcons.textformat,
                        iconColor: DongwenColors.warning,
                        title: '默认字幕语言',
                        subtitle: '开播自动优选简体中文字幕，支持一键 AI 双语翻译',
                        value: const ['chs', 'cht', 'off']
                                .contains(settings.subtitlePref)
                            ? settings.subtitlePref
                            : 'chs',
                        items: const [
                          DropdownMenuItem(value: 'chs', child: Text('简体中文优先')),
                          DropdownMenuItem(value: 'cht', child: Text('繁体中文优先')),
                          DropdownMenuItem(value: 'off', child: Text('默认关闭')),
                        ],
                        onChanged: (v) {
                          if (v != null) {
                            appState.updateSettings(
                              settings.copyWith(subtitlePref: v),
                            );
                          }
                        },
                      ),
                      _sep(dw),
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
                            Text(
                              '字幕字号',
                              style: TextStyle(
                                fontSize: 15,
                                fontWeight: FontWeight.w500,
                                color: dw.textPrimary,
                              ),
                            ),
                            Expanded(
                              child: CupertinoSlider(
                                value: settings.subtitleFontSize,
                                min: 22,
                                max: 56,
                                divisions: 17,
                                activeColor: dw.accent,
                                onChanged: (v) => appState.updateSettings(
                                  settings.copyWith(subtitleFontSize: v),
                                ),
                              ),
                            ),
                            SizedBox(
                              width: 34,
                              child: Text(
                                '${settings.subtitleFontSize.round()}',
                                textAlign: TextAlign.right,
                                style: TextStyle(
                                  fontSize: 14,
                                  fontWeight: FontWeight.w600,
                                  color: dw.textSecondary,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                      _sep(dw),
                      _switchRow(
                        dw: dw,
                        icon: CupertinoIcons.chat_bubble_text_fill,
                        iconColor: const Color(0xFFFF375F),
                        title: '默认开启弹幕',
                        subtitle: '冬温账号自动接入官方多源弹幕库，支持手动搜源切换',
                        value: settings.danmakuEnabled,
                        onChanged: (v) => appState.updateSettings(
                          settings.copyWith(danmakuEnabled: v),
                        ),
                      ),
                      _sep(dw),
                      InkWell(
                        onTap: () => _editCustomDanmakuApi(context, settings.danmakuCustomApi),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 16,
                            vertical: 12,
                          ),
                          child: Row(
                            children: [
                              const Icon(
                                CupertinoIcons.globe,
                                color: Color(0xFF5E5CE6),
                                size: 22,
                              ),
                              const SizedBox(width: 14),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      '自定义弹幕 API（可选）',
                                      style: TextStyle(
                                        fontSize: 15,
                                        fontWeight: FontWeight.w500,
                                        color: dw.textPrimary,
                                      ),
                                    ),
                                    Text(
                                      settings.danmakuCustomApi.trim().isNotEmpty
                                          ? settings.danmakuCustomApi.trim()
                                          : '留空则冬温账号默认使用官方弹幕库',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 12,
                                        color: dw.textMuted,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              Icon(
                                CupertinoIcons.chevron_right,
                                size: 16,
                                color: dw.textMuted,
                              ),
                            ],
                          ),
                        ),
                      ),
                      _sep(dw),
                      _switchRow(
                        dw: dw,
                        icon: CupertinoIcons.moon_fill,
                        iconColor: const Color(0xFFBF5AF2),
                        title: '纯黑影院暗夜外观',
                        subtitle: '关闭后切换为明亮 Apple 浅色外观',
                        value: settings.darkTheme,
                        onChanged: (v) => appState.updateSettings(
                          settings.copyWith(darkTheme: v),
                        ),
                      ),
                    ],
                  ),

                  const SizedBox(height: 28),
                  Center(
                    child: Text(
                      'Dongwen Player 2.0.1 · MDK / EXO / MPV Tri-Engine Cinema',
                      style: TextStyle(
                        fontSize: 12,
                        color: dw.textFaint,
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

  Future<void> _editCustomDanmakuApi(BuildContext context, String initial) async {
    final ctrl = TextEditingController(text: initial);
    final res = await showDialog<String>(
      context: context,
      builder: (ctx) {
        final dw = ctx.dw;
        return AlertDialog(
          backgroundColor: dw.surface,
          title: Text(
            '自定义弹幕 API 地址',
            style: TextStyle(color: dw.textPrimary, fontSize: 17),
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '适用于第三方 Emby / Jellyfin / Plex 媒体库（兼容弹弹play v2 接口）。留空时冬温官方账号将自动走冬温官方弹幕库。',
                style: TextStyle(fontSize: 12.5, color: dw.textMuted),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: ctrl,
                style: TextStyle(color: dw.textPrimary, fontSize: 14),
                decoration: const InputDecoration(
                  hintText: 'https://danmu.example.com',
                ),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('取消'),
            ),
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(''),
              child: const Text('恢复默认'),
            ),
            ElevatedButton(
              onPressed: () => Navigator.of(ctx).pop(ctrl.text.trim()),
              child: const Text('保存'),
            ),
          ],
        );
      },
    );
    ctrl.dispose();
    if (res != null) {
      await appState.updateSettings(
        appState.settings.copyWith(danmakuCustomApi: res),
      );
    }
  }

  Widget _sep(DongwenPalette dw) => Divider(
        height: 0.5,
        thickness: 0.5,
        indent: 56,
        color: dw.separator,
      );

  Widget _dropdownRow<T>({
    required DongwenPalette dw,
    required IconData icon,
    required Color iconColor,
    required String title,
    required String subtitle,
    required T value,
    required List<DropdownMenuItem<T>> items,
    required ValueChanged<T?> onChanged,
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
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w500,
                    color: dw.textPrimary,
                  ),
                ),
                Text(
                  subtitle,
                  style: TextStyle(fontSize: 12, color: dw.textMuted),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          DropdownButtonHideUnderline(
            child: DropdownButton<T>(
              value: value,
              dropdownColor: dw.surface,
              iconEnabledColor: dw.textMuted,
              borderRadius: BorderRadius.circular(12),
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w600,
                color: dw.textSecondary,
              ),
              items: items,
              onChanged: onChanged,
            ),
          ),
        ],
      ),
    );
  }

  Widget _groupedCard(DongwenPalette dw, {required List<Widget> children}) {
    return Container(
      decoration: BoxDecoration(
        color: dw.surface,
        borderRadius: BorderRadius.circular(15),
        border: Border.all(color: dw.hairline, width: 0.5),
        boxShadow: !dw.isDark
            ? [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.04),
                  blurRadius: 12,
                  offset: const Offset(0, 3),
                ),
              ]
            : null,
      ),
      child: Column(children: children),
    );
  }

  Widget _buildDongwenPassCard(
    BuildContext context,
    ServerProfile profile,
    DongwenPalette dw,
  ) {
    final dwInfo = profile.dongwen;
    final traffic = appState.traffic;
    final tierLabel = switch ((dwInfo?.planTier ?? '').toLowerCase()) {
      'premium' => 'PREMIUM · 三网优化',
      'lite' => 'LITE · 双线直连',
      'phoenix' => 'BASIC · 德国直连',
      _ => dwInfo?.isAdmin == true ? 'ADMIN' : '冬温会员',
    };

    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: dw.surface,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color: dw.isDark
              ? DongwenColors.remuxGold.withValues(alpha: 0.25)
              : dw.hairline,
          width: 0.6,
        ),
        boxShadow: !dw.isDark
            ? [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.05),
                  blurRadius: 16,
                  offset: const Offset(0, 5),
                ),
              ]
            : null,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const DongwenLogoMark(size: 44),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      dwInfo?.displayName?.isNotEmpty == true
                          ? dwInfo!.displayName!
                          : profile.username,
                      style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w700,
                        color: dw.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '$tierLabel${dwInfo?.daysLeft != null ? ' · 剩余 ${dwInfo!.daysLeft} 天' : ''}',
                      style: TextStyle(
                        fontSize: 12.5,
                        color: dw.textMuted,
                      ),
                    ),
                  ],
                ),
              ),
              CupertinoButton(
                padding: const EdgeInsets.all(6),
                minimumSize: Size.zero,
                onPressed: () => appState.refreshDongwenAccount(),
                child: Icon(
                  CupertinoIcons.refresh,
                  size: 19,
                  color: dw.textMuted,
                ),
              ),
            ],
          ),
          if (traffic != null) ...[
            const SizedBox(height: 16),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  '本月流量',
                  style: TextStyle(
                    fontSize: 12.5,
                    color: dw.textMuted,
                  ),
                ),
                Text(
                  '${traffic.usedFormatted} / ${traffic.limitFormatted}',
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                    fontFeatures: const [FontFeature.tabularFigures()],
                    color: dw.textPrimary,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 7),
            ClipRRect(
              borderRadius: BorderRadius.circular(99),
              child: LinearProgressIndicator(
                value: traffic.ratio,
                minHeight: 5,
                backgroundColor: dw.surfaceElevated,
                valueColor: AlwaysStoppedAnimation(dw.accent),
              ),
            ),
          ],
          const SizedBox(height: 16),
          CinemaPressScale(
            pressedScale: 0.975,
            onTap: () => showLineSwitcherSheet(context, appState: appState),
            child: Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(vertical: 12),
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: dw.surfaceElevated,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Text(
                '当前线路：${dwInfo?.activeLine?.name ?? '默认'}  ·  测速与切换',
                style: TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w600,
                  color: dw.textPrimary,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildProfileRow(
    BuildContext context,
    ServerProfile p,
    bool active,
    DongwenPalette dw,
  ) {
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
              color: active ? dw.accent : dw.textMuted,
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    p.name,
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w500,
                      color: dw.textPrimary,
                    ),
                  ),
                  Text(
                    '${p.type.label} · ${p.subtitle}',
                    style: TextStyle(
                      fontSize: 12,
                      color: dw.textMuted,
                    ),
                  ),
                ],
              ),
            ),
            if (active)
              Padding(
                padding: const EdgeInsets.only(right: 6),
                child: Icon(
                  CupertinoIcons.checkmark_alt,
                  color: dw.accent,
                  size: 19,
                ),
              ),
            CupertinoButton(
              padding: const EdgeInsets.all(4),
              minimumSize: Size.zero,
              onPressed: () => appState.removeProfile(p.id),
              child: Icon(
                CupertinoIcons.trash,
                size: 17,
                color: dw.textMuted,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _switchRow({
    required DongwenPalette dw,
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
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w500,
                    color: dw.textPrimary,
                  ),
                ),
                Text(
                  subtitle,
                  style: TextStyle(
                    fontSize: 12,
                    color: dw.textMuted,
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

  Widget _sectionHeader(String title, DongwenPalette dw) {
    return Padding(
      padding: const EdgeInsets.only(left: 12),
      child: Text(
        title,
        style: TextStyle(
          fontSize: 12.5,
          fontWeight: FontWeight.w600,
          color: dw.textMuted,
          letterSpacing: 0.3,
        ),
      ),
    );
  }
}
