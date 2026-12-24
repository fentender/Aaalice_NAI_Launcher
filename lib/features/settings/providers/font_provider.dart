import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../../core/extensions/list_sort_extensions.dart';
import '../../../infrastructure/platform/platform_capabilities.dart';
import '../../../core/services/system_font_service.dart';
import '../../../infrastructure/storage/local_storage_service.dart';
import '../../../design_system/theme/font_config.dart';

part 'font_provider.g.dart';

/// 字体状态 Notifier
@riverpod
class FontNotifier extends _$FontNotifier {
  @override
  FontConfig build() {
    final storage = ref.read(localStorageServiceProvider);
    final fontKey = storage.getFontFamily();
    return FontConfig.fromKey(fontKey);
  }

  /// 设置字体
  Future<void> setFont(FontConfig font) async {
    state = font;
    final storage = ref.read(localStorageServiceProvider);
    await storage.setFontFamily(font.key);
  }
}

/// 系统字体列表 Provider（异步加载）
@riverpod
Future<List<FontConfig>> systemFontList(Ref ref) async {
  final service = ref.read(systemFontServiceProvider);
  final fonts = await service.getSystemFonts();

  // 转换为 FontConfig 列表
  final fontConfigs = fonts.map((name) {
    return FontConfig(
      displayName: name,
      fontFamily: name,
      source: FontSource.system,
    );
  }).toList();

  return fontConfigs..sortByKey((font) => font.displayName.toLowerCase());
}

/// 所有可用字体列表 Provider
@riverpod
Future<Map<String, List<FontConfig>>> allFonts(Ref ref) async {
  final fontGroups = <String, List<FontConfig>>{
    '应用默认': [FontConfig.defaultFont],
    'Google Fonts': GoogleFontPresets.all,
  };

  if (PlatformCapabilities.current.supportsSystemFontEnumeration) {
    fontGroups['系统字体'] = await ref.watch(systemFontListProvider.future);
  }

  return fontGroups;
}
