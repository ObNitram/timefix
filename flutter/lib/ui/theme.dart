import 'package:dynamic_color/dynamic_color.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/colors.dart';

/// Colors made by Android from the wallpaper (Android 12+). Null elsewhere.
///
/// Built from the tones of the system rather than with [DynamicColorBuilder],
/// whose color schemes are those of another widget library (`material_ui`).
final wallpaperSchemesProvider =
    FutureProvider<({ColorScheme light, ColorScheme dark})?>((ref) async {
  try {
    final palette = await DynamicColorPlugin.getCorePalette();
    if (palette == null) return null;
    ColorScheme scheme(Brightness brightness) {
      Color pick(int Function(int tone) tones, int light, int dark) =>
          Color(tones(brightness == Brightness.light ? light : dark));
      final primary = palette.primary.get;
      final secondary = palette.secondary.get;
      final tertiary = palette.tertiary.get;
      final neutral = palette.neutral.get;
      final variant = palette.neutralVariant.get;
      return ColorScheme.fromSeed(seedColor: Color(primary(40)), brightness: brightness).copyWith(
        primary: pick(primary, 40, 80),
        onPrimary: pick(primary, 100, 20),
        primaryContainer: pick(primary, 90, 30),
        onPrimaryContainer: pick(primary, 10, 90),
        secondary: pick(secondary, 40, 80),
        onSecondary: pick(secondary, 100, 20),
        secondaryContainer: pick(secondary, 90, 30),
        onSecondaryContainer: pick(secondary, 10, 90),
        tertiary: pick(tertiary, 40, 80),
        onTertiary: pick(tertiary, 100, 20),
        tertiaryContainer: pick(tertiary, 90, 30),
        onTertiaryContainer: pick(tertiary, 10, 90),
        surface: pick(neutral, 98, 6),
        onSurface: pick(neutral, 10, 90),
        onSurfaceVariant: pick(variant, 30, 80),
        surfaceContainerLowest: pick(neutral, 100, 4),
        surfaceContainerLow: pick(neutral, 96, 10),
        surfaceContainer: pick(neutral, 94, 12),
        surfaceContainerHigh: pick(neutral, 92, 17),
        surfaceContainerHighest: pick(neutral, 90, 22),
        outline: pick(variant, 50, 60),
        outlineVariant: pick(variant, 80, 30),
        inverseSurface: pick(neutral, 20, 90),
        onInverseSurface: pick(neutral, 95, 20),
        inversePrimary: pick(primary, 80, 40),
      );
    }

    return (light: scheme(Brightness.light), dark: scheme(Brightness.dark));
  } on PlatformException {
    return null;
  }
});

/// The theme of the app, in the colors of the wallpaper when [wallpaper] is
/// given, else in the blues of the current Google apps.
ThemeData buildTheme(Brightness brightness, {ColorScheme? wallpaper}) {
  final scheme = wallpaper ??
      ColorScheme.fromSeed(
        seedColor: googleBlue,
        brightness: brightness,
      ).copyWith(
        primary: brightness == Brightness.light ? const Color(0xFF0B57D0) : const Color(0xFFA8C7FA),
      );
  final base = ThemeData(useMaterial3: true, colorScheme: scheme);
  return base.copyWith(
    scaffoldBackgroundColor: scheme.surface,
    appBarTheme: AppBarTheme(
      backgroundColor: scheme.surface,
      surfaceTintColor: Colors.transparent,
      scrolledUnderElevation: 0,
      elevation: 0,
      titleTextStyle: base.textTheme.titleLarge!.copyWith(
        color: scheme.onSurface,
        fontSize: 22,
        fontWeight: FontWeight.w400,
      ),
    ),
    floatingActionButtonTheme: FloatingActionButtonThemeData(
      backgroundColor: scheme.primaryContainer,
      foregroundColor: scheme.onPrimaryContainer,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      sizeConstraints: const BoxConstraints.tightFor(width: 64, height: 64),
    ),
    dividerTheme: DividerThemeData(color: scheme.outlineVariant, thickness: 1, space: 1),
    navigationDrawerTheme: NavigationDrawerThemeData(
      indicatorColor: scheme.primaryContainer,
    ),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
    ),
  );
}

/// Colors used by the calendar views.
extension CalendarColors on ColorScheme {
  /// Background of an hour or of a day.
  Color get gridCell => Color.alphaBlend(
      primary.withValues(alpha: brightness == Brightness.light ? 0.07 : 0.06), surfaceContainer);

  /// Same, for the days of the previous and next months.
  Color get gridCellMuted => surfaceContainerLow;

  /// Weekdays, hours.
  Color get mutedText => onSurfaceVariant;

  /// Days of the previous and next months.
  Color get fadedText => Color.alphaBlend(onSurfaceVariant.withValues(alpha: 0.82), surface);
  Color get nowIndicator => const Color(0xFFEA4335);
}
