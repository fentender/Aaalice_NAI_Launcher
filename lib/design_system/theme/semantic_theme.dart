import 'package:flutter/material.dart';

import 'core/input_surface_style.dart';
import 'core/layered_surface_style.dart';
import 'core/legible_color.dart';

enum AppSurfaceRole { page, panel, card, input, overlay }

enum AppStateRole { selected, disabled, locked, warning, error }

/// 语义色从当前 Material 配色即时解析，随预设、亮度和主题插值更新。
class AppSemanticTheme {
  const AppSemanticTheme._(this._colors);

  final ColorScheme _colors;

  Color surface(AppSurfaceRole role) => switch (role) {
    AppSurfaceRole.page => _colors.surface,
    AppSurfaceRole.panel => sectionSurfaceColor(_colors),
    AppSurfaceRole.card => _colors.surfaceContainerLow,
    AppSurfaceRole.input => inputSurfaceFillColor(_colors),
    AppSurfaceRole.overlay => overlaySurfaceColor(_colors),
  };

  ({Color foreground, Color background}) state(AppStateRole role) {
    final (foreground, background) = switch (role) {
      AppStateRole.selected => (
        _colors.onPrimaryContainer,
        _colors.primaryContainer,
      ),
      AppStateRole.disabled => (
        _colors.onSurface.withValues(alpha: 0.38),
        _colors.onSurface.withValues(alpha: 0.12),
      ),
      AppStateRole.locked => (
        _colors.onSurfaceVariant,
        _colors.surfaceContainerHighest,
      ),
      AppStateRole.warning => (
        _colors.onTertiaryContainer,
        _colors.tertiaryContainer,
      ),
      AppStateRole.error => (_colors.onErrorContainer, _colors.errorContainer),
    };
    return (
      foreground: role == AppStateRole.disabled
          ? foreground
          : legibleForeground(foreground, background),
      background: background,
    );
  }
}

extension SemanticThemeData on ThemeData {
  AppSemanticTheme get semantic => AppSemanticTheme._(colorScheme);
}
