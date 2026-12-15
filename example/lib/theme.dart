import 'package:flutter/material.dart';

/// Design tokens for the NitroVani studio UI.
///
/// Roles, not decoration:
/// - [dataPrimary]  (indigo)  — magnitude marks: waveform, spectrum, meter.
/// - [dataSecondary](teal)    — the oscilloscope trace (separate chart).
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

  static const light = VaniTokens(
    dataPrimary: Color(0xFF4F46E5),
    dataSecondary: Color(0xFF0F766E),
    silence: Color(0xFF94A3B8),
    statusGood: Color(0xFF15803D),
    statusWarning: Color(0xFFB45309),
    statusCritical: Color(0xFFDC2626),
    chartSurface: Color(0xFFEEF2F8),
  );

  static const dark = VaniTokens(
    dataPrimary: Color(0xFF93A4FF),
    dataSecondary: Color(0xFF2DD4BF),
    silence: Color(0xFF6B7486),
    statusGood: Color(0xFF22C55E),
    statusWarning: Color(0xFFFBBF24),
    statusCritical: Color(0xFFF87171),
    chartSurface: Color(0xFF182030),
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

  final surface = isDark ? const Color(0xFF0A0E16) : const Color(0xFFF3F5FA);
  final card = isDark ? const Color(0xFF121A28) : Colors.white;
  final onSurface = isDark ? const Color(0xFFF1F5FB) : const Color(0xFF111827);
  final onSurfaceVariant = isDark
      ? const Color(0xFF94A3B8)
      : const Color(0xFF5B6475);
  final outline = isDark ? const Color(0xFF3A475E) : const Color(0xFFBEC8D8);
  final outlineVariant = isDark
      ? const Color(0xFF283449)
      : const Color(0xFFD8E0EC);

  final scheme =
      ColorScheme.fromSeed(
        seedColor: tokens.dataPrimary,
        brightness: brightness,
      ).copyWith(
        primary: tokens.dataPrimary,
        onPrimary: isDark ? const Color(0xFF0F1520) : Colors.white,
        secondary: tokens.dataSecondary,
        onSecondary: isDark ? const Color(0xFF0F1520) : Colors.white,
        onError: isDark ? const Color(0xFF2A0A0A) : Colors.white,
        surface: surface,
        onSurface: onSurface,
        onSurfaceVariant: onSurfaceVariant,
        outline: outline,
        outlineVariant: outlineVariant,
        surfaceContainerLowest: isDark
            ? const Color(0xFF070A10)
            : const Color(0xFFF8FAFD),
        surfaceContainerLow: isDark
            ? const Color(0xFF0F1520)
            : const Color(0xFFEDF0F7),
        surfaceContainer: isDark
            ? const Color(0xFF151D2B)
            : const Color(0xFFE7ECF5),
        surfaceContainerHigh: isDark
            ? const Color(0xFF1B2536)
            : const Color(0xFFE1E7F1),
        surfaceContainerHighest: isDark
            ? const Color(0xFF223047)
            : const Color(0xFFDAE2ED),
        error: isDark ? const Color(0xFFF87171) : const Color(0xFFDC2626),
        errorContainer: isDark
            ? const Color(0xFF3B1214)
            : const Color(0xFFFEE2E2),
        onErrorContainer: isDark
            ? const Color(0xFFFECACA)
            : const Color(0xFF7F1D1D),
      );

  final baseText = ThemeData(brightness: brightness).textTheme;
  final textTheme = baseText
      .copyWith(
        headlineMedium: baseText.headlineMedium?.copyWith(
          fontWeight: FontWeight.w800,
          letterSpacing: -0.8,
          height: 1.15,
        ),
        headlineSmall: baseText.headlineSmall?.copyWith(
          fontWeight: FontWeight.w800,
          letterSpacing: -0.5,
          height: 1.2,
        ),
        titleLarge: baseText.titleLarge?.copyWith(
          fontWeight: FontWeight.w800,
          letterSpacing: -0.35,
        ),
        titleMedium: baseText.titleMedium?.copyWith(
          fontWeight: FontWeight.w800,
          letterSpacing: -0.2,
        ),
        titleSmall: baseText.titleSmall?.copyWith(
          fontWeight: FontWeight.w700,
          letterSpacing: -0.1,
        ),
        bodyLarge: baseText.bodyLarge?.copyWith(height: 1.45),
        bodyMedium: baseText.bodyMedium?.copyWith(height: 1.4),
        labelLarge: baseText.labelLarge?.copyWith(
          fontWeight: FontWeight.w700,
          letterSpacing: 0.1,
        ),
      )
      .apply(bodyColor: onSurface, displayColor: onSurface);

  return ThemeData(
    useMaterial3: true,
    brightness: brightness,
    colorScheme: scheme,
    scaffoldBackgroundColor: scheme.surface,
    visualDensity: VisualDensity.standard,
    textTheme: textTheme,
    appBarTheme: AppBarTheme(
      backgroundColor: scheme.surface,
      surfaceTintColor: Colors.transparent,
      centerTitle: true,
      titleTextStyle: textTheme.titleMedium?.copyWith(color: onSurface),
    ),
    cardTheme: CardThemeData(
      elevation: 0,
      color: card,
      surfaceTintColor: Colors.transparent,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: BorderSide(color: outlineVariant.withValues(alpha: 0.85)),
      ),
      margin: EdgeInsets.zero,
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: card,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
    ),
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: card,
      modalBackgroundColor: card,
      surfaceTintColor: Colors.transparent,
      showDragHandle: false,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: tokens.chartSurface,
      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
      labelStyle: TextStyle(color: onSurfaceVariant, fontSize: 12),
      floatingLabelStyle: TextStyle(color: scheme.primary, fontSize: 12),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(color: outlineVariant),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(color: outlineVariant.withValues(alpha: 0.9)),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(color: scheme.primary, width: 1.5),
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        minimumSize: const Size(0, 44),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        textStyle: const TextStyle(fontWeight: FontWeight.w700),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        minimumSize: const Size(0, 42),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
        side: BorderSide(color: outlineVariant),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        textStyle: const TextStyle(fontWeight: FontWeight.w600),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        textStyle: const TextStyle(fontWeight: FontWeight.w600),
      ),
    ),
    iconButtonTheme: IconButtonThemeData(
      style: IconButton.styleFrom(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      ),
    ),
    dividerTheme: DividerThemeData(
      color: outlineVariant.withValues(alpha: 0.65),
      space: 1,
    ),
    progressIndicatorTheme: ProgressIndicatorThemeData(
      color: scheme.primary,
      linearTrackColor: scheme.surfaceContainerHighest,
    ),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      backgroundColor: isDark
          ? const Color(0xFF253047)
          : const Color(0xFF111827),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
    ),
    tooltipTheme: TooltipThemeData(
      decoration: BoxDecoration(
        color: isDark ? const Color(0xFF2A354B) : const Color(0xFF1E293B),
        borderRadius: BorderRadius.circular(8),
      ),
      textStyle: const TextStyle(color: Colors.white, fontSize: 12),
    ),
    extensions: [tokens],
  );
}

ThemeData buildVaniLightTheme() => _buildTheme(Brightness.light);
ThemeData buildVaniDarkTheme() => _buildTheme(Brightness.dark);
