import 'dart:io';

import 'package:dongwen/app_version.dart';
import 'package:dongwen/services/update_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('AppVersion sync with pubspec.yaml', () {
    test('AppVersion matches pubspec.yaml version and build number', () {
      final pubspec = File('pubspec.yaml').readAsStringSync();
      final match = RegExp(
        r'^version:\s*([0-9]+\.[0-9]+\.[0-9]+)\+([0-9]+)\s*$',
        multiLine: true,
      ).firstMatch(pubspec);
      expect(match, isNotNull, reason: 'pubspec.yaml must declare semver+build');
      expect(AppVersion.version, equals(match!.group(1)));
      expect(AppVersion.buildNumber, equals(int.parse(match.group(2)!)));
      expect(AppVersion.userAgent, equals('DongwenPlayer/${AppVersion.version}'));
    });
  });

  group('UpdateService.compareVersions', () {
    test('compares semver parts numerically', () {
      expect(UpdateService.compareVersions('2.2.15', '2.2.14'), greaterThan(0));
      expect(UpdateService.compareVersions('v2.2.15', '2.2.15'), equals(0));
      expect(UpdateService.compareVersions('2.10.0', '2.2.15'), greaterThan(0));
      expect(UpdateService.compareVersions('2.2.14', '2.2.15'), lessThan(0));
      expect(UpdateService.compareVersions('3.0.0', '2.9.99'), greaterThan(0));
    });

    test('uses build number as tiebreaker when semver is equal', () {
      expect(
        UpdateService.compareVersions(
          '2.2.15',
          '2.2.15',
          remoteBuild: 23,
          localBuild: 22,
        ),
        greaterThan(0),
      );
      expect(
        UpdateService.compareVersions('2.2.15+23', '2.2.15+22'),
        greaterThan(0),
      );
      expect(
        UpdateService.compareVersions(
          '2.2.15',
          '2.2.15',
          remoteBuild: 22,
          localBuild: 22,
        ),
        equals(0),
      );
    });
  });

  group('UpdateManifest & UpdateAsset parsing', () {
    const validHash =
        '46c93e76bdedfe90f66e8faf80e59674df0fc6e7b97cdbbbc7fbace1a9aaf72c';

    test('parses valid Chuncheon manifest JSON', () {
      final manifest = UpdateManifest.fromJson({
        'version': 'v2.2.16',
        'build': 23,
        'releasedAt': '2026-12-23T00:00:00Z',
        'notes': '优化播放体验',
        'force': false,
        'assets': {
          'android-arm64': {
            'url':
                'https://stream.dongwen.cc/download/player/v2.2.16/Dongwen-Player-android-arm64.apk',
            'sha256': validHash,
            'size': 68272874,
          },
          'windows-x64': {
            'url':
                'https://stream.dongwen.cc/download/player/v2.2.16/Dongwen-Player-windows-x64.zip',
            'sha256': validHash,
            'size': 79635405,
          },
        },
      });

      expect(manifest, isNotNull);
      expect(manifest!.version, equals('2.2.16'));
      expect(manifest.build, equals(23));
      expect(manifest.notes, equals('优化播放体验'));
      expect(manifest.assets.keys, containsAll(['android-arm64', 'windows-x64']));
      expect(manifest.assets['android-arm64']!.size, equals(68272874));
    });

    test('rejects non-https URLs and invalid sha256 hashes', () {
      expect(
        UpdateAsset.fromJson({
          'url': 'http://stream.dongwen.cc/download/player/a.apk',
          'sha256': validHash,
        }),
        isNull,
      );
      expect(
        UpdateAsset.fromJson({
          'url': 'https://stream.dongwen.cc/download/player/a.apk',
          'sha256': 'not-a-valid-sha256',
        }),
        isNull,
      );
    });
  });

  group('UpdateService.selectAndroidAssetKey', () {
    const hash =
        '46c93e76bdedfe90f66e8faf80e59674df0fc6e7b97cdbbbc7fbace1a9aaf72c';
    final assets = <String, UpdateAsset>{
      'android-arm64': const UpdateAsset(
        url: 'https://stream.dongwen.cc/download/player/v2.2.15/arm64.apk',
        sha256: hash,
      ),
      'android-armv7': const UpdateAsset(
        url: 'https://stream.dongwen.cc/download/player/v2.2.15/armv7.apk',
        sha256: hash,
      ),
      'android-x86_64': const UpdateAsset(
        url: 'https://stream.dongwen.cc/download/player/v2.2.15/x86_64.apk',
        sha256: hash,
      ),
    };

    test('selects matching ABI in priority order', () {
      expect(
        UpdateService.selectAndroidAssetKey(['arm64-v8a', 'armeabi-v7a'], assets),
        equals('android-arm64'),
      );
      expect(
        UpdateService.selectAndroidAssetKey(['armeabi-v7a'], assets),
        equals('android-armv7'),
      );
      expect(
        UpdateService.selectAndroidAssetKey(['x86_64'], assets),
        equals('android-x86_64'),
      );
      expect(
        UpdateService.selectAndroidAssetKey(['riscv64', 'armeabi-v7a'], assets),
        equals('android-armv7'),
      );
    });
  });

  group('SHA-256 verification and desktop helper scripts', () {
    test('computes and verifies file sha256 accurately', () async {
      final tmp = await Directory.systemTemp.createTemp('dw_upd_test_');
      try {
        final f = File('${tmp.path}/sample.bin');
        await f.writeAsString('dongwen-player-update-test');
        const expected =
            '7789d76d5cc96e4b1993aa5c4fc59457913450056fb6a5ffeb504b4a79e557eb';
        final actual = await UpdateService.computeFileSha256(f);
        expect(actual.length, equals(64));
        expect(await UpdateService.verifyFileSha256(f, actual), isTrue);
        expect(await UpdateService.verifyFileSha256(f, expected == actual ? '0' * 64 : expected), isFalse);
      } finally {
        await tmp.delete(recursive: true);
      }
    });

    test('Windows updater script waits for PID before replacing and relaunches', () {
      final ps = UpdateService.buildWindowsUpdaterScript();
      expect(ps, contains(r'Get-Process -Id $PidToWait'));
      expect(ps, contains('Expand-Archive'));
      expect(ps, contains('Copy-Item'));
      expect(ps, contains(r'Start-Process -FilePath $ExePath'));
    });

    test('Linux updater script waits for PID before replacing and relaunches', () {
      final sh = UpdateService.buildLinuxUpdaterScript();
      expect(sh, contains(r'kill -0 "$PID_TO_WAIT"'));
      expect(sh, contains('tar -xzf'));
      expect(sh, contains('cp -a'));
      expect(sh, contains(r'nohup "$EXE_PATH"'));
    });
  });
}
