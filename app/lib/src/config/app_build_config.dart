class AppBuildConfig {
  const AppBuildConfig._();

  /// Fallback version string synchronized with `app/pubspec.yaml`.
  static const String appVersion = '0.2.12';

  /// GitHub repository slug (`owner/repo`) used for in-app Release checks.
  static const String githubRepo = 'starlitxiling/shutterdrop';

  static const String releasesPageUrl =
      'https://github.com/$githubRepo/releases/latest';

  static const String latestReleaseApiUrl =
      'https://api.github.com/repos/$githubRepo/releases/latest';

  /// Enables offline virtual cameras, simulated power-off wakeup,
  /// simulated FTP push, simulated BLE pairing, and simulated guest pickup.
  /// Pass `--dart-define=ENABLE_DEMO_SIM=false` for clean production APKs.
  static const bool enableDemoSim = bool.fromEnvironment(
    'ENABLE_DEMO_SIM',
    defaultValue: true,
  );
}
