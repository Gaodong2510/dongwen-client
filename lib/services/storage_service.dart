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
  });

  final bool hardwareDecode;
  final int bufferSizeMb;
  final bool darkTheme;
  final double subtitleFontSize;

  PlayerSettings copyWith({
    bool? hardwareDecode,
    int? bufferSizeMb,
    bool? darkTheme,
    double? subtitleFontSize,
  }) {
    return PlayerSettings(
      hardwareDecode: hardwareDecode ?? this.hardwareDecode,
      bufferSizeMb: bufferSizeMb ?? this.bufferSizeMb,
      darkTheme: darkTheme ?? this.darkTheme,
      subtitleFontSize: subtitleFontSize ?? this.subtitleFontSize,
    );
  }

  factory PlayerSettings.fromJson(Map<String, dynamic> json) {
    return PlayerSettings(
      hardwareDecode: json['hardwareDecode'] != false,
      bufferSizeMb: (json['bufferSizeMb'] as num?)?.toInt() ?? 64,
      darkTheme: json['darkTheme'] != false,
      subtitleFontSize: (json['subtitleFontSize'] as num?)?.toDouble() ?? 36,
    );
  }

  Map<String, dynamic> toJson() => {
        'hardwareDecode': hardwareDecode,
        'bufferSizeMb': bufferSizeMb,
        'darkTheme': darkTheme,
        'subtitleFontSize': subtitleFontSize,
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
