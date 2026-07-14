import 'package:flutter/material.dart';

/// Design tokens for the NitroVani demo, taken from a validated data-viz
/// reference palette (CVD-checked per surface with the palette validator).
///
/// Roles, not decoration:
/// - [dataPrimary]  (violet)  — magnitude marks: waveform, spectrum, meter.
/// - [dataSecondary](aqua)    — the oscilloscope trace (separate chart).
/// - [silence]                — neutral ink for "no voice" marks.
/// - status colors are FIXED (never reused as series) and always ship with
///   an icon or text label — color never carries meaning alone.
class VaniTokens extends ThemeExtension<VaniTokens> {
  const VaniTokens({
    required this.dataPrimary,
    required this.dataSecondary,
    required this.silence,
    required this.statusGood,
    required this.statusWarning,
    required this.statusCritical,
    required this.chartSurface,
  });

  final Color dataPrimary;
  final Color dataSecondary;
  final Color silence;
  final Color statusGood;
  final Color statusWarning;
  final Color statusCritical;

  /// Recessed panel behind scope/spectrum plots.
  final Color chartSurface;

  /// Light-surface steps (surface #fcfcfb).
  static const light = VaniTokens(
    dataPrimary: Color(0xFF3457D5),
    dataSecondary: Color(0xFF0B8F75),
    silence: Color(0xFF9C9B94), // neutral ink, recessive
    statusGood: Color(0xFF0CA30C),
    statusWarning: Color(0xFFB97F00), // warning stepped darker for light text
    statusCritical: Color(0xFFD03B3B),
    chartSurface: Color(0xFFF3F5F8),
  );

  /// Dark-surface steps (surface #1a1a19) — selected, not auto-flipped.
  static const dark = VaniTokens(
    dataPrimary: Color(0xFF87A0FF),
    dataSecondary: Color(0xFF3DD2B3),
    silence: Color(0xFF74777E),
    statusGood: Color(0xFF0CA30C),
    statusWarning: Color(0xFFFAB219),
    statusCritical: Color(0xFFE66767), // stepped up for dark-surface contrast
    chartSurface: Color(0xFF20242B),
  );

  @override
  VaniTokens copyWith({
    Color? dataPrimary,
    Color? dataSecondary,
    Color? silence,
    Color? statusGood,
    Color? statusWarning,
    Color? statusCritical,
    Color? chartSurface,
  }) {
    return VaniTokens(
      dataPrimary: dataPrimary ?? this.dataPrimary,
      dataSecondary: dataSecondary ?? this.dataSecondary,
      silence: silence ?? this.silence,
      statusGood: statusGood ?? this.statusGood,
      statusWarning: statusWarning ?? this.statusWarning,
      statusCritical: statusCritical ?? this.statusCritical,
      chartSurface: chartSurface ?? this.chartSurface,
    );
  }

  @override
  VaniTokens lerp(VaniTokens? other, double t) {
    if (other == null) return this;
    return VaniTokens(
      dataPrimary: Color.lerp(dataPrimary, other.dataPrimary, t)!,
      dataSecondary: Color.lerp(dataSecondary, other.dataSecondary, t)!,
      silence: Color.lerp(silence, other.silence, t)!,
      statusGood: Color.lerp(statusGood, other.statusGood, t)!,
      statusWarning: Color.lerp(statusWarning, other.statusWarning, t)!,
      statusCritical: Color.lerp(statusCritical, other.statusCritical, t)!,
      chartSurface: Color.lerp(chartSurface, other.chartSurface, t)!,
    );
  }
}

extension VaniTokensContext on BuildContext {
  VaniTokens get vani =>
      Theme.of(this).extension<VaniTokens>() ?? VaniTokens.light;
}

ThemeData _buildTheme(Brightness brightness) {
  final isDark = brightness == Brightness.dark;
  final tokens = isDark ? VaniTokens.dark : VaniTokens.light;

  final scheme = ColorScheme.fromSeed(
    seedColor: tokens.dataPrimary,
    brightness: brightness,
    surface: isDark ? const Color(0xFF15181D) : const Color(0xFFF8FAFC),
  ).copyWith(primary: tokens.dataPrimary);

  return ThemeData(
    useMaterial3: true,
    colorScheme: scheme,
    scaffoldBackgroundColor: scheme.surface,
    visualDensity: VisualDensity.standard,
    appBarTheme: AppBarTheme(
      backgroundColor: scheme.surface,
      surfaceTintColor: Colors.transparent,
      centerTitle: true,
      titleTextStyle: TextStyle(
        color: scheme.onSurface,
        fontSize: 17,
        fontWeight: FontWeight.w700,
        letterSpacing: 0,
      ),
    ),
    cardTheme: CardThemeData(
      elevation: 0,
      color: isDark ? const Color(0xFF1B1F26) : Colors.white,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(8),
        side: BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.5)),
      ),
      margin: EdgeInsets.zero,
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: isDark ? const Color(0xFF20242B) : const Color(0xFFF7F9FC),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(8),
        borderSide: BorderSide(color: scheme.outlineVariant),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(8),
        borderSide: BorderSide(color: scheme.outlineVariant),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(8),
        borderSide: BorderSide(color: scheme.primary, width: 1.4),
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
      ),
    ),
    iconButtonTheme: IconButtonThemeData(
      style: IconButton.styleFrom(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
      ),
    ),
    dividerTheme: DividerThemeData(
      color: scheme.outlineVariant.withValues(alpha: 0.5),
      space: 1,
    ),
    extensions: [tokens],
  );
}

ThemeData buildVaniLightTheme() => _buildTheme(Brightness.light);
ThemeData buildVaniDarkTheme() => _buildTheme(Brightness.dark);
