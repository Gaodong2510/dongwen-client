enum ServerType {
  dongwen,
  emby,
  jellyfin,
  plex;

  String get label {
    switch (this) {
      case ServerType.dongwen:
        return '冬温官方';
      case ServerType.emby:
        return 'Emby';
      case ServerType.jellyfin:
        return 'Jellyfin';
      case ServerType.plex:
        return 'Plex';
    }
  }

  static ServerType fromString(String? value) {
    switch ((value ?? '').toLowerCase()) {
      case 'dongwen':
        return ServerType.dongwen;
      case 'jellyfin':
        return ServerType.jellyfin;
      case 'plex':
        return ServerType.plex;
      default:
        return ServerType.emby;
    }
  }
}

class DongwenLine {
  const DongwenLine({
    required this.key,
    required this.name,
    required this.url,
    this.hint = '',
  });

  final String key;
  final String name;
  final String url;
  final String hint;

  factory DongwenLine.fromJson(Map<String, dynamic> json) {
    return DongwenLine(
      key: (json['key'] ?? '').toString(),
      name: (json['name'] ?? '').toString(),
      url: (json['url'] ?? '').toString().replaceAll(RegExp(r'/+$'), ''),
      hint: (json['hint'] ?? '').toString(),
    );
  }

  Map<String, dynamic> toJson() => {
        'key': key,
        'name': name,
        'url': url,
        'hint': hint,
      };
}

class DongwenAccountMeta {
  const DongwenAccountMeta({
    required this.portalToken,
    required this.username,
    this.displayName,
    this.planTier,
    this.subscriptionStatus,
    this.daysLeft,
    this.isAdmin = false,
    this.lines = const [],
    this.activeLineKey,
  });

  final String portalToken;
  final String username;
  final String? displayName;
  final String? planTier;
  final String? subscriptionStatus;
  final int? daysLeft;
  final bool isAdmin;
  final List<DongwenLine> lines;
  final String? activeLineKey;

  DongwenLine? get activeLine {
    if (lines.isEmpty) return null;
    if (activeLineKey != null) {
      for (final l in lines) {
        if (l.key == activeLineKey) return l;
      }
    }
    return lines.first;
  }

  DongwenAccountMeta copyWith({
    String? portalToken,
    String? username,
    String? displayName,
    String? planTier,
    String? subscriptionStatus,
    int? daysLeft,
    bool? isAdmin,
    List<DongwenLine>? lines,
    String? activeLineKey,
  }) {
    return DongwenAccountMeta(
      portalToken: portalToken ?? this.portalToken,
      username: username ?? this.username,
      displayName: displayName ?? this.displayName,
      planTier: planTier ?? this.planTier,
      subscriptionStatus: subscriptionStatus ?? this.subscriptionStatus,
      daysLeft: daysLeft ?? this.daysLeft,
      isAdmin: isAdmin ?? this.isAdmin,
      lines: lines ?? this.lines,
      activeLineKey: activeLineKey ?? this.activeLineKey,
    );
  }

  factory DongwenAccountMeta.fromJson(Map<String, dynamic> json) {
    final rawLines = (json['lines'] as List?) ?? const [];
    return DongwenAccountMeta(
      portalToken: (json['portalToken'] ?? '').toString(),
      username: (json['username'] ?? '').toString(),
      displayName: json['displayName']?.toString(),
      planTier: json['planTier']?.toString(),
      subscriptionStatus: json['subscriptionStatus']?.toString(),
      daysLeft: json['daysLeft'] is num ? (json['daysLeft'] as num).toInt() : null,
      isAdmin: json['isAdmin'] == true,
      lines: rawLines
          .whereType<Map>()
          .map((e) => DongwenLine.fromJson(Map<String, dynamic>.from(e)))
          .toList(),
      activeLineKey: json['activeLineKey']?.toString(),
    );
  }

  Map<String, dynamic> toJson() => {
        'portalToken': portalToken,
        'username': username,
        'displayName': displayName,
        'planTier': planTier,
        'subscriptionStatus': subscriptionStatus,
        'daysLeft': daysLeft,
        'isAdmin': isAdmin,
        'lines': lines.map((e) => e.toJson()).toList(),
        'activeLineKey': activeLineKey,
      };
}

class TrafficSummary {
  const TrafficSummary({
    required this.usedBytes,
    required this.limitBytes,
    this.month = '',
    this.extraLines = const {},
  });

  final int usedBytes;
  final int limitBytes;
  final String month;
  final Map<String, dynamic> extraLines;

  double get ratio => limitBytes <= 0 ? 0 : (usedBytes / limitBytes).clamp(0, 1);

  String get usedFormatted => formatBytes(usedBytes);
  String get limitFormatted => limitBytes <= 0 ? '不限' : formatBytes(limitBytes);

  static String formatBytes(int bytes) {
    if (bytes <= 0) return '0 B';
    const units = ['B', 'KB', 'MB', 'GB', 'TB'];
    double v = bytes.toDouble();
    int idx = 0;
    while (v >= 1024 && idx < units.length - 1) {
      v /= 1024;
      idx++;
    }
    return '${v.toStringAsFixed(v >= 100 ? 0 : 1)} ${units[idx]}';
  }
}

class ServerProfile {
  const ServerProfile({
    required this.id,
    required this.name,
    required this.type,
    required this.serverUrl,
    required this.accessToken,
    required this.userId,
    required this.username,
    this.password,
    this.dongwen,
    this.lineTokens = const {},
    this.lineUserIds = const {},
  });

  final String id;
  final String name;
  final ServerType type;
  final String serverUrl;
  final String accessToken;
  final String userId;
  final String username;

  /// 仅在冬温官方多线自动切换时用于按需换取目标线路的 Emby Token（本地存储）
  final String? password;
  final DongwenAccountMeta? dongwen;

  /// 冬温各线路缓存的 Emby AccessToken（lineKey -> token）
  final Map<String, String> lineTokens;

  /// 冬温各线路缓存的 Emby UserId（lineKey -> userId）
  final Map<String, String> lineUserIds;

  String get normalizedUrl => serverUrl.replaceAll(RegExp(r'/+$'), '');

  /// 是否具备三网优化（含 DIY 专区播放）权益；第三方非冬温服务器默认不限。
  bool get hasPremiumAccess {
    if (type != ServerType.dongwen) return true;
    final dw = dongwen;
    if (dw == null) return true;
    if (dw.isAdmin) return true;
    final tier = (dw.planTier ?? '').toLowerCase();
    if (tier.contains('premium') || tier.contains('pro') || tier.contains('vip')) {
      return true;
    }
    return dw.lines.any((l) => l.key == 'premium');
  }

  String get subtitle {
    if (type == ServerType.dongwen) {
      final lineName = dongwen?.activeLine?.name ?? '冬温线路';
      return '$username · $lineName';
    }
    final host = Uri.tryParse(normalizedUrl)?.host ?? normalizedUrl;
    return '$username · $host';
  }

  ServerProfile copyWith({
    String? id,
    String? name,
    ServerType? type,
    String? serverUrl,
    String? accessToken,
    String? userId,
    String? username,
    String? password,
    DongwenAccountMeta? dongwen,
    Map<String, String>? lineTokens,
    Map<String, String>? lineUserIds,
  }) {
    return ServerProfile(
      id: id ?? this.id,
      name: name ?? this.name,
      type: type ?? this.type,
      serverUrl: serverUrl ?? this.serverUrl,
      accessToken: accessToken ?? this.accessToken,
      userId: userId ?? this.userId,
      username: username ?? this.username,
      password: password ?? this.password,
      dongwen: dongwen ?? this.dongwen,
      lineTokens: lineTokens ?? this.lineTokens,
      lineUserIds: lineUserIds ?? this.lineUserIds,
    );
  }

  factory ServerProfile.fromJson(Map<String, dynamic> json) {
    return ServerProfile(
      id: (json['id'] ?? '').toString(),
      name: (json['name'] ?? '').toString(),
      type: ServerType.fromString(json['type']?.toString()),
      serverUrl: (json['serverUrl'] ?? '').toString(),
      accessToken: (json['accessToken'] ?? '').toString(),
      userId: (json['userId'] ?? '').toString(),
      username: (json['username'] ?? '').toString(),
      password: json['password']?.toString(),
      dongwen: json['dongwen'] is Map
          ? DongwenAccountMeta.fromJson(
              Map<String, dynamic>.from(json['dongwen'] as Map),
            )
          : null,
      lineTokens: (json['lineTokens'] is Map)
          ? Map<String, String>.from(
              (json['lineTokens'] as Map).map(
                (k, v) => MapEntry(k.toString(), v.toString()),
              ),
            )
          : const {},
      lineUserIds: (json['lineUserIds'] is Map)
          ? Map<String, String>.from(
              (json['lineUserIds'] as Map).map(
                (k, v) => MapEntry(k.toString(), v.toString()),
              ),
            )
          : const {},
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'type': type.name,
        'serverUrl': serverUrl,
        'accessToken': accessToken,
        'userId': userId,
        'username': username,
        'password': password,
        'dongwen': dongwen?.toJson(),
        'lineTokens': lineTokens,
        'lineUserIds': lineUserIds,
      };
}
