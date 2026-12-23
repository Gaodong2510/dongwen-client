import 'dart:io';
import 'dart:ui';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import '../app_version.dart';
import '../screens/changelog_screen.dart';
import '../services/update_service.dart';
import '../theme/dongwen_theme.dart';

bool _updateDialogOpen = false;

/// 弹出简洁、契合冬温视觉风格的更新弹窗
Future<void> showUpdateDialog(BuildContext context) async {
  if (_updateDialogOpen) return;
  _updateDialogOpen = true;
  try {
    await showGeneralDialog<void>(
      context: context,
      barrierDismissible: true,
      barrierLabel: '更新提示',
      barrierColor: Colors.black.withValues(alpha: 0.55),
      transitionDuration: const Duration(milliseconds: 220),
      pageBuilder: (ctx, _, __) => const _UpdateDialog(),
      transitionBuilder: (ctx, anim, _, child) {
        final curved =
            CurvedAnimation(parent: anim, curve: Curves.easeOutCubic);
        return FadeTransition(
          opacity: curved,
          child: ScaleTransition(
            scale: Tween<double>(begin: 0.94, end: 1.0).animate(curved),
            child: child,
          ),
        );
      },
    );
  } finally {
    _updateDialogOpen = false;
  }
}

class _UpdateDialog extends StatelessWidget {
  const _UpdateDialog();

  @override
  Widget build(BuildContext context) {
    final dw = context.dw;
    final svc = UpdateService.instance;

    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 380),
          child: Material(
            color: Colors.transparent,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(20),
              child: BackdropFilter(
                filter: ImageFilter.blur(sigmaX: 28, sigmaY: 28),
                child: AnimatedBuilder(
                  animation: svc,
                  builder: (context, _) {
                    final manifest = svc.manifest;
                    final asset = svc.asset;
                    final status = svc.status;

                    final title = switch (status) {
                      UpdateStatus.readyToRestart => '新版本已就绪',
                      UpdateStatus.needsPermission => '需要安装权限',
                      UpdateStatus.downloading => '正在下载更新',
                      UpdateStatus.verifying => '正在校验安装包',
                      UpdateStatus.error => '更新失败',
                      _ => '发现新版本',
                    };

                    final versionLabel = manifest != null
                        ? 'v${AppVersion.version}  →  v${manifest.version}'
                        : 'v${AppVersion.version}';

                    final sizeText = asset?.size != null
                        ? '$versionLabel · ${UpdateService.formatBytes(asset!.size!)}'
                        : versionLabel;

                    return Container(
                      padding: const EdgeInsets.fromLTRB(22, 22, 22, 18),
                      decoration: BoxDecoration(
                        color: dw.glassTint.withValues(alpha: 0.92),
                        borderRadius: BorderRadius.circular(20),
                        border: Border.all(
                          color: dw.hairline,
                          width: 0.8,
                        ),
                      ),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Container(
                                width: 38,
                                height: 38,
                                decoration: BoxDecoration(
                                  gradient: DongwenColors.accentGradient,
                                  borderRadius: BorderRadius.circular(11),
                                ),
                                child: const Icon(
                                  CupertinoIcons.arrow_down_circle_fill,
                                  color: Colors.white,
                                  size: 21,
                                ),
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      title,
                                      style: TextStyle(
                                        fontSize: 17,
                                        fontWeight: FontWeight.w600,
                                        color: dw.textPrimary,
                                      ),
                                    ),
                                    const SizedBox(height: 2),
                                    Text(
                                      sizeText,
                                      style: TextStyle(
                                        fontSize: 12,
                                        color: dw.textMuted,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                          if (manifest != null &&
                              manifest.notes.isNotEmpty) ...[
                            const SizedBox(height: 14),
                            Container(
                              width: double.infinity,
                              constraints:
                                  const BoxConstraints(maxHeight: 140),
                              padding: const EdgeInsets.all(12),
                              decoration: BoxDecoration(
                                color: dw.surface.withValues(alpha: 0.7),
                                borderRadius: BorderRadius.circular(12),
                                border:
                                    Border.all(color: dw.separator, width: 0.5),
                              ),
                              child: SingleChildScrollView(
                                child: Text(
                                  manifest.notes,
                                  style: TextStyle(
                                    fontSize: 13,
                                    height: 1.5,
                                    color: dw.textSecondary,
                                  ),
                                ),
                              ),
                            ),
                          ],
                          if (status == UpdateStatus.downloading) ...[
                            const SizedBox(height: 16),
                            ClipRRect(
                              borderRadius: BorderRadius.circular(4),
                              child: LinearProgressIndicator(
                                value: svc.totalBytes > 0 ? svc.progress : null,
                                minHeight: 5,
                                backgroundColor: dw.separator,
                                valueColor:
                                    AlwaysStoppedAnimation<Color>(dw.accent),
                              ),
                            ),
                            const SizedBox(height: 8),
                            Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                Text(
                                  svc.totalBytes > 0
                                      ? '${UpdateService.formatBytes(svc.receivedBytes)} / ${UpdateService.formatBytes(svc.totalBytes)}'
                                      : UpdateService.formatBytes(
                                          svc.receivedBytes,
                                        ),
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: dw.textMuted,
                                  ),
                                ),
                                if (svc.totalBytes > 0)
                                  Text(
                                    '${(svc.progress * 100).round()}%',
                                    style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w600,
                                      color: dw.textPrimary,
                                    ),
                                  ),
                              ],
                            ),
                          ],
                          if (status == UpdateStatus.verifying) ...[
                            const SizedBox(height: 16),
                            Row(
                              children: [
                                const CupertinoActivityIndicator(radius: 9),
                                const SizedBox(width: 10),
                                Text(
                                  '正在校验安装包完整性…',
                                  style: TextStyle(
                                    fontSize: 13,
                                    color: dw.textSecondary,
                                  ),
                                ),
                              ],
                            ),
                          ],
                          if (status == UpdateStatus.needsPermission) ...[
                            const SizedBox(height: 14),
                            Text(
                              '请先在系统设置中开启「允许安装未知应用」，授权后返回点击继续安装。',
                              style: TextStyle(
                                fontSize: 13,
                                height: 1.45,
                                color: dw.textSecondary,
                              ),
                            ),
                          ],
                          if (status == UpdateStatus.readyToRestart) ...[
                            const SizedBox(height: 14),
                            Text(
                              '新版本已在后台下载并校验完成。点击下方按钮后应用将退出，自动替换文件并重新打开。',
                              style: TextStyle(
                                fontSize: 13,
                                height: 1.45,
                                color: dw.textSecondary,
                              ),
                            ),
                          ],
                          if (status == UpdateStatus.error &&
                              svc.errorMessage != null) ...[
                            const SizedBox(height: 14),
                            Text(
                              svc.errorMessage!,
                              style: const TextStyle(
                                fontSize: 13,
                                height: 1.45,
                                color: DongwenColors.danger,
                              ),
                            ),
                          ],
                          Align(
                            alignment: Alignment.centerLeft,
                            child: TextButton(
                              key: const ValueKey('update_dialog_changelog'),
                              style: TextButton.styleFrom(
                                foregroundColor: dw.accent,
                                minimumSize: const Size(0, 30),
                                padding:
                                    const EdgeInsets.symmetric(horizontal: 4),
                              ),
                              onPressed: () => openChangelogScreen(context),
                              child: const Text(
                                '查看完整更新日志',
                                style: TextStyle(fontSize: 13),
                              ),
                            ),
                          ),
                          const SizedBox(height: 10),
                          _buildActions(context, dw, svc, status),
                        ],
                      ),
                    );
                  },
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildActions(
    BuildContext context,
    DongwenPalette dw,
    UpdateService svc,
    UpdateStatus status,
  ) {
    Widget secondaryBtn(String label, VoidCallback onPressed) {
      return Expanded(
        child: SizedBox(
          height: 40,
          child: TextButton(
            style: TextButton.styleFrom(
              backgroundColor: dw.secondaryBtnBg,
              foregroundColor: dw.secondaryBtnFg,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(11),
              ),
            ),
            onPressed: onPressed,
            child: Text(
              label,
              style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w500),
            ),
          ),
        ),
      );
    }

    Widget primaryBtn(String label, VoidCallback onPressed) {
      return Expanded(
        child: SizedBox(
          height: 40,
          child: TextButton(
            style: TextButton.styleFrom(
              backgroundColor: dw.accent,
              foregroundColor: Colors.white,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(11),
              ),
            ),
            onPressed: onPressed,
            child: Text(
              label,
              style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
            ),
          ),
        ),
      );
    }

    switch (status) {
      case UpdateStatus.available:
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                secondaryBtn('稍后', () => Navigator.of(context).pop()),
                const SizedBox(width: 10),
                primaryBtn(
                  Platform.isAndroid ? '立即更新' : '开始下载',
                  () => svc.downloadUpdate(silent: false),
                ),
              ],
            ),
            if (svc.manifest?.force != true) ...[
              const SizedBox(height: 6),
              TextButton(
                style: TextButton.styleFrom(
                  foregroundColor: dw.textMuted,
                  minimumSize: const Size(0, 30),
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                ),
                onPressed: () async {
                  await svc.ignoreCurrentVersion();
                  if (context.mounted) Navigator.of(context).pop();
                },
                child: const Text('忽略此版本', style: TextStyle(fontSize: 12)),
              ),
            ],
          ],
        );

      case UpdateStatus.downloading:
      case UpdateStatus.verifying:
        return Row(
          children: [
            secondaryBtn('后台下载', () => Navigator.of(context).pop()),
          ],
        );

      case UpdateStatus.needsPermission:
        return Row(
          children: [
            secondaryBtn(
              '前往授权',
              () => svc.openAndroidInstallPermissionSettings(),
            ),
            const SizedBox(width: 10),
            primaryBtn('继续安装', () => svc.installAndroidApk()),
          ],
        );

      case UpdateStatus.readyToInstall:
        return Row(
          children: [
            secondaryBtn('稍后', () => Navigator.of(context).pop()),
            const SizedBox(width: 10),
            primaryBtn('立即安装', () => svc.installAndroidApk()),
          ],
        );

      case UpdateStatus.readyToRestart:
        return Row(
          children: [
            secondaryBtn('稍后', () => Navigator.of(context).pop()),
            const SizedBox(width: 10),
            primaryBtn('重启以完成更新', () => svc.applyDesktopUpdateAndRestart()),
          ],
        );

      case UpdateStatus.error:
        return Row(
          children: [
            secondaryBtn('关闭', () => Navigator.of(context).pop()),
            const SizedBox(width: 10),
            primaryBtn('重试', () {
              if (svc.manifest != null && svc.asset != null) {
                svc.downloadUpdate(silent: false);
              } else {
                svc.checkForUpdates(silent: false);
              }
            }),
          ],
        );

      default:
        return Row(
          children: [
            secondaryBtn('关闭', () => Navigator.of(context).pop()),
          ],
        );
    }
  }
}
