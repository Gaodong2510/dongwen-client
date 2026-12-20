import 'dart:convert';
import 'dart:math';

import 'package:shared_preferences/shared_preferences.dart';

import '../models/server_profile.dart';

class PlayerSettings {
  const PlayerSettings({
    this.hardwareDecode = true,
    this.bufferSizeMb = 64,
    this.darkTheme = true,
    this.subtitleFontSize = 36,
    this.dolbyVisionMode = 'auto',
    this.toneMapping = 'auto',
    this.fastStartProxy = true,
    this.showPlaybackStats = false,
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

  PlayerSettings copyWith({
    bool? hardwareDecode,
    int? bufferSizeMb,
    bool? darkTheme,
    double? subtitleFontSize,
    String? dolbyVisionMode,
    String? toneMapping,
    bool? fastStartProxy,
    bool? showPlaybackStats,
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
    );
  }

  factory PlayerSettings.fromJson(Map<String, dynamic> json) {
    return PlayerSettings(
      hardwareDecode: json['hardwareDecode'] != false,
      bufferSizeMb: (json['bufferSizeMb'] as num?)?.toInt() ?? 64,
      darkTheme: json['darkTheme'] != false,
      subtitleFontSize: (json['subtitleFontSize'] as num?)?.toDouble() ?? 36,
      dolbyVisionMode: (json['dolbyVisionMode'] as String?) ?? 'auto',
      toneMapping: (json['toneMapping'] as String?) ?? 'auto',
      fastStartProxy: json['fastStartProxy'] != false,
      showPlaybackStats: json['showPlaybackStats'] == true,
    );
  }

  Map<String, dynamic> toJson() => {
        'hardwareDecode': hardwareDecode,
        'bufferSizeMb': bufferSizeMb,
        'darkTheme': darkTheme,
        'subtitleFontSize': subtitleFontSize,
        'dolbyVisionMode': dolbyVisionMode,
        'toneMapping': toneMapping,
        'fastStartProxy': fastStartProxy,
        'showPlaybackStats': showPlaybackStats,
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
