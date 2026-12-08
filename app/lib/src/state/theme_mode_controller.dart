import 'package:flutter/material.dart';
import 'package:shutterdrop_native/shutterdrop_native.dart';

/// Persists and notifies listeners about the user's preferred [ThemeMode]
/// (`system`, `light`, or `dark`) using [ShutterDropNative] preferences.
class ThemeModeController extends ChangeNotifier {
  ThemeModeController({
    ShutterDropNative? native,
    ThemeMode initialMode = ThemeMode.system,
  })  : _native = native ?? ShutterDropNative.instance,
        _themeMode = initialMode;

  static const String _storageKey = 'shutterdrop_theme_mode_v1';

  final ShutterDropNative _native;
  ThemeMode _themeMode;
  bool _initialized = false;

  ThemeMode get themeMode => _themeMode;
  bool get initialized => _initialized;

  Future<void> init() async {
    if (_initialized) return;
    _initialized = true;
    try {
      final raw = await _native.getStringList(_storageKey);
      if (raw.isNotEmpty) {
        final parsed = _parseThemeMode(raw.first);
        if (parsed != _themeMode) {
          _themeMode = parsed;
          notifyListeners();
        }
      }
    } catch (e, st) {
      debugPrint('ThemeModeController.init fallback to system: $e\n$st');
    }
  }

  Future<void> setThemeMode(ThemeMode mode) async {
    if (_themeMode == mode) return;
    _themeMode = mode;
    notifyListeners();
    try {
      await _native.setStringList(_storageKey, [mode.name]);
    } catch (e, st) {
      debugPrint('ThemeModeController.setThemeMode persist failed: $e\n$st');
    }
  }

  static ThemeMode _parseThemeMode(String raw) {
    return switch (raw.trim()) {
      'light' => ThemeMode.light,
      'dark' => ThemeMode.dark,
      _ => ThemeMode.system,
    };
  }
}
