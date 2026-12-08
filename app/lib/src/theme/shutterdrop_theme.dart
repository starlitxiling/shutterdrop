import 'package:camera_core/camera_core.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Legacy static light palette preserved for dormant screens and existing tests.
abstract final class ShutterDropColors {
  static const Color canvas = Color(0xFFEFE9DC);
  static const Color surface = Color(0xFFFFFDF8);
  static const Color surfaceElevated = Color(0xFFF6F0E3);
  static const Color border = Color(0x1A18211A);
  static const Color borderStrong = Color(0x3318211A);
  static const Color ink = Color(0xFF18211A);
  static const Color textPrimary = Color(0xFF18211A);
  static const Color textSecondary = Color(0xFF565E4F);
  static const Color textMuted = Color(0xFF8A8E7D);
  static const Color accent = Color(0xFFF4A23A);
  static const Color accentSoft = Color(0x28F4A23A);
  static const Color gold = Color(0xFFF4A23A);
  static const Color cyan = Color(0xFF7CC3BD);
  static const Color success = Color(0xFF2E5B43);
  static const Color successSoft = Color(0xFFE3EEE7);
  static const Color danger = Color(0xFFC8432B);
  static const Color dangerSoft = Color(0xFFFBEAEA);

  static Color forBrand(CameraBrand brand) =>
      ShutterDropPalette.light.forBrand(brand);
}

/// Wildlight · 野光 (Photography × Nature) palette (v3)
/// supporting Day ("晨雾 · 黄金时刻") and Night ("玄武岩 · 火山暗房") materiality.
@immutable
class ShutterDropPalette extends ThemeExtension<ShutterDropPalette> {
  static const Color ember = Color(0xFFFF6A2C);
  static const Color amber = Color(0xFFF4A23A);
  static const Color honey = Color(0xFFFFD58C);
  static const Color moss = Color(0xFF2E5B43);
  static const Color mossDeep = Color(0xFF142B20);
  static const Color lichen = Color(0xFFC4D3A8);
  static const Color glacier = Color(0xFF7CC3BD);
  static const Color basalt = Color(0xFF0C0E0B);

  static const List<String> serifFontFallback = [
    'Songti SC',
    'Noto Serif CJK SC',
    'Source Han Serif SC',
    'STSong',
    'Georgia',
    'serif',
  ];

  static const List<String> displayFontFallback = [
    'Didot',
    'Georgia',
    'Playfair Display',
    'Times New Roman',
    'serif',
  ];
  const ShutterDropPalette({
    required this.canvas,
    required this.surface,
    required this.surfaceElevated,
    required this.surfaceSunken,
    required this.instrumentPlate,
    required this.instrumentInk,
    required this.border,
    required this.borderStrong,
    required this.specularHighlight,
    required this.shadowColor,
    required this.ink,
    required this.onInk,
    required this.textPrimary,
    required this.textSecondary,
    required this.textMuted,
    required this.accent,
    required this.accentDeep,
    required this.accentSoft,
    required this.onAccent,
    required this.ctaPrimaryBg,
    required this.ctaPrimaryFg,
    required this.gold,
    required this.cyan,
    required this.success,
    required this.successSoft,
    required this.danger,
    required this.dangerSoft,
    required this.isDark,
  });

  final Color canvas;
  final Color surface;
  final Color surfaceElevated;
  final Color surfaceSunken;
  final Color instrumentPlate;
  final Color instrumentInk;
  final Color border;
  final Color borderStrong;
  final Color specularHighlight;
  final Color shadowColor;
  final Color ink;
  final Color onInk;
  final Color textPrimary;
  final Color textSecondary;
  final Color textMuted;
  final Color accent;
  final Color accentDeep;
  final Color accentSoft;
  final Color onAccent;
  final Color ctaPrimaryBg;
  final Color ctaPrimaryFg;
  final Color gold;
  final Color cyan;
  final Color success;
  final Color successSoft;
  final Color danger;
  final Color dangerSoft;
  final bool isDark;

  static const ShutterDropPalette light = ShutterDropPalette(
    canvas: Color(0xFFEFE9DC),
    surface: Color(0xFFFFFDF8),
    surfaceElevated: Color(0xFFF6F0E3),
    surfaceSunken: Color(0xFFE5DEC9),
    instrumentPlate: Color(0xFF142B20),
    instrumentInk: Color(0xFFFFF8EA),
    border: Color(0x1A18211A),
    borderStrong: Color(0x3318211A),
    specularHighlight: Color(0xE6FFFFFF),
    shadowColor: Color(0x1F142B20),
    ink: Color(0xFF18211A),
    onInk: Color(0xFFFFF8EA),
    textPrimary: Color(0xFF18211A),
    textSecondary: Color(0xFF565E4F),
    textMuted: Color(0xFF8A8E7D),
    accent: Color(0xFFF4A23A),
    accentDeep: Color(0xFFD9821E),
    accentSoft: Color(0x28F4A23A),
    onAccent: Color(0xFF2A1604),
    ctaPrimaryBg: Color(0xFF142B20),
    ctaPrimaryFg: Color(0xFFFFF8EA),
    gold: Color(0xFFF4A23A),
    cyan: Color(0xFF7CC3BD),
    success: Color(0xFF2E5B43),
    successSoft: Color(0xFFE3EEE7),
    danger: Color(0xFFC8432B),
    dangerSoft: Color(0xFFFBEAEA),
    isDark: false,
  );

  static const ShutterDropPalette dark = ShutterDropPalette(
    canvas: Color(0xFF0C0E0B),
    surface: Color(0xFF171A15),
    surfaceElevated: Color(0xFF20241D),
    surfaceSunken: Color(0xFF080A07),
    instrumentPlate: Color(0xFF151813),
    instrumentInk: Color(0xFFF2ECDF),
    border: Color(0x17F2ECDF),
    borderStrong: Color(0x2EF2ECDF),
    specularHighlight: Color(0x1CFFF6E8),
    shadowColor: Color(0x7A000000),
    ink: Color(0xFFF2ECDF),
    onInk: Color(0xFF0C0E0B),
    textPrimary: Color(0xFFF2ECDF),
    textSecondary: Color(0xFFA9AB9C),
    textMuted: Color(0xFF6F7366),
    accent: Color(0xFFFF6A2C),
    accentDeep: Color(0xFFE05218),
    accentSoft: Color(0x24FF6A2C),
    onAccent: Color(0xFF1D0700),
    ctaPrimaryBg: Color(0xFFFF6A2C),
    ctaPrimaryFg: Color(0xFF1D0700),
    gold: Color(0xFFFFD58C),
    cyan: Color(0xFF7CC3BD),
    success: Color(0xFF8FE0A6),
    successSoft: Color(0xFF15261D),
    danger: Color(0xFFFF7A66),
    dangerSoft: Color(0xFF2E1714),
    isDark: true,
  );

  Color forBrand(CameraBrand brand) {
    if (isDark) {
      return switch (brand) {
        CameraBrand.nikon => const Color(0xFFE2AE42),
        CameraBrand.hasselblad => const Color(0xFFEA7448),
        CameraBrand.sony => const Color(0xFFC88454),
        CameraBrand.canon => const Color(0xFFE55A64),
        CameraBrand.fujifilm => const Color(0xFF42B396),
        CameraBrand.generic => textSecondary,
      };
    }
    return switch (brand) {
      CameraBrand.nikon => const Color(0xFFC28B1E),
      CameraBrand.hasselblad => const Color(0xFFD45224),
      CameraBrand.sony => const Color(0xFF9C5C30),
      CameraBrand.canon => const Color(0xFFC22B35),
      CameraBrand.fujifilm => const Color(0xFF1E7861),
      CameraBrand.generic => textSecondary,
    };
  }

  @override
  ShutterDropPalette copyWith({
    Color? canvas,
    Color? surface,
    Color? surfaceElevated,
    Color? surfaceSunken,
    Color? instrumentPlate,
    Color? instrumentInk,
    Color? border,
    Color? borderStrong,
    Color? specularHighlight,
    Color? shadowColor,
    Color? ink,
    Color? onInk,
    Color? textPrimary,
    Color? textSecondary,
    Color? textMuted,
    Color? accent,
    Color? accentDeep,
    Color? accentSoft,
    Color? onAccent,
    Color? ctaPrimaryBg,
    Color? ctaPrimaryFg,
    Color? gold,
    Color? cyan,
    Color? success,
    Color? successSoft,
    Color? danger,
    Color? dangerSoft,
    bool? isDark,
  }) {
    return ShutterDropPalette(
      canvas: canvas ?? this.canvas,
      surface: surface ?? this.surface,
      surfaceElevated: surfaceElevated ?? this.surfaceElevated,
      surfaceSunken: surfaceSunken ?? this.surfaceSunken,
      instrumentPlate: instrumentPlate ?? this.instrumentPlate,
      instrumentInk: instrumentInk ?? this.instrumentInk,
      border: border ?? this.border,
      borderStrong: borderStrong ?? this.borderStrong,
      specularHighlight: specularHighlight ?? this.specularHighlight,
      shadowColor: shadowColor ?? this.shadowColor,
      ink: ink ?? this.ink,
      onInk: onInk ?? this.onInk,
      textPrimary: textPrimary ?? this.textPrimary,
      textSecondary: textSecondary ?? this.textSecondary,
      textMuted: textMuted ?? this.textMuted,
      accent: accent ?? this.accent,
      accentDeep: accentDeep ?? this.accentDeep,
      accentSoft: accentSoft ?? this.accentSoft,
      onAccent: onAccent ?? this.onAccent,
      ctaPrimaryBg: ctaPrimaryBg ?? this.ctaPrimaryBg,
      ctaPrimaryFg: ctaPrimaryFg ?? this.ctaPrimaryFg,
      gold: gold ?? this.gold,
      cyan: cyan ?? this.cyan,
      success: success ?? this.success,
      successSoft: successSoft ?? this.successSoft,
      danger: danger ?? this.danger,
      dangerSoft: dangerSoft ?? this.dangerSoft,
      isDark: isDark ?? this.isDark,
    );
  }

  @override
  ShutterDropPalette lerp(
    covariant ThemeExtension<ShutterDropPalette>? other,
    double t,
  ) {
    if (other is! ShutterDropPalette) return this;
    return ShutterDropPalette(
      canvas: Color.lerp(canvas, other.canvas, t) ?? canvas,
      surface: Color.lerp(surface, other.surface, t) ?? surface,
      surfaceElevated:
          Color.lerp(surfaceElevated, other.surfaceElevated, t) ??
              surfaceElevated,
      surfaceSunken:
          Color.lerp(surfaceSunken, other.surfaceSunken, t) ?? surfaceSunken,
      instrumentPlate:
          Color.lerp(instrumentPlate, other.instrumentPlate, t) ??
              instrumentPlate,
      instrumentInk:
          Color.lerp(instrumentInk, other.instrumentInk, t) ?? instrumentInk,
      border: Color.lerp(border, other.border, t) ?? border,
      borderStrong:
          Color.lerp(borderStrong, other.borderStrong, t) ?? borderStrong,
      specularHighlight:
          Color.lerp(specularHighlight, other.specularHighlight, t) ??
              specularHighlight,
      shadowColor:
          Color.lerp(shadowColor, other.shadowColor, t) ?? shadowColor,
      ink: Color.lerp(ink, other.ink, t) ?? ink,
      onInk: Color.lerp(onInk, other.onInk, t) ?? onInk,
      textPrimary: Color.lerp(textPrimary, other.textPrimary, t) ?? textPrimary,
      textSecondary:
          Color.lerp(textSecondary, other.textSecondary, t) ?? textSecondary,
      textMuted: Color.lerp(textMuted, other.textMuted, t) ?? textMuted,
      accent: Color.lerp(accent, other.accent, t) ?? accent,
      accentDeep: Color.lerp(accentDeep, other.accentDeep, t) ?? accentDeep,
      accentSoft: Color.lerp(accentSoft, other.accentSoft, t) ?? accentSoft,
      onAccent: Color.lerp(onAccent, other.onAccent, t) ?? onAccent,
      ctaPrimaryBg:
          Color.lerp(ctaPrimaryBg, other.ctaPrimaryBg, t) ?? ctaPrimaryBg,
      ctaPrimaryFg:
          Color.lerp(ctaPrimaryFg, other.ctaPrimaryFg, t) ?? ctaPrimaryFg,
      gold: Color.lerp(gold, other.gold, t) ?? gold,
      cyan: Color.lerp(cyan, other.cyan, t) ?? cyan,
      success: Color.lerp(success, other.success, t) ?? success,
      successSoft:
          Color.lerp(successSoft, other.successSoft, t) ?? successSoft,
      danger: Color.lerp(danger, other.danger, t) ?? danger,
      dangerSoft: Color.lerp(dangerSoft, other.dangerSoft, t) ?? dangerSoft,
      isDark: t < 0.5 ? isDark : other.isDark,
    );
  }
}

extension ShutterDropThemeX on BuildContext {
  ShutterDropPalette get sdColors =>
      Theme.of(this).extension<ShutterDropPalette>() ?? ShutterDropPalette.light;
}

ThemeData buildShutterDropTheme() => buildShutterDropLightTheme();

ThemeData buildShutterDropLightTheme() => _buildTheme(ShutterDropPalette.light);

ThemeData buildShutterDropDarkTheme() => _buildTheme(ShutterDropPalette.dark);

ThemeData _buildTheme(ShutterDropPalette p) {
  final scheme = (p.isDark ? ColorScheme.dark : ColorScheme.light)(
    primary: p.ctaPrimaryBg,
    onPrimary: p.ctaPrimaryFg,
    primaryContainer: p.accentSoft,
    onPrimaryContainer: p.accent,
    secondary: p.accent,
    onSecondary: p.onAccent,
    secondaryContainer: p.surfaceElevated,
    onSecondaryContainer: p.ink,
    surface: p.surface,
    onSurface: p.textPrimary,
    surfaceContainerHighest: p.surfaceElevated,
    onSurfaceVariant: p.textSecondary,
    outline: p.borderStrong,
    outlineVariant: p.border,
    error: p.danger,
    onError: p.surface,
  );

  final overlayStyle = (p.isDark
          ? SystemUiOverlayStyle.light
          : SystemUiOverlayStyle.dark)
      .copyWith(
    statusBarColor: Colors.transparent,
    systemNavigationBarColor: p.surface,
    systemNavigationBarIconBrightness:
        p.isDark ? Brightness.light : Brightness.dark,
  );

  return ThemeData(
    useMaterial3: true,
    brightness: p.isDark ? Brightness.dark : Brightness.light,
    colorScheme: scheme,
    scaffoldBackgroundColor: p.canvas,
    extensions: [p],
    fontFamilyFallback: const [
      'PingFang SC',
      'Hiragino Sans GB',
      'Microsoft YaHei',
      'Noto Sans CJK SC',
      'sans-serif',
    ],
    textTheme: TextTheme(
      displaySmall: TextStyle(
        color: p.textPrimary,
        fontSize: 26,
        fontWeight: FontWeight.w700,
        letterSpacing: -0.6,
        height: 1.22,
      ),
      headlineMedium: TextStyle(
        color: p.textPrimary,
        fontSize: 24,
        fontWeight: FontWeight.w700,
        letterSpacing: -0.5,
        height: 1.25,
      ),
      titleLarge: TextStyle(
        color: p.textPrimary,
        fontSize: 20,
        fontWeight: FontWeight.w700,
        letterSpacing: -0.35,
        height: 1.3,
      ),
      titleMedium: TextStyle(
        color: p.textPrimary,
        fontSize: 16,
        fontWeight: FontWeight.w700,
        letterSpacing: -0.15,
        height: 1.35,
      ),
      titleSmall: TextStyle(
        color: p.textPrimary,
        fontSize: 14,
        fontWeight: FontWeight.w600,
        height: 1.4,
      ),
      bodyMedium: TextStyle(
        color: p.textPrimary,
        fontSize: 13.5,
        height: 1.6,
      ),
      bodySmall: TextStyle(
        color: p.textSecondary,
        fontSize: 12.5,
        height: 1.55,
      ),
    ),
    appBarTheme: AppBarTheme(
      backgroundColor: p.canvas,
      surfaceTintColor: Colors.transparent,
      scrolledUnderElevation: 0,
      foregroundColor: p.textPrimary,
      elevation: 0,
      centerTitle: false,
      systemOverlayStyle: overlayStyle,
      titleTextStyle: TextStyle(
        color: p.textPrimary,
        fontSize: 18.5,
        fontWeight: FontWeight.w700,
        letterSpacing: -0.45,
      ),
    ),
    cardTheme: CardThemeData(
      color: p.surface,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: BorderSide(color: p.border, width: 1),
      ),
      margin: EdgeInsets.zero,
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        backgroundColor: p.ctaPrimaryBg,
        foregroundColor: p.ctaPrimaryFg,
        disabledBackgroundColor: p.surfaceElevated,
        disabledForegroundColor: p.textMuted,
        elevation: 0,
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
        minimumSize: const Size(0, 48),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
        ),
        textStyle: const TextStyle(
          fontSize: 14.5,
          fontWeight: FontWeight.w700,
          letterSpacing: 0.1,
        ),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        backgroundColor: p.surface,
        foregroundColor: p.ink,
        disabledForegroundColor: p.textMuted,
        elevation: 0,
        side: BorderSide(
          color: p.borderStrong,
          width: 1,
        ),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        minimumSize: const Size(0, 44),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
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
        foregroundColor: p.textSecondary,
        disabledForegroundColor: p.textMuted,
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
        foregroundColor: p.textPrimary,
      ),
    ),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: p.surface,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      height: 62,
      indicatorColor: p.surfaceElevated,
      indicatorShape: const StadiumBorder(),
      labelTextStyle: WidgetStateProperty.resolveWith((states) {
        final selected = states.contains(WidgetState.selected);
        return TextStyle(
          fontSize: 12,
          fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
          color: selected ? p.ink : p.textSecondary,
        );
      }),
      iconTheme: WidgetStateProperty.resolveWith((states) {
        final selected = states.contains(WidgetState.selected);
        return IconThemeData(
          size: 22,
          color: selected ? p.ink : p.textSecondary,
        );
      }),
    ),
    chipTheme: ChipThemeData(
      backgroundColor: p.surfaceElevated,
      selectedColor: p.accentSoft,
      checkmarkColor: p.accent,
      side: BorderSide(color: p.border),
      labelStyle: TextStyle(
        fontSize: 12.5,
        fontWeight: FontWeight.w500,
        color: p.textPrimary,
      ),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      shape: const StadiumBorder(),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: p.surfaceElevated,
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: BorderSide(color: p.border),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: BorderSide(color: p.border),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: BorderSide(
          color: p.accent,
          width: 1.4,
        ),
      ),
      labelStyle: TextStyle(
        color: p.textSecondary,
        fontSize: 13,
      ),
      hintStyle: TextStyle(
        color: p.textMuted,
        fontSize: 13,
      ),
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
    ),
    switchTheme: SwitchThemeData(
      thumbColor: WidgetStateProperty.resolveWith((states) {
        if (states.contains(WidgetState.selected)) {
          return p.onAccent;
        }
        return p.textSecondary;
      }),
      trackColor: WidgetStateProperty.resolveWith((states) {
        if (states.contains(WidgetState.selected)) {
          return p.accent;
        }
        return p.surfaceElevated;
      }),
      trackOutlineColor: WidgetStateProperty.resolveWith((states) {
        if (states.contains(WidgetState.selected)) {
          return Colors.transparent;
        }
        return p.borderStrong;
      }),
    ),
    dividerTheme: DividerThemeData(
      color: p.border,
      thickness: 1,
      space: 1,
    ),
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: Colors.transparent,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      showDragHandle: false,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: p.surface,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: BorderSide(color: p.border),
      ),
    ),
    snackBarTheme: SnackBarThemeData(
      backgroundColor: p.instrumentPlate,
      contentTextStyle: TextStyle(
        color: p.instrumentInk,
        fontSize: 13,
      ),
      behavior: SnackBarBehavior.floating,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(10),
        side: BorderSide(color: p.border),
      ),
    ),
  );
}
