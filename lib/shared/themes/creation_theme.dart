import 'package:flutter/material.dart';

import 'core/layered_surface_style.dart';
import 'modules/color/palettes/grunge_palette.dart';

/// 只在创作相关界面将拼贴深色的强调色映射到画布与操作栏。
abstract final class CreationTheme {
  static ThemeData of(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final grunge = const GrungePalette().darkScheme;
    if (theme.brightness != Brightness.dark ||
        colors.primary != grunge.primary ||
        colors.secondary != grunge.secondary) {
      return theme;
    }

    const gold = Color(0xffffda97);
    const selection = Color(0xff614722);
    const canvas = Color(0xff191a1e);
    const ink = Color(0xffededee);
    const muted = Color(0xffb3b3b9);
    // ColorScheme.copyWith 会将旧画布回填到未指定的容器角色，按新画布统一重算。
    final layers = resolveLayeredSurfaceColors(
      grunge.copyWith(
        surface: canvas,
        surfaceContainerLowest: canvas,
        surfaceContainerLow: canvas,
        surfaceContainer: canvas,
        surfaceContainerHigh: canvas,
        surfaceContainerHighest: canvas,
      ),
    );
    final palette = layers.copyWith(
      primary: gold,
      onPrimary: canvas,
      primaryContainer: selection,
      onPrimaryContainer: gold,
      secondary: muted,
      onSecondary: canvas,
      secondaryContainer: layers.surfaceContainerHighest,
      onSecondaryContainer: ink,
      onSurface: ink,
      onSurfaceVariant: muted,
      surfaceTint: Colors.transparent,
    );
    return theme.copyWith(
      colorScheme: palette,
      scaffoldBackgroundColor: canvas,
      cardTheme: theme.cardTheme.copyWith(color: palette.surfaceContainerLow),
      textTheme: theme.textTheme.apply(bodyColor: ink, displayColor: ink),
      iconTheme: theme.iconTheme.copyWith(color: ink),
      textButtonTheme: TextButtonThemeData(
        style: theme.textButtonTheme.style!.merge(
          TextButton.styleFrom(
            foregroundColor: ink,
            disabledForegroundColor: ink.withValues(alpha: 0.38),
          ),
        ),
      ),
      appBarTheme: theme.appBarTheme.copyWith(
        backgroundColor: canvas,
        foregroundColor: ink,
      ),
      drawerTheme: theme.drawerTheme.copyWith(backgroundColor: canvas),
      segmentedButtonTheme: SegmentedButtonThemeData(
        style: SegmentedButton.styleFrom(
          selectedBackgroundColor: selection,
          selectedForegroundColor: ink,
          foregroundColor: muted,
          disabledForegroundColor: ink.withValues(alpha: .38),
        ),
      ),
      chipTheme: theme.chipTheme.copyWith(
        selectedColor: palette.surfaceContainerHighest,
        secondaryLabelStyle: theme.chipTheme.secondaryLabelStyle?.copyWith(
          color: ink,
        ),
        checkmarkColor: gold,
      ),
    );
  }
}
