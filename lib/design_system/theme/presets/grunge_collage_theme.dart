/// Grunge Collage Theme Preset
///
/// 复古拼贴风格主题 - 颗粒感、做旧效果、高对比度
/// Reference: docs/UI设计提示词合集/第二套UI.txt
library;

import 'package:flutter/material.dart';
import 'package:nai_launcher/design_system/theme/core/theme_composer.dart';
import 'package:nai_launcher/design_system/theme/modules/color/palettes/grunge_palette.dart';
import 'package:nai_launcher/design_system/theme/modules/typography/presets/grunge_typography.dart';
import 'package:nai_launcher/design_system/theme/modules/shape/presets/standard_shapes.dart';
import 'package:nai_launcher/design_system/theme/modules/motion/presets/jitter_motion.dart';

/// Grunge Collage theme configuration.
///
/// Combines:
/// - GrungePalette（浅色纸面，深色暖金）
/// - GrungeTypography (Impact/Oswald + Courier New)
/// - StandardShapes (12-16px radius)
/// - JitterMotion (rough, organic movement)
///
/// This theme supports both light and dark modes.
class GrungeCollageTheme {
  const GrungeCollageTheme._();

  static const _composer = ThemeComposer(
    color: GrungePalette(),
    typography: GrungeTypography(),
    shape: StandardShapes(),
    motion: JitterMotion(),
  );

  /// The light theme.
  static ThemeData get light => _composer.buildTheme(Brightness.light);

  /// The dark theme.
  static ThemeData get dark => _composer.buildTheme(Brightness.dark);

  /// Whether this theme supports dark mode.
  static bool get supportsDarkMode => true;

  /// Theme display name.
  static String get displayName => 'Grunge Collage';

  /// Theme description.
  static String get description => '复古拼贴风格 - 高对比色块与错位排版的朋克美学';
}
