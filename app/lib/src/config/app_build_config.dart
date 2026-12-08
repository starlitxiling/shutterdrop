import 'package:flutter/foundation.dart';

class AppBuildConfig {
  const AppBuildConfig._();

  /// Fallback version string synchronized with `app/pubspec.yaml`.
  static const String appVersion = '0.5.0';

  /// GitHub repository slug (`owner/repo`) used for in-app Release checks.
  static const String githubRepo = 'starlitxiling/shutterdrop';

  static const String releasesPageUrl =
      'https://github.com/$githubRepo/releases/latest';

  static const String latestReleaseApiUrl =
      'https://api.github.com/repos/$githubRepo/releases/latest';

  /// Enables offline virtual cameras, simulated power-off wakeup,
  /// simulated FTP push, simulated BLE pairing, and developer diagnostics.
  /// Defaults to `kDebugMode` so Release builds stay clean for photographers;
  /// pass `--dart-define=ENABLE_DEMO_SIM=true|false` to override explicitly.
  static const bool enableDemoSim = bool.fromEnvironment(
    'ENABLE_DEMO_SIM',
    defaultValue: kDebugMode,
  );
}
