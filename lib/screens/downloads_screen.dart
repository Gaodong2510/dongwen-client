import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import '../providers/app_state.dart';
import '../services/download_service.dart';
import '../theme/dongwen_theme.dart';
import '../widgets/cinema_motion.dart';
import 'player_screen.dart';

/// 离线缓存与下载管理页（Apple TV / Infuse 磨砂质感 + 断点续传 + 一键离线直播）
class DownloadsScreen extends StatelessWidget {
  const DownloadsScreen({super.key, required this.appState});

  final AppState appState;

  @override
  Widget build(BuildContext context) {
    final dw = context.dw;
    final isWide = MediaQuery.sizeOf(context).width >= 760;
    final headers = appState.adapter?.imageHeaders ?? const <String, String>{};
    final canDownload =
        DownloadService.canDownloadForProfile(appState.activeProfile);

    return DongwenAtmosphericCanvas(
      child: Scaffold(
        backgroundColor: Colors.transparent,
        body: AnimatedBuilder(
          animation: DownloadService.instance,
          builder: (context, _) {
            final svc = DownloadService.instance;
            final active = svc.activeAndPendingTasks;
            final completed = svc.completedTasks;

            return SafeArea(
              bottom: false,
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 780),
                  child: Column(
                    children: [
                      // 顶部导航栏
                      Padding(
                        padding: EdgeInsets.fromLTRB(
                          isWide ? 36 : 14,
                          12,
                          isWide ? 36 : 14,
                          8,
                        ),
                        child: Row(
                          children: [
                            CinemaPressScale(
                              onTap: () => Navigator.of(context).pop(),
                              child: Container(
                                width: 36,
                                height: 36,
                                alignment: Alignment.center,
                                decoration: BoxDecoration(
                                  color: Colors.white.withValues(alpha: 0.08),
                                  shape: BoxShape.circle,
                                  border: Border.all(
                                    color: Colors.white.withValues(alpha: 0.12),
                                    width: 0.6,
                                  ),
                                ),
                                child: Icon(
                                  CupertinoIcons.chevron_left,
                                  size: 18,
                                  color: dw.textPrimary,
                                ),
                              ),
                            ),
                            const SizedBox(width: 14),
                            Expanded(
                              child: Text(
                                '离线下载',
                                style: TextStyle(
                                  fontSize: 24,
                                  fontWeight: FontWeight.w800,
                                  letterSpacing: -0.4,
                                  color: dw.textPrimary,
                                ),
                              ),
                            ),
                            if (completed.isNotEmpty)
                              TextButton(
                                onPressed: () =>
                                    _confirmClearCompleted(context, svc),
                                child: Text(
                                  '清空已缓存',
                                  style: TextStyle(
                                    fontSize: 13,
                                    color: dw.textMuted,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),

                      Expanded(
                        child: ListView(
                          physics: const BouncingScrollPhysics(),
                          padding: EdgeInsets.fromLTRB(
                            isWide ? 36 : 16,
                            8,
                            isWide ? 36 : 16,
                            48,
                          ),
                          children: [
                            _buildStorageSummaryCard(
                              dw,
                              svc,
                              canDownload: canDownload,
                            ),
                            const SizedBox(height: 22),

                            if (active.isEmpty && completed.isEmpty)
                              _buildEmptyState(dw, canDownload: canDownload)
                            else ...[
                              if (active.isNotEmpty) ...[
                                _sectionTitle(
                                  '下载队列 (${active.length})',
                                  dw,
                                ),
                                const SizedBox(height: 10),
                                for (final t in active)
                                  Padding(
                                    padding: const EdgeInsets.only(bottom: 10),
                                    child: _buildTaskCard(
                                      context,
                                      t,
                                      headers,
                                      dw,
                                    ),
                                  ),
                                const SizedBox(height: 16),
                              ],
                              if (completed.isNotEmpty) ...[
                                _sectionTitle(
                                  '已缓存 · 支持离线播放 (${completed.length})',
                                  dw,
                                ),
                                const SizedBox(height: 10),
                                for (final t in completed)
                                  Padding(
                                    padding: const EdgeInsets.only(bottom: 10),
                                    child: _buildTaskCard(
                                      context,
                                      t,
                                      headers,
                                      dw,
                                    ),
                                  ),
                              ],
                            ],
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _buildStorageSummaryCard(
    DongwenPalette dw,
    DownloadService svc, {
    required bool canDownload,
  }) {
    return GlassSurface(
      borderRadius: BorderRadius.circular(18),
      blur: 22,
      tint: dw.surface,
      borderColor: dw.hairline,
      padding: const EdgeInsets.all(18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 42,
                height: 42,
                decoration: BoxDecoration(
                  color: dw.accent.withValues(alpha: 0.16),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(
                  CupertinoIcons.arrow_down_circle_fill,
                  color: dw.accent,
                  size: 22,
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '已缓存 ${svc.completedCount} 部 · 已用 ${DownloadTask.formatBytes(svc.totalCompletedBytes)}',
                      style: TextStyle(
                        fontSize: 15.5,
                        fontWeight: FontWeight.w700,
                        color: dw.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      svc.activeCount > 0
                          ? '正在下载 ${svc.activeCount} 项（支持断点续传与后台续播）'
                          : '已缓存影片支持断网零流量秒开，兼容 MDK / EXO / MPV',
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
          if (!canDownload) ...[
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
              decoration: BoxDecoration(
                color: DongwenColors.warning.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(11),
                border: Border.all(
                  color: DongwenColors.warning.withValues(alpha: 0.3),
                  width: 0.6,
                ),
              ),
              child: const Row(
                children: [
                  Icon(
                    CupertinoIcons.info_circle_fill,
                    size: 16,
                    color: DongwenColors.warning,
                  ),
                  SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      DownloadService.basicTierBlockedMessage,
                      style: TextStyle(
                        fontSize: 12,
                        color: DongwenColors.warning,
                        height: 1.35,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildTaskCard(
    BuildContext context,
    DownloadTask task,
    Map<String, String> headers,
    DongwenPalette dw,
  ) {
    final svc = DownloadService.instance;
    final done = task.status == DownloadStatus.completed;
    final art = task.thumbUrl ?? task.posterUrl;

    return CinemaPressScale(
      pressedScale: 0.985,
      onTap: done
          ? () {
              final offlineItem = svc.toOfflineMediaItem(task);
              Navigator.of(context).push(
                PlayerPageRoute<void>(
                  builder: (_) => PlayerScreen(
                    appState: appState,
                    item: offlineItem,
                  ),
                ),
              );
            }
          : () {
              if (task.status == DownloadStatus.downloading ||
                  task.status == DownloadStatus.queued) {
                svc.pause(task.id);
              } else {
                svc.resume(task.id);
              }
            },
      child: GlassSurface(
        borderRadius: BorderRadius.circular(16),
        blur: 18,
        tint: dw.surface,
        borderColor: done
            ? DongwenColors.success.withValues(alpha: 0.28)
            : dw.hairline,
        padding: const EdgeInsets.all(12),
        child: Row(
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(10),
              child: SizedBox(
                width: 94,
                height: 62,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    if (art != null && art.isNotEmpty)
                      CachedNetworkImage(
                        imageUrl: art,
                        httpHeaders: headers,
                        fit: BoxFit.cover,
                        errorWidget: (_, __, ___) =>
                            Container(color: dw.surfaceElevated),
                      )
                    else
                      Container(
                        color: dw.surfaceElevated,
                        alignment: Alignment.center,
                        child: Icon(
                          CupertinoIcons.film,
                          color: dw.textFaint,
                          size: 22,
                        ),
                      ),
                    if (done)
                      Center(
                        child: Container(
                          padding: const EdgeInsets.all(6),
                          decoration: BoxDecoration(
                            color: Colors.black.withValues(alpha: 0.55),
                            shape: BoxShape.circle,
                          ),
                          child: const Icon(
                            CupertinoIcons.play_fill,
                            size: 14,
                            color: Colors.white,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    task.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 14.5,
                      fontWeight: FontWeight.w700,
                      color: dw.textPrimary,
                    ),
                  ),
                  if (task.subtitle.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: Text(
                        task.subtitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 11.5,
                          color: dw.textMuted,
                        ),
                      ),
                    ),
                  const SizedBox(height: 7),
                  if (!done) ...[
                    ClipRRect(
                      borderRadius: BorderRadius.circular(99),
                      child: LinearProgressIndicator(
                        value: task.totalBytes > 0 ? task.progress : null,
                        minHeight: 4,
                        backgroundColor: Colors.white.withValues(alpha: 0.1),
                        valueColor: AlwaysStoppedAnimation(
                          task.status == DownloadStatus.failed
                              ? DongwenColors.danger
                              : dw.accent,
                        ),
                      ),
                    ),
                    const SizedBox(height: 5),
                  ],
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          task.status == DownloadStatus.failed &&
                                  task.errorMessage != null &&
                                  task.errorMessage!.isNotEmpty
                              ? task.errorMessage!
                              : '${task.displaySize} · ${done ? "点击离线播放" : task.speedLabel}',
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 11.5,
                            fontFeatures: const [FontFeature.tabularFigures()],
                            color: task.status == DownloadStatus.failed
                                ? DongwenColors.danger
                                : (done ? DongwenColors.success : dw.textSecondary),
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(width: 6),
            if (!done)
              IconButton(
                tooltip: task.isActive ? '暂停' : '继续',
                icon: Icon(
                  task.isActive
                      ? CupertinoIcons.pause_circle_fill
                      : CupertinoIcons.play_circle_fill,
                  color: dw.accent,
                  size: 24,
                ),
                onPressed: () {
                  if (task.isActive) {
                    svc.pause(task.id);
                  } else {
                    svc.resume(task.id);
                  }
                },
              ),
            IconButton(
              tooltip: '删除',
              icon: Icon(
                CupertinoIcons.trash,
                color: dw.textMuted,
                size: 19,
              ),
              onPressed: () => svc.remove(task.id),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildEmptyState(DongwenPalette dw, {required bool canDownload}) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 56, horizontal: 20),
      child: Column(
        children: [
          Icon(
            CupertinoIcons.cloud_download,
            size: 46,
            color: dw.textFaint,
          ),
          const SizedBox(height: 14),
          Text(
            '暂无离线缓存影片',
            style: TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w700,
              color: dw.textPrimary,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            canDownload
                ? '在任意影片详情页或剧集列表点击下载图标，即可缓存到本地离线观看'
                : '升级 Lite / Premium 套餐或添加自建媒体库即可开启离线下载',
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 13,
              color: dw.textMuted,
              height: 1.5,
            ),
          ),
        ],
      ),
    );
  }

  Widget _sectionTitle(String title, DongwenPalette dw) {
    return Padding(
      padding: const EdgeInsets.only(left: 4),
      child: Text(
        title,
        style: TextStyle(
          fontSize: 13,
          fontWeight: FontWeight.w700,
          color: dw.textMuted,
          letterSpacing: 0.2,
        ),
      ),
    );
  }

  Future<void> _confirmClearCompleted(
    BuildContext context,
    DownloadService svc,
  ) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) {
        final dw = ctx.dw;
        return AlertDialog(
          backgroundColor: dw.surface,
          title: Text(
            '清空全部已缓存影片？',
            style: TextStyle(color: dw.textPrimary, fontSize: 17),
          ),
          content: Text(
            '将删除本地 ${svc.completedCount} 个已缓存视频文件，释放 ${DownloadTask.formatBytes(svc.totalCompletedBytes)} 存储空间。',
            style: TextStyle(color: dw.textMuted, fontSize: 13.5),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('取消'),
            ),
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: DongwenColors.danger,
              ),
              onPressed: () => Navigator.of(ctx).pop(true),
              child: const Text('确认删除'),
            ),
          ],
        );
      },
    );
    if (ok == true) {
      await svc.clearCompleted();
    }
  }
}
