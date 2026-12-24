import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:nai_launcher/l10n/app_localizations.dart';
import 'package:window_manager/window_manager.dart';

import '../infrastructure/platform/platform_capabilities.dart';
import '../desktop/core/services/desktop_app_shutdown_service.dart';
import '../features/settings/shortcuts/default_shortcuts.dart';
import '../design_system/layouts/interaction_policy.dart';
import '../design_system/layouts/window_size_class.dart';
import 'routing/app_router_config.dart';
import 'routing/app_routes.dart';
import 'shell/shell_panel.dart';
import '../features/settings/providers/theme_provider.dart';
import '../features/settings/providers/font_provider.dart';
import '../features/settings/providers/font_scale_provider.dart';
import '../core/utils/locale_provider.dart';
import '../features/queue/providers/queue_execution_provider.dart';
import '../design_system/theme/app_theme.dart';
import '../desktop/presentation/widgets/common/desktop_window_frame.dart';
import '../features/settings/widgets/shortcuts/shortcut_aware_widget.dart';
import '../features/settings/widgets/shortcuts/shortcut_help_dialog.dart';
import '../features/settings/widgets/shortcuts/shortcut_tooltip.dart';
import '../design_system/shortcut_hint.dart';
import 'bootstrap/app_bootstrap_effects.dart';

/// NAI Launcher 主应用
/// 预加载已在 SplashScreen 完成
class NAILauncherApp extends ConsumerWidget {
  const NAILauncherApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final themeSettings = ref.watch(themeNotifierProvider);
    final fontType = ref.watch(fontNotifierProvider);
    final fontScale = ref.watch(fontScaleNotifierProvider);
    final locale = ref.watch(localeNotifierProvider);
    final router = ref.watch(appRouterProvider);

    // 定义全局快捷键映射
    final globalShortcuts = <String, VoidCallback>{
      // 页面导航快捷键
      ShortcutIds.navigateToGeneration: () {
        router.go(AppRoutes.generation);
      },
      ShortcutIds.navigateToLocalGallery: () {
        router.go(AppRoutes.localGallery);
      },
      ShortcutIds.navigateToOnlineGallery: () {
        router.go(AppRoutes.onlineGallery);
      },
      ShortcutIds.navigateToRandomConfig: () {
        router.go(AppRoutes.promptConfig);
      },
      ShortcutIds.navigateToTagLibrary: () {
        router.go(AppRoutes.tagLibraryPage);
      },
      ShortcutIds.navigateToStatistics: () {
        router.go(AppRoutes.statistics);
      },
      ShortcutIds.navigateToSettings: () {
        router.go(AppRoutes.settings);
      },

      // 全局应用快捷键
      ShortcutIds.showShortcutHelp: () {
        ShortcutHelpDialog.show(context);
      },
      if (PlatformCapabilities.current.supportsDesktopWindowControls) ...{
        ShortcutIds.minimizeToTray: () {
          windowManager.hide();
        },
        ShortcutIds.quitApp: () {
          unawaited(DesktopAppShutdownService.shutdownAndExit(0));
        },
      },
      ShortcutIds.toggleQueue: () {
        ref.read(shellPanelProvider.notifier).toggle(ShellPanel.queue);
      },
      ShortcutIds.toggleQueuePause: () {
        final executionState = ref.read(queueExecutionNotifierProvider);
        if (executionState.isPaused) {
          ref.read(queueExecutionNotifierProvider.notifier).resume();
        } else if (executionState.isRunning || executionState.isReady) {
          ref.read(queueExecutionNotifierProvider.notifier).pause();
        }
      },
      ShortcutIds.toggleTheme: () {
        ref
            .read(themeNotifierProvider.notifier)
            .nextStyle(
              WidgetsBinding.instance.platformDispatcher.platformBrightness,
            );
      },
    };

    return AppBootstrapEffects(
      child: GlobalShortcuts(
        shortcuts: globalShortcuts,
        child: MaterialApp.router(
          title: 'NAI Launcher',
          debugShowCheckedModeBanner: false,
          restorationScopeId: 'nai_launcher',

          // 主题 (fontFamily 为空时使用主题原生字体)
          theme: AppTheme.getTheme(
            themeSettings.lightStyle,
            Brightness.light,
            fontConfig: fontType.fontFamily.isEmpty ? null : fontType,
          ),
          darkTheme: AppTheme.getTheme(
            themeSettings.darkStyle,
            Brightness.dark,
            fontConfig: fontType.fontFamily.isEmpty ? null : fontType,
          ),
          themeMode: themeSettings.themeMode,
          // 国际化
          locale: locale,
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: AppLocalizations.localizationsDelegates,

          // 路由
          routerConfig: router,

          // 字体缩放全局应用
          builder: (context, child) {
            final mediaQuery = MediaQuery.of(context);
            final platformScale = mediaQuery.textScaler.scale(16) / 16;
            final effectiveScale = (platformScale * fontScale)
                .clamp(0.8, 3.0)
                .toDouble();
            final brightness = Theme.of(context).brightness;
            final iconBrightness = brightness == Brightness.dark
                ? Brightness.light
                : Brightness.dark;
            return AnnotatedRegion<SystemUiOverlayStyle>(
              value: SystemUiOverlayStyle(
                statusBarColor: Colors.transparent,
                statusBarIconBrightness: iconBrightness,
                statusBarBrightness: brightness,
                systemNavigationBarColor: Colors.transparent,
                systemNavigationBarDividerColor: Colors.transparent,
                systemNavigationBarIconBrightness: iconBrightness,
                systemNavigationBarContrastEnforced: false,
              ),
              child: MediaQuery(
                data: mediaQuery.copyWith(
                  textScaler: TextScaler.linear(effectiveScale),
                ),
                child: InteractionPolicyScope(
                  initialPolicy: PlatformCapabilities.current.isMobile
                      ? InteractionPolicy.touchFirst
                      : InteractionPolicy.neutral,
                  child: ShortcutHintScope(
                    builder: (shortcutId, message, child) => ShortcutTooltip(
                      shortcutId: shortcutId,
                      message: message,
                      child: child,
                    ),
                    child: DesktopWindowFrame(
                      child: LargestDisplayFeatureSubScreen(child: child!),
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}
