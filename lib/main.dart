import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:fvp/fvp.dart' as fvp;
import 'package:media_kit/media_kit.dart';

import 'app.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  MediaKit.ensureInitialized();
  if (!kIsWeb &&
      (Platform.isAndroid || Platform.isWindows || Platform.isLinux)) {
    final fontsDir = Platform.isAndroid
        ? '/system/fonts'
        : Platform.isWindows
            ? r'C:\Windows\Fonts'
            : '/usr/share/fonts';
    fvp.registerWith(
      options: {
        'platforms': ['android', 'windows', 'linux'],
        'global': {
          'subtitle.fonts.dir': fontsDir,
          'subtitle.seek_on_switch': 1,
        },
      },
    );
  }
  runApp(const DongwenApp());
}
