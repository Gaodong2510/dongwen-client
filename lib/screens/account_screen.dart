import 'dart:io';

import 'package:flutter/cupertino.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../models/server_profile.dart';
import '../app_version.dart';
import '../providers/app_state.dart';
import '../services/update_service.dart';
import '../widgets/update_dialog.dart';
import '../services/download_service.dart';
import '../theme/dongwen_theme.dart';
import '../widgets/cinema_motion.dart';
import '../widgets/line_switcher_sheet.dart';
import 'changelog_screen.dart';
import 'downloads_screen.dart';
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
                    const SizedBox(height: 24),
                  ],

                  if (!kIsWeb) ...[
                    _sectionHeader('离线缓存', dw),
                    const SizedBox(height: 8),
                    AnimatedBuilder(
                      animation: DownloadService.instance,
                      builder: (context, _) {
                        final svc = DownloadService.instance;
                        final canDl =
                            DownloadService.canDownloadForProfile(profile);
                        final sub = svc.activeCount > 0
                            ? '正在下载 ${svc.activeCount} 项 · 已缓存 ${svc.completedCount} 部 (${DownloadTask.formatBytes(svc.totalCompletedBytes)})'
                            : (svc.completedCount > 0
                                ? '已缓存 ${svc.completedCount} 部影片 · 占用 ${DownloadTask.formatBytes(svc.totalCompletedBytes)}'
                                : (canDl
                                    ? '支持离线缓存、断点续传与断网本地播放'
                                    : 'Basic 档仅限在线观看，Lite / Premium 开放下载'));
                        return _groupedCard(
                          dw,
                          children: [
                            InkWell(
                              borderRadius: BorderRadius.circular(16),
                              onTap: () {
                                Navigator.of(context).push(
                                  CinemaPageRoute<void>(
                                    builder: (_) =>
                                        DownloadsScreen(appState: appState),
                                  ),
                                );
                              },
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 16,
                                  vertical: 13,
                                ),
                                child: Row(
                                  children: [
                                    Icon(
                                      CupertinoIcons.arrow_down_circle_fill,
                                      color: dw.accent,
                                      size: 22,
                                    ),
                                    const SizedBox(width: 14),
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Text(
                                            '离线下载管理',
                                            style: TextStyle(
                                              fontSize: 15,
                                              fontWeight: FontWeight.w500,
                                              color: dw.textPrimary,
                                            ),
                                          ),
                                          Text(
                                            sub,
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
                                    if (svc.activeCount > 0)
                                      Container(
                                        margin: const EdgeInsets.only(right: 8),
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 8,
                                          vertical: 2,
                                        ),
                                        decoration: BoxDecoration(
                                          color:
                                              dw.accent.withValues(alpha: 0.18),
                                          borderRadius:
                                              BorderRadius.circular(99),
                                        ),
                                        child: Text(
                                          '${svc.activeCount}',
                                          style: TextStyle(
                                            fontSize: 11.5,
                                            fontWeight: FontWeight.w700,
                                            color: dw.accent,
                                          ),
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
                          ],
                        );
                      },
                    ),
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
                  _sectionHeader('自研播放引擎与 HDR 原彩（Dongwen Core 3.0）', dw),
                  const SizedBox(height: 8),
                  _groupedCard(
                    dw,
                    children: [
                      Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 12,
                        ),
                        child: Row(
                          children: [
                            Icon(
                              CupertinoIcons.play_rectangle_fill,
                              color: dw.accent,
                              size: 22,
                            ),
                            const SizedBox(width: 14),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    '自研播放内核 · Dongwen Core 3.0',
                                    style: TextStyle(
                                      fontSize: 15,
                                      fontWeight: FontWeight.w600,
                                      color: dw.textPrimary,
                                    ),
                                  ),
                                  Text(
                                    '10-bit HDR 直通 · 杜比视界 P5/P8 RPU 重塑 · 蓝光 ISO 原盘直读',
                                    style: TextStyle(
                                      fontSize: 12,
                                      color: dw.textMuted,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 9,
                                vertical: 3.5,
                              ),
                              decoration: BoxDecoration(
                                gradient: DongwenColors.remuxGradient,
                                borderRadius: BorderRadius.circular(999),
                              ),
                              child: const Text(
                                '自研旗舰',
                                style: TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w800,
                                  color: Color(0xFF1A1205),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                      _sep(dw),
                      _switchRow(
                        dw: dw,
                        icon: CupertinoIcons.bolt_fill,
                        iconColor: const Color(0xFF0A84FF),
                        title: '硬件解码加速',
                        subtitle: '4K HEVC 10-bit P010 / 杜比视界 / 高码蓝光原盘零拷贝硬解',
                        value: settings.hardwareDecode,
                        onChanged: (v) => appState.updateSettings(
                          settings.copyWith(hardwareDecode: v),
                        ),
                      ),
                      _sep(dw),
                      _switchRow(
                        dw: dw,
                        icon: CupertinoIcons.sun_max_fill,
                        iconColor: DongwenColors.remuxGold,
                        title: 'HDR 原片亮度直通',
                        subtitle:
                            'HDR 显示器输出 10-bit PQ / 16-bit scRGB 真实峰值亮度，SDR 自动色调映射',
                        value: settings.hdrPassthrough,
                        onChanged: (v) => appState.updateSettings(
                          settings.copyWith(hdrPassthrough: v),
                        ),
                      ),
                      _sep(dw),
                      _dropdownRow<String>(
                        dw: dw,
                        icon: CupertinoIcons.sparkles,
                        iconColor: const Color(0xFFFF9F0A),
                        title: '杜比视界 P5 / P8 动态重塑',
                        subtitle: '逐帧解析 RPU 多项式与 MMR 曲线，精准还原 IPTPQc2 与 BT.2020 原彩',
                        value: settings.dolbyVisionMode,
                        items: const [
                          DropdownMenuItem(
                            value: 'auto',
                            child: Text('智能 RPU 重塑'),
                          ),
                          DropdownMenuItem(
                            value: 'hardware',
                            child: Text('强制硬解直出'),
                          ),
                          DropdownMenuItem(
                            value: 'software',
                            child: Text('高精度软解'),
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
                        icon: CupertinoIcons.slider_horizontal_3,
                        iconColor: const Color(0xFFFF375F),
                        title: 'HDR 色调映射曲线',
                        subtitle: 'SDR 屏幕或超峰高光采用动态滚降曲线，忠实保留原片暗部与高光层次',
                        value: settings.toneMapping,
                        items: const [
                          DropdownMenuItem(
                            value: 'auto',
                            child: Text('自动 (BT.2446a+RPU)'),
                          ),
                          DropdownMenuItem(
                            value: 'bt.2446a',
                            child: Text('ITU-R BT.2446a'),
                          ),
                          DropdownMenuItem(
                            value: 'spline',
                            child: Text('Spline (保原片亮度)'),
                          ),
                          DropdownMenuItem(value: 'hable', child: Text('Hable 胶片')),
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
                        title: '极速流缓存加速代理',
                        subtitle: 'Infuse 同款连续长流 + 256–512MB 自动磁盘缓存 + 弱网自适应并发',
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
                        subtitle: '联动代理磁盘预读最高 512 MB（REMUX 原盘建议 128–256 MB）',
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
                                value: settings.subtitleFontSize.clamp(14.0, 36.0),
                                min: 14,
                                max: 36,
                                divisions: 22,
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
                        borderRadius: const BorderRadius.vertical(
                          bottom: Radius.circular(16),
                        ),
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
                    ],
                  ),

                  const SizedBox(height: 26),
                  _sectionHeader('官方社区与支持', dw),
                  const SizedBox(height: 8),
                  _groupedCard(
                    dw,
                    children: [
                      InkWell(
                        borderRadius: const BorderRadius.vertical(
                          top: Radius.circular(16),
                        ),
                        onTap: () => _openExternalLink(
                          context,
                          url: 'https://t.me/dongwenMediaHub',
                          label: '冬温 Telegram 群组',
                        ),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 16,
                            vertical: 13,
                          ),
                          child: Row(
                            children: [
                              const Icon(
                                CupertinoIcons.paperplane_fill,
                                color: Color(0xFF2AABEE),
                                size: 21,
                              ),
                              const SizedBox(width: 14),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      '加入冬温 Telegram 群组',
                                      style: TextStyle(
                                        fontSize: 15,
                                        fontWeight: FontWeight.w500,
                                        color: dw.textPrimary,
                                      ),
                                    ),
                                    Text(
                                      't.me/dongwenMediaHub · 交流片源、线路与更新动态',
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
                                CupertinoIcons.arrow_up_right,
                                size: 16,
                                color: dw.textMuted,
                              ),
                            ],
                          ),
                        ),
                      ),
                      _sep(dw),
                      InkWell(
                        onTap: () => _openExternalLink(
                          context,
                          url: 'https://www.dongwen.cc',
                          label: '冬温官方门户',
                        ),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 16,
                            vertical: 13,
                          ),
                          child: Row(
                            children: [
                              Icon(
                                CupertinoIcons.globe,
                                color: dw.gold,
                                size: 21,
                              ),
                              const SizedBox(width: 14),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      '冬温官方门户',
                                      style: TextStyle(
                                        fontSize: 15,
                                        fontWeight: FontWeight.w500,
                                        color: dw.textPrimary,
                                      ),
                                    ),
                                    Text(
                                      'www.dongwen.cc · 套餐续费、公告与帮助中心',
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
                                CupertinoIcons.arrow_up_right,
                                size: 16,
                                color: dw.textMuted,
                              ),
                            ],
                          ),
                        ),
                      ),
                      _sep(dw),
                      AnimatedBuilder(
                        animation: UpdateService.instance,
                        builder: (context, _) {
                          final svc = UpdateService.instance;
                          final subtitle = switch (svc.status) {
                            UpdateStatus.checking => '正在检查更新…',
                            UpdateStatus.downloading => svc.totalBytes > 0
                                ? '正在后台下载 v${svc.manifest?.version ?? ''} (${(svc.progress * 100).round()}%)'
                                : '正在后台下载更新…',
                            UpdateStatus.verifying => '正在校验安装包…',
                            UpdateStatus.readyToRestart =>
                              '新版本 v${svc.manifest?.version ?? ''} 已就绪，点击重启以完成更新',
                            UpdateStatus.readyToInstall ||
                            UpdateStatus.needsPermission =>
                              '新版本 v${svc.manifest?.version ?? ''} 已下载，点击安装',
                            UpdateStatus.available =>
                              '发现新版本 v${svc.manifest?.version ?? ''}，点击查看',
                            _ => '当前版本 v${AppVersion.version} · 点击检查更新',
                          };
                          return InkWell(
                            onTap: () => _handleManualUpdateCheck(context),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 16,
                                vertical: 13,
                              ),
                              child: Row(
                                children: [
                                  Icon(
                                    CupertinoIcons.arrow_down_circle,
                                    color: svc.hasPendingUpdate
                                        ? dw.accent
                                        : dw.textSecondary,
                                    size: 21,
                                  ),
                                  const SizedBox(width: 14),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          '检查更新',
                                          style: TextStyle(
                                            fontSize: 15,
                                            fontWeight: FontWeight.w500,
                                            color: dw.textPrimary,
                                          ),
                                        ),
                                        Text(
                                          subtitle,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            fontSize: 12,
                                            color: svc.hasPendingUpdate
                                                ? dw.accent
                                                : dw.textMuted,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  if (svc.status == UpdateStatus.checking)
                                    const CupertinoActivityIndicator(radius: 8)
                                  else
                                    Icon(
                                      CupertinoIcons.chevron_right,
                                      size: 16,
                                      color: dw.textMuted,
                                    ),
                                ],
                              ),
                            ),
                          );
                        },
                      ),
                      _sep(dw),
                      InkWell(
                        key: const ValueKey('account_changelog'),
                        borderRadius: const BorderRadius.vertical(
                          bottom: Radius.circular(16),
                        ),
                        onTap: () => openChangelogScreen(context),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 16,
                            vertical: 13,
                          ),
                          child: Row(
                            children: [
                              Icon(
                                CupertinoIcons.doc_text,
                                color: dw.textSecondary,
                                size: 21,
                              ),
                              const SizedBox(width: 14),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      '更新日志',
                                      style: TextStyle(
                                        fontSize: 15,
                                        fontWeight: FontWeight.w500,
                                        color: dw.textPrimary,
                                      ),
                                    ),
                                    Text(
                                      '查看各版本的更新与修复内容',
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
                    ],
                  ),

                  const SizedBox(height: 28),
                  Center(
                    child: Text(
                      'Dongwen Player ${AppVersion.version} · Powered by Dongwen Core 3.0',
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

  Future<void> _handleManualUpdateCheck(BuildContext context) async {
    final svc = UpdateService.instance;
    if (!svc.isSupportedPlatform) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('当前平台暂不支持应用内自动更新'),
          behavior: SnackBarBehavior.floating,
        ),
      );
      return;
    }
    if (svc.hasPendingUpdate) {
      await showUpdateDialog(context);
      return;
    }
    await svc.checkForUpdates(silent: false);
    if (!context.mounted) return;
    if (svc.hasPendingUpdate) {
      await showUpdateDialog(context);
    } else if (svc.status == UpdateStatus.upToDate) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('当前已是最新版本 v${AppVersion.version}'),
          behavior: SnackBarBehavior.floating,
        ),
      );
    } else if (svc.status == UpdateStatus.error) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(svc.errorMessage ?? '检查更新失败，请稍后重试'),
          behavior: SnackBarBehavior.floating,
        ),
      );
    }
  }

  Future<void> _openExternalLink(
    BuildContext context, {
    required String url,
    required String label,
  }) async {
    final uri = Uri.parse(url);
    bool launched = false;
    try {
      launched = await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (_) {
      launched = false;
    }
    if (!launched) {
      await Clipboard.setData(ClipboardData(text: url));
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('未能直接打开 $label，已复制链接：$url')),
        );
      }
    }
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
    return GlassSurface(
      borderRadius: BorderRadius.circular(16),
      blur: 22,
      tint: dw.surface,
      borderColor: dw.hairline,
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
