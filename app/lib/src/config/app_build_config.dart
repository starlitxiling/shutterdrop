class AppBuildConfig {
  const AppBuildConfig._();

  /// Enables offline virtual cameras, simulated power-off wakeup,
  /// simulated FTP push, simulated BLE pairing, and simulated guest pickup.
  /// Pass `--dart-define=ENABLE_DEMO_SIM=false` for clean production APKs.
  static const bool enableDemoSim = bool.fromEnvironment(
    'ENABLE_DEMO_SIM',
    defaultValue: true,
  );
}
