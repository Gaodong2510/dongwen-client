/// 客户端内置更新日志。内容只取自 git 提交、GitHub 发布说明和已确认的改动，不编造。
class ChangelogEntry {
  const ChangelogEntry({
    required this.version,
    required this.items,
    this.date,
    this.unreleased = false,
  });

  final String version;
  final String? date;
  final bool unreleased;
  final List<String> items;
}

class AppChangelog {
  AppChangelog._();

  static const List<ChangelogEntry> entries = [
    ChangelogEntry(
      version: '2.2.19',
      date: '2026-12-25',
      items: [
        '片库新增 3D 星空汇聚入场动效与轻景深边缘滚动，进入、切分类与刷新时首屏海报错峰磁吸落位，动效结束后即停帧不增加日常耗电',
        '片库右上角新增「星海漫游」3D 海报空间模式：中心留白双螺旋景深轨道、跟手阻尼前后穿梭、点击海报弹出磨砂快览卡（支持查看详情与直达播放）',
        '星海模式切换 Tab、退到后台或打开快览卡时自动静默停帧，海报解码增加内存尺寸上限以控制功耗与内存占用',
      ],
    ),
    ChangelogEntry(
      version: '2.2.18',
      date: '2026-12-24',
      items: [
        '修复 MDK 内核剧集播完自动连播下一集时黑屏、进度停在 00:00 不动的问题',
        '修复 MDK 内核拖动进度条后画面一帧一帧卡顿的问题',
        '「合集」库现在会显示合集列表，点进合集可打开合集页；查看合集内的影片需要服务端更新，目前尚未上线',
        '新增下拉刷新动画：下拉时显示播放器 logo 与落下的光球，松手后光球落下散成光点',
        '新增本更新日志，可在「我的」页面查看各版本更新内容',
      ],
    ),
    ChangelogEntry(
      version: '2.2.17',
      date: '2026-12-23',
      items: [
        '播放时刷新率优先匹配 24Hz 或 48Hz，没有这两档时使用 120Hz，减少原盘 24 帧影片的顿挫',
        '修复电影详情页「继续播放」与多版本按钮重叠',
        '修复剧集页「第 1 季」与下方集数之间的空白',
        '播放器左上角改为显示影片或剧集自己的 logo，没有 logo 时仍显示片名',
        '修复弹幕透明度调节不起作用',
        '没有中文字幕时，字幕面板提供「AI 双语翻译」入口',
        '注意：AI 翻译目前因服务端缺少字幕提取所需的 ffmpeg 会失败，需等服务端修复',
      ],
    ),
    ChangelogEntry(
      version: '2.2.16',
      date: '2026-12-22',
      items: [
        '新增播放锁屏按钮与简洁的解锁浮层',
      ],
    ),
    ChangelogEntry(
      version: '2.2.15',
      date: '2026-12-22',
      items: [
        '新增应用内更新',
        '统一应用版本号显示',
      ],
    ),
    ChangelogEntry(
      version: '2.2.14',
      date: '2026-12-22',
      items: [
        '播放时降低屏幕刷新率，退出播放后恢复最高刷新率',
      ],
    ),
    ChangelogEntry(
      version: '2.2.13',
      date: '2026-12-22',
      items: [
        '重构线路切换菜单：更紧凑的深色磨砂玻璃样式，去掉标题栏与测速按钮',
        '优化菜单打开与收回的缩放动效，高亮胶囊平滑跟随',
        '自动适配弹出方向：手机向下弹出，电视和宽屏向上弹出',
      ],
    ),
    ChangelogEntry(
      version: '2.2.12',
      date: '2026-12-22',
      items: [
        '修复 MDK 拖动进度条后回弹到片头的问题',
        '修复本地代理断流时 MDK 静默从头重播的问题，并补充读取超时设置',
      ],
    ),
    ChangelogEntry(
      version: '2.2.11',
      date: '2026-12-22',
      items: [
        '修复尾部索引较大的 MP4 一直卡在 00:00 缓冲的问题',
        '修正本地代理的重连与探测参数，加固 MPV、MDK、EXO 播放',
        '修复 EXO 画中画黑屏，支持完播自动连播下一集',
      ],
    ),
    ChangelogEntry(
      version: '2.2.10',
      date: '2026-12-22',
      items: [
        '加固外挂、AI、ASS、PGS 字幕同步与切集后的字幕同步',
      ],
    ),
    ChangelogEntry(
      version: '2.2.9',
      date: '2026-12-22',
      items: [
        '修复 MDK 字幕提前 3–16 秒显示和漏句的问题',
        '新增字幕同步微调（±0.5 秒步进，可一键归零）',
      ],
    ),
    ChangelogEntry(
      version: '2.2.8',
      date: '2026-12-22',
      items: [
        '修复 MDK 拖动进度条丢失、回弹和连续跳转异常',
        '修复 EXO 内核单击屏幕不显示进度条',
      ],
    ),
    ChangelogEntry(
      version: '2.2.7',
      date: '2026-12-22',
      items: [
        '修复拖动进度条无反应、进度卡住的问题',
        '拖动后从精确位置开始读取，减少等待',
        '缓冲进度条恢复显示真实缓冲进度',
        '跳转增加超时保护，避免一次失败锁死后续拖动',
      ],
    ),
    ChangelogEntry(
      version: '2.2.6',
      date: '2026-12-21',
      items: [
        '改用单条连续长流读取，解决冷启动和续播速度慢的问题',
        '新增 256–512MB 临时磁盘缓存',
        '修复播放器顶部实时速度显示偏低',
        '启动时预先准备拉流代理，进入播放更快',
      ],
    ),
    ChangelogEntry(
      version: '2.2.5',
      date: '2026-12-21',
      items: [
        '修复长连接被提前断开导致的速度瓶颈，改为 8MB 分片、8 路并发下载',
        '新增 256–512MB 临时磁盘流缓存，提升 4K 原盘播放稳定性',
        '离线下载升级为 6 路并发',
        '修复求片中心频繁报网络错误',
      ],
    ),
    ChangelogEntry(
      version: '2.2.4',
      date: '2026-12-21',
      items: [
        '优化起播、拖动和三内核播放速度',
        '新增离线下载与本地离线播放',
        '新增官方 Telegram 群组入口',
      ],
    ),
    ChangelogEntry(
      version: '2.2.3',
      date: '2026-12-21',
      items: [
        '修复 MDK 从中间续播时有字幕无画面的黑屏问题',
        '修复 EXO 播放 2 秒后卡死，以及 MDK 播放中误报加载失败',
        '切换内核时使用独立的拉流会话',
      ],
    ),
    ChangelogEntry(
      version: '2.2.2',
      date: '2026-12-21',
      items: [
        '片库与搜索恢复为 3 列大海报',
        '修复三内核卡顿和从中间续播一直缓冲无画面',
      ],
    ),
    ChangelogEntry(
      version: '2.2.1',
      date: '2026-12-21',
      items: [
        '拉流代理移到后台线程，减少播放卡顿',
        '修复从中间续播一直缓冲无画面',
        '退出播放时竖屏切换更平滑',
        '重构详情页规格卡，求片中心改为 3 列',
      ],
    ),
    ChangelogEntry(
      version: '2.2.0',
      date: '2026-12-21',
      items: [
        '新增原生求片中心',
        '管理员可搜片下载并管理求片',
        '调整小海报比例',
      ],
    ),
    ChangelogEntry(
      version: '2.1.0',
      date: '2026-12-21',
      items: [
        '新增 6 路并发拉流加速',
        '修复 ASS 字幕乱码和字号过大',
        '播放时自动横屏',
        '进度条用三种颜色区分未缓冲、已缓冲和已播放',
        '更新为混合色磨砂界面，精简首页布局',
      ],
    ),
    ChangelogEntry(
      version: '2.0.1',
      date: '2026-12-21',
      items: [
        '应用更名为 Dongwen Player',
        '修复安卓安装包签名',
      ],
    ),
    ChangelogEntry(
      version: '2.0.0',
      date: '2026-12-20',
      items: [
        '新增 MDK、EXO、MPV 三内核播放，可在播放中切换',
        '新增画中画和弹幕',
        '默认优先简体中文字幕，支持 AI 双语字幕',
        '重构首页动效',
      ],
    ),
    ChangelogEntry(
      version: '1.3.0',
      date: '2026-12-20',
      items: [
        '修复杜比视界偏色',
        '通过本地拉流代理和播放参数调优，加快起播与拖动',
      ],
    ),
    ChangelogEntry(
      version: '1.2.0',
      date: '2026-12-20',
      items: [
        '重构详情页，新增编码与码率标识、相似影片推荐',
        '新增动画效果，修复浅色模式',
        '分类名称改为艺术字，启用新的播放器图标',
      ],
    ),
    ChangelogEntry(
      version: '1.1.0',
      date: '2026-12-20',
      items: [
        '按 Apple TV / Infuse 8 风格重构纯黑界面',
        '国内移动网络登录时自动切换高速线路',
        '解锁高刷新率',
      ],
    ),
  ];
}
