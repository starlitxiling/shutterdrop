import 'package:camera_core/camera_core.dart';
import 'package:flutter/material.dart';

abstract final class ShutterDropColors {
  static const Color canvas = Color(0xFF0D0F13);
  static const Color surface = Color(0xFF161A21);
  static const Color surfaceElevated = Color(0xFF1E242E);
  static const Color border = Color(0xFF2A313F);
  static const Color accent = Color(0xFFFF6B35); // Shutter blade orange
  static const Color gold = Color(0xFFF5B731);
  static const Color cyan = Color(0xFF2DD4BF);
  static const Color success = Color(0xFF22C55E);
  static const Color danger = Color(0xFFEF4444);
  static const Color textPrimary = Color(0xFFF4F6FA);
  static const Color textSecondary = Color(0xFF98A2B3);

  static Color forBrand(CameraBrand brand) => Color(brand.accentHex);
}

ThemeData buildShutterDropTheme() {
  const baseScheme = ColorScheme.dark(
    primary: ShutterDropColors.accent,
    onPrimary: Color(0xFFFFFFFF),
    secondary: ShutterDropColors.cyan,
    onSecondary: Color(0xFF061B18),
    surface: ShutterDropColors.surface,
    onSurface: ShutterDropColors.textPrimary,
    error: ShutterDropColors.danger,
  );

  return ThemeData(
    useMaterial3: true,
    brightness: Brightness.dark,
    colorScheme: baseScheme,
    scaffoldBackgroundColor: ShutterDropColors.canvas,
    fontFamilyFallback: const [
      'PingFang SC',
      'Hiragino Sans GB',
      'Microsoft YaHei',
      'Noto Sans CJK SC',
      'sans-serif',
    ],
    appBarTheme: const AppBarTheme(
      backgroundColor: ShutterDropColors.canvas,
      foregroundColor: ShutterDropColors.textPrimary,
      elevation: 0,
      centerTitle: false,
      titleTextStyle: TextStyle(
        color: ShutterDropColors.textPrimary,
        fontSize: 18,
        fontWeight: FontWeight.w700,
        letterSpacing: 0.2,
      ),
    ),
    cardTheme: CardThemeData(
      color: ShutterDropColors.surface,
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: const BorderSide(color: ShutterDropColors.border, width: 1),
      ),
      margin: EdgeInsets.zero,
    ),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: ShutterDropColors.surface,
      indicatorColor: ShutterDropColors.accent.withValues(alpha: 0.16),
      labelTextStyle: WidgetStateProperty.resolveWith((states) {
        final selected = states.contains(WidgetState.selected);
        return TextStyle(
          fontSize: 12,
          fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
          color:
              selected ? ShutterDropColors.accent : ShutterDropColors.textSecondary,
        );
      }),
      iconTheme: WidgetStateProperty.resolveWith((states) {
        final selected = states.contains(WidgetState.selected);
        return IconThemeData(
          color:
              selected ? ShutterDropColors.accent : ShutterDropColors.textSecondary,
        );
      }),
    ),
    chipTheme: ChipThemeData(
      backgroundColor: ShutterDropColors.surfaceElevated,
      selectedColor: ShutterDropColors.accent.withValues(alpha: 0.2),
      side: const BorderSide(color: ShutterDropColors.border),
      labelStyle:
          const TextStyle(fontSize: 12, color: ShutterDropColors.textPrimary),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: ShutterDropColors.surfaceElevated,
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: const BorderSide(color: ShutterDropColors.border),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: const BorderSide(color: ShutterDropColors.border),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: const BorderSide(color: ShutterDropColors.accent, width: 1.5),
      ),
      labelStyle: const TextStyle(color: ShutterDropColors.textSecondary),
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
    ),
  );
}
