// SPDX-License-Identifier: AGPL-3.0-or-later
import 'package:flutter/material.dart';

/// Fallback seed (fresh green) used when dynamic color is unavailable.
const seedColor = Color(0xFF2E7D32);

/// Seed for "expires this week" and other things that need attention.
const attentionColor = Color(0xFFB26A00);

ThemeData buildTheme(Brightness brightness, [ColorScheme? dynamicScheme]) {
  final base =
      dynamicScheme ??
      ColorScheme.fromSeed(seedColor: seedColor, brightness: brightness);
  // The third colour means "needs attention soon" everywhere, so it is always
  // amber instead of whatever hue the system palette happens to produce.
  final amber = ColorScheme.fromSeed(
    seedColor: attentionColor,
    brightness: brightness,
  );
  final scheme = base.copyWith(
    tertiary: amber.primary,
    onTertiary: amber.onPrimary,
    tertiaryContainer: amber.primaryContainer,
    onTertiaryContainer: amber.onPrimaryContainer,
  );
  // Cards stand out from the page: white on tinted, or lighter on dark.
  final light = brightness == Brightness.light;
  final page = light ? scheme.surfaceContainerLow : scheme.surface;
  final card = light ? scheme.surfaceContainerLowest : scheme.surfaceContainer;
  return ThemeData(
    useMaterial3: true,
    colorScheme: scheme,
    visualDensity: VisualDensity.standard,
    scaffoldBackgroundColor: page,
    appBarTheme: AppBarTheme(
      centerTitle: false,
      backgroundColor: page,
      scrolledUnderElevation: 0,
    ),
    cardTheme: CardThemeData(
      elevation: 0,
      color: card,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: scheme.surfaceContainerHighest.withValues(alpha: 0.5),
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
    ),
    snackBarTheme: const SnackBarThemeData(behavior: SnackBarBehavior.floating),
    chipTheme: ChipThemeData(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
    ),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: scheme.surfaceContainer,
    ),
    navigationRailTheme: NavigationRailThemeData(
      backgroundColor: scheme.surfaceContainer,
    ),
    searchBarTheme: const SearchBarThemeData(
      elevation: WidgetStatePropertyAll(0),
      // No maximum width: it lines up with the list below it.
      constraints: BoxConstraints(minHeight: 52),
    ),
    listTileTheme: const ListTileThemeData(
      contentPadding: EdgeInsets.symmetric(horizontal: 16),
    ),
  );
}
