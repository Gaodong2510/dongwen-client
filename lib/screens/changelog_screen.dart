import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import '../app_version.dart';
import '../changelog.dart';
import '../theme/dongwen_theme.dart';
import '../widgets/cinema_motion.dart';

void openChangelogScreen(BuildContext context) {
  Navigator.of(context).push(
    CinemaPageRoute<void>(builder: (_) => const ChangelogScreen()),
  );
}

/// 按版本列出的更新日志
class ChangelogScreen extends StatelessWidget {
  const ChangelogScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final dw = context.dw;
    return Scaffold(
      appBar: AppBar(
        title: const Text('更新日志'),
        leading: IconButton(
          icon: const Icon(CupertinoIcons.back),
          onPressed: () => Navigator.of(context).maybePop(),
        ),
      ),
      body: ListView.separated(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
        itemCount: AppChangelog.entries.length,
        separatorBuilder: (_, __) => const SizedBox(height: 12),
        itemBuilder: (context, index) {
          final e = AppChangelog.entries[index];
          final isCurrent = !e.unreleased && e.version == AppVersion.version;
          return Container(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
            decoration: BoxDecoration(
              color: dw.surface.withValues(alpha: 0.7),
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: dw.separator, width: 0.5),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Text(
                      'v${e.version}',
                      style: TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w700,
                        color: dw.textPrimary,
                      ),
                    ),
                    if (e.unreleased || isCurrent) ...[
                      const SizedBox(width: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 7,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: dw.accent.withValues(alpha: 0.16),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Text(
                          e.unreleased ? '待发布' : '当前版本',
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                            color: dw.accent,
                          ),
                        ),
                      ),
                    ],
                    const Spacer(),
                    if (e.date != null)
                      Text(
                        e.date!,
                        style: TextStyle(fontSize: 12, color: dw.textMuted),
                      ),
                  ],
                ),
                const SizedBox(height: 8),
                for (final item in e.items)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '•  ',
                          style: TextStyle(
                            fontSize: 14,
                            height: 1.45,
                            color: dw.textMuted,
                          ),
                        ),
                        Expanded(
                          child: Text(
                            item,
                            style: TextStyle(
                              fontSize: 14,
                              height: 1.45,
                              color: dw.textSecondary,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          );
        },
      ),
    );
  }
}
