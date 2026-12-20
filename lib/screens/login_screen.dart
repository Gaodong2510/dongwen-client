import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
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

  bool _obscure = true;
  bool _loading = false;
  String? _error;

  PlexPinSession? _plexPin;
  Timer? _plexPollTimer;

  @override
  void dispose() {
    _plexPollTimer?.cancel();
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
    return Scaffold(
      backgroundColor: dw.canvas,
      body: Stack(
        fit: StackFit.expand,
        children: [
          if (dw.isDark)
            const DecoratedBox(
              decoration: BoxDecoration(
                gradient: RadialGradient(
                  center: Alignment(0, -1.05),
                  radius: 1.15,
                  colors: [
                    Color(0x28352A18),
                    Color(0x0A141218),
                    Colors.black,
                  ],
                  stops: [0.0, 0.45, 1.0],
                ),
              ),
            ),
          SafeArea(
            child: Column(
              children: [
                if (widget.isModalAdd)
                  Align(
                    alignment: Alignment.centerLeft,
                    child: CupertinoButton(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 18,
                        vertical: 12,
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

                              CupertinoSlidingSegmentedControl<ServerType>(
                                groupValue: _mode,
                                backgroundColor: dw.isDark
                                    ? DongwenColors.bgGroupedDark
                                    : const Color(0xFFE4E4EA),
                                thumbColor: dw.isDark
                                    ? const Color(0xFF3A3A3C)
                                    : Colors.white,
                                padding: const EdgeInsets.all(3),
                                children: {
                                  ServerType.dongwen:
                                      _SegmentText('冬温', color: dw.textPrimary),
                                  ServerType.emby: _SegmentText(
                                    'Emby',
                                    color: dw.textPrimary,
                                  ),
                                  ServerType.jellyfin: _SegmentText(
                                    'Jellyfin',
                                    color: dw.textPrimary,
                                  ),
                                  ServerType.plex: _SegmentText(
                                    'Plex',
                                    color: dw.textPrimary,
                                  ),
                                },
                                onValueChanged: (v) {
                                  if (v == null) return;
                                  setState(() {
                                    _mode = v;
                                    _error = null;
                                  });
                                },
                              ),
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

                              CinemaPressScale(
                                pressedScale: 0.97,
                                onTap: _loading
                                    ? null
                                    : (_mode == ServerType.dongwen
                                        ? _submitDongwen
                                        : _submitCustom),
                                child: Container(
                                  height: 50,
                                  decoration: BoxDecoration(
                                    color: _loading
                                        ? dw.primaryBtnBg
                                            .withValues(alpha: 0.55)
                                        : dw.primaryBtnBg,
                                    borderRadius: BorderRadius.circular(13),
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

                              if (_mode == ServerType.plex) ...[
                                const SizedBox(height: 12),
                                CupertinoButton(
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
                              ],

                              const SizedBox(height: 26),
                              Text(
                                '支持 4K HDR · 杜比视界 · 蓝光 REMUX · libmpv 硬件解码',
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
            child: TextField(
              controller: _dwUserCtrl,
              textInputAction: TextInputAction.next,
              style: TextStyle(fontSize: 15.5, color: dw.textPrimary),
              decoration: _plainInput('用户名或邮箱', dw),
            ),
          ),
          _rowDivider(dw),
          _groupedRow(
            dw: dw,
            label: '密码',
            child: TextField(
              controller: _dwPassCtrl,
              obscureText: _obscure,
              onSubmitted: (_) => _submitDongwen(),
              style: TextStyle(fontSize: 15.5, color: dw.textPrimary),
              decoration: _plainInput('输入密码', dw),
            ),
            trailing: GestureDetector(
              onTap: () => setState(() => _obscure = !_obscure),
              child: Icon(
                _obscure ? CupertinoIcons.eye_slash : CupertinoIcons.eye,
                size: 19,
                color: dw.textMuted,
              ),
            ),
          ),
          if (_captcha != null) ...[
            _rowDivider(dw),
            _groupedRow(
              dw: dw,
              label: '验证',
              child: TextField(
                controller: _dwCaptchaCtrl,
                style: TextStyle(fontSize: 15.5, color: dw.textPrimary),
                decoration: _plainInput('图形验证码', dw),
              ),
              trailing: GestureDetector(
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
            child: TextField(
              controller: _customNameCtrl,
              textInputAction: TextInputAction.next,
              style: TextStyle(fontSize: 15.5, color: dw.textPrimary),
              decoration: _plainInput('可选，如 客厅 ${_mode.label}', dw),
            ),
          ),
          _rowDivider(dw),
          _groupedRow(
            dw: dw,
            label: '地址',
            child: TextField(
              controller: _customUrlCtrl,
              keyboardType: TextInputType.url,
              textInputAction: TextInputAction.next,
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
              child: TextField(
                controller: _plexTokenCtrl,
                style: TextStyle(fontSize: 15.5, color: dw.textPrimary),
                decoration: _plainInput('X-Plex-Token', dw),
              ),
            )
          else ...[
            _groupedRow(
              dw: dw,
              label: '用户',
              child: TextField(
                controller: _customUserCtrl,
                textInputAction: TextInputAction.next,
                style: TextStyle(fontSize: 15.5, color: dw.textPrimary),
                decoration: _plainInput('用户名', dw),
              ),
            ),
            _rowDivider(dw),
            _groupedRow(
              dw: dw,
              label: '密码',
              child: TextField(
                controller: _customPassCtrl,
                obscureText: _obscure,
                onSubmitted: (_) => _submitCustom(),
                style: TextStyle(fontSize: 15.5, color: dw.textPrimary),
                decoration: _plainInput('输入密码', dw),
              ),
              trailing: GestureDetector(
                onTap: () => setState(() => _obscure = !_obscure),
                child: Icon(
                  _obscure ? CupertinoIcons.eye_slash : CupertinoIcons.eye,
                  size: 19,
                  color: dw.textMuted,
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
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 3),
      child: Row(
        children: [
          SizedBox(
            width: 54,
            child: Text(
              label,
              style: TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w500,
                color: dw.textSecondary,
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

class _SegmentText extends StatelessWidget {
  const _SegmentText(this.text, {required this.color});

  final String text;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 4),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 13,
          fontWeight: FontWeight.w600,
          color: color,
        ),
      ),
    );
  }
}
