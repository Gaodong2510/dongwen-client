import 'dart:convert';
import 'dart:math';

import 'package:shared_preferences/shared_preferences.dart';

import '../models/server_profile.dart';

class PlayerSettings {
  const PlayerSettings({
    this.hardwareDecode = true,
    this.bufferSizeMb = 64,
    this.darkTheme = true,
    this.subtitleFontSize = 22,
    this.dolbyVisionMode = 'auto',
    this.toneMapping = 'auto',
    this.fastStartProxy = true,
    this.showPlaybackStats = false,
    this.playerEngine = 'auto',
    this.subtitlePref = 'chs',
    this.danmakuEnabled = true,
    this.danmakuAntiFace = false,
    this.danmakuOpacity = 0.84,
    this.danmakuFontSize = 18.0,
    this.danmakuArea = 0.5,
    this.danmakuSpeed = 1.0,
    this.danmakuCustomApi = '',
    this.autoPipOnBackground = true,
    this.starfieldCinemaEffects = true,
    this.starfieldGyroParallax = true,
    this.playerVolume,
    this.playerMuted = false,
  });

  final bool hardwareDecode;
  final int bufferSizeMb;
  final bool darkTheme;
  final double subtitleFontSize;

  /// auto（智能防偏色） | hardware（始终硬解） | software（始终软解）
  final String dolbyVisionMode;

  /// auto | bt.2446a | spline | hable | reinhard
  final String toneMapping;

  /// 本地 Range 并发预热与保活加速代理
  final bool fastStartProxy;

  /// 播放器内实时画质/网速参数浮窗
  final bool showPlaybackStats;

  /// auto（Android 默认 MDK，桌面默认 MPV） | mdk | exo | mpv
  final String playerEngine;

  /// 默认字幕偏好：chs（简体中文优先） | cht（繁体中文优先） | off（默认关闭）
  final String subtitlePref;

  /// 弹幕配置
  final bool danmakuEnabled;

  /// 智能防挡脸（Android 端侧 AI 实时人像遮罩，桌面端中心人像区智能轨道避让）
  final bool danmakuAntiFace;
  final double danmakuOpacity;
  final double danmakuFontSize;
  final double danmakuArea;
  final double danmakuSpeed;
  final String danmakuCustomApi;

  /// 切后台自动进入画中画（Android 8+）
  final bool autoPipOnBackground;

  /// 星海 / 海报墙高阶影院视效（光学景深拉焦、动态星云极光、列差视差弹性；关闭为省电轻量模式）
  final bool starfieldCinemaEffects;

  /// 手机陀螺仪裸眼 3D 景深视差（仅在高阶视效开启时生效）
  final bool starfieldGyroParallax;

  /// 记忆的播放音量（0–100）；为 null 表示尚未手动调节过（桌面端默认 60%，移动端默认 100% 跟随系统媒体音量）
  final double? playerVolume;

  /// 记忆的静音状态
  final bool playerMuted;

  /// 计算当前平台应恢复的初始音量（桌面端首次不再默认 100% 爆音，已调过则精确记忆上次音量）
  double resolveInitialVolume({required bool isDesktop}) {
    if (playerVolume != null && playerVolume!.isFinite) {
      return playerVolume!.clamp(0.0, 100.0);
    }
    return isDesktop ? 60.0 : 100.0;
  }

  PlayerSettings copyWith({
    bool? hardwareDecode,
    int? bufferSizeMb,
    bool? darkTheme,
    double? subtitleFontSize,
    String? dolbyVisionMode,
    String? toneMapping,
    bool? fastStartProxy,
    bool? showPlaybackStats,
    String? playerEngine,
    String? subtitlePref,
    bool? danmakuEnabled,
    bool? danmakuAntiFace,
    double? danmakuOpacity,
    double? danmakuFontSize,
    double? danmakuArea,
    double? danmakuSpeed,
    String? danmakuCustomApi,
    bool? autoPipOnBackground,
    bool? starfieldCinemaEffects,
    bool? starfieldGyroParallax,
    double? playerVolume,
    bool? playerMuted,
  }) {
    return PlayerSettings(
      hardwareDecode: hardwareDecode ?? this.hardwareDecode,
      bufferSizeMb: bufferSizeMb ?? this.bufferSizeMb,
      darkTheme: darkTheme ?? this.darkTheme,
      subtitleFontSize: subtitleFontSize ?? this.subtitleFontSize,
      dolbyVisionMode: dolbyVisionMode ?? this.dolbyVisionMode,
      toneMapping: toneMapping ?? this.toneMapping,
      fastStartProxy: fastStartProxy ?? this.fastStartProxy,
      showPlaybackStats: showPlaybackStats ?? this.showPlaybackStats,
      playerEngine: playerEngine ?? this.playerEngine,
      subtitlePref: subtitlePref ?? this.subtitlePref,
      danmakuEnabled: danmakuEnabled ?? this.danmakuEnabled,
      danmakuAntiFace: danmakuAntiFace ?? this.danmakuAntiFace,
      danmakuOpacity: danmakuOpacity ?? this.danmakuOpacity,
      danmakuFontSize: danmakuFontSize ?? this.danmakuFontSize,
      danmakuArea: danmakuArea ?? this.danmakuArea,
      danmakuSpeed: danmakuSpeed ?? this.danmakuSpeed,
      danmakuCustomApi: danmakuCustomApi ?? this.danmakuCustomApi,
      autoPipOnBackground: autoPipOnBackground ?? this.autoPipOnBackground,
      starfieldCinemaEffects:
          starfieldCinemaEffects ?? this.starfieldCinemaEffects,
      starfieldGyroParallax:
          starfieldGyroParallax ?? this.starfieldGyroParallax,
      playerVolume: playerVolume ?? this.playerVolume,
      playerMuted: playerMuted ?? this.playerMuted,
    );
  }

  factory PlayerSettings.fromJson(Map<String, dynamic> json) {
    final schemaVer = (json['schemaVersion'] as num?)?.toInt() ?? 1;
    double subSize = (json['subtitleFontSize'] as num?)?.toDouble() ?? 22;
    // 旧版 v1/v2.0 默认字号为 36（在手机横屏下过大），自动平滑迁移到 22
    if (schemaVer < 2 && (subSize - 36.0).abs() < 0.1) {
      subSize = 22;
    }
    subSize = subSize.clamp(14.0, 38.0);
    return PlayerSettings(
      hardwareDecode: json['hardwareDecode'] != false,
      bufferSizeMb: (json['bufferSizeMb'] as num?)?.toInt() ?? 64,
      darkTheme: true,
      subtitleFontSize: subSize,
      dolbyVisionMode: (json['dolbyVisionMode'] as String?) ?? 'auto',
      toneMapping: (json['toneMapping'] as String?) ?? 'auto',
      fastStartProxy: json['fastStartProxy'] != false,
      showPlaybackStats: json['showPlaybackStats'] == true,
      playerEngine: (json['playerEngine'] as String?) ?? 'auto',
      subtitlePref: (json['subtitlePref'] as String?) ?? 'chs',
      danmakuEnabled: json['danmakuEnabled'] != false,
      danmakuAntiFace: json['danmakuAntiFace'] == true,
      danmakuOpacity: (json['danmakuOpacity'] as num?)?.toDouble() ?? 0.84,
      danmakuFontSize: (json['danmakuFontSize'] as num?)?.toDouble() ?? 18.0,
      danmakuArea: (json['danmakuArea'] as num?)?.toDouble() ?? 0.5,
      danmakuSpeed: (json['danmakuSpeed'] as num?)?.toDouble() ?? 1.0,
      danmakuCustomApi: (json['danmakuCustomApi'] as String?) ?? '',
      autoPipOnBackground: json['autoPipOnBackground'] != false,
      starfieldCinemaEffects: json['starfieldCinemaEffects'] != false,
      starfieldGyroParallax: json['starfieldGyroParallax'] != false,
      playerVolume: (json['playerVolume'] as num?)?.toDouble().clamp(0.0, 100.0),
      playerMuted: json['playerMuted'] == true,
    );
  }

  Map<String, dynamic> toJson() => {
        'schemaVersion': 2,
        'hardwareDecode': hardwareDecode,
        'bufferSizeMb': bufferSizeMb,
        'darkTheme': darkTheme,
        'subtitleFontSize': subtitleFontSize,
        'dolbyVisionMode': dolbyVisionMode,
        'toneMapping': toneMapping,
        'fastStartProxy': fastStartProxy,
        'showPlaybackStats': showPlaybackStats,
        'playerEngine': playerEngine,
        'subtitlePref': subtitlePref,
        'danmakuEnabled': danmakuEnabled,
        'danmakuAntiFace': danmakuAntiFace,
        'danmakuOpacity': danmakuOpacity,
        'danmakuFontSize': danmakuFontSize,
        'danmakuArea': danmakuArea,
        'danmakuSpeed': danmakuSpeed,
        'danmakuCustomApi': danmakuCustomApi,
        'autoPipOnBackground': autoPipOnBackground,
        'starfieldCinemaEffects': starfieldCinemaEffects,
        'starfieldGyroParallax': starfieldGyroParallax,
        if (playerVolume != null) 'playerVolume': playerVolume,
        'playerMuted': playerMuted,
      };
}

class StorageService {
  static const _kProfiles = 'dongwen_profiles_v1';
  static const _kActiveProfileId = 'dongwen_active_profile_v1';
  static const _kDeviceId = 'dongwen_device_id_v1';
  static const _kPlayerSettings = 'dongwen_player_settings_v1';

  Future<String> getOrCreateDeviceId() async {
    final prefs = await SharedPreferences.getInstance();
    final existing = prefs.getString(_kDeviceId);
    if (existing != null && existing.isNotEmpty) return existing;
    final rand = Random.secure();
    final bytes = List<int>.generate(12, (_) => rand.nextInt(256));
    final id = 'dw-${bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join()}';
    await prefs.setString(_kDeviceId, id);
    return id;
  }

  Future<List<ServerProfile>> loadProfiles() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_kProfiles);
    if (raw == null || raw.isEmpty) return [];
    try {
      final list = jsonDecode(raw) as List;
      return list
          .whereType<Map>()
          .map((e) => ServerProfile.fromJson(Map<String, dynamic>.from(e)))
          .toList();
    } catch (_) {
      return [];
    }
  }

  Future<void> saveProfiles(List<ServerProfile> profiles) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      _kProfiles,
      jsonEncode(profiles.map((e) => e.toJson()).toList()),
    );
  }

  Future<String?> loadActiveProfileId() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(_kActiveProfileId);
  }

  Future<void> saveActiveProfileId(String? id) async {
    final prefs = await SharedPreferences.getInstance();
    if (id == null || id.isEmpty) {
      await prefs.remove(_kActiveProfileId);
    } else {
      await prefs.setString(_kActiveProfileId, id);
    }
  }

  Future<PlayerSettings> loadPlayerSettings() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_kPlayerSettings);
    if (raw == null || raw.isEmpty) return const PlayerSettings();
    try {
      return PlayerSettings.fromJson(
        Map<String, dynamic>.from(jsonDecode(raw) as Map),
      );
    } catch (_) {
      return const PlayerSettings();
    }
  }

  Future<void> savePlayerSettings(PlayerSettings settings) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kPlayerSettings, jsonEncode(settings.toJson()));
  }
}
