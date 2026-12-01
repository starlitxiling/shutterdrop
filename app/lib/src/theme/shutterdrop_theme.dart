import 'package:camera_core/camera_core.dart';
import 'package:flutter/material.dart';

abstract final class ShutterDropColors {
  static const Color canvas = Color(0xFFFAF9F6);
  static const Color surface = Color(0xFFFFFFFF);
  static const Color surfaceElevated = Color(0xFFF3F1EC);
  static const Color border = Color(0x1418181B);
  static const Color borderStrong = Color(0x2418181B);
  static const Color ink = Color(0xFF1E1D1B);
  static const Color textPrimary = Color(0xFF1E1D1B);
  static const Color textSecondary = Color(0xFF6B6862);
  static const Color textMuted = Color(0xFF9A968E);
  static const Color accent = Color(0xFFC85A32);
  static const Color accentSoft = Color(0xFFF6EBE5);
  static const Color gold = Color(0xFFB47B1E);
  static const Color cyan = Color(0xFF2A7B6F);
  static const Color success = Color(0xFF2D7A4F);
  static const Color successSoft = Color(0xFFEAF5EE);
  static const Color danger = Color(0xFFC53B3B);
  static const Color dangerSoft = Color(0xFFFCEEEE);

  static Color forBrand(CameraBrand brand) {
    return switch (brand) {
      CameraBrand.hasselblad => const Color(0xFFC85A32),
      CameraBrand.sony => const Color(0xFFB85A26),
      CameraBrand.nikon => const Color(0xFFB47B1E),
      CameraBrand.canon => const Color(0xFFB83232),
      CameraBrand.fujifilm => const Color(0xFF2A7B6F),
      CameraBrand.generic => const Color(0xFF6B6862),
    };
  }
}

ThemeData buildShutterDropTheme() {
  const baseScheme = ColorScheme.light(
    primary: ShutterDropColors.ink,
    onPrimary: ShutterDropColors.canvas,
    primaryContainer: ShutterDropColors.accentSoft,
    onPrimaryContainer: ShutterDropColors.accent,
    secondary: ShutterDropColors.accent,
    onSecondary: ShutterDropColors.surface,
    secondaryContainer: ShutterDropColors.surfaceElevated,
    onSecondaryContainer: ShutterDropColors.ink,
    surface: ShutterDropColors.surface,
    onSurface: ShutterDropColors.textPrimary,
    surfaceContainerHighest: ShutterDropColors.surfaceElevated,
    onSurfaceVariant: ShutterDropColors.textSecondary,
    outline: ShutterDropColors.borderStrong,
    outlineVariant: ShutterDropColors.border,
    error: ShutterDropColors.danger,
    onError: ShutterDropColors.surface,
  );

  return ThemeData(
    useMaterial3: true,
    brightness: Brightness.light,
    colorScheme: baseScheme,
    scaffoldBackgroundColor: ShutterDropColors.canvas,
    fontFamilyFallback: const [
      'PingFang SC',
      'Hiragino Sans GB',
      'Microsoft YaHei',
      'Noto Sans CJK SC',
      'sans-serif',
    ],
    textTheme: const TextTheme(
      titleLarge: TextStyle(
        color: ShutterDropColors.textPrimary,
        fontSize: 20,
        fontWeight: FontWeight.w700,
        letterSpacing: -0.3,
        height: 1.3,
      ),
      titleMedium: TextStyle(
        color: ShutterDropColors.textPrimary,
        fontSize: 16,
        fontWeight: FontWeight.w700,
        letterSpacing: -0.1,
        height: 1.35,
      ),
      titleSmall: TextStyle(
        color: ShutterDropColors.textPrimary,
        fontSize: 14,
        fontWeight: FontWeight.w600,
        height: 1.4,
      ),
      bodyMedium: TextStyle(
        color: ShutterDropColors.textPrimary,
        fontSize: 14,
        height: 1.55,
      ),
      bodySmall: TextStyle(
        color: ShutterDropColors.textSecondary,
        fontSize: 12.5,
        height: 1.5,
      ),
    ),
    appBarTheme: const AppBarTheme(
      backgroundColor: ShutterDropColors.canvas,
      surfaceTintColor: Colors.transparent,
      scrolledUnderElevation: 0,
      foregroundColor: ShutterDropColors.textPrimary,
      elevation: 0,
      centerTitle: false,
      titleTextStyle: TextStyle(
        color: ShutterDropColors.textPrimary,
        fontSize: 17,
        fontWeight: FontWeight.w700,
        letterSpacing: -0.2,
      ),
    ),
    cardTheme: CardThemeData(
      color: ShutterDropColors.surface,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: const BorderSide(color: ShutterDropColors.border, width: 1),
      ),
      margin: EdgeInsets.zero,
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        backgroundColor: ShutterDropColors.ink,
        foregroundColor: ShutterDropColors.canvas,
        disabledBackgroundColor: ShutterDropColors.surfaceElevated,
        disabledForegroundColor: ShutterDropColors.textMuted,
        elevation: 0,
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 13),
        minimumSize: const Size(0, 44),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(10),
        ),
        textStyle: const TextStyle(
          fontSize: 14,
          fontWeight: FontWeight.w600,
          letterSpacing: 0.1,
        ),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        backgroundColor: ShutterDropColors.surface,
        foregroundColor: ShutterDropColors.ink,
        disabledForegroundColor: ShutterDropColors.textMuted,
        elevation: 0,
        side: const BorderSide(
          color: ShutterDropColors.borderStrong,
          width: 1,
        ),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        minimumSize: const Size(0, 44),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(10),
        ),
        textStyle: const TextStyle(
          fontSize: 14,
          fontWeight: FontWeight.w600,
        ),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        backgroundColor: Colors.transparent,
        foregroundColor: ShutterDropColors.textSecondary,
        disabledForegroundColor: ShutterDropColors.textMuted,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(10),
        ),
        textStyle: const TextStyle(
          fontSize: 13,
          fontWeight: FontWeight.w600,
        ),
      ),
    ),
    iconButtonTheme: IconButtonThemeData(
      style: IconButton.styleFrom(
        foregroundColor: ShutterDropColors.textPrimary,
      ),
    ),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: ShutterDropColors.surface,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      height: 64,
      indicatorColor: ShutterDropColors.surfaceElevated,
      indicatorShape: const StadiumBorder(),
      labelTextStyle: WidgetStateProperty.resolveWith((states) {
        final selected = states.contains(WidgetState.selected);
        return TextStyle(
          fontSize: 12,
          fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
          color: selected
              ? ShutterDropColors.ink
              : ShutterDropColors.textSecondary,
        );
      }),
      iconTheme: WidgetStateProperty.resolveWith((states) {
        final selected = states.contains(WidgetState.selected);
        return IconThemeData(
          size: 22,
          color: selected
              ? ShutterDropColors.ink
              : ShutterDropColors.textSecondary,
        );
      }),
    ),
    chipTheme: ChipThemeData(
      backgroundColor: ShutterDropColors.surfaceElevated,
      selectedColor: ShutterDropColors.accentSoft,
      checkmarkColor: ShutterDropColors.accent,
      side: const BorderSide(color: ShutterDropColors.border),
      labelStyle: const TextStyle(
        fontSize: 12.5,
        fontWeight: FontWeight.w500,
        color: ShutterDropColors.textPrimary,
      ),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      shape: const StadiumBorder(),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: ShutterDropColors.surfaceElevated,
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: const BorderSide(color: ShutterDropColors.border),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: const BorderSide(color: ShutterDropColors.border),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: const BorderSide(
          color: ShutterDropColors.ink,
          width: 1.4,
        ),
      ),
      labelStyle: const TextStyle(
        color: ShutterDropColors.textSecondary,
        fontSize: 13,
      ),
      hintStyle: const TextStyle(
        color: ShutterDropColors.textMuted,
        fontSize: 13,
      ),
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
    ),
    switchTheme: SwitchThemeData(
      thumbColor: WidgetStateProperty.resolveWith((states) {
        if (states.contains(WidgetState.selected)) {
          return ShutterDropColors.surface;
        }
        return ShutterDropColors.textSecondary;
      }),
      trackColor: WidgetStateProperty.resolveWith((states) {
        if (states.contains(WidgetState.selected)) {
          return ShutterDropColors.ink;
        }
        return ShutterDropColors.surfaceElevated;
      }),
      trackOutlineColor: WidgetStateProperty.resolveWith((states) {
        if (states.contains(WidgetState.selected)) {
          return Colors.transparent;
        }
        return ShutterDropColors.borderStrong;
      }),
    ),
    dividerTheme: const DividerThemeData(
      color: ShutterDropColors.border,
      thickness: 1,
      space: 1,
    ),
    bottomSheetTheme: const BottomSheetThemeData(
      backgroundColor: ShutterDropColors.surface,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      showDragHandle: true,
      dragHandleColor: ShutterDropColors.borderStrong,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: ShutterDropColors.surface,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: const BorderSide(color: ShutterDropColors.border),
      ),
    ),
    snackBarTheme: SnackBarThemeData(
      backgroundColor: ShutterDropColors.ink,
      contentTextStyle: const TextStyle(
        color: ShutterDropColors.canvas,
        fontSize: 13,
      ),
      behavior: SnackBarBehavior.floating,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(10),
      ),
    ),
  );
}
