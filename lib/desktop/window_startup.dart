import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:hive_ce_flutter/hive_ce_flutter.dart';
import 'package:tray_manager/tray_manager.dart';
import 'package:window_manager/window_manager.dart';
import 'package:screen_retriever/screen_retriever.dart';

import '../shared/core/constants/storage_keys.dart';
import '../shared/l10n/app_localizations.dart';
import '../shared/l10n/app_localizations_en.dart';
import '../shared/l10n/app_localizations_ja.dart';
import '../shared/l10n/app_localizations_zh.dart';
import 'core/services/desktop_app_shutdown_service.dart';
import '../shared/core/services/interactive_work_gate.dart';
import '../shared/core/utils/app_locale.dart';
import '../shared/core/utils/app_logger.dart';
import 'core/utils/window_focus_tracker.dart';
import 'core/utils/window_state_persistence.dart';
import 'core/windowing/desktop_window_state_controller.dart';
import 'core/windowing/desktop_window_state_observer.dart';
import 'core/windowing/windows_native_window_state.dart';

/// 托盘菜单沿用启动时保存的语言设置。
AppLocalizations _getLocalizedStrings() {
  final box = Hive.box(StorageKeys.settingsBox);
  final localeCode = box.get(StorageKeys.locale, defaultValue: 'zh') as String;
  switch (appLocaleCode(appLocaleFromCode(localeCode))) {
    case 'en':
      return AppLocalizationsEn();
    case 'ja':
      return AppLocalizationsJa();
    case traditionalChineseLocaleCode:
      return AppLocalizationsZhHant();
    default:
      return AppLocalizationsZh();
  }
}

Future<void> _restoreWindowIfMinimized() async {
  if (await windowManager.isMinimized()) await windowManager.restore();
}

/// 系统托盘监听器，处理托盘图标交互
class AppTrayListener extends TrayListener {
  @override
  Future<void> onTrayIconMouseDown() async {
    if (DesktopAppShutdownService.isShuttingDown) return;
    // 左键点击托盘图标 - 恢复窗口
    try {
      await _restoreWindowIfMinimized();
      if (DesktopAppShutdownService.isShuttingDown) return;
      await windowManager.show();
      await windowManager.focus();
      AppLogger.d('Window restored from tray (left click)', 'TrayListener');
    } catch (e) {
      AppLogger.e('Failed to restore window from tray: $e', 'TrayListener');
    }
  }

  @override
  void onTrayIconRightMouseDown() {
    if (DesktopAppShutdownService.isShuttingDown) return;
    // 右键点击托盘图标 - 显示上下文菜单 (Windows)
    trayManager.popUpContextMenu();
  }

  @override
  Future<void> onTrayMenuItemClick(MenuItem menuItem) async {
    if (DesktopAppShutdownService.isShuttingDown) return;
    try {
      if (menuItem.key == 'show') {
        // 显示窗口
        await _restoreWindowIfMinimized();
        if (DesktopAppShutdownService.isShuttingDown) return;
        await windowManager.show();
        await windowManager.focus();
        AppLogger.d('Window shown via tray menu', 'TrayListener');
      } else if (menuItem.key == 'exit') {
        await DesktopAppShutdownService.shutdownAndExit(0);
      }
    } catch (e) {
      AppLogger.e('Failed to handle tray menu click: $e', 'TrayListener');
    }
  }
}

/// 窗口监听器只保存有效普通 bounds；最大化与最小化不覆盖它。
class AppWindowListener extends WindowListener {
  AppWindowListener(this.controller, {required this.hideOnClose});

  final DesktopWindowStateController controller;
  final bool hideOnClose;

  @override
  Future<void> onWindowClose() async {
    if (!hideOnClose) return;
    try {
      await controller.flush();
    } catch (error, stackTrace) {
      AppLogger.e(
        'Failed to persist window state before hiding to tray',
        error,
        stackTrace,
        'WindowListener',
      );
    }

    try {
      await windowManager.hide();
      AppLogger.d('Window hidden to tray', 'WindowListener');
    } catch (error, stackTrace) {
      AppLogger.e('Failed to hide window', error, stackTrace, 'WindowListener');
    }
  }

  @override
  void onWindowFocus() {
    WindowFocusTracker.markFocused();
    InteractiveWorkGate.instance.setWindowFocused(true);
    AppLogger.d('Window focused', 'WindowListener');
  }

  @override
  void onWindowBlur() {
    WindowFocusTracker.markBlurred();
    InteractiveWorkGate.instance.setWindowFocused(false);
    AppLogger.d('Window blurred', 'WindowListener');
  }

  @override
  void onWindowResize() {
    if (Platform.isLinux) unawaited(_capture('resize'));
  }

  @override
  void onWindowResized() {
    if (Platform.isMacOS) unawaited(_capture('resize end'));
  }

  @override
  void onWindowMove() {
    if (Platform.isLinux) unawaited(_capture('move'));
  }

  @override
  void onWindowMoved() {
    if (Platform.isMacOS) unawaited(_capture('move end'));
  }

  @override
  void onWindowMaximize() => unawaited(_recordMaximized());

  @override
  void onWindowUnmaximize() => unawaited(_recordUnmaximized());

  @override
  void onWindowRestore() => unawaited(_capture('restore'));

  Future<void> _capture(String reason) async {
    try {
      await controller.captureCurrentState();
    } catch (error, stackTrace) {
      AppLogger.e(
        'Failed to capture window state after $reason',
        error,
        stackTrace,
        'WindowListener',
      );
    }
  }

  Future<void> _recordMaximized() async {
    try {
      await controller.recordMaximized();
    } catch (error, stackTrace) {
      AppLogger.e(
        'Failed to persist maximized window state',
        error,
        stackTrace,
        'WindowListener',
      );
    }
  }

  Future<void> _recordUnmaximized() async {
    try {
      await controller.recordUnmaximized();
    } catch (error, stackTrace) {
      AppLogger.e(
        'Failed to persist restored window state',
        error,
        stackTrace,
        'WindowListener',
      );
    }
  }
}

/// 处理来自 Windows 原生层的唤醒消息
/// 当新实例启动时，已存在的实例会收到此消息
void setupWindowsWakeUpChannel() {
  if (!Platform.isWindows) return;

  const channel = MethodChannel('com.nailauncher/window_control');
  channel.setMethodCallHandler((call) async {
    if (call.method == 'wakeUp') {
      try {
        // 确保窗口显示并置于前台
        await _restoreWindowIfMinimized();
        await windowManager.show();
        await windowManager.focus();
        AppLogger.i('Window woken up by new instance', 'Main');
      } catch (e) {
        AppLogger.e('Failed to wake up window: $e', 'Main');
      }
    }
  });
}

class DesktopWindowConfiguration {
  const DesktopWindowConfiguration({
    required this.options,
    required this.restorePlan,
    required this.stateController,
    required this.nativePlatform,
  });

  final WindowOptions options;
  final WindowRestorePlan restorePlan;
  final DesktopWindowStateController stateController;
  final WindowsNativeWindowStatePlatform? nativePlatform;

  Future<void> show() async {
    await windowManager.waitUntilReadyToShow(options, () async {
      if (Platform.isWindows) {
        await const WindowsNativeWindowStatePlatform().restore(restorePlan);
      } else {
        await windowManager.setBounds(restorePlan.normalBounds);
        if (restorePlan.maximized) await windowManager.maximize();
        await windowManager.show();
      }
      await windowManager.focus();
      AppLogger.i(
        'Desktop window restored to ${restorePlan.normalBounds} '
            '(maximized: ${restorePlan.maximized})',
        'Main',
      );
    });

    WidgetsBinding.instance.addObserver(
      DesktopWindowStateObserver(stateController),
    );
    nativePlatform?.setBoundsChangedHandler(() async {
      try {
        await stateController.captureCurrentState();
      } catch (error, stackTrace) {
        AppLogger.e(
          'Failed to capture native Windows bounds change',
          error,
          stackTrace,
          'Main',
        );
      }
    });
    final trayReady = await _initializeSystemTray();
    if (trayReady) await windowManager.setPreventClose(true);
    windowManager.addListener(
      AppWindowListener(stateController, hideOnClose: trayReady),
    );
  }
}

Rect _displayWorkArea(Display display) {
  final size = display.visibleSize ?? display.size;
  final position = display.visiblePosition ?? Offset.zero;
  return Rect.fromLTWH(position.dx, position.dy, size.width, size.height);
}

Future<DesktopWindowConfiguration?> prepareDesktopWindow() async {
  if (!(Platform.isWindows || Platform.isLinux || Platform.isMacOS)) {
    return null;
  }

  try {
    await windowManager.ensureInitialized();
    if (Platform.isWindows) setupWindowsWakeUpChannel();

    var workAreas = const <Rect>[];
    var workAreaScaleFactors = const <Rect, double>{};
    Rect? primaryWorkArea;
    var legacyScale = 1.0;
    DesktopWindowStatePlatform statePlatform =
        const WindowManagerStatePlatform();
    WindowsNativeWindowStatePlatform? nativePlatform;
    if (Platform.isWindows) {
      nativePlatform = const WindowsNativeWindowStatePlatform();
      final nativeWorkAreas = await nativePlatform.getWorkAreas();
      workAreas = nativeWorkAreas.all;
      primaryWorkArea = nativeWorkAreas.primary;
      workAreaScaleFactors = nativeWorkAreas.scaleFactors;
      legacyScale = nativeWorkAreas.primaryScaleFactor;
      statePlatform = nativePlatform;
    } else {
      try {
        final displays = await screenRetriever.getAllDisplays();
        final primaryDisplay = await screenRetriever.getPrimaryDisplay();
        workAreas = displays.map(_displayWorkArea).toList(growable: false);
        primaryWorkArea = _displayWorkArea(primaryDisplay);
      } catch (error, stackTrace) {
        AppLogger.e(
          'Unable to read desktop work areas; using validated saved bounds',
          error,
          stackTrace,
          'Main',
        );
      }
    }

    final box = Hive.box(StorageKeys.settingsBox);
    final storedState = readWindowStateSnapshot(
      storedState: box.get(StorageKeys.windowStateV2),
      legacyWidth: box.get(StorageKeys.windowWidth),
      legacyHeight: box.get(StorageKeys.windowHeight),
      legacyX: box.get(StorageKeys.windowX),
      legacyY: box.get(StorageKeys.windowY),
      legacyScale: legacyScale,
      legacyWorkAreaScaleFactors: workAreaScaleFactors,
    );
    final restorePlan = resolveWindowRestorePlan(
      snapshot: storedState,
      workAreas: workAreas,
      primaryWorkArea: primaryWorkArea,
      workAreaScaleFactors: workAreaScaleFactors,
    );
    final resolvedState = WindowStateSnapshot(
      normalBounds: restorePlan.normalBounds,
      maximized: restorePlan.maximized,
      scaleFactor: restorePlan.scaleFactor,
    );
    Future<void> persist(WindowStateSnapshot snapshot) {
      return persistWindowStateSnapshot(
        put: (key, value) => box.put(key, value),
        snapshot: snapshot,
      );
    }

    await persist(resolvedState);
    final stateController = DesktopWindowStateController(
      initialState: resolvedState,
      persist: persist,
      platform: statePlatform,
    );
    DesktopAppShutdownService.setWindowStateFlushHandler(stateController.flush);

    await windowManager.setMinimumSize(
      const Size(minimumWindowWidth, minimumWindowHeight),
    );
    AppLogger.d('Desktop window restore plan prepared', 'Main');

    final initialLogicalSize = Platform.isWindows
        ? Size(
            restorePlan.normalBounds.width / legacyScale,
            restorePlan.normalBounds.height / legacyScale,
          )
        : restorePlan.normalBounds.size;
    return DesktopWindowConfiguration(
      options: WindowOptions(
        size: initialLogicalSize,
        minimumSize: const Size(minimumWindowWidth, minimumWindowHeight),
        center: false,
        backgroundColor: const Color(0xFF121212),
        skipTaskbar: false,
        titleBarStyle: Platform.isWindows
            ? TitleBarStyle.hidden
            : TitleBarStyle.normal,
        windowButtonVisibility: !Platform.isWindows,
        title: 'NAI Launcher',
      ),
      restorePlan: restorePlan,
      stateController: stateController,
      nativePlatform: nativePlatform,
    );
  } catch (error, stackTrace) {
    AppLogger.e('Desktop window preparation failed', error, stackTrace, 'Main');
    rethrow;
  }
}

Future<bool> _initializeSystemTray() async {
  if (!(Platform.isWindows || Platform.isMacOS)) return false;
  try {
    await trayManager.setIcon(
      Platform.isWindows
          ? 'assets/icons/app_icon.ico'
          : 'assets/icons/tray_icon.png',
    );
    await trayManager.setToolTip('NAI Launcher');
    final l10n = _getLocalizedStrings();
    await trayManager.setContextMenu(
      Menu(
        items: [
          MenuItem(key: 'show', label: l10n.tray_show),
          MenuItem.separator(),
          MenuItem(key: 'exit', label: l10n.tray_exit),
        ],
      ),
    );
    trayManager.addListener(AppTrayListener());
    return true;
  } catch (error, stackTrace) {
    AppLogger.e(
      'System tray initialization failed; normal window close remains enabled',
      error,
      stackTrace,
      'Main',
    );
    return false;
  }
}
