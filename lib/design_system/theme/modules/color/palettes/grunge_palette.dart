/// Grunge Collage Palette - Grunge拼贴配色
///
/// Colors from: docs/UI设计提示词合集/第二套UI.txt
/// 浅色沿用纸色，深色采用暖金强调与中性画布。
library;

import 'package:flutter/material.dart';
import 'package:nai_launcher/design_system/theme/modules/color/color_module.dart';

/// Grunge Collage color palette - distressed, punk aesthetic.
class GrungePalette extends BaseColorModule {
  const GrungePalette();

  static const Color _secondary = Color(0xFF1A1A1A);
  static const Color _accent = Color(0xFFDC143C);
  static const Color _surface = Color(0xFFF5F5F0);
  static const Color _background = Color(0xFFE8E4D4);
  static const Color _darkCanvas = Color(0xFF191919);
  static const Color _gold = Color(0xFFFFDA97);
  static const Color _ink = Color(0xFFEDEDEE);
  static const Color _muted = Color(0xFFB3B3B9);

  @override
  ColorScheme get lightScheme => const ColorScheme.light(
    primary: _secondary, // Invert: dark primary on light bg
    onPrimary: Colors.white,
    primaryContainer: Color(0xFFE8E4DC), // Light warm gray for contrast
    onPrimaryContainer: Color(0xFF1A1A1A), // Dark gray for text/icons
    secondary: _accent,
    onSecondary: Colors.white,
    tertiary: Color(0xFF8B4513), // Rust brown
    surface: _surface,
    onSurface: _secondary,
    onSurfaceVariant: Color(0xFF6B5B4F), // Warm brown-gray
    surfaceContainerHighest: _background,
    outline: Color(0xFFD4CFC0), // Old paper border
    error: _accent,
  );

  @override
  ColorScheme get darkScheme => const ColorScheme.dark(
    primary: _gold,
    onPrimary: _darkCanvas,
    primaryContainer: Color(0xFF614722),
    onPrimaryContainer: _gold,
    secondary: _muted,
    onSecondary: _darkCanvas,
    secondaryContainer: Color(0xFF3C3C40),
    onSecondaryContainer: _ink,
    tertiary: Color(0xFFD2691E),
    onTertiary: Color(0xFF281406),
    surface: _darkCanvas,
    onSurface: _ink,
    onSurfaceVariant: _muted,
    surfaceTint: Colors.transparent,
    outline: Color(0xFF525252), // Neutral-600
    error: Color(0xFFFFB4AB),
    onError: Color(0xFF601410),
    errorContainer: Color(0xFF5C1A1A), // Dark red for error container
    onErrorContainer: Color(0xFFFFDAD6), // Light pink for error text
  );

  @override
  bool get supportsDarkMode => true;
}
