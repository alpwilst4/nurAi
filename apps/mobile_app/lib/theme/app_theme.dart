// ignore: deprecated_member_use
import 'package:flutter/material.dart';

enum AppPaletteMode { daylightPaper, night, highContrast }

/// Immutable accessibility & reading preferences (WCAG 2.2 AA compliant).
final class ReadingSettings {
  const ReadingSettings({
    this.palette = AppPaletteMode.daylightPaper,
    this.easyView = false,
    this.fontScale = 1.0,
  });

  final AppPaletteMode palette;
  final bool easyView;
  final double fontScale;

  /// Effective touch target height: 48 dp standard, 60 dp in Easy View (56-64 dp guideline).
  double get minTouchTarget => easyView ? 60.0 : 48.0;

  double get effectiveFontScale => (easyView ? fontScale * 1.18 : fontScale).clamp(0.9, 2.0);

  ReadingSettings copyWith({
    AppPaletteMode? palette,
    bool? easyView,
    double? fontScale,
  }) {
    return ReadingSettings(
      palette: palette ?? this.palette,
      easyView: easyView ?? this.easyView,
      fontScale: fontScale ?? this.fontScale,
    );
  }
}

final class ReadingSettingsController extends ValueNotifier<ReadingSettings> {
  ReadingSettingsController() : super(const ReadingSettings());

  void toggleEasyView() {
    value = value.copyWith(easyView: !value.easyView);
  }

  void cyclePalette() {
    final next = switch (value.palette) {
      AppPaletteMode.daylightPaper => AppPaletteMode.night,
      AppPaletteMode.night => AppPaletteMode.highContrast,
      AppPaletteMode.highContrast => AppPaletteMode.daylightPaper,
    };
    value = value.copyWith(palette: next);
  }

  void adjustFontScale(double delta) {
    final next = (value.fontScale + delta).clamp(0.9, 1.8);
    value = value.copyWith(fontScale: next);
  }
}

final class AppThemeBuilder {
  const AppThemeBuilder._();

  static ThemeData build(ReadingSettings settings) {
    final minTarget = settings.minTouchTarget;

    final ColorScheme scheme = switch (settings.palette) {
      AppPaletteMode.daylightPaper => const ColorScheme(
          brightness: Brightness.light,
          primary: Color(0xFF0A5C55),
          onPrimary: Color(0xFFFFFFFF),
          secondary: Color(0xFF8C4E14),
          onSecondary: Color(0xFFFFFFFF),
          error: Color(0xFFA61B1B),
          onError: Color(0xFFFFFFFF),
          surface: Color(0xFFFAF6EE),
          onSurface: Color(0xFF132A33),
          surfaceContainerHighest: Color(0xFFEBE4D6),
          outline: Color(0xFF6B7C82),
        ),
      AppPaletteMode.night => const ColorScheme(
          brightness: Brightness.dark,
          primary: Color(0xFF68D3C8),
          onPrimary: Color(0xFF0A2422),
          secondary: Color(0xFFE5B575),
          onSecondary: Color(0xFF2B1804),
          error: Color(0xFFFF8A80),
          onError: Color(0xFF330606),
          surface: Color(0xFF101C22),
          onSurface: Color(0xFFF3EFE6),
          surfaceContainerHighest: Color(0xFF1D2E37),
          outline: Color(0xFF8AA1AB),
        ),
      AppPaletteMode.highContrast => const ColorScheme(
          brightness: Brightness.light,
          primary: Color(0xFF003B36),
          onPrimary: Color(0xFFFFFFFF),
          secondary: Color(0xFF5C2E00),
          onSecondary: Color(0xFFFFFFFF),
          error: Color(0xFF8A0000),
          onError: Color(0xFFFFFFFF),
          surface: Color(0xFFFFFFFF),
          onSurface: Color(0xFF000000),
          surfaceContainerHighest: Color(0xFFE6ECEA),
          outline: Color(0xFF000000),
        ),
    };

    final isHighContrast = settings.palette == AppPaletteMode.highContrast;

    return ThemeData(
      useMaterial3: true,
      colorScheme: scheme,
      scaffoldBackgroundColor: scheme.surface,
      cardTheme: CardThemeData(
        color: settings.palette == AppPaletteMode.night
            ? const Color(0xFF172730)
            : Colors.white,
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: BorderSide(
            color: isHighContrast
                ? scheme.onSurface
                : scheme.outline.withValues(alpha: 0.35),
            width: isHighContrast ? 2 : 1,
          ),
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          minimumSize: Size(minTarget, minTarget),
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          minimumSize: Size(minTarget, minTarget),
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          side: BorderSide(
            color: isHighContrast ? scheme.onSurface : scheme.primary,
            width: isHighContrast ? 2 : 1.2,
          ),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: settings.palette == AppPaletteMode.night
            ? const Color(0xFF172730)
            : Colors.white,
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(
            color: isHighContrast ? scheme.onSurface : scheme.outline,
            width: isHighContrast ? 2 : 1,
          ),
        ),
      ),
    );
  }
}
