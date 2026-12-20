import 'package:core_domain/core_domain.dart';
// ignore: deprecated_member_use
import 'package:flutter/material.dart';

enum AppPaletteMode { daylightPaper, night, highContrast }

/// Lightweight record of the user's most recently opened work & passage.
final class LastReadPosition {
  const LastReadPosition({
    required this.workId,
    required this.workTitle,
    required this.langCode,
    this.passageId,
    this.chapterPath,
  });

  final String workId;
  final String workTitle;
  final String langCode;
  final PassageId? passageId;
  final String? chapterPath;
}

/// Immutable accessibility, language & reading preferences (WCAG 2.2 AA compliant).
final class ReadingSettings {
  const ReadingSettings({
    this.palette = AppPaletteMode.daylightPaper,
    this.easyView = false,
    this.fontScale = 1.0,
    this.selectedLangCode = 'tr',
    this.lastRead,
  });

  final AppPaletteMode palette;
  final bool easyView;
  final double fontScale;
  final String selectedLangCode;
  final LastReadPosition? lastRead;

  /// Effective touch target height: 48 dp standard, 60 dp in Easy View (56-64 dp guideline).
  double get minTouchTarget => easyView ? 60.0 : 48.0;

  double get effectiveFontScale =>
      (easyView ? fontScale * 1.18 : fontScale).clamp(0.9, 2.0);

  ReadingSettings copyWith({
    AppPaletteMode? palette,
    bool? easyView,
    double? fontScale,
    String? selectedLangCode,
    LastReadPosition? lastRead,
  }) {
    return ReadingSettings(
      palette: palette ?? this.palette,
      easyView: easyView ?? this.easyView,
      fontScale: fontScale ?? this.fontScale,
      selectedLangCode: selectedLangCode ?? this.selectedLangCode,
      lastRead: lastRead ?? this.lastRead,
    );
  }
}

final class ReadingSettingsController extends ValueNotifier<ReadingSettings> {
  ReadingSettingsController() : super(const ReadingSettings());

  void toggleEasyView() {
    value = value.copyWith(easyView: !value.easyView);
  }

  void setPalette(AppPaletteMode mode) {
    value = value.copyWith(palette: mode);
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

  void setFontScale(double scale) {
    value = value.copyWith(fontScale: scale.clamp(0.9, 1.8));
  }

  void setSelectedLangCode(String langCode) {
    final norm = langCode.trim().toLowerCase();
    if (norm == value.selectedLangCode) return;
    value = value.copyWith(selectedLangCode: norm);
  }

  void recordLastRead(LastReadPosition pos) {
    value = value.copyWith(lastRead: pos);
  }
}

/// Centers desktop/tablet layouts comfortably so prose & chat never stretch across ultra-wide windows.
class CalmContentFrame extends StatelessWidget {
  const CalmContentFrame({
    super.key,
    required this.child,
    this.maxWidth = 860,
  });

  final Widget child;
  final double maxWidth;

  @override
  Widget build(BuildContext context) {
    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: maxWidth),
        child: child,
      ),
    );
  }
}

final class AppThemeBuilder {
  const AppThemeBuilder._();

  static ThemeData build(ReadingSettings settings) {
    final minTarget = settings.minTouchTarget;

    final ColorScheme scheme = switch (settings.palette) {
      AppPaletteMode.daylightPaper => const ColorScheme(
          brightness: Brightness.light,
          primary: Color(0xFF0F5C52),
          onPrimary: Color(0xFFFFFFFF),
          primaryContainer: Color(0xFFDCEEE9),
          onPrimaryContainer: Color(0xFF0A3933),
          secondary: Color(0xFF9A5B1A),
          onSecondary: Color(0xFFFFFFFF),
          secondaryContainer: Color(0xFFF6E7D4),
          onSecondaryContainer: Color(0xFF4D2B08),
          error: Color(0xFFB3261E),
          onError: Color(0xFFFFFFFF),
          surface: Color(0xFFFAF7F2),
          onSurface: Color(0xFF1A262B),
          surfaceContainerHighest: Color(0xFFEEE8DD),
          surfaceContainerLow: Color(0xFFF4EFE6),
          outline: Color(0xFF8A969B),
          outlineVariant: Color(0xFFDDD5C7),
        ),
      AppPaletteMode.night => const ColorScheme(
          brightness: Brightness.dark,
          primary: Color(0xFF6DD5C9),
          onPrimary: Color(0xFF082622),
          primaryContainer: Color(0xFF173D39),
          onPrimaryContainer: Color(0xFFCFF4EF),
          secondary: Color(0xFFE8B97A),
          onSecondary: Color(0xFF2E1A04),
          secondaryContainer: Color(0xFF3E2C15),
          onSecondaryContainer: Color(0xFFFBE6C8),
          error: Color(0xFFFF8A80),
          onError: Color(0xFF330606),
          surface: Color(0xFF0F171D),
          onSurface: Color(0xFFF0ECE3),
          surfaceContainerHighest: Color(0xFF1C2B35),
          surfaceContainerLow: Color(0xFF152129),
          outline: Color(0xFF7B909B),
          outlineVariant: Color(0xFF283A46),
        ),
      AppPaletteMode.highContrast => const ColorScheme(
          brightness: Brightness.light,
          primary: Color(0xFF003B36),
          onPrimary: Color(0xFFFFFFFF),
          primaryContainer: Color(0xFFD4ECE8),
          onPrimaryContainer: Color(0xFF002420),
          secondary: Color(0xFF5C2E00),
          onSecondary: Color(0xFFFFFFFF),
          secondaryContainer: Color(0xFFF4DFC8),
          onSecondaryContainer: Color(0xFF3A1C00),
          error: Color(0xFF8A0000),
          onError: Color(0xFFFFFFFF),
          surface: Color(0xFFFFFFFF),
          onSurface: Color(0xFF000000),
          surfaceContainerHighest: Color(0xFFE6ECEA),
          surfaceContainerLow: Color(0xFFF4F6F5),
          outline: Color(0xFF000000),
          outlineVariant: Color(0xFF000000),
        ),
    };

    final isHighContrast = settings.palette == AppPaletteMode.highContrast;
    final isNight = settings.palette == AppPaletteMode.night;

    return ThemeData(
      useMaterial3: true,
      colorScheme: scheme,
      scaffoldBackgroundColor: scheme.surface,
      appBarTheme: AppBarTheme(
        backgroundColor: scheme.surface,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        centerTitle: false,
        titleTextStyle: TextStyle(
          color: scheme.onSurface,
          fontSize: 20,
          fontWeight: FontWeight.w700,
          letterSpacing: -0.2,
        ),
      ),
      navigationBarTheme: NavigationBarThemeData(
        backgroundColor: isNight ? const Color(0xFF131F27) : Colors.white,
        surfaceTintColor: Colors.transparent,
        indicatorColor: scheme.primaryContainer,
        labelBehavior: NavigationDestinationLabelBehavior.alwaysShow,
        height: settings.easyView ? 76 : 68,
        labelTextStyle: WidgetStateProperty.resolveWith((states) {
          final isSelected = states.contains(WidgetState.selected);
          return TextStyle(
            fontSize: 11.0,
            fontWeight: isSelected ? FontWeight.w700 : FontWeight.w500,
            color: isSelected
                ? scheme.onSurface
                : scheme.onSurfaceVariant,
            overflow: TextOverflow.ellipsis,
          );
        }),
      ),
      cardTheme: CardThemeData(
        color: isNight ? const Color(0xFF16242D) : Colors.white,
        elevation: 0,
        margin: EdgeInsets.zero,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(
            color: isHighContrast
                ? scheme.onSurface
                : scheme.outlineVariant,
            width: isHighContrast ? 2 : 1,
          ),
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          minimumSize: Size(minTarget, minTarget),
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 13),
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
            color: isHighContrast ? scheme.onSurface : scheme.outlineVariant,
            width: isHighContrast ? 2 : 1.2,
          ),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
        ),
      ),
      chipTheme: ChipThemeData(
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(10),
        ),
        side: BorderSide(
          color: isHighContrast ? scheme.onSurface : scheme.outlineVariant,
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: isNight ? const Color(0xFF16242D) : Colors.white,
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: BorderSide(
            color: isHighContrast ? scheme.onSurface : scheme.outlineVariant,
            width: isHighContrast ? 2 : 1,
          ),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: BorderSide(
            color: isHighContrast ? scheme.onSurface : scheme.outlineVariant,
            width: isHighContrast ? 2 : 1,
          ),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: BorderSide(
            color: scheme.primary,
            width: 1.8,
          ),
        ),
      ),
    );
  }
}
