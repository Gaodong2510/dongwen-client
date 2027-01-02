import 'dart:async';

import 'package:flutter/foundation.dart';

import '../models/media_models.dart';
import '../models/server_profile.dart';
import '../services/dongwen_api.dart';
import '../services/download_service.dart';
import '../services/emby_jellyfin_adapter.dart';
import '../services/media_adapter.dart';
import '../services/plex_adapter.dart';
import '../services/storage_service.dart';
import '../services/stream_proxy.dart';

/// 全局应用状态：多服管理、冬温官方账号 & 线路测速切换、播放器偏好
class AppState extends ChangeNotifier {
  AppState({
    StorageService? storage,
    DongwenPortalApi? dongwenApi,
  })  : _storage = storage ?? StorageService(),
        _dongwenApi = dongwenApi ?? DongwenPortalApi();

  final StorageService _storage;
  final DongwenPortalApi _dongwenApi;

  bool _initialized = false;
  bool get initialized => _initialized;

  String _deviceId = 'dw-device';
  String get deviceId => _deviceId;

  List<ServerProfile> _profiles = [];
  List<ServerProfile> get profiles => List.unmodifiable(_profiles);

  String? _activeProfileId;
  ServerProfile? get activeProfile {
    if (_profiles.isEmpty) return null;
    if (_activeProfileId != null) {
      for (final p in _profiles) {
        if (p.id == _activeProfileId) return p;
      }
    }
    return _profiles.first;
  }

  MediaServerAdapter? _adapter;
  MediaServerAdapter? get adapter => _adapter;

  /// 当前账号是否可播放 DIY 专区（管理员或三网优化套餐为 true，普通套餐仅预览）
  bool get canPlayDiy => activeProfile?.hasPremiumAccess ?? true;

  PlayerSettings _settings = const PlayerSettings();
  PlayerSettings get settings => _settings;

  TrafficSummary? _traffic;
  TrafficSummary? get traffic => _traffic;

  /// lineKey -> latency in ms (-1 means unreachable)
  final Map<String, int> _lineLatencies = {};
  Map<String, int> get lineLatencies => Map.unmodifiable(_lineLatencies);

  bool _pingingLines = false;
  bool get pingingLines => _pingingLines;

  int _sessionEpoch = 0;
  int get sessionEpoch => _sessionEpoch;

  List<MediaLibrary> _cachedLibraries = const [];
  List<MediaLibrary> get cachedLibraries => _cachedLibraries;

  void updateCachedLibraries(List<MediaLibrary> libs) {
    _cachedLibraries = List.unmodifiable(libs);
  }

  Future<void> init() async {
    _deviceId = await _storage.getOrCreateDeviceId();
    _settings = await _storage.loadPlayerSettings();
    _profiles = await _storage.loadProfiles();
    _activeProfileId = await _storage.loadActiveProfileId();
    _rebuildAdapter();
    unawaited(DownloadService.instance.init());
    if (!kIsWeb) {
      // 提前拉起后台流代理 Isolate，消除首次点击播放时的 Isolate 冷启动延迟
      unawaited(StreamProxy.instance.ensureStarted().catchError((_) => 0));
    }
    _initialized = true;
    notifyListeners();

    if (activeProfile?.type == ServerType.dongwen) {
      unawaited(refreshDongwenAccount());
      unawaited(
        Future<void>.delayed(
          const Duration(milliseconds: 2500),
          pingAllDongwenLines,
        ),
      );
    }
  }

  void _rebuildAdapter() {
    _cachedLibraries = const [];
    final p = activeProfile;
    if (p == null) {
      _adapter = null;
      return;
    }
    if (p.type == ServerType.plex) {
      _adapter = PlexAdapter(profile: p, clientId: _deviceId);
    } else {
      _adapter = EmbyJellyfinAdapter(profile: p, deviceId: _deviceId);
    }
  }

  static const List<DongwenLine> _fallbackLines = [
    DongwenLine(
      key: 'premium',
      name: '三网优化线路',
      url: 'https://cdn.dongwen.cc',
      hint: '国内三网低延迟优化',
    ),
    DongwenLine(
      key: 'lite',
      name: '春川直连线路',
      url: 'https://stream.dongwen.cc',
      hint: '韩国春川直连',
    ),
    DongwenLine(
      key: 'phoenix',
      name: '德国直连线路',
      url: 'https://de.dongwen.cc',
      hint: '德国主节点 · 含 REMUX 原盘',
    ),
  ];

  /// 冬温官方一键登录：免填服务器地址，自动拉取套餐线路并认证首选线路。
  /// 当国内移动 4G/5G 晚高峰直连德国主站超时时，自动容灾直连三网优化 / 春川高速节点完成认证。
  Future<ServerProfile> loginDongwen({
    required String username,
    required String password,
    String? captchaToken,
    String? captchaCode,
  }) async {
    DongwenAccountMeta? meta;
    DongwenLoginException? portalNetErr;
    try {
      meta = await _dongwenApi.login(
        username: username,
        password: password,
        captchaToken: captchaToken,
        captchaCode: captchaCode,
      );
    } on DongwenLoginException catch (e) {
      if (!e.isNetworkError || e.captchaRequired) {
        rethrow;
      }
      portalNetErr = e;
    }

    final lines = (meta != null && meta.lines.isNotEmpty)
        ? meta.lines
        : _fallbackLines;

    // 优先认证首选线路，如不可达或无权限（403）则自动尝试后续线路
    DongwenLine? chosenLine;
    AuthResult? auth;
    int? lastStatus;
    for (final line in lines) {
      try {
        auth = await EmbyJellyfinAdapter.authenticate(
          serverUrl: line.url,
          serverType: ServerType.dongwen,
          username: (meta != null && meta.username.isNotEmpty)
              ? meta.username
              : username.trim(),
          password: password,
          deviceId: _deviceId,
        );
        chosenLine = line;
        break;
      } catch (e) {
        final msg = e.toString();
        if (msg.contains('401')) {
          lastStatus = 401;
          break;
        }
        if (msg.contains('403')) {
          lastStatus = 403;
        }
      }
    }

    if (chosenLine == null || auth == null) {
      if (lastStatus == 401) {
        throw DongwenLoginException('用户名或密码错误');
      }
      if (lastStatus == 403) {
        throw DongwenLoginException('当前账号暂无可用播放线路或套餐已到期');
      }
      throw DongwenLoginException(
        portalNetErr?.message ?? '连接冬温播放节点超时，请检查当前网络后重试',
      );
    }

    final effectiveMeta = (meta ??
            DongwenAccountMeta(
              portalToken: '',
              username: auth.username,
              lines: _fallbackLines,
              activeLineKey: chosenLine.key,
            ))
        .copyWith(activeLineKey: chosenLine.key);

    final profileId = 'dongwen_${effectiveMeta.username.toLowerCase()}';
    final profile = ServerProfile(
      id: profileId,
      name: '冬温 · ${chosenLine.name}',
      type: ServerType.dongwen,
      serverUrl: chosenLine.url,
      accessToken: auth.accessToken,
      userId: auth.userId,
      username: auth.username,
      password: password,
      dongwen: effectiveMeta,
      lineTokens: {chosenLine.key: auth.accessToken},
      lineUserIds: {chosenLine.key: auth.userId},
    );

    await _upsertAndActivate(profile);
    unawaited(refreshDongwenAccount());
    unawaited(
      Future<void>.delayed(
        const Duration(milliseconds: 2500),
        pingAllDongwenLines,
      ),
    );
    return profile;
  }

  Future<DongwenCaptchaChallenge> fetchDongwenCaptcha() =>
      _dongwenApi.fetchLoginCaptcha();

  /// 添加自定义 Emby / Jellyfin 服务器
  Future<ServerProfile> addEmbyOrJellyfin({
    required ServerType type,
    required String serverUrl,
    required String username,
    required String password,
    String? customName,
  }) async {
    final normalized = _normalizeUrl(serverUrl);
    final auth = await EmbyJellyfinAdapter.authenticate(
      serverUrl: normalized,
      serverType: type,
      username: username,
      password: password,
      deviceId: _deviceId,
    );
    final id =
        '${type.name}_${Uri.tryParse(normalized)?.host ?? normalized}_${auth.userId}';
    final profile = ServerProfile(
      id: id,
      name: (customName != null && customName.trim().isNotEmpty)
          ? customName.trim()
          : (auth.serverName.isNotEmpty ? auth.serverName : type.label),
      type: type,
      serverUrl: normalized,
      accessToken: auth.accessToken,
      userId: auth.userId,
      username: auth.username,
    );
    await _upsertAndActivate(profile);
    return profile;
  }

  /// 添加自定义 Plex 服务器（支持直接填写 X-Plex-Token 或 Plex PIN 授权后得到的 Token）
  Future<ServerProfile> addPlexServer({
    required String serverUrl,
    required String plexToken,
    String? customName,
  }) async {
    final normalized = _normalizeUrl(serverUrl);
    final auth = await PlexAdapter.verifyToken(
      serverUrl: normalized,
      plexToken: plexToken,
      clientId: _deviceId,
    );
    final id = 'plex_${Uri.tryParse(normalized)?.host ?? normalized}_${auth.userId}';
    final profile = ServerProfile(
      id: id,
      name: (customName != null && customName.trim().isNotEmpty)
          ? customName.trim()
          : auth.serverName,
      type: ServerType.plex,
      serverUrl: normalized,
      accessToken: auth.accessToken,
      userId: auth.userId,
      username: auth.username,
    );
    await _upsertAndActivate(profile);
    return profile;
  }

  /// 一键切换冬温线路（自动复用缓存 Token，或用凭据静默签发目标线路 Token）
  Future<void> switchDongwenLine(DongwenLine targetLine) async {
    final cur = activeProfile;
    if (cur == null || cur.type != ServerType.dongwen || cur.dongwen == null) {
      return;
    }
    if (cur.dongwen!.activeLineKey == targetLine.key &&
        cur.normalizedUrl == targetLine.url) {
      return;
    }

    String? tok = cur.lineTokens[targetLine.key];
    String? uid = cur.lineUserIds[targetLine.key];

    if (tok == null || tok.isEmpty || uid == null || uid.isEmpty) {
      final pw = cur.password;
      if (pw == null || pw.isEmpty) {
        throw Exception('切换新线路需要重新登录冬温账号以签发线路凭证');
      }
      final auth = await EmbyJellyfinAdapter.authenticate(
        serverUrl: targetLine.url,
        serverType: ServerType.dongwen,
        username: cur.dongwen!.username.isNotEmpty
            ? cur.dongwen!.username
            : cur.username,
        password: pw,
        deviceId: _deviceId,
      );
      tok = auth.accessToken;
      uid = auth.userId;
    }

    final updated = cur.copyWith(
      name: '冬温 · ${targetLine.name}',
      serverUrl: targetLine.url,
      accessToken: tok,
      userId: uid,
      dongwen: cur.dongwen!.copyWith(activeLineKey: targetLine.key),
      lineTokens: {...cur.lineTokens, targetLine.key: tok},
      lineUserIds: {...cur.lineUserIds, targetLine.key: uid},
    );
    await _upsertAndActivate(updated);
  }

  /// 供求片等门户接口在遇到 401 时无感重签最新门户 JWT，避免客户端频繁掉线报错
  Future<String?> refreshDongwenPortalToken() async {
    final cur = activeProfile;
    if (cur == null || cur.type != ServerType.dongwen) return null;
    final pw = cur.password;
    if (pw == null || pw.isEmpty) return null;
    try {
      final hydrated = await _dongwenApi.login(
        username: cur.dongwen?.username.isNotEmpty == true
            ? cur.dongwen!.username
            : cur.username,
        password: pw,
      );
      if (hydrated.portalToken.isEmpty) return null;
      final activeKey = cur.dongwen?.activeLineKey;
      final keepKey = hydrated.lines.any((l) => l.key == activeKey)
          ? activeKey
          : (hydrated.lines.isNotEmpty ? hydrated.lines.first.key : null);
      final updated = cur.copyWith(
        dongwen: hydrated.copyWith(activeLineKey: keepKey),
      );
      final idx = _profiles.indexWhere((p) => p.id == cur.id);
      if (idx >= 0) {
        _profiles[idx] = updated;
        await _storage.saveProfiles(_profiles);
        notifyListeners();
      }
      return hydrated.portalToken;
    } catch (_) {
      return null;
    }
  }

  Future<void> refreshDongwenAccount() async {
    final cur = activeProfile;
    if (cur == null || cur.type != ServerType.dongwen || cur.dongwen == null) {
      _traffic = null;
      notifyListeners();
      return;
    }
    var portalToken = cur.dongwen!.portalToken;
    if (portalToken.isEmpty) {
      final pw = cur.password;
      if (pw == null || pw.isEmpty) return;
      try {
        final hydrated = await _dongwenApi.login(
          username: cur.username,
          password: pw,
        );
        portalToken = hydrated.portalToken;
        final activeKey = cur.dongwen!.activeLineKey;
        final keepKey = hydrated.lines.any((l) => l.key == activeKey)
            ? activeKey
            : (hydrated.lines.isNotEmpty ? hydrated.lines.first.key : null);
        final updated = cur.copyWith(
          dongwen: hydrated.copyWith(activeLineKey: keepKey),
        );
        final idx = _profiles.indexWhere((p) => p.id == cur.id);
        if (idx >= 0) {
          _profiles[idx] = updated;
          await _storage.saveProfiles(_profiles);
        }
      } catch (_) {
        return;
      }
    }

    try {
      final latestMeta = await _dongwenApi.refreshMe(portalToken);
      final activeKey = cur.dongwen!.activeLineKey;
      final keepKey = latestMeta.lines.any((l) => l.key == activeKey)
          ? activeKey
          : (latestMeta.lines.isNotEmpty ? latestMeta.lines.first.key : null);
      final updated = cur.copyWith(
        dongwen: latestMeta.copyWith(activeLineKey: keepKey),
      );
      final idx = _profiles.indexWhere((p) => p.id == cur.id);
      if (idx >= 0) {
        _profiles[idx] = updated;
        await _storage.saveProfiles(_profiles);
      }
    } catch (_) {}

    final t = await _dongwenApi.fetchTraffic(portalToken);
    if (t != null) {
      _traffic = t;
    }
    notifyListeners();
  }

  Future<void> pingAllDongwenLines() async {
    final cur = activeProfile;
    final lines = cur?.dongwen?.lines ?? const <DongwenLine>[];
    if (lines.isEmpty || _pingingLines) return;
    _pingingLines = true;
    notifyListeners();
    try {
      await Future.wait(
        lines.map((line) async {
          final ms = await _dongwenApi.pingLine(line);
          _lineLatencies[line.key] = ms ?? -1;
        }),
      );
    } finally {
      _pingingLines = false;
      notifyListeners();
    }
  }

  Future<void> selectProfile(String profileId) async {
    if (_activeProfileId == profileId) return;
    _activeProfileId = profileId;
    _traffic = null;
    _lineLatencies.clear();
    _sessionEpoch++;
    _rebuildAdapter();
    await _storage.saveActiveProfileId(_activeProfileId);
    notifyListeners();

    if (activeProfile?.type == ServerType.dongwen) {
      unawaited(refreshDongwenAccount());
      unawaited(
        Future<void>.delayed(
          const Duration(milliseconds: 2500),
          pingAllDongwenLines,
        ),
      );
    }
  }

  Future<void> removeProfile(String profileId) async {
    _profiles.removeWhere((p) => p.id == profileId);
    if (_activeProfileId == profileId) {
      _activeProfileId = _profiles.isNotEmpty ? _profiles.first.id : null;
      _traffic = null;
      _lineLatencies.clear();
      _sessionEpoch++;
    }
    _rebuildAdapter();
    await _storage.saveProfiles(_profiles);
    await _storage.saveActiveProfileId(_activeProfileId);
    notifyListeners();
  }

  Future<void> updateSettings(PlayerSettings next) async {
    _settings = next;
    await _storage.savePlayerSettings(next);
    notifyListeners();
  }

  Future<void> _upsertAndActivate(ServerProfile profile) async {
    final idx = _profiles.indexWhere((p) => p.id == profile.id);
    if (idx >= 0) {
      _profiles[idx] = profile;
    } else {
      _profiles.insert(0, profile);
    }
    _activeProfileId = profile.id;
    _sessionEpoch++;
    _rebuildAdapter();
    await _storage.saveProfiles(_profiles);
    await _storage.saveActiveProfileId(_activeProfileId);
    notifyListeners();
  }

  String _normalizeUrl(String raw) {
    var s = raw.trim().replaceAll(RegExp(r'/+$'), '');
    if (!s.startsWith('http://') && !s.startsWith('https://')) {
      s = 'https://$s';
    }
    return s;
  }
}
