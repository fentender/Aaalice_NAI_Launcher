import 'package:flutter/widgets.dart';
import 'package:nai_launcher/l10n/app_localizations.dart';

import '../../core/utils/app_locale.dart';

/// BuildContext 扩展，简化多语言调用
///
/// 使用示例：
/// ```dart
/// Text(context.l10n.settings)
/// ```
extension LocalizationExtension on BuildContext {
  /// 获取当前语言环境的 AppLocalizations 实例
  AppLocalizations get l10n => AppLocalizations.of(this)!;

  /// 获取 timeago 使用的本地化代码
  String get timeagoLocaleCode {
    final locale = Localizations.localeOf(this);
    if (isTraditionalChineseLocale(locale)) return traditionalChineseLocaleCode;
    switch (locale.languageCode) {
      case 'zh':
        return 'zh';
      case 'ja':
        return 'ja';
      default:
        return 'en';
    }
  }
}
