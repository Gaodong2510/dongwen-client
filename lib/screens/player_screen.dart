import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../models/media_models.dart';
import '../models/server_profile.dart';
import '../providers/app_state.dart';
import '../theme/dongwen_theme.dart';
import '../widgets/line_switcher_sheet.dart';

enum _DrawerKind { none, audio, subtitle, episodes, speed }

/// 影院级全屏 libmpv 播放器：
/// - 硬件解码（4K HEVC / HDR / 杜比视界 / ASS & PGS 字幕）
/// - 极简自动隐藏 HUD + 右侧毛玻璃抽屉（音轨 / 字幕 / 选集 / 倍速）
/// - 播放中一键无缝切换冬温线路（自动恢复到当前秒数）
/// - 自动上报播放进度到冬温 / Emby / Jellyfin / Plex
class PlayerScreen extends StatefulWidget {
  const PlayerScreen({
    super.key,
    required this.appState,
    required this.item,
    this.initialMediaSourceId,
    this.playlist,
  });

  final AppState appState;
  final MediaItem item;
  final String? initialMediaSourceId;
  final List<MediaItem>? playlist;

  @override
  State<PlayerScreen> createState() => _PlayerScreenState();
}

class _PlayerScreenState extends State<PlayerScreen> {
  late final Player _player;
  late final VideoController _controller;

  late MediaItem _currentItem;
  PlaybackInfoResult? _playbackInfo;
  MediaSourceInfo? _activeSource;

  bool _loading = true;
  String? _error;

  bool _playing = false;
  bool _buffering = true;
  Duration _position = Duration.zero;
  Duration _duration = Duration.zero;
  double _volume = 100;
  double _rate = 1.0;
  bool _longPressBoost = false;
  BoxFit _videoFit = BoxFit.contain;

  bool _controlsVisible = true;
  Timer? _hideTimer;
  Timer? _progressTimer;
  bool _draggingSlider = false;
  double _dragValueMs = 0;

  _DrawerKind _drawer = _DrawerKind.none;
  final List<StreamSubscription<dynamic>> _subs = [];
  final FocusNode _focusNode = FocusNode();

  Tracks _mpvTracks = const Tracks();
  Track _selectedTrack = const Track();

  @override
  void initState() {
    super.initState();
    _currentItem = widget.item;
    final settings = widget.appState.settings;
    _player = Player(
      configuration: PlayerConfiguration(
        bufferSize: settings.bufferSizeMb * 1024 * 1024,
        title: _currentItem.displayTitle,
      ),
    );
    _controller = VideoController(
      _player,
      configuration: VideoControllerConfiguration(
        enableHardwareAcceleration: settings.hardwareDecode,
      ),
    );

    _subs.addAll([
      _player.stream.playing.listen((v) {
        if (mounted) setState(() => _playing = v);
      }),
      _player.stream.buffering.listen((v) {
        if (mounted) setState(() => _buffering = v);
      }),
      _player.stream.position.listen((d) {
        if (mounted && !_draggingSlider) setState(() => _position = d);
      }),
      _player.stream.duration.listen((d) {
        if (mounted) setState(() => _duration = d);
      }),
      _player.stream.volume.listen((v) {
        if (mounted) setState(() => _volume = v);
      }),
      _player.stream.tracks.listen((t) {
        if (mounted) setState(() => _mpvTracks = t);
      }),
      _player.stream.track.listen((t) {
        if (mounted) setState(() => _selectedTrack = t);
      }),
      _player.stream.error.listen((err) {
        if (err.isNotEmpty && mounted) {
          setState(() => _error = err);
        }
      }),
    ]);

    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    _openCurrentItem(
      mediaSourceId: widget.initialMediaSourceId,
      startAt: _currentItem.playbackPosition.inSeconds > 10
          ? _currentItem.playbackPosition
          : null,
    );
    _startProgressReporter();
    _scheduleAutoHide();
  }

  @override
  void dispose() {
    _hideTimer?.cancel();
    _progressTimer?.cancel();
    _reportStoppedSync();
    for (final s in _subs) {
      s.cancel();
    }
    _player.dispose();
    _focusNode.dispose();
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    super.dispose();
  }

  Future<void> _openCurrentItem({
    String? mediaSourceId,
    Duration? startAt,
  }) async {
    final adapter = widget.appState.adapter;
    if (adapter == null) return;

    setState(() {
      _loading = true;
      _error = null;
    });

    try {
      final info = await adapter.getPlaybackInfo(
        _currentItem.id,
        mediaSourceId: mediaSourceId,
      );
      final source = info.primarySource;
      if (source == null || source.streamUrl.isEmpty) {
        throw Exception('未获取到可播放的媒体流地址');
      }

      if (!mounted) return;
      setState(() {
        _playbackInfo = info;
        _activeSource = source;
        _loading = false;
      });

      await _player.open(
        Media(
          source.streamUrl,
          httpHeaders: source.headers,
          start: startAt,
        ),
        play: true,
      );

      if (startAt != null && startAt.inSeconds > 10 && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            duration: const Duration(seconds: 2),
            content: Text('已为您续播至 ${_fmt(startAt)}'),
          ),
        );
      }

      await adapter.reportPlaybackStart(
        itemId: _currentItem.id,
        mediaSourceId: source.id,
        playSessionId: info.playSessionId,
        position: startAt ?? Duration.zero,
      );
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = e.toString().replaceFirst('Exception: ', '');
          _loading = false;
        });
      }
    }
  }

  void _startProgressReporter() {
    _progressTimer = Timer.periodic(const Duration(seconds: 10), (_) {
      final adapter = widget.appState.adapter;
      final info = _playbackInfo;
      final src = _activeSource;
      if (adapter == null || info == null || src == null) return;
      if (_position <= Duration.zero) return;
      adapter.reportPlaybackProgress(
        itemId: _currentItem.id,
        mediaSourceId: src.id,
        playSessionId: info.playSessionId,
        position: _position,
        duration: _duration,
        isPaused: !_playing,
      );
    });
  }

  void _reportStoppedSync() {
    final adapter = widget.appState.adapter;
    final info = _playbackInfo;
    final src = _activeSource;
    if (adapter == null || info == null || src == null) return;
    adapter.reportPlaybackStopped(
      itemId: _currentItem.id,
      mediaSourceId: src.id,
      playSessionId: info.playSessionId,
      position: _position,
      duration: _duration,
    );
  }

  void _scheduleAutoHide() {
    _hideTimer?.cancel();
    if (_drawer != _DrawerKind.none) return;
    _hideTimer = Timer(const Duration(seconds: 4), () {
      if (mounted && _playing && _drawer == _DrawerKind.none) {
        setState(() => _controlsVisible = false);
      }
    });
  }

  void _revealControls() {
    if (!_controlsVisible) {
      setState(() => _controlsVisible = true);
    }
    _scheduleAutoHide();
  }

  Future<void> _seekBy(Duration delta) async {
    final targetMs = (_position + delta)
        .inMilliseconds
        .clamp(0, _duration.inMilliseconds > 0 ? _duration.inMilliseconds : 1 << 30);
    await _player.seek(Duration(milliseconds: targetMs));
    _revealControls();
  }

  Future<void> _switchEpisode(MediaItem nextEp) async {
    _reportStoppedSync();
    setState(() {
      _currentItem = nextEp;
      _drawer = _DrawerKind.none;
    });
    await _openCurrentItem(
      startAt: nextEp.playbackPosition.inSeconds > 10
          ? nextEp.playbackPosition
          : null,
    );
  }

  KeyEventResult _handleKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.space) {
      _player.playOrPause();
      _revealControls();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowRight) {
      _seekBy(const Duration(seconds: 10));
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowLeft) {
      _seekBy(const Duration(seconds: -10));
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowUp) {
      _player.setVolume((_volume + 10).clamp(0, 100));
      _revealControls();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowDown) {
      _player.setVolume((_volume - 10).clamp(0, 100));
      _revealControls();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.escape) {
      if (_drawer != _DrawerKind.none) {
        setState(() => _drawer = _DrawerKind.none);
      } else {
        Navigator.of(context).pop();
      }
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final settings = widget.appState.settings;
    final isDongwen = widget.appState.activeProfile?.type == ServerType.dongwen;

    return Focus(
      focusNode: _focusNode,
      autofocus: true,
      onKeyEvent: _handleKey,
      child: Scaffold(
        backgroundColor: Colors.black,
        body: MouseRegion(
          onHover: (_) => _revealControls(),
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () {
              if (_drawer != _DrawerKind.none) {
                setState(() => _drawer = _DrawerKind.none);
                _scheduleAutoHide();
                return;
              }
              setState(() => _controlsVisible = !_controlsVisible);
              if (_controlsVisible) _scheduleAutoHide();
            },
            onDoubleTap: () {
              _player.playOrPause();
              _revealControls();
            },
            onLongPressStart: (_) {
              _player.setRate(2.0);
              setState(() => _longPressBoost = true);
            },
            onLongPressEnd: (_) {
              _player.setRate(_rate);
              setState(() => _longPressBoost = false);
            },
            child: Stack(
              fit: StackFit.expand,
              children: [
                // libmpv 视频渲染层
                Video(
                  controller: _controller,
                  fit: _videoFit,
                  controls: NoVideoControls,
                  subtitleViewConfiguration: SubtitleViewConfiguration(
                    style: TextStyle(
                      height: 1.35,
                      fontSize: settings.subtitleFontSize,
                      color: Colors.white,
                      fontWeight: FontWeight.w600,
                      shadows: const [
                        Shadow(
                          color: Colors.black,
                          blurRadius: 8,
                          offset: Offset(0, 2),
                        ),
                      ],
                    ),
                    padding: const EdgeInsets.fromLTRB(24, 0, 24, 36),
                  ),
                ),

                // 长按 2x 倍速胶囊提示
                if (_longPressBoost)
                  Positioned(
                    top: 68,
                    left: 0,
                    right: 0,
                    child: Center(
                      child: GlassSurface(
                        borderRadius: BorderRadius.circular(999),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 7,
                        ),
                        child: const Text(
                          '2.0x 倍速播放中',
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w700,
                            color: DongwenColors.accent,
                          ),
                        ),
                      ),
                    ),
                  ),

                // 缓冲 / 加载中
                if (_loading || _buffering)
                  const Center(
                    child: CircularProgressIndicator(
                      strokeWidth: 2.5,
                      color: Colors.white,
                    ),
                  ),

                // 播放错误覆盖层
                if (_error != null) _buildErrorOverlay(),

                // 极简自动隐藏影院 HUD
                IgnorePointer(
                  ignoring: !_controlsVisible,
                  child: AnimatedOpacity(
                    opacity: _controlsVisible ? 1.0 : 0.0,
                    duration: const Duration(milliseconds: 200),
                    child: _buildHudOverlay(isDongwen),
                  ),
                ),

                // 右侧毛玻璃抽屉（音轨 / 字幕 / 选集 / 倍速）
                if (_drawer != _DrawerKind.none) _buildSideDrawer(),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildHudOverlay(bool isDongwen) {
    final totalMs =
        _duration.inMilliseconds > 0 ? _duration.inMilliseconds.toDouble() : 1.0;
    final currentMs = _draggingSlider
        ? _dragValueMs
        : _position.inMilliseconds.toDouble().clamp(0.0, totalMs);

    return Stack(
      children: [
        // 顶部柔和渐暗
        const Positioned(
          top: 0,
          left: 0,
          right: 0,
          height: 110,
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [Color(0xCC000000), Colors.transparent],
              ),
            ),
          ),
        ),

        // 底部柔和渐暗
        const Positioned(
          bottom: 0,
          left: 0,
          right: 0,
          height: 150,
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.bottomCenter,
                end: Alignment.topCenter,
                colors: [Color(0xDD000000), Colors.transparent],
              ),
            ),
          ),
        ),

        // 顶栏
        Positioned(
          top: 0,
          left: 0,
          right: 0,
          child: SafeArea(
            bottom: false,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
              child: Row(
                children: [
                  IconButton(
                    icon: const Icon(
                      Icons.arrow_back_ios_new_rounded,
                      color: Colors.white,
                      size: 20,
                    ),
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          _currentItem.displayTitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w700,
                            color: Colors.white,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          [
                            widget.appState.settings.hardwareDecode
                                ? 'libmpv · 硬解'
                                : 'libmpv · 软解',
                            if (_activeSource?.resolutionTag.isNotEmpty == true)
                              _activeSource!.resolutionTag,
                            if (_activeSource?.videoRangeTag.isNotEmpty == true)
                              _activeSource!.videoRangeTag,
                            if (_activeSource?.sizeLabel.isNotEmpty == true)
                              _activeSource!.sizeLabel,
                          ].join(' · '),
                          style: const TextStyle(
                            fontSize: 11.5,
                            color: DongwenColors.textSecondaryDark,
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (isDongwen)
                    TextButton.icon(
                      onPressed: () async {
                        final resumePos = _position;
                        await showLineSwitcherSheet(
                          context,
                          appState: widget.appState,
                          onSwitched: () {
                            _openCurrentItem(startAt: resumePos);
                          },
                        );
                      },
                      icon: const Icon(
                        Icons.swap_horiz_rounded,
                        size: 17,
                        color: DongwenColors.accent,
                      ),
                      label: Text(
                        widget.appState.activeProfile?.dongwen?.activeLine
                                ?.name ??
                            '切线路',
                        style: const TextStyle(
                          fontSize: 12.5,
                          color: Colors.white,
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),

        // 中央快捷播放控制
        Center(
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              _circleBtn(
                Icons.replay_10_rounded,
                () => _seekBy(const Duration(seconds: -10)),
              ),
              const SizedBox(width: 26),
              _circleBtn(
                _playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
                () {
                  _player.playOrPause();
                  _revealControls();
                },
                size: 38,
                padding: 16,
              ),
              const SizedBox(width: 26),
              _circleBtn(
                Icons.forward_10_rounded,
                () => _seekBy(const Duration(seconds: 10)),
              ),
            ],
          ),
        ),

        // 底栏进度条 + 功能区
        Positioned(
          left: 0,
          right: 0,
          bottom: 0,
          child: SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 14),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      Text(
                        _fmt(Duration(milliseconds: currentMs.round())),
                        style: const TextStyle(
                          fontSize: 12,
                          fontFeatures: [FontFeature.tabularFigures()],
                          color: Colors.white,
                        ),
                      ),
                      Expanded(
                        child: SliderTheme(
                          data: SliderTheme.of(context).copyWith(
                            trackHeight: _draggingSlider ? 5 : 2.8,
                            thumbShape: RoundSliderThumbShape(
                              enabledThumbRadius: _draggingSlider ? 7 : 5,
                            ),
                            activeTrackColor: DongwenColors.accent,
                            inactiveTrackColor: Colors.white24,
                            thumbColor: Colors.white,
                            overlayColor:
                                DongwenColors.accent.withValues(alpha: 0.2),
                          ),
                          child: Slider(
                            value: currentMs.clamp(0, totalMs),
                            min: 0,
                            max: totalMs,
                            onChangeStart: (v) {
                              _hideTimer?.cancel();
                              setState(() {
                                _draggingSlider = true;
                                _dragValueMs = v;
                              });
                            },
                            onChanged: (v) => setState(() => _dragValueMs = v),
                            onChangeEnd: (v) async {
                              setState(() => _draggingSlider = false);
                              await _player.seek(
                                Duration(milliseconds: v.round()),
                              );
                              _scheduleAutoHide();
                            },
                          ),
                        ),
                      ),
                      Text(
                        _fmt(_duration),
                        style: const TextStyle(
                          fontSize: 12,
                          fontFeatures: [FontFeature.tabularFigures()],
                          color: DongwenColors.textSecondaryDark,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 2),
                  Row(
                    children: [
                      IconButton(
                        icon: Icon(
                          _volume == 0
                              ? Icons.volume_off_rounded
                              : Icons.volume_up_rounded,
                          color: Colors.white,
                          size: 20,
                        ),
                        onPressed: () {
                          _player.setVolume(_volume == 0 ? 100 : 0);
                          _revealControls();
                        },
                      ),
                      const Spacer(),
                      if (widget.playlist != null &&
                          widget.playlist!.length > 1)
                        _hudChip('选集', () => _openDrawer(_DrawerKind.episodes)),
                      _hudChip(
                        '${_rate}x',
                        () => _openDrawer(_DrawerKind.speed),
                      ),
                      _hudChip('音轨', () => _openDrawer(_DrawerKind.audio)),
                      _hudChip('字幕', () => _openDrawer(_DrawerKind.subtitle)),
                      _hudChip(
                        _videoFit == BoxFit.contain ? '适应' : '铺满',
                        () {
                          setState(() {
                            _videoFit = _videoFit == BoxFit.contain
                                ? BoxFit.cover
                                : BoxFit.contain;
                          });
                          _revealControls();
                        },
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }

  void _openDrawer(_DrawerKind kind) {
    _hideTimer?.cancel();
    setState(() {
      _drawer = _drawer == kind ? _DrawerKind.none : kind;
      _controlsVisible = true;
    });
  }

  Widget _buildSideDrawer() {
    final title = switch (_drawer) {
      _DrawerKind.audio => '选择音轨',
      _DrawerKind.subtitle => '选择字幕',
      _DrawerKind.episodes => '选集',
      _DrawerKind.speed => '播放倍速',
      _DrawerKind.none => '',
    };

    return Positioned(
      top: 0,
      bottom: 0,
      right: 0,
      width: 310,
      child: GestureDetector(
        onTap: () {}, // 拦截点击穿透
        child: GlassSurface(
          borderRadius: const BorderRadius.horizontal(left: Radius.circular(24)),
          blur: 30,
          tint: const Color(0xDF0A0E16),
          borderColor: DongwenColors.hairlineStrong,
          child: SafeArea(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 16, 12, 12),
                  child: Row(
                    children: [
                      Text(
                        title,
                        style: const TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                          color: Colors.white,
                        ),
                      ),
                      const Spacer(),
                      IconButton(
                        icon: const Icon(Icons.close_rounded, size: 20),
                        onPressed: () {
                          setState(() => _drawer = _DrawerKind.none);
                          _scheduleAutoHide();
                        },
                      ),
                    ],
                  ),
                ),
                const Divider(height: 1),
                Expanded(
                  child: ListView(
                    padding: const EdgeInsets.all(14),
                    children: _drawerChildren(),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  List<Widget> _drawerChildren() {
    switch (_drawer) {
      case _DrawerKind.speed:
        const speeds = [0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0];
        return speeds.map((s) {
          final active = (_rate - s).abs() < 0.01;
          return _drawerTile(
            '${s}x',
            selected: active,
            onTap: () {
              _player.setRate(s);
              setState(() {
                _rate = s;
                _drawer = _DrawerKind.none;
              });
              _scheduleAutoHide();
            },
          );
        }).toList();

      case _DrawerKind.audio:
        final tracks = _mpvTracks.audio
            .where((t) => t.id != 'auto' && t.id != 'no')
            .toList();
        if (tracks.isEmpty) {
          return const [
            Padding(
              padding: EdgeInsets.all(12),
              child: Text(
                '暂无可切换音轨',
                style: TextStyle(color: DongwenColors.textMutedDark),
              ),
            ),
          ];
        }
        return tracks.map((t) {
          final label = [
            if (t.title != null && t.title!.isNotEmpty) t.title!,
            if (t.language != null && t.language!.isNotEmpty)
              t.language!.toUpperCase(),
            if (t.codec != null && t.codec!.isNotEmpty) t.codec!.toUpperCase(),
          ].join(' · ');
          return _drawerTile(
            label.isNotEmpty ? label : '音轨 #${t.id}',
            selected: _selectedTrack.audio.id == t.id,
            onTap: () {
              _player.setAudioTrack(t);
              setState(() => _drawer = _DrawerKind.none);
              _scheduleAutoHide();
            },
          );
        }).toList();

      case _DrawerKind.subtitle:
        final embedded = _mpvTracks.subtitle
            .where((t) => t.id != 'auto' && t.id != 'no')
            .toList();
        final external = (_activeSource?.subtitleTracks ?? const <MediaTrack>[])
            .where((s) => s.deliveryUrl != null && s.deliveryUrl!.isNotEmpty)
            .toList();

        return [
          _drawerTile(
            '关闭字幕',
            selected: _selectedTrack.subtitle.id == 'no',
            onTap: () {
              _player.setSubtitleTrack(SubtitleTrack.no());
              setState(() => _drawer = _DrawerKind.none);
              _scheduleAutoHide();
            },
          ),
          for (final t in embedded)
            _drawerTile(
              [
                '内封',
                if (t.title != null && t.title!.isNotEmpty) t.title!,
                if (t.language != null && t.language!.isNotEmpty)
                  t.language!.toUpperCase(),
              ].join(' · '),
              selected: _selectedTrack.subtitle.id == t.id,
              onTap: () {
                _player.setSubtitleTrack(t);
                setState(() => _drawer = _DrawerKind.none);
                _scheduleAutoHide();
              },
            ),
          for (final ext in external)
            _drawerTile(
              '外挂 · ${ext.displayLabel}',
              selected: false,
              onTap: () {
                _player.setSubtitleTrack(
                  SubtitleTrack.uri(
                    ext.deliveryUrl!,
                    title: ext.title,
                    language: ext.language,
                  ),
                );
                setState(() => _drawer = _DrawerKind.none);
                _scheduleAutoHide();
              },
            ),
        ];

      case _DrawerKind.episodes:
        final eps = widget.playlist ?? const <MediaItem>[];
        return eps.map((ep) {
          final active = ep.id == _currentItem.id;
          return _drawerTile(
            ep.episodeCode.isNotEmpty
                ? '${ep.episodeCode} · ${ep.name}'
                : ep.name,
            selected: active,
            onTap: () => _switchEpisode(ep),
          );
        }).toList();

      case _DrawerKind.none:
        return const [];
    }
  }

  Widget _drawerTile(
    String label, {
    required bool selected,
    required VoidCallback onTap,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            color: selected
                ? DongwenColors.accent.withValues(alpha: 0.16)
                : const Color(0x0EFFFFFF),
            border: Border.all(
              color: selected
                  ? DongwenColors.accent.withValues(alpha: 0.6)
                  : DongwenColors.hairline,
            ),
          ),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  label,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                    color: selected ? DongwenColors.accent : Colors.white,
                  ),
                ),
              ),
              if (selected)
                const Icon(
                  Icons.check_rounded,
                  size: 17,
                  color: DongwenColors.accent,
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _circleBtn(
    IconData icon,
    VoidCallback onTap, {
    double size = 28,
    double padding = 12,
  }) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(999),
        onTap: onTap,
        child: GlassSurface(
          borderRadius: BorderRadius.circular(999),
          blur: 14,
          padding: EdgeInsets.all(padding),
          tint: Colors.black.withValues(alpha: 0.45),
          child: Icon(icon, color: Colors.white, size: size),
        ),
      ),
    );
  }

  Widget _hudChip(String label, VoidCallback onTap) {
    return Padding(
      padding: const EdgeInsets.only(left: 8),
      child: TextButton(
        onPressed: onTap,
        style: TextButton.styleFrom(
          foregroundColor: Colors.white,
          backgroundColor: const Color(0x22FFFFFF),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          minimumSize: Size.zero,
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(10),
          ),
        ),
        child: Text(
          label,
          style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
        ),
      ),
    );
  }

  Widget _buildErrorOverlay() {
    return Center(
      child: GlassSurface(
        borderRadius: BorderRadius.circular(20),
        padding: const EdgeInsets.all(24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 360),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(
                Icons.error_outline_rounded,
                color: DongwenColors.danger,
                size: 40,
              ),
              const SizedBox(height: 12),
              const Text(
                '播放加载失败',
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 6),
              Text(
                _error ?? '',
                textAlign: TextAlign.center,
                style: const TextStyle(
                  fontSize: 12.5,
                  color: DongwenColors.textMutedDark,
                ),
              ),
              const SizedBox(height: 16),
              ElevatedButton.icon(
                onPressed: () => _openCurrentItem(startAt: _position),
                icon: const Icon(Icons.refresh_rounded, size: 18),
                label: const Text('重试播放'),
              ),
            ],
          ),
        ),
      ),
    );
  }

  String _fmt(Duration d) {
    final h = d.inHours;
    final m = d.inMinutes.remainder(60).toString().padLeft(2, '0');
    final s = d.inSeconds.remainder(60).toString().padLeft(2, '0');
    return h > 0 ? '$h:$m:$s' : '$m:$s';
  }
}
