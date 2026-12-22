/// Dongwen Player 单一版本真相源（与 pubspec.yaml 保持一致，由单元测试校验）
class AppVersion {
  AppVersion._();

  static const String version = '2.2.16';
  static const int buildNumber = 23;
  static const String fullVersion = '$version+$buildNumber';
  static const String userAgent = 'DongwenPlayer/$version';
}
