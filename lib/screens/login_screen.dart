import 'dart:async';
import 'dart:convert';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:url_launcher/url_launcher.dart';

import '../models/server_profile.dart';
import '../providers/app_state.dart';
import '../services/dongwen_api.dart';
import '../services/plex_adapter.dart';
import '../theme/dongwen_theme.dart';
import '../widgets/cinema_motion.dart';

/// Apple TV / Infuse 8 原生极简登录页（完整深浅双模式 + 新冬温播放器徽标 + 流畅进场动效）
class LoginScreen extends StatefulWidget {
  const LoginScreen({
    super.key,
    required this.appState,
    this.isModalAdd = false,
  });

  final AppState appState;
  final bool isModalAdd;

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  static const List<ServerType> _modes = [
    ServerType.dongwen,
    ServerType.emby,
    ServerType.jellyfin,
    ServerType.plex,
  ];

  ServerType _mode = ServerType.dongwen;

  final _dwUserCtrl = TextEditingController();
  final _dwPassCtrl = TextEditingController();
  final _dwCaptchaCtrl = TextEditingController();
  DongwenCaptchaChallenge? _captcha;

  final _customNameCtrl = TextEditingController();
  final _customUrlCtrl = TextEditingController();
  final _customUserCtrl = TextEditingController();
  final _customPassCtrl = TextEditingController();
  final _plexTokenCtrl = TextEditingController();

  // Android TV 遥控器方向键 / 桌面键盘完整焦点链（彻底消除 CupertinoSlidingSegmentedControl 上下左右锁死问题）
  late final List<FocusNode> _modeTabNodes;
  final FocusNode _cancelFocus = FocusNode(debugLabel: 'login_cancel');
  final FocusNode _dwUserFocus = FocusNode(debugLabel: 'login_dw_user');
  final FocusNode _dwPassFocus = FocusNode(debugLabel: 'login_dw_pass');
  final FocusNode _dwCaptchaFocus = FocusNode(debugLabel: 'login_dw_captcha');
  final FocusNode _customNameFocus = FocusNode(debugLabel: 'login_custom_name');
  final FocusNode _customUrlFocus = FocusNode(debugLabel: 'login_custom_url');
  final FocusNode _customUserFocus = FocusNode(debugLabel: 'login_custom_user');
  final FocusNode _customPassFocus = FocusNode(debugLabel: 'login_custom_pass');
  final FocusNode _plexTokenFocus = FocusNode(debugLabel: 'login_plex_token');
  final FocusNode _submitFocus = FocusNode(debugLabel: 'login_submit');
  final FocusNode _plexPinFocus = FocusNode(debugLabel: 'login_plex_pin');

  bool _obscure = true;
  bool _loading = false;
  String? _error;

  PlexPinSession? _plexPin;
  Timer? _plexPollTimer;

  @override
  void initState() {
    super.initState();
    _modeTabNodes = List<FocusNode>.generate(
      _modes.length,
      (i) => FocusNode(debugLabel: 'login_mode_${_modes[i].name}'),
    );
    for (final n in _allFocusNodes) {
      n.addListener(_onFocusChanged);
    }
    _attachFieldKeyHandler(_dwUserFocus, up: _activeModeTabNode, down: () => _dwPassFocus);
    _attachFieldKeyHandler(
      _dwPassFocus,
      up: () => _dwUserFocus,
      down: () => _captcha != null ? _dwCaptchaFocus : _submitFocus,
    );
    _attachFieldKeyHandler(_dwCaptchaFocus, up: () => _dwPassFocus, down: () => _submitFocus);
    _attachFieldKeyHandler(_customNameFocus, up: _activeModeTabNode, down: () => _customUrlFocus);
    _attachFieldKeyHandler(
      _customUrlFocus,
      up: () => _customNameFocus,
      down: () => _mode == ServerType.plex ? _plexTokenFocus : _customUserFocus,
    );
    _attachFieldKeyHandler(_customUserFocus, up: () => _customUrlFocus, down: () => _customPassFocus);
    _attachFieldKeyHandler(_customPassFocus, up: () => _customUserFocus, down: () => _submitFocus);
    _attachFieldKeyHandler(_plexTokenFocus, up: () => _customUrlFocus, down: () => _submitFocus);
  }

  Iterable<FocusNode> get _allFocusNodes => [
        ..._modeTabNodes,
        _cancelFocus,
        _dwUserFocus,
        _dwPassFocus,
        _dwCaptchaFocus,
        _customNameFocus,
        _customUrlFocus,
        _customUserFocus,
        _customPassFocus,
        _plexTokenFocus,
        _submitFocus,
        _plexPinFocus,
      ];

  void _onFocusChanged() {
    if (mounted) setState(() {});
  }

  FocusNode _activeModeTabNode() {
    final idx = _modes.indexOf(_mode).clamp(0, _modeTabNodes.length - 1);
    return _modeTabNodes[idx];
  }

  FocusNode _firstInputNodeForCurrentMode() {
    return _mode == ServerType.dongwen ? _dwUserFocus : _customNameFocus;
  }

  FocusNode _lastInputNodeForCurrentMode() {
    if (_mode == ServerType.dongwen) {
      return _captcha != null ? _dwCaptchaFocus : _dwPassFocus;
    }
    if (_mode == ServerType.plex) {
      return _plexTokenFocus;
    }
    return _customPassFocus;
  }

  void _attachFieldKeyHandler(
    FocusNode node, {
    required FocusNode Function() up,
    required FocusNode Function() down,
  }) {
    node.onKeyEvent = (_, KeyEvent event) {
      if (event is! KeyDownEvent) return KeyEventResult.ignored;
      if (event.logicalKey == LogicalKeyboardKey.arrowDown) {
        down().requestFocus();
        return KeyEventResult.handled;
      }
      if (event.logicalKey == LogicalKeyboardKey.arrowUp) {
        up().requestFocus();
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    };
  }

  bool _isActivateKey(LogicalKeyboardKey key) {
    return key == LogicalKeyboardKey.select ||
        key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter ||
        key == LogicalKeyboardKey.space;
  }

  void _selectMode(ServerType next, {bool focusTab = false}) {
    if (_mode != next || _error != null) {
      setState(() {
        _mode = next;
        _error = null;
      });
    }
    if (focusTab) {
      final idx = _modes.indexOf(next);
      if (idx >= 0 && idx < _modeTabNodes.length) {
        _modeTabNodes[idx].requestFocus();
      }
    }
  }

  @override
  void dispose() {
    _plexPollTimer?.cancel();
    for (final n in _allFocusNodes) {
      n.removeListener(_onFocusChanged);
      n.dispose();
    }
    _dwUserCtrl.dispose();
    _dwPassCtrl.dispose();
    _dwCaptchaCtrl.dispose();
    _customNameCtrl.dispose();
    _customUrlCtrl.dispose();
    _customUserCtrl.dispose();
    _customPassCtrl.dispose();
    _plexTokenCtrl.dispose();
    super.dispose();
  }

  Future<void> _submitDongwen() async {
    final u = _dwUserCtrl.text.trim();
    final p = _dwPassCtrl.text;
    if (u.isEmpty || p.isEmpty) {
      setState(() => _error = '请输入冬温账号和密码');
      return;
    }
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      await widget.appState.loginDongwen(
        username: u,
        password: p,
        captchaToken: _captcha?.token,
        captchaCode: _dwCaptchaCtrl.text.trim(),
      );
      if (mounted && widget.isModalAdd) {
        Navigator.of(context).pop(true);
      }
    } on DongwenLoginException catch (e) {
      if (e.captchaRequired) {
        await _loadCaptcha();
      }
      if (mounted) {
        setState(() {
          _error = e.message;
          _loading = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = e.toString();
          _loading = false;
        });
      }
    }
  }

  Future<void> _loadCaptcha() async {
    try {
      final ch = await widget.appState.fetchDongwenCaptcha();
      if (mounted) {
        setState(() {
          _captcha = ch;
          _dwCaptchaCtrl.clear();
        });
      }
    } catch (_) {}
  }

  Future<void> _submitCustom() async {
    final url = _customUrlCtrl.text.trim();
    if (url.isEmpty) {
      setState(() => _error = '请输入服务器地址（例如 https://emby.example.com）');
      return;
    }
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      if (_mode == ServerType.plex) {
        final tok = _plexTokenCtrl.text.trim();
        if (tok.isEmpty) {
          throw Exception('请输入 X-Plex-Token 或通过 Plex.tv 网页授权');
        }
        await widget.appState.addPlexServer(
          serverUrl: url,
          plexToken: tok,
          customName: _customNameCtrl.text.trim(),
        );
      } else {
        final u = _customUserCtrl.text.trim();
        if (u.isEmpty) throw Exception('请输入用户名');
        await widget.appState.addEmbyOrJellyfin(
          type: _mode,
          serverUrl: url,
          username: u,
          password: _customPassCtrl.text,
          customName: _customNameCtrl.text.trim(),
        );
      }
      if (mounted && widget.isModalAdd) {
        Navigator.of(context).pop(true);
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = e.toString().replaceFirst('Exception: ', '');
          _loading = false;
        });
      }
    }
  }

  Future<void> _startPlexPinAuth() async {
    setState(() => _error = null);
    try {
      final pin = await PlexAdapter.createPin(widget.appState.deviceId);
      if (!mounted) return;
      setState(() => _plexPin = pin);
      final uri = Uri.tryParse(pin.authUrl);
      if (uri != null) {
        await launchUrl(uri, mode: LaunchMode.externalApplication);
      }
      _plexPollTimer?.cancel();
      _plexPollTimer = Timer.periodic(const Duration(seconds: 3), (t) async {
        if (!mounted || _plexPin == null) {
          t.cancel();
          return;
        }
        try {
          final tok = await PlexAdapter.pollPinToken(
            _plexPin!.id,
            widget.appState.deviceId,
          );
          if (tok != null && tok.isNotEmpty) {
            t.cancel();
            if (mounted) {
              setState(() {
                _plexTokenCtrl.text = tok;
                _plexPin = null;
              });
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(content: Text('Plex 授权成功，已自动填入 Token')),
              );
            }
          }
        } catch (_) {}
      });
    } catch (e) {
      if (mounted) setState(() => _error = '发起 Plex 授权失败：$e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final dw = context.dw;
    return DongwenAtmosphericCanvas(
      child: Scaffold(
        backgroundColor: Colors.transparent,
        body: Stack(
          fit: StackFit.expand,
          children: [
            SafeArea(
            child: Column(
              children: [
                if (widget.isModalAdd)
                  Align(
                    alignment: Alignment.centerLeft,
                    child: Focus(
                      focusNode: _cancelFocus,
                      onKeyEvent: (_, event) {
                        if (event is! KeyDownEvent) {
                          return KeyEventResult.ignored;
                        }
                        if (event.logicalKey == LogicalKeyboardKey.arrowDown) {
                          _activeModeTabNode().requestFocus();
                          return KeyEventResult.handled;
                        }
                        if (_isActivateKey(event.logicalKey)) {
                          Navigator.of(context).pop();
                          return KeyEventResult.handled;
                        }
                        return KeyEventResult.ignored;
                      },
                      child: Container(
                        margin: const EdgeInsets.only(left: 8, top: 4),
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(10),
                          border: _cancelFocus.hasFocus
                              ? Border.all(color: dw.accent, width: 2)
                              : null,
                        ),
                        child: CupertinoButton(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 10,
                          ),
                          onPressed: () => Navigator.of(context).pop(),
                          child: Text(
                            '取消',
                            style: TextStyle(
                              fontSize: 16,
                              color: dw.accent,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                Expanded(
                  child: Center(
                    child: SingleChildScrollView(
                      physics: const BouncingScrollPhysics(),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 22,
                        vertical: 28,
                      ),
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 400),
                        child: StaggeredEntrance(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              const Center(child: DongwenLogoMark(size: 76)),
                              const SizedBox(height: 18),
                              Text(
                                'DONGWEN PLAYER',
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                  fontSize: 21,
                                  fontWeight: FontWeight.w800,
                                  letterSpacing: 3.4,
                                  color: dw.textPrimary,
                                ),
                              ),
                              const SizedBox(height: 6),
                              Text(
                                _mode == ServerType.dongwen
                                    ? '登录冬温账号，免填地址直连片库'
                                    : '添加 ${_mode.label} 媒体服务器',
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                  fontSize: 13.5,
                                  color: dw.textMuted,
                                ),
                              ),
                              const SizedBox(height: 28),

                              _buildTvFriendlyModeBar(dw),
                              const SizedBox(height: 22),

                              AnimatedSwitcher(
                                duration: const Duration(milliseconds: 220),
                                child: _mode == ServerType.dongwen
                                    ? KeyedSubtree(
                                        key: const ValueKey('form_dw'),
                                        child: _buildDongwenGroupedForm(dw),
                                      )
                                    : KeyedSubtree(
                                        key: ValueKey('form_${_mode.name}'),
                                        child: _buildCustomGroupedForm(dw),
                                      ),
                              ),

                              if (_error != null) ...[
                                const SizedBox(height: 14),
                                Padding(
                                  padding:
                                      const EdgeInsets.symmetric(horizontal: 6),
                                  child: Text(
                                    _error!,
                                    textAlign: TextAlign.center,
                                    style: const TextStyle(
                                      color: DongwenColors.danger,
                                      fontSize: 13,
                                      height: 1.45,
                                    ),
                                  ),
                                ),
                              ],

                              const SizedBox(height: 24),

                              Focus(
                                focusNode: _submitFocus,
                                onKeyEvent: (_, event) {
                                  if (event is! KeyDownEvent) {
                                    return KeyEventResult.ignored;
                                  }
                                  if (event.logicalKey ==
                                      LogicalKeyboardKey.arrowUp) {
                                    _lastInputNodeForCurrentMode()
                                        .requestFocus();
                                    return KeyEventResult.handled;
                                  }
                                  if (event.logicalKey ==
                                      LogicalKeyboardKey.arrowDown) {
                                    if (_mode == ServerType.plex) {
                                      _plexPinFocus.requestFocus();
                                    }
                                    return KeyEventResult.handled;
                                  }
                                  if (_isActivateKey(event.logicalKey)) {
                                    if (!_loading) {
                                      if (_mode == ServerType.dongwen) {
                                        _submitDongwen();
                                      } else {
                                        _submitCustom();
                                      }
                                    }
                                    return KeyEventResult.handled;
                                  }
                                  return KeyEventResult.ignored;
                                },
                                child: CinemaPressScale(
                                  key: const ValueKey('login_submit_btn'),
                                  pressedScale: 0.97,
                                  onTap: _loading
                                      ? null
                                      : (_mode == ServerType.dongwen
                                          ? _submitDongwen
                                          : _submitCustom),
                                  child: AnimatedContainer(
                                    duration: const Duration(milliseconds: 160),
                                    height: 50,
                                    decoration: BoxDecoration(
                                      color: _loading
                                          ? dw.primaryBtnBg
                                              .withValues(alpha: 0.55)
                                          : dw.primaryBtnBg,
                                      borderRadius: BorderRadius.circular(13),
                                      border: _submitFocus.hasFocus
                                          ? Border.all(
                                              color: dw.accent,
                                              width: 2.5,
                                            )
                                          : null,
                                      boxShadow: _submitFocus.hasFocus
                                          ? [
                                              BoxShadow(
                                                color: dw.accent
                                                    .withValues(alpha: 0.55),
                                                blurRadius: 16,
                                                spreadRadius: 1,
                                              ),
                                            ]
                                          : null,
                                    ),
                                    alignment: Alignment.center,
                                    child: _loading
                                        ? CupertinoActivityIndicator(
                                            color: dw.primaryBtnFg,
                                          )
                                        : Text(
                                            _mode == ServerType.dongwen
                                                ? '一键登录冬温'
                                                : '连接 ${_mode.label} 服务器',
                                            style: TextStyle(
                                              color: dw.primaryBtnFg,
                                              fontSize: 16,
                                              fontWeight: FontWeight.w600,
                                            ),
                                          ),
                                  ),
                                ),
                              ),

                              if (_mode == ServerType.plex) ...[
                                const SizedBox(height: 12),
                                Focus(
                                  focusNode: _plexPinFocus,
                                  onKeyEvent: (_, event) {
                                    if (event is! KeyDownEvent) {
                                      return KeyEventResult.ignored;
                                    }
                                    if (event.logicalKey ==
                                        LogicalKeyboardKey.arrowUp) {
                                      _submitFocus.requestFocus();
                                      return KeyEventResult.handled;
                                    }
                                    if (_isActivateKey(event.logicalKey)) {
                                      _startPlexPinAuth();
                                      return KeyEventResult.handled;
                                    }
                                    return KeyEventResult.ignored;
                                  },
                                  child: Container(
                                    decoration: BoxDecoration(
                                      borderRadius: BorderRadius.circular(10),
                                      border: _plexPinFocus.hasFocus
                                          ? Border.all(
                                              color: dw.accent,
                                              width: 1.8,
                                            )
                                          : null,
                                    ),
                                    child: CupertinoButton(
                                      onPressed: _startPlexPinAuth,
                                      child: Text(
                                        _plexPin == null
                                            ? '通过 Plex.tv 网页授权获取 Token'
                                            : '等待网页授权（代码 ${_plexPin!.code}）...',
                                        style: TextStyle(
                                          fontSize: 14,
                                          color: dw.accent,
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ],

                              const SizedBox(height: 26),
                              Text(
                                '支持 4K HDR · 杜比视界 · 蓝光 REMUX · MDK / EXO / MPV 三引擎',
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                  fontSize: 11.5,
                                  color: dw.textFaint,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
      ),
    );
  }

  Widget _buildTvFriendlyModeBar(DongwenPalette dw) {
    const labels = ['冬温', 'Emby', 'Jellyfin', 'Plex'];
    return Container(
      key: const ValueKey('login_mode_bar'),
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: dw.isDark
            ? DongwenColors.bgGroupedDark
            : const Color(0xFFE4E4EA),
        borderRadius: BorderRadius.circular(11),
      ),
      child: Row(
        children: List.generate(_modes.length, (i) {
          final m = _modes[i];
          final node = _modeTabNodes[i];
          final selected = _mode == m;
          final focused = node.hasFocus;
          return Expanded(
            child: Focus(
              focusNode: node,
              onKeyEvent: (_, event) {
                if (event is! KeyDownEvent) return KeyEventResult.ignored;
                final key = event.logicalKey;
                if (key == LogicalKeyboardKey.arrowLeft) {
                  if (i > 0) {
                    _selectMode(_modes[i - 1], focusTab: true);
                  }
                  return KeyEventResult.handled;
                }
                if (key == LogicalKeyboardKey.arrowRight) {
                  if (i < _modes.length - 1) {
                    _selectMode(_modes[i + 1], focusTab: true);
                  }
                  return KeyEventResult.handled;
                }
                // 关键：按方向键「下」直接跳入下方账号/服务器输入框，绝不锁死在登录方式栏内
                if (key == LogicalKeyboardKey.arrowDown) {
                  _firstInputNodeForCurrentMode().requestFocus();
                  return KeyEventResult.handled;
                }
                if (key == LogicalKeyboardKey.arrowUp) {
                  if (widget.isModalAdd) {
                    _cancelFocus.requestFocus();
                  }
                  return KeyEventResult.handled;
                }
                if (_isActivateKey(key)) {
                  if (_mode != m) {
                    _selectMode(m, focusTab: true);
                  } else {
                    _firstInputNodeForCurrentMode().requestFocus();
                  }
                  return KeyEventResult.handled;
                }
                return KeyEventResult.ignored;
              },
              child: GestureDetector(
                key: ValueKey('login_mode_tab_${m.name}'),
                behavior: HitTestBehavior.opaque,
                onTap: () => _selectMode(m),
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 180),
                  curve: Curves.easeOutCubic,
                  padding:
                      const EdgeInsets.symmetric(vertical: 7.5, horizontal: 4),
                  decoration: BoxDecoration(
                    color: selected
                        ? (dw.isDark ? const Color(0xFF3A3A3C) : Colors.white)
                        : Colors.transparent,
                    borderRadius: BorderRadius.circular(8.5),
                    border: focused
                        ? Border.all(color: dw.accent, width: 2)
                        : Border.all(color: Colors.transparent, width: 2),
                    boxShadow: selected
                        ? [
                            BoxShadow(
                              color: Colors.black.withValues(alpha: 0.2),
                              blurRadius: 6,
                              offset: const Offset(0, 1.5),
                            ),
                          ]
                        : null,
                  ),
                  alignment: Alignment.center,
                  child: Text(
                    labels[i],
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight:
                          selected || focused ? FontWeight.w700 : FontWeight.w600,
                      color: selected || focused ? dw.textPrimary : dw.textMuted,
                    ),
                  ),
                ),
              ),
            ),
          );
        }),
      ),
    );
  }

  Widget _buildDongwenGroupedForm(DongwenPalette dw) {
    return Container(
      decoration: BoxDecoration(
        color: dw.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: dw.hairline, width: 0.5),
      ),
      child: Column(
        children: [
          _groupedRow(
            dw: dw,
            label: '账号',
            focused: _dwUserFocus.hasFocus,
            isFirst: true,
            child: TextField(
              key: const ValueKey('login_dw_user_field'),
              controller: _dwUserCtrl,
              focusNode: _dwUserFocus,
              textInputAction: TextInputAction.next,
              onSubmitted: (_) => _dwPassFocus.requestFocus(),
              style: TextStyle(fontSize: 15.5, color: dw.textPrimary),
              decoration: _plainInput('用户名或邮箱', dw),
            ),
          ),
          _rowDivider(dw),
          _groupedRow(
            dw: dw,
            label: '密码',
            focused: _dwPassFocus.hasFocus,
            isLast: _captcha == null,
            child: TextField(
              key: const ValueKey('login_dw_pass_field'),
              controller: _dwPassCtrl,
              focusNode: _dwPassFocus,
              obscureText: _obscure,
              textInputAction: _captcha != null
                  ? TextInputAction.next
                  : TextInputAction.done,
              onSubmitted: (_) => _captcha != null
                  ? _dwCaptchaFocus.requestFocus()
                  : _submitDongwen(),
              style: TextStyle(fontSize: 15.5, color: dw.textPrimary),
              decoration: _plainInput('输入密码', dw),
            ),
            trailing: ExcludeFocus(
              child: GestureDetector(
                onTap: () => setState(() => _obscure = !_obscure),
                child: Icon(
                  _obscure ? CupertinoIcons.eye_slash : CupertinoIcons.eye,
                  size: 19,
                  color: dw.textMuted,
                ),
              ),
            ),
          ),
          if (_captcha != null) ...[
            _rowDivider(dw),
            _groupedRow(
              dw: dw,
              label: '验证',
              focused: _dwCaptchaFocus.hasFocus,
              isLast: true,
              child: TextField(
                key: const ValueKey('login_dw_captcha_field'),
                controller: _dwCaptchaCtrl,
                focusNode: _dwCaptchaFocus,
                textInputAction: TextInputAction.done,
                onSubmitted: (_) => _submitDongwen(),
                style: TextStyle(fontSize: 15.5, color: dw.textPrimary),
                decoration: _plainInput('图形验证码', dw),
              ),
              trailing: ExcludeFocus(
                child: GestureDetector(
                  onTap: _loadCaptcha,
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(8),
                    child: Container(
                      width: 92,
                      height: 36,
                      color: Colors.white,
                      alignment: Alignment.center,
                      child: _renderCaptchaSvg(_captcha!.svgDataUri),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildCustomGroupedForm(DongwenPalette dw) {
    final isPlex = _mode == ServerType.plex;
    return Container(
      decoration: BoxDecoration(
        color: dw.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: dw.hairline, width: 0.5),
      ),
      child: Column(
        children: [
          _groupedRow(
            dw: dw,
            label: '名称',
            focused: _customNameFocus.hasFocus,
            isFirst: true,
            child: TextField(
              key: const ValueKey('login_custom_name_field'),
              controller: _customNameCtrl,
              focusNode: _customNameFocus,
              textInputAction: TextInputAction.next,
              onSubmitted: (_) => _customUrlFocus.requestFocus(),
              style: TextStyle(fontSize: 15.5, color: dw.textPrimary),
              decoration: _plainInput('可选，如 客厅 ${_mode.label}', dw),
            ),
          ),
          _rowDivider(dw),
          _groupedRow(
            dw: dw,
            label: '地址',
            focused: _customUrlFocus.hasFocus,
            child: TextField(
              key: const ValueKey('login_custom_url_field'),
              controller: _customUrlCtrl,
              focusNode: _customUrlFocus,
              keyboardType: TextInputType.url,
              textInputAction: TextInputAction.next,
              onSubmitted: (_) => (isPlex ? _plexTokenFocus : _customUserFocus)
                  .requestFocus(),
              style: TextStyle(fontSize: 15.5, color: dw.textPrimary),
              decoration: _plainInput(
                isPlex ? 'https://plex:32400' : 'https://emby.example.com',
                dw,
              ),
            ),
          ),
          _rowDivider(dw),
          if (isPlex)
            _groupedRow(
              dw: dw,
              label: 'Token',
              focused: _plexTokenFocus.hasFocus,
              isLast: true,
              child: TextField(
                key: const ValueKey('login_plex_token_field'),
                controller: _plexTokenCtrl,
                focusNode: _plexTokenFocus,
                textInputAction: TextInputAction.done,
                onSubmitted: (_) => _submitCustom(),
                style: TextStyle(fontSize: 15.5, color: dw.textPrimary),
                decoration: _plainInput('X-Plex-Token', dw),
              ),
            )
          else ...[
            _groupedRow(
              dw: dw,
              label: '用户',
              focused: _customUserFocus.hasFocus,
              child: TextField(
                key: const ValueKey('login_custom_user_field'),
                controller: _customUserCtrl,
                focusNode: _customUserFocus,
                textInputAction: TextInputAction.next,
                onSubmitted: (_) => _customPassFocus.requestFocus(),
                style: TextStyle(fontSize: 15.5, color: dw.textPrimary),
                decoration: _plainInput('用户名', dw),
              ),
            ),
            _rowDivider(dw),
            _groupedRow(
              dw: dw,
              label: '密码',
              focused: _customPassFocus.hasFocus,
              isLast: true,
              child: TextField(
                key: const ValueKey('login_custom_pass_field'),
                controller: _customPassCtrl,
                focusNode: _customPassFocus,
                obscureText: _obscure,
                textInputAction: TextInputAction.done,
                onSubmitted: (_) => _submitCustom(),
                style: TextStyle(fontSize: 15.5, color: dw.textPrimary),
                decoration: _plainInput('输入密码', dw),
              ),
              trailing: ExcludeFocus(
                child: GestureDetector(
                  onTap: () => setState(() => _obscure = !_obscure),
                  child: Icon(
                    _obscure ? CupertinoIcons.eye_slash : CupertinoIcons.eye,
                    size: 19,
                    color: dw.textMuted,
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _groupedRow({
    required DongwenPalette dw,
    required String label,
    required Widget child,
    Widget? trailing,
    bool focused = false,
    bool isFirst = false,
    bool isLast = false,
  }) {
    final radius = BorderRadius.vertical(
      top: isFirst ? const Radius.circular(13.5) : Radius.zero,
      bottom: isLast ? const Radius.circular(13.5) : Radius.zero,
    );
    return AnimatedContainer(
      duration: const Duration(milliseconds: 140),
      decoration: BoxDecoration(
        color: focused ? dw.accent.withValues(alpha: 0.12) : Colors.transparent,
        borderRadius: radius,
        border: focused
            ? Border.all(color: dw.accent.withValues(alpha: 0.85), width: 1.5)
            : null,
      ),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 3),
      child: Row(
        children: [
          SizedBox(
            width: 54,
            child: Text(
              label,
              style: TextStyle(
                fontSize: 15,
                fontWeight: focused ? FontWeight.w700 : FontWeight.w500,
                color: focused ? dw.accent : dw.textSecondary,
              ),
            ),
          ),
          Expanded(child: child),
          if (trailing != null) ...[
            const SizedBox(width: 8),
            trailing,
          ],
        ],
      ),
    );
  }

  Widget _rowDivider(DongwenPalette dw) {
    return Divider(
      height: 0.5,
      thickness: 0.5,
      indent: 16,
      color: dw.separator,
    );
  }

  InputDecoration _plainInput(String hint, DongwenPalette dw) {
    return InputDecoration(
      hintText: hint,
      hintStyle: TextStyle(
        color: dw.textFaint,
        fontSize: 15,
      ),
      filled: false,
      border: InputBorder.none,
      enabledBorder: InputBorder.none,
      focusedBorder: InputBorder.none,
      contentPadding: const EdgeInsets.symmetric(vertical: 14),
      isDense: true,
    );
  }

  Widget _renderCaptchaSvg(String dataUri) {
    try {
      const marker = 'base64,';
      final idx = dataUri.indexOf(marker);
      if (idx >= 0) {
        final Uint8List bytes =
            base64Decode(dataUri.substring(idx + marker.length));
        return SvgPicture.memory(bytes, fit: BoxFit.contain);
      }
      if (dataUri.trim().startsWith('<svg')) {
        return SvgPicture.string(dataUri, fit: BoxFit.contain);
      }
    } catch (_) {}
    return const Icon(CupertinoIcons.refresh, color: Colors.black54, size: 18);
  }
}
