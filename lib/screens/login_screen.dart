import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:url_launcher/url_launcher.dart';

import '../models/server_profile.dart';
import '../providers/app_state.dart';
import '../services/dongwen_api.dart';
import '../services/plex_adapter.dart';
import '../theme/dongwen_theme.dart';

/// 商业级影院登录页：
/// 桌面端采用非对称暗房影院分屏（左侧品牌画幅与规格宣言，右侧液态磨砂登录台）；
/// 默认聚焦冬温官方零配置直连，一键平滑切换 Emby / Jellyfin / Plex。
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
          throw Exception('请输入 X-Plex-Token 或点击下方 Plex 网页授权获取');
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
    final width = MediaQuery.sizeOf(context).width;
    final isWide = width >= 920;

    return Scaffold(
      backgroundColor: DongwenColors.bgDark,
      body: Stack(
        fit: StackFit.expand,
        children: [
          // 电影银幕级暗房光影背景（无廉价渐变球，极克制银幕光晕）
          CustomPaint(painter: _CinemaAmbientPainter()),
          SafeArea(
            child: Stack(
              children: [
                if (isWide)
                  Row(
                    children: [
                      Expanded(
                        flex: 11,
                        child: _buildEditorialShowcase(),
                      ),
                      Expanded(
                        flex: 9,
                        child: Center(
                          child: SingleChildScrollView(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 40,
                              vertical: 32,
                            ),
                            child: ConstrainedBox(
                              constraints: const BoxConstraints(maxWidth: 410),
                              child: _buildAuthCard(),
                            ),
                          ),
                        ),
                      ),
                    ],
                  )
                else
                  Center(
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 22,
                        vertical: 28,
                      ),
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 420),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const DongwenLogoMark(size: 52),
                            const SizedBox(height: 16),
                            const Text(
                              'DONGWEN',
                              style: TextStyle(
                                fontSize: 22,
                                fontWeight: FontWeight.w800,
                                letterSpacing: 5,
                                color: DongwenColors.textDark,
                              ),
                            ),
                            const SizedBox(height: 6),
                            const Text(
                              '私人影院 · 兼容 Emby / Jellyfin / Plex',
                              style: TextStyle(
                                fontSize: 13,
                                color: DongwenColors.textMutedDark,
                              ),
                            ),
                            const SizedBox(height: 28),
                            _buildAuthCard(),
                          ],
                        ),
                      ),
                    ),
                  ),
                if (widget.isModalAdd)
                  Positioned(
                    top: 12,
                    left: 16,
                    child: IconButton(
                      style: IconButton.styleFrom(
                        backgroundColor: const Color(0x18FFFFFF),
                      ),
                      icon: const Icon(Icons.close_rounded, size: 20),
                      onPressed: () => Navigator.of(context).pop(),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildEditorialShowcase() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(72, 56, 48, 56),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          const Row(
            children: [
              DongwenLogoMark(size: 40),
              SizedBox(width: 14),
              Text(
                'DONGWEN',
                style: TextStyle(
                  fontSize: 19,
                  fontWeight: FontWeight.w800,
                  letterSpacing: 5.5,
                  color: DongwenColors.textDark,
                ),
              ),
            ],
          ),
          const SizedBox(height: 44),
          const Text(
            '私人影院，\n本该如此纯粹。',
            style: TextStyle(
              fontSize: 48,
              fontWeight: FontWeight.w800,
              height: 1.18,
              letterSpacing: -1.0,
              color: Colors.white,
            ),
          ),
          const SizedBox(height: 18),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 460),
            child: const Text(
              '无需记忆端口与地址。登录冬温账号即自动同步专属线路与观影进度，同时原生兼容你的所有 Emby、Jellyfin 与 Plex 私人片库。',
              style: TextStyle(
                fontSize: 15,
                height: 1.7,
                color: DongwenColors.textSecondaryDark,
              ),
            ),
          ),
          const SizedBox(height: 44),
          _pillarRow('01', '账号即线路', '自动拉取套餐节点，支持全线测速与播放中无缝切换'),
          const SizedBox(height: 20),
          _pillarRow('02', '原盘级硬件解码', '内置 libmpv 引擎，直出 4K HDR、杜比视界与蓝光 REMUX'),
          const SizedBox(height: 20),
          _pillarRow('03', '一端聚合多服', '原生兼容 Emby / Jellyfin / Plex，多端进度实时同步'),
        ],
      ),
    );
  }

  Widget _pillarRow(String index, String title, String desc) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 2),
          child: Text(
            index,
            style: const TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w700,
              color: DongwenColors.accent,
              letterSpacing: 1,
            ),
          ),
        ),
        const SizedBox(width: 16),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: const TextStyle(
                  fontSize: 14.5,
                  fontWeight: FontWeight.w700,
                  color: DongwenColors.textDark,
                ),
              ),
              const SizedBox(height: 3),
              Text(
                desc,
                style: const TextStyle(
                  fontSize: 13,
                  color: DongwenColors.textMutedDark,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildAuthCard() {
    return GlassSurface(
      borderRadius: BorderRadius.circular(26),
      blur: 32,
      tint: const Color(0xD90E1119),
      borderColor: DongwenColors.hairlineStrong,
      shadow: [
        BoxShadow(
          color: Colors.black.withValues(alpha: 0.65),
          blurRadius: 48,
          offset: const Offset(0, 24),
        ),
      ],
      padding: const EdgeInsets.all(28),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _buildModeSegment(),
          const SizedBox(height: 26),
          AnimatedSwitcher(
            duration: const Duration(milliseconds: 220),
            child: _mode == ServerType.dongwen
                ? _buildDongwenForm()
                : _buildCustomForm(),
          ),
          if (_error != null) ...[
            const SizedBox(height: 16),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
              decoration: BoxDecoration(
                color: DongwenColors.danger.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                  color: DongwenColors.danger.withValues(alpha: 0.3),
                ),
              ),
              child: Text(
                _error!,
                style: const TextStyle(
                  color: DongwenColors.danger,
                  fontSize: 12.5,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildModeSegment() {
    return Container(
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: const Color(0xFF090B10),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: DongwenColors.hairline),
      ),
      child: Row(
        children: ServerType.values.map((t) {
          final active = _mode == t;
          return Expanded(
            child: GestureDetector(
              onTap: () {
                setState(() {
                  _mode = t;
                  _error = null;
                });
              },
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 180),
                curve: Curves.easeOutCubic,
                padding: const EdgeInsets.symmetric(vertical: 9),
                decoration: BoxDecoration(
                  color: active ? Colors.white : Colors.transparent,
                  borderRadius: BorderRadius.circular(10),
                ),
                alignment: Alignment.center,
                child: Text(
                  t == ServerType.dongwen ? '冬温' : t.label,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: active ? FontWeight.w700 : FontWeight.w500,
                    color: active
                        ? DongwenColors.bgDark
                        : DongwenColors.textMutedDark,
                  ),
                ),
              ),
            ),
          );
        }).toList(),
      ),
    );
  }

  Widget _buildDongwenForm() {
    return Column(
      key: const ValueKey('dongwen'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Text(
          '登录冬温账号',
          style: TextStyle(
            fontSize: 20,
            fontWeight: FontWeight.w700,
            letterSpacing: -0.3,
          ),
        ),
        const SizedBox(height: 6),
        const Text(
          '免填服务器地址，登录后自动匹配您的最优线路',
          style: TextStyle(fontSize: 13, color: DongwenColors.textMutedDark),
        ),
        const SizedBox(height: 22),
        TextField(
          controller: _dwUserCtrl,
          textInputAction: TextInputAction.next,
          decoration: const InputDecoration(
            labelText: '用户名或邮箱',
            prefixIcon: Icon(Icons.person_outline_rounded, size: 20),
          ),
        ),
        const SizedBox(height: 14),
        TextField(
          controller: _dwPassCtrl,
          obscureText: _obscure,
          onSubmitted: (_) => _submitDongwen(),
          decoration: InputDecoration(
            labelText: '密码',
            prefixIcon: const Icon(Icons.lock_outline_rounded, size: 20),
            suffixIcon: IconButton(
              icon: Icon(
                _obscure
                    ? Icons.visibility_off_outlined
                    : Icons.visibility_outlined,
                size: 19,
              ),
              onPressed: () => setState(() => _obscure = !_obscure),
            ),
          ),
        ),
        if (_captcha != null) ...[
          const SizedBox(height: 14),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _dwCaptchaCtrl,
                  decoration: const InputDecoration(labelText: '图形验证码'),
                ),
              ),
              const SizedBox(width: 10),
              GestureDetector(
                onTap: _loadCaptcha,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(12),
                  child: Container(
                    width: 112,
                    height: 50,
                    color: Colors.white,
                    alignment: Alignment.center,
                    child: _renderCaptchaSvg(_captcha!.svgDataUri),
                  ),
                ),
              ),
            ],
          ),
        ],
        const SizedBox(height: 24),
        SizedBox(
          height: 50,
          child: ElevatedButton(
            onPressed: _loading ? null : _submitDongwen,
            child: _loading
                ? const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(
                      strokeWidth: 2.2,
                      color: DongwenColors.bgDark,
                    ),
                  )
                : const Text('一键登录冬温'),
          ),
        ),
      ],
    );
  }

  Widget _buildCustomForm() {
    final isPlex = _mode == ServerType.plex;
    return Column(
      key: ValueKey(_mode.name),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          '连接 ${_mode.label}',
          style: const TextStyle(
            fontSize: 20,
            fontWeight: FontWeight.w700,
            letterSpacing: -0.3,
          ),
        ),
        const SizedBox(height: 6),
        Text(
          isPlex
              ? '输入 Plex 服务器地址与 Token，或通过网页快速授权'
              : '支持任意自建或第三方 ${_mode.label} 媒体服务器',
          style:
              const TextStyle(fontSize: 13, color: DongwenColors.textMutedDark),
        ),
        const SizedBox(height: 20),
        TextField(
          controller: _customNameCtrl,
          textInputAction: TextInputAction.next,
          decoration: InputDecoration(
            labelText: '备注名称（可选，如 客厅 ${_mode.label}）',
            prefixIcon: const Icon(Icons.bookmark_border_rounded, size: 20),
          ),
        ),
        const SizedBox(height: 12),
        TextField(
          controller: _customUrlCtrl,
          keyboardType: TextInputType.url,
          textInputAction: TextInputAction.next,
          decoration: InputDecoration(
            labelText: '服务器地址',
            hintText: isPlex
                ? 'https://plex.example.com:32400'
                : 'https://emby.example.com:443',
            prefixIcon: const Icon(Icons.link_rounded, size: 20),
          ),
        ),
        const SizedBox(height: 12),
        if (isPlex) ...[
          TextField(
            controller: _plexTokenCtrl,
            decoration: const InputDecoration(
              labelText: 'X-Plex-Token',
              prefixIcon: Icon(Icons.vpn_key_outlined, size: 20),
            ),
          ),
          const SizedBox(height: 12),
          OutlinedButton.icon(
            onPressed: _startPlexPinAuth,
            icon: const Icon(Icons.open_in_new_rounded, size: 16),
            label: Text(
              _plexPin == null
                  ? '通过 Plex.tv 网页授权获取 Token'
                  : '等待授权完成（代码：${_plexPin!.code}）...',
            ),
            style: OutlinedButton.styleFrom(
              foregroundColor: DongwenColors.accent,
              side: BorderSide(
                color: DongwenColors.accent.withValues(alpha: 0.4),
              ),
              padding: const EdgeInsets.symmetric(vertical: 13),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(999),
              ),
            ),
          ),
        ] else ...[
          TextField(
            controller: _customUserCtrl,
            textInputAction: TextInputAction.next,
            decoration: const InputDecoration(
              labelText: '用户名',
              prefixIcon: Icon(Icons.person_outline_rounded, size: 20),
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _customPassCtrl,
            obscureText: _obscure,
            onSubmitted: (_) => _submitCustom(),
            decoration: InputDecoration(
              labelText: '密码',
              prefixIcon: const Icon(Icons.lock_outline_rounded, size: 20),
              suffixIcon: IconButton(
                icon: Icon(
                  _obscure
                      ? Icons.visibility_off_outlined
                      : Icons.visibility_outlined,
                  size: 19,
                ),
                onPressed: () => setState(() => _obscure = !_obscure),
              ),
            ),
          ),
        ],
        const SizedBox(height: 22),
        SizedBox(
          height: 50,
          child: ElevatedButton(
            onPressed: _loading ? null : _submitCustom,
            child: _loading
                ? const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(
                      strokeWidth: 2.2,
                      color: DongwenColors.bgDark,
                    ),
                  )
                : Text('连接 ${_mode.label} 服务器'),
          ),
        ),
      ],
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
    return const Icon(Icons.refresh, color: Colors.black54);
  }
}

class _CinemaAmbientPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;

    // 左上冷调放映机散射光
    final topGlow = Paint()
      ..shader = RadialGradient(
        center: const Alignment(-0.72, -0.68),
        radius: 1.15,
        colors: [
          const Color(0x28275D8F),
          const Color(0x0D142B47),
          Colors.transparent,
        ],
        stops: const [0.0, 0.45, 1.0],
      ).createShader(rect);
    canvas.drawRect(rect, topGlow);

    // 右下微暖银幕反光
    final bottomGlow = Paint()
      ..shader = RadialGradient(
        center: const Alignment(0.75, 0.85),
        radius: 0.95,
        colors: [
          const Color(0x188C6B3B),
          Colors.transparent,
        ],
      ).createShader(rect);
    canvas.drawRect(rect, bottomGlow);

    // 极细腻建筑感细弧线
    final arcPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 0.8
      ..color = Colors.white.withValues(alpha: 0.045);
    canvas.drawCircle(
      Offset(size.width * 0.12, size.height * 0.48),
      size.height * 0.62,
      arcPaint,
    );
    canvas.drawCircle(
      Offset(size.width * 0.12, size.height * 0.48),
      size.height * 0.86,
      arcPaint,
    );
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}
