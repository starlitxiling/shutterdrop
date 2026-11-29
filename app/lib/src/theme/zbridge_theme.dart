import 'package:flutter/material.dart';

abstract final class ZBridgeColors {
  static const Color canvas = Color(0xFF0E1014);
  static const Color surface = Color(0xFF171B22);
  static const Color surfaceElevated = Color(0xFF1F2530);
  static const Color border = Color(0xFF2B3240);
  static const Color accent = Color(0xFFF5B731); // Nikon-inspired amber gold
  static const Color cyan = Color(0xFF2DD4BF); // High-speed link badge
  static const Color success = Color(0xFF22C55E);
  static const Color danger = Color(0xFFEF4444);
  static const Color textPrimary = Color(0xFFF3F5F8);
  static const Color textSecondary = Color(0xFF9AA4B5);
}

ThemeData buildZBridgeTheme() {
  const baseScheme = ColorScheme.dark(
    primary: ZBridgeColors.accent,
    onPrimary: Color(0xFF141108),
    secondary: ZBridgeColors.cyan,
    onSecondary: Color(0xFF061B18),
    surface: ZBridgeColors.surface,
    onSurface: ZBridgeColors.textPrimary,
    error: ZBridgeColors.danger,
  );

  return ThemeData(
    useMaterial3: true,
    brightness: Brightness.dark,
    colorScheme: baseScheme,
    scaffoldBackgroundColor: ZBridgeColors.canvas,
    fontFamilyFallback: const [
      'PingFang SC',
      'Hiragino Sans GB',
      'Microsoft YaHei',
      'Noto Sans CJK SC',
      'sans-serif',
    ],
    appBarTheme: const AppBarTheme(
      backgroundColor: ZBridgeColors.canvas,
      foregroundColor: ZBridgeColors.textPrimary,
      elevation: 0,
      centerTitle: false,
      titleTextStyle: TextStyle(
        color: ZBridgeColors.textPrimary,
        fontSize: 18,
        fontWeight: FontWeight.w700,
        letterSpacing: 0.2,
      ),
    ),
    cardTheme: CardThemeData(
      color: ZBridgeColors.surface,
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: const BorderSide(color: ZBridgeColors.border, width: 1),
      ),
      margin: EdgeInsets.zero,
    ),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: ZBridgeColors.surface,
      indicatorColor: ZBridgeColors.accent.withValues(alpha: 0.16),
      labelTextStyle: WidgetStateProperty.resolveWith((states) {
        final selected = states.contains(WidgetState.selected);
        return TextStyle(
          fontSize: 12,
          fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
          color: selected ? ZBridgeColors.accent : ZBridgeColors.textSecondary,
        );
      }),
      iconTheme: WidgetStateProperty.resolveWith((states) {
        final selected = states.contains(WidgetState.selected);
        return IconThemeData(
          color: selected ? ZBridgeColors.accent : ZBridgeColors.textSecondary,
        );
      }),
    ),
    chipTheme: ChipThemeData(
      backgroundColor: ZBridgeColors.surfaceElevated,
      selectedColor: ZBridgeColors.accent.withValues(alpha: 0.2),
      side: const BorderSide(color: ZBridgeColors.border),
      labelStyle: const TextStyle(fontSize: 12, color: ZBridgeColors.textPrimary),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: ZBridgeColors.surfaceElevated,
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: const BorderSide(color: ZBridgeColors.border),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: const BorderSide(color: ZBridgeColors.border),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: const BorderSide(color: ZBridgeColors.accent, width: 1.5),
      ),
      labelStyle: const TextStyle(color: ZBridgeColors.textSecondary),
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
    ),
  );
}
