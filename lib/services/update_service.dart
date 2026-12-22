import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../app_version.dart';

/// 单个平台的更新包元数据
class UpdateAsset {
  const UpdateAsset({
    required this.url,
    required this.sha256,
    this.size,
  });

  final String url;
  final String sha256;
  final int? size;

  static final RegExp _sha256Pattern = RegExp(r'^[0-9a-fA-F]{64}$');

  static UpdateAsset? fromJson(dynamic raw) {
    if (raw is! Map) return null;
    final url = raw['url']?.toString().trim() ?? '';
    final hash = raw['sha256']?.toString().trim().toLowerCase() ?? '';
    if (!url.startsWith('https://') || !_sha256Pattern.hasMatch(hash)) {
      return null;
    }
    final sizeRaw = raw['size'];
    final size = sizeRaw is int
        ? sizeRaw
        : (sizeRaw is num ? sizeRaw.toInt() : int.tryParse('$sizeRaw'));
    return UpdateAsset(
      url: url,
      sha256: hash,
      size: size != null && size > 0 ? size : null,
    );
  }
}

/// 春川托管的版本清单（latest.json）
class UpdateManifest {
  const UpdateManifest({
    required this.version,
    required this.build,
    required this.notes,
    required this.assets,
    this.releasedAt,
    this.force = false,
  });

  final String version;
  final int build;
  final String notes;
  final String? releasedAt;
  final bool force;
  final Map<String, UpdateAsset> assets;

  static UpdateManifest? fromJson(dynamic raw) {
    if (raw is! Map) return null;
    final version = (raw['version']?.toString().trim() ?? '')
        .replaceFirst(RegExp(r'^[vV]'), '');
    if (version.isEmpty) return null;
    final buildRaw = raw['build'];
    final build = buildRaw is int
        ? buildRaw
        : (buildRaw is num ? buildRaw.toInt() : int.tryParse('$buildRaw') ?? 0);
    final notes = raw['notes']?.toString().trim() ?? '';
    final releasedAt = raw['releasedAt']?.toString().trim();
    final force = raw['force'] == true;
    final assetsRaw = raw['assets'];
    if (assetsRaw is! Map) return null;
    final assets = <String, UpdateAsset>{};
    assetsRaw.forEach((key, value) {
      final parsed = UpdateAsset.fromJson(value);
      if (parsed != null) {
        assets[key.toString()] = parsed;
      }
    });
    if (assets.isEmpty) return null;
    return UpdateManifest(
      version: version,
      build: build,
      notes: notes,
      releasedAt: releasedAt,
      force: force,
      assets: assets,
    );
  }
}

enum UpdateStatus {
  idle,
  checking,
  upToDate,
  available,
  downloading,
  verifying,
  needsPermission,
  readyToInstall,
  readyToRestart,
  error,
}

class _DigestSink implements Sink<Digest> {
  Digest? value;

  @override
  void add(Digest data) {
    value = data;
  }

  @override
  void close() {}
}

/// 冬温播放器应用内更新服务（春川直连清单 + 校验 + 安卓系统安装 / Windows & Linux 退出后替换重启）
class UpdateService extends ChangeNotifier {
  UpdateService._();

  static final UpdateService instance = UpdateService._();

  static const String manifestUrl =
      'https://stream.dongwen.cc/download/player/latest.json';
  static const String _ignoredVersionKey = 'dongwen_ignored_update_version';
  static const MethodChannel _androidChannel = MethodChannel('dongwen/updater');

  UpdateStatus _status = UpdateStatus.idle;
  UpdateManifest? _manifest;
  UpdateAsset? _asset;
  String? _assetKey;
  String? _downloadedFilePath;
  double _progress = 0.0;
  int _receivedBytes = 0;
  int _totalBytes = 0;
  String? _errorMessage;
  bool _hasAutoPrompted = false;
  bool _checkInFlight = false;
  bool _downloadInFlight = false;

  UpdateStatus get status => _status;
  UpdateManifest? get manifest => _manifest;
  UpdateAsset? get asset => _asset;
  String? get assetKey => _assetKey;
  String? get downloadedFilePath => _downloadedFilePath;
  double get progress => _progress;
  int get receivedBytes => _receivedBytes;
  int get totalBytes => _totalBytes;
  String? get errorMessage => _errorMessage;
  bool get hasAutoPrompted => _hasAutoPrompted;

  bool get isSupportedPlatform =>
      !kIsWeb && (Platform.isAndroid || Platform.isWindows || Platform.isLinux);

  bool get hasPendingUpdate =>
      _manifest != null &&
      _asset != null &&
      (_status == UpdateStatus.available ||
          _status == UpdateStatus.downloading ||
          _status == UpdateStatus.verifying ||
          _status == UpdateStatus.needsPermission ||
          _status == UpdateStatus.readyToInstall ||
          _status == UpdateStatus.readyToRestart);

  void markAutoPrompted() {
    _hasAutoPrompted = true;
  }

  /// 比较版本号：remote > local 返回 > 0，相等返回 0，否则 < 0
  static int compareVersions(
    String remoteVersion,
    String localVersion, {
    int remoteBuild = 0,
    int localBuild = 0,
  }) {
    final r = _parseVersion(remoteVersion, fallbackBuild: remoteBuild);
    final l = _parseVersion(localVersion, fallbackBuild: localBuild);
    final maxLen =
        r.parts.length > l.parts.length ? r.parts.length : l.parts.length;
    for (var i = 0; i < maxLen; i++) {
      final rv = i < r.parts.length ? r.parts[i] : 0;
      final lv = i < l.parts.length ? l.parts[i] : 0;
      if (rv != lv) return rv.compareTo(lv);
    }
    if (r.build > 0 && l.build > 0 && r.build != l.build) {
      return r.build.compareTo(l.build);
    }
    return 0;
  }

  static ({List<int> parts, int build}) _parseVersion(
    String raw, {
    int fallbackBuild = 0,
  }) {
    var cleaned = raw.trim().replaceFirst(RegExp(r'^[vV]'), '');
    var build = fallbackBuild;
    final plusIdx = cleaned.indexOf('+');
    if (plusIdx >= 0) {
      final parsed = int.tryParse(cleaned.substring(plusIdx + 1).trim());
      if (parsed != null && parsed > 0) build = parsed;
      cleaned = cleaned.substring(0, plusIdx);
    }
    final dashIdx = cleaned.indexOf('-');
    if (dashIdx >= 0) {
      cleaned = cleaned.substring(0, dashIdx);
    }
    final parts = cleaned
        .split('.')
        .map((s) => int.tryParse(s.trim()) ?? 0)
        .toList();
    return (parts: parts, build: build);
  }

  /// 按设备支持的 ABI 优先顺序挑选对应的安卓安装包
  static String? selectAndroidAssetKey(
    List<String> supportedAbis,
    Map<String, UpdateAsset> assets,
  ) {
    for (final rawAbi in supportedAbis) {
      final abi = rawAbi.trim().toLowerCase();
      final key = switch (abi) {
        'arm64-v8a' || 'aarch64' => 'android-arm64',
        'armeabi-v7a' || 'armeabi' => 'android-armv7',
        'x86_64' => 'android-x86_64',
        _ => null,
      };
      if (key != null && assets.containsKey(key)) {
        return key;
      }
    }
    return null;
  }

  /// 流式计算文件 SHA-256（避免把大安装包整包读入内存）
  static Future<String> computeFileSha256(File file) async {
    final sink = _DigestSink();
    final input = sha256.startChunkedConversion(sink);
    await for (final chunk in file.openRead()) {
      input.add(chunk);
    }
    input.close();
    return sink.value?.toString().toLowerCase() ?? '';
  }

  static Future<bool> verifyFileSha256(File file, String expectedHex) async {
    if (!await file.exists()) return false;
    final actual = await computeFileSha256(file);
    return actual.isNotEmpty && actual == expectedHex.trim().toLowerCase();
  }

  static String formatBytes(int bytes) {
    if (bytes <= 0) return '0 B';
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }

  /// 启动静默检查或手动检查更新
  Future<void> checkForUpdates({bool silent = true}) async {
    if (!isSupportedPlatform) return;
    if (_checkInFlight || _downloadInFlight) return;
    if (_status == UpdateStatus.readyToRestart ||
        _status == UpdateStatus.readyToInstall) {
      return;
    }

    _checkInFlight = true;
    if (!silent) {
      _errorMessage = null;
      _status = UpdateStatus.checking;
      notifyListeners();
    }

    try {
      final dio = Dio(
        BaseOptions(
          connectTimeout: const Duration(seconds: 8),
          receiveTimeout: const Duration(seconds: 10),
          headers: {
            'User-Agent': AppVersion.userAgent,
            'Cache-Control': 'no-cache',
            'Pragma': 'no-cache',
          },
          responseType: ResponseType.plain,
        ),
      );
      final ts = DateTime.now().millisecondsSinceEpoch;
      final resp = await dio.get<String>('$manifestUrl?t=$ts');
      final body = resp.data;
      if (resp.statusCode != 200 || body == null || body.trim().isEmpty) {
        throw Exception('无法读取版本清单');
      }
      final decoded = jsonDecode(body);
      final manifest = UpdateManifest.fromJson(decoded);
      if (manifest == null) {
        throw Exception('版本清单格式无效');
      }

      final cmp = compareVersions(
        manifest.version,
        AppVersion.version,
        remoteBuild: manifest.build,
        localBuild: AppVersion.buildNumber,
      );
      if (cmp <= 0) {
        _manifest = manifest;
        _asset = null;
        _assetKey = null;
        _status = silent ? UpdateStatus.idle : UpdateStatus.upToDate;
        notifyListeners();
        return;
      }

      if (silent && !manifest.force) {
        final prefs = await SharedPreferences.getInstance();
        final ignored = prefs.getString(_ignoredVersionKey);
        if (ignored == manifest.version) {
          _status = UpdateStatus.idle;
          return;
        }
      }

      final selectedKey = await _resolvePlatformAssetKey(manifest.assets);
      final selectedAsset =
          selectedKey != null ? manifest.assets[selectedKey] : null;
      if (selectedKey == null || selectedAsset == null) {
        _status = silent ? UpdateStatus.idle : UpdateStatus.upToDate;
        notifyListeners();
        return;
      }

      _manifest = manifest;
      _assetKey = selectedKey;
      _asset = selectedAsset;
      _errorMessage = null;

      // Windows / Linux：发现新版本后后台静默下载并校验，就绪后提示「重启以完成更新」
      if (Platform.isWindows || Platform.isLinux) {
        _status = UpdateStatus.available;
        notifyListeners();
        unawaited(downloadUpdate(silent: silent));
      } else {
        _status = UpdateStatus.available;
        notifyListeners();
      }
    } catch (_) {
      if (silent) {
        // 启动检查失败必须完全静默，不影响正常使用
        _status = UpdateStatus.idle;
      } else {
        _errorMessage = '检查更新失败，请稍后重试';
        _status = UpdateStatus.error;
        notifyListeners();
      }
    } finally {
      _checkInFlight = false;
    }
  }

  Future<String?> _resolvePlatformAssetKey(
    Map<String, UpdateAsset> assets,
  ) async {
    if (Platform.isWindows) {
      return assets.containsKey('windows-x64') ? 'windows-x64' : null;
    }
    if (Platform.isLinux) {
      return assets.containsKey('linux-x64') ? 'linux-x64' : null;
    }
    if (Platform.isAndroid) {
      try {
        final raw =
            await _androidChannel.invokeListMethod<String>('getSupportedAbis');
        if (raw != null && raw.isNotEmpty) {
          return selectAndroidAssetKey(raw, assets);
        }
      } catch (_) {}
      return assets.containsKey('android-arm64') ? 'android-arm64' : null;
    }
    return null;
  }

  /// 忽略当前版本（仅跳过启动自动提示，手动检查仍会发现）
  Future<void> ignoreCurrentVersion() async {
    final ver = _manifest?.version;
    if (ver != null && ver.isNotEmpty) {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_ignoredVersionKey, ver);
    }
    _hasAutoPrompted = true;
    _status = UpdateStatus.idle;
    notifyListeners();
  }

  /// 下载并校验更新包
  Future<void> downloadUpdate({bool silent = false}) async {
    final manifest = _manifest;
    final asset = _asset;
    if (manifest == null || asset == null) return;
    if (_downloadInFlight) return;

    _downloadInFlight = true;
    _errorMessage = null;
    _progress = 0.0;
    _receivedBytes = 0;
    _totalBytes = asset.size ?? 0;
    _status = UpdateStatus.downloading;
    notifyListeners();

    try {
      final targetFile = await _targetDownloadFile(manifest.version);
      await targetFile.parent.create(recursive: true);

      // 若已下载过同版本且校验通过，直接复用
      if (await verifyFileSha256(targetFile, asset.sha256)) {
        _downloadedFilePath = targetFile.path;
        _progress = 1.0;
        await _onVerified(targetFile);
        return;
      }

      // 清理旧安装包，避免占用空间
      await _cleanupOldDownloads(
        targetFile.parent,
        keepName: targetFile.uri.pathSegments.last,
      );

      final partFile = File('${targetFile.path}.part');
      if (await partFile.exists()) {
        await partFile.delete();
      }

      final dio = Dio(
        BaseOptions(
          connectTimeout: const Duration(seconds: 15),
          receiveTimeout: const Duration(minutes: 10),
          headers: {'User-Agent': AppVersion.userAgent},
        ),
      );

      await dio.download(
        asset.url,
        partFile.path,
        deleteOnError: true,
        onReceiveProgress: (received, total) {
          _receivedBytes = received;
          final effectiveTotal = total > 0 ? total : (asset.size ?? 0);
          _totalBytes = effectiveTotal;
          if (effectiveTotal > 0) {
            _progress = (received / effectiveTotal).clamp(0.0, 1.0);
          }
          notifyListeners();
        },
      );

      _status = UpdateStatus.verifying;
      _progress = 1.0;
      notifyListeners();

      final valid = await verifyFileSha256(partFile, asset.sha256);
      if (!valid) {
        if (await partFile.exists()) await partFile.delete();
        throw Exception('安装包完整性校验失败，请重试');
      }

      if (await targetFile.exists()) {
        await targetFile.delete();
      }
      await partFile.rename(targetFile.path);
      _downloadedFilePath = targetFile.path;
      await _onVerified(targetFile);
    } catch (e) {
      if (silent) {
        _status = UpdateStatus.idle;
        notifyListeners();
      } else {
        _errorMessage = e is DioException
            ? '下载更新包失败，请检查网络后重试'
            : e.toString().replaceFirst('Exception: ', '');
        _status = UpdateStatus.error;
        notifyListeners();
      }
    } finally {
      _downloadInFlight = false;
    }
  }

  Future<void> _onVerified(File file) async {
    if (Platform.isAndroid) {
      _status = UpdateStatus.readyToInstall;
      notifyListeners();
      await installAndroidApk();
    } else if (Platform.isWindows || Platform.isLinux) {
      _status = UpdateStatus.readyToRestart;
      notifyListeners();
    }
  }

  Future<File> _targetDownloadFile(String version) async {
    final sep = Platform.pathSeparator;
    if (Platform.isAndroid) {
      final cacheDir = await getTemporaryDirectory();
      return File(
        '${cacheDir.path}${sep}updates${sep}Dongwen-Player-v$version.apk',
      );
    }
    final ext = Platform.isWindows ? 'zip' : 'tar.gz';
    final tmp = Directory.systemTemp.path;
    return File(
      '$tmp${sep}dongwen_update${sep}v$version${sep}update.$ext',
    );
  }

  Future<void> _cleanupOldDownloads(
    Directory dir, {
    required String keepName,
  }) async {
    try {
      if (!await dir.exists()) return;
      await for (final entity in dir.list()) {
        if (entity is File) {
          final name = entity.uri.pathSegments.last;
          if (name != keepName &&
              (name.endsWith('.apk') ||
                  name.endsWith('.zip') ||
                  name.endsWith('.tar.gz') ||
                  name.endsWith('.part'))) {
            try {
              await entity.delete();
            } catch (_) {}
          }
        }
      }
    } catch (_) {}
  }

  /// 安卓：校验未知来源安装权限并调起系统安装器（非静默安装）
  Future<void> installAndroidApk() async {
    if (!Platform.isAndroid) return;
    final path = _downloadedFilePath;
    if (path == null || !await File(path).exists()) {
      _errorMessage = '找不到已下载的安装包，请重新下载';
      _status = UpdateStatus.error;
      notifyListeners();
      return;
    }
    try {
      final res = await _androidChannel.invokeMethod<String>(
        'installApk',
        {'path': path},
      );
      if (res == 'needs_permission') {
        _status = UpdateStatus.needsPermission;
        notifyListeners();
      } else {
        _status = UpdateStatus.readyToInstall;
        notifyListeners();
      }
    } catch (_) {
      _errorMessage = '调起系统安装器失败，请稍后重试';
      _status = UpdateStatus.error;
      notifyListeners();
    }
  }

  /// 安卓：跳转到系统的「允许安装未知应用」授权页
  Future<void> openAndroidInstallPermissionSettings() async {
    if (!Platform.isAndroid) return;
    try {
      await _androidChannel.invokeMethod<bool>('openInstallPermissionSettings');
    } catch (_) {}
  }

  /// Windows / Linux：启动独立辅助脚本并退出当前进程，由辅助脚本替换文件并重新打开
  Future<void> applyDesktopUpdateAndRestart() async {
    final archivePath = _downloadedFilePath;
    if (archivePath == null || !await File(archivePath).exists()) {
      _errorMessage = '找不到已下载的更新包，请重新检查更新';
      _status = UpdateStatus.error;
      notifyListeners();
      return;
    }

    final exePath = Platform.resolvedExecutable;
    final targetDir = File(exePath).parent.path;
    final sep = Platform.pathSeparator;
    final baseTmp = '${Directory.systemTemp.path}${sep}dongwen_update';
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final stageDir = '$baseTmp${sep}stage_$nowMs';

    try {
      await Directory(baseTmp).create(recursive: true);

      if (Platform.isWindows) {
        final scriptPath = '$baseTmp${sep}apply_update.ps1';
        final script = buildWindowsUpdaterScript();
        // 写入 UTF-8 BOM，确保 Windows PowerShell 5.1 正确处理中文路径
        final bytes = <int>[0xEF, 0xBB, 0xBF, ...utf8.encode(script)];
        await File(scriptPath).writeAsBytes(bytes, flush: true);

        final canWrite = await _canWriteToDirectory(targetDir);
        if (canWrite) {
          await Process.start(
            'powershell.exe',
            [
              '-NoProfile',
              '-NonInteractive',
              '-ExecutionPolicy',
              'Bypass',
              '-WindowStyle',
              'Hidden',
              '-File',
              scriptPath,
              '-PidToWait',
              pid.toString(),
              '-ZipPath',
              archivePath,
              '-TargetDir',
              targetDir,
              '-ExePath',
              exePath,
              '-StageDir',
              stageDir,
            ],
            mode: ProcessStartMode.detached,
          );
        } else {
          // 若安装目录在 Program Files 等受保护位置，通过 UAC 提权执行替换脚本
          String psQuote(String v) => "'${v.replaceAll("'", "''")}'";
          final argList = [
            '-NoProfile',
            '-NonInteractive',
            '-ExecutionPolicy',
            'Bypass',
            '-WindowStyle',
            'Hidden',
            '-File',
            psQuote(scriptPath),
            '-PidToWait',
            pid.toString(),
            '-ZipPath',
            psQuote(archivePath),
            '-TargetDir',
            psQuote(targetDir),
            '-ExePath',
            psQuote(exePath),
            '-StageDir',
            psQuote(stageDir),
          ].join(' ');
          final quotedArgs = psQuote(argList);
          await Process.start(
            'powershell.exe',
            [
              '-NoProfile',
              '-NonInteractive',
              '-WindowStyle',
              'Hidden',
              '-Command',
              'Start-Process powershell.exe -Verb RunAs -WindowStyle Hidden -ArgumentList $quotedArgs',
            ],
            mode: ProcessStartMode.detached,
          );
        }
        exit(0);
      }

      if (Platform.isLinux) {
        final canWrite = await _canWriteToDirectory(targetDir);
        if (!canWrite) {
          _errorMessage = '当前程序目录无写入权限，已校验的更新包位于：$archivePath';
          _status = UpdateStatus.error;
          notifyListeners();
          return;
        }
        final scriptPath = '$baseTmp/apply_update.sh';
        await File(scriptPath)
            .writeAsString(buildLinuxUpdaterScript(), flush: true);
        await Process.run('chmod', ['+x', scriptPath]);
        await Process.start(
          '/bin/sh',
          [
            scriptPath,
            pid.toString(),
            archivePath,
            targetDir,
            exePath,
            stageDir,
          ],
          mode: ProcessStartMode.detached,
        );
        exit(0);
      }
    } catch (e) {
      _errorMessage = '启动更新程序失败：$e';
      _status = UpdateStatus.error;
      notifyListeners();
    }
  }

  Future<bool> _canWriteToDirectory(String dirPath) async {
    try {
      final sep = Platform.pathSeparator;
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      final probe = File('$dirPath$sep.dongwen_update_probe_$nowMs');
      await probe.writeAsString('ok', flush: true);
      await probe.delete();
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Windows 独立更新辅助脚本（等待主进程完全退出后再解压覆盖并重启）
  static String buildWindowsUpdaterScript() {
    return r'''
param(
  [Parameter(Mandatory=$true)][int]$PidToWait,
  [Parameter(Mandatory=$true)][string]$ZipPath,
  [Parameter(Mandatory=$true)][string]$TargetDir,
  [Parameter(Mandatory=$true)][string]$ExePath,
  [Parameter(Mandatory=$true)][string]$StageDir
)

$ErrorActionPreference = 'Stop'

# 1. 等待原客户端进程完全退出（最长 30 秒），绝不在运行时覆盖自身
for ($i = 0; $i -lt 100; $i++) {
  $proc = Get-Process -Id $PidToWait -ErrorAction SilentlyContinue
  if (-not $proc) { break }
  Start-Sleep -Milliseconds 300
}
Start-Sleep -Milliseconds 600

try {
  # 2. 解压到临时目录
  if (Test-Path -LiteralPath $StageDir) {
    Remove-Item -LiteralPath $StageDir -Recurse -Force -ErrorAction SilentlyContinue
  }
  New-Item -ItemType Directory -Path $StageDir -Force | Out-Null
  Expand-Archive -LiteralPath $ZipPath -DestinationPath $StageDir -Force

  # 定位解压根目录（支持直接平铺或单层目录包裹）
  $srcRoot = $StageDir
  $exeName = Split-Path -Leaf $ExePath
  if (-not (Test-Path -LiteralPath (Join-Path $srcRoot $exeName))) {
    $dirs = Get-ChildItem -LiteralPath $StageDir -Directory
    if ($dirs.Count -eq 1 -and (Test-Path -LiteralPath (Join-Path $dirs[0].FullName $exeName))) {
      $srcRoot = $dirs[0].FullName
    } else {
      throw "Updated executable not found in archive"
    }
  }

  # 3. 带重试复制覆盖到安装目录（应对杀毒软件或 DLL 短暂占用）
  $copied = $false
  for ($attempt = 1; $attempt -le 6; $attempt++) {
    try {
      Get-ChildItem -LiteralPath $srcRoot -Force | ForEach-Object {
        Copy-Item -LiteralPath $_.FullName -Destination $TargetDir -Recurse -Force
      }
      $copied = $true
      break
    } catch {
      Start-Sleep -Milliseconds 800
    }
  }
  if (-not $copied) {
    throw "Failed to copy updated files into target directory"
  }

  # 4. 重新打开冬温播放器
  Start-Process -FilePath $ExePath -WorkingDirectory $TargetDir
} finally {
  Remove-Item -LiteralPath $StageDir -Recurse -Force -ErrorAction SilentlyContinue
  Remove-Item -LiteralPath $ZipPath -Force -ErrorAction SilentlyContinue
}
''';
  }

  /// Linux 独立更新辅助脚本（等待主进程退出后解压覆盖并重启）
  static String buildLinuxUpdaterScript() {
    return r'''#!/bin/sh
set -eu
PID_TO_WAIT="$1"
ARCHIVE_PATH="$2"
TARGET_DIR="$3"
EXE_PATH="$4"
STAGE_DIR="$5"

# 1. 等待原进程退出（最长 30 秒）
i=0
while [ "$i" -lt 100 ]; do
  if ! kill -0 "$PID_TO_WAIT" 2>/dev/null; then
    break
  fi
  sleep 0.3
  i=$((i + 1))
done
sleep 0.5

cleanup() {
  rm -rf "$STAGE_DIR" "$ARCHIVE_PATH" 2>/dev/null || true
}
trap cleanup EXIT

# 2. 解压到临时目录并校验可执行文件存在
rm -rf "$STAGE_DIR"
mkdir -p "$STAGE_DIR"
tar -xzf "$ARCHIVE_PATH" -C "$STAGE_DIR"

EXE_NAME=$(basename "$EXE_PATH")
if [ ! -f "$STAGE_DIR/$EXE_NAME" ]; then
  exit 1
fi

# 3. 覆盖安装目录并重新启动
cp -a "$STAGE_DIR"/. "$TARGET_DIR"/
nohup "$EXE_PATH" >/dev/null 2>&1 &
''';
  }
}
