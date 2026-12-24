import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_driver/driver_extension.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:hive_ce_flutter/hive_ce_flutter.dart';

import 'package:timeago/timeago.dart' as timeago;

import '../routing/app_router_config.dart';
import '../routing/app_navigation.dart';
import '../composition/database/database_manager.dart';
import '../composition/database/database_providers.dart';
import '../../features/library/database/datasources/gallery_data_source_provider.dart';
import '../../desktop/presentation/screens/dlss/dlss_enhancement_panel.dart';
import '../../features/settings/screens/settings/settings_screen.dart';
import '../../features/settings/screens/settings/settings_section.dart';
import '../../desktop/window_startup.dart';
import '../../desktop/core/services/desktop_app_shutdown_service.dart';
import '../../desktop/core/storage/windows/launcher_windows_secure_storage.dart';
import '../../desktop/core/utils/drag_export_file_store.dart';
import '../../desktop/core/utils/windows_clipboard_history_key_fix.dart';
import '../../core/constants/app_version.dart';
import '../../core/constants/storage_keys.dart';
import '../../core/services/interactive_work_gate.dart';
import '../../features/queue/storage/replication_queue_startup_gate.dart';
import '../../core/utils/app_error_reporter.dart';
import '../../core/utils/fatal_diagnostics.dart';
import '../../core/utils/app_logger.dart';
import '../../core/utils/hive_startup_box_opener.dart';
import '../../core/utils/hive_storage_helper.dart';
import '../../core/utils/share_temp_directories.dart';
import '../../features/library/data/models/gallery/nai_image_metadata.dart';
import '../../features/library/data/repositories/gallery_folder_repository.dart';
import '../../features/generation/data/services/temp_image_service.dart';
import '../../features/library/data/services/metadata/l2_cache_cleaner.dart';
import '../../features/library/cache/local_gallery_thumbnail_migration.dart';
import '../../core/services/sqflite_bootstrap_service.dart';
import '../../features/library/providers/online_gallery_blacklist_provider.dart';
import 'startup_initialization_provider.dart';
import '../screens/splash/app_bootstrap.dart';
import '../../features/library/services/generation_history_storage_service.dart';

Future<void> _openHiveBoxIfNeeded<E>(String name, {String? hivePath}) async {
  if (!Hive.isBoxOpen(name)) {
    await HiveStartupBoxOpener.openBox<E>(name, hivePath: hivePath);
  }
}

Future<void> _runNonFatalStartupStep(
  String name,
  Future<void> Function() action,
) async {
  final stopwatch = Stopwatch()..start();
  try {
    await action();
  } catch (e, stackTrace) {
    AppLogger.e(
      '$name failed after ${stopwatch.elapsedMilliseconds}ms; continuing startup',
      e,
      stackTrace,
      'Main',
    );
    return;
  }

  AppLogger.i(
    '$name completed in ${stopwatch.elapsedMilliseconds}ms',
    'Startup',
  );
}

void _scheduleDeferredStartup(
  ProviderContainer container,
  DateTime launchedAt,
) {
  unawaited(
    InteractiveWorkGate.instance.runWhenIdle(
      minimumDelay: const Duration(seconds: 5),
      priority: InteractiveWorkPriority.maintenance,
      action: () => _runDeferredStartup(container, launchedAt),
    ),
  );
  unawaited(
    InteractiveWorkGate.instance.runWhenIdle(
      minimumDelay: const Duration(seconds: 10),
      priority: InteractiveWorkPriority.maintenance,
      action: () => _runNonFatalStartupStep(
        'Online gallery blacklist sync',
        () => container
            .read(onlineGalleryBlacklistNotifierProvider.notifier)
            .syncOnStartup(),
      ),
    ),
  );
}

Future<void> _runDeferredStartup(
  ProviderContainer container,
  DateTime launchedAt,
) async {
  await _runNonFatalStartupStep(
    'Legacy gallery album import',
    () => container
        .read(startupInitializationTasksProvider)
        .runDeferredDataMaintenance(),
  );
  await _runNonFatalStartupStep('Legacy local thumbnail migration', () async {
    final rootPath = await GalleryFolderRepository.instance.getRootPath();
    if (rootPath == null) return;
    final result = await const LocalGalleryThumbnailMigration().runOnce(
      rootPath,
    );
    if (!result.alreadyCompleted) {
      AppLogger.i(
        'Legacy thumbnail migration: removed ${result.removedFiles} files '
            '(${result.removedBytes} bytes), preserved '
            '${result.preservedFiles}, failures ${result.failures}',
        'Main',
      );
    }
  });
  await _runNonFatalStartupStep(
    'L2 cache cleanup',
    () => L2CacheCleaner().checkAndClean(),
  );
  await _runNonFatalStartupStep(
    'Temp files cleanup',
    () => TempImageService().cleanupOldTempFiles(),
  );
  await _runNonFatalStartupStep('Share temp files cleanup', () async {
    final removed = await ShareTempDirectories.sweepPreviousRuns(launchedAt);
    if (removed > 0) {
      AppLogger.i(
        'Removed $removed share temp entries from earlier runs',
        'Main',
      );
    }
  });
}

Future<void> bootstrapApplication() async {
  // 单实例运行，早于此刻的分享临时文件都属于之前异常退出的进程。
  final launchedAt = DateTime.now();
  if (const bool.fromEnvironment('ENABLE_FLUTTER_DRIVER')) {
    enableFlutterDriverExtension(enableTextEntryEmulation: false);
  }
  WidgetsFlutterBinding.ensureInitialized();
  if (Platform.isWindows) LauncherWindowsSecureStorage.register();
  WindowsClipboardHistoryKeyFix.instance.install();
  AppErrorReporter.installGlobalHandlers();

  // 先初始化控制台日志；文件日志稍后读取设置后按需开启，默认关闭。
  await AppLogger.initialize(
    isTestEnvironment: false,
    enableFileLogging: false,
  );
  AppLogger.i('Application starting', 'Main');

  await _runNonFatalStartupStep('Fatal diagnostics initialization', () async {
    await FatalDiagnostics.initialize();
  });

  // 初始化版本信息（从 pubspec.yaml 读取）
  await _runNonFatalStartupStep('App version initialization', () async {
    await AppVersion.initialize();
    AppLogger.i('App version: ${AppVersion.fullVersion}', 'Main');
  });

  // 移动端必须给解码图、WebView、视频与 ONNX 留出足够内存余量。
  final isMobile = Platform.isAndroid || Platform.isIOS;
  PaintingBinding.instance.imageCache.maximumSize = isMobile ? 120 : 500;
  PaintingBinding.instance.imageCache.maximumSizeBytes =
      (isMobile ? 64 : 200) << 20;

  // FFI 注册本身不打开数据库，需在数据库调用方出现前完成。
  await SqfliteBootstrapService.instance.ensureInitialized();

  // 初始化 Hive（使用子目录存储，支持迁移旧数据）
  await HiveStorageHelper.instance.init();
  final hivePath = await HiveStorageHelper.instance.getPath();

  // 注册 Hive adapters（用于元数据存储）
  if (!Hive.isAdapterRegistered(24)) {
    Hive.registerAdapter(NaiImageMetadataAdapter());
  }
  if (!Hive.isAdapterRegistered(25)) {
    Hive.registerAdapter(CharacterPromptInfoAdapter());
  }

  // settings 是 Splash 首帧唯一必需 box，先单独迁移，避免 Windows 文件锁阻止覆盖。
  // 其余 Hive 文件由 Splash Warmup 迁移。
  await HiveStorageHelper.instance.migrateSettingsFromOldLocation(hivePath);

  await _openHiveBoxIfNeeded(StorageKeys.settingsBox, hivePath: hivePath);
  final desktopWindowFuture = prepareDesktopWindow();

  // Timeago 本地化配置
  timeago.setLocaleMessages('zh', timeago.ZhCnMessages());
  timeago.setLocaleMessages('zh_CN', timeago.ZhCnMessages());
  timeago.setLocaleMessages('zh_Hant', timeago.ZhMessages());
  timeago.setLocaleMessages('ja', timeago.JaMessages());

  final desktopWindow = await desktopWindowFuture;
  final container = ProviderContainer(
    retry: (retryCount, error) => null,
    overrides: [
      appNavigationProvider.overrideWith((ref) => ref.watch(appRouterProvider)),
      galleryDataSourceProvider.overrideWith((ref) async {
        final database = await ref.watch(databaseManagerProvider.future);
        return database.galleryDataSource ?? (throw StateError('图库数据源初始化失败'));
      }),
      dlssSettingsBuilderProvider.overrideWithValue(
        (_) => const SettingsScreen(
          initialSection: SettingsSection.integrations,
          initiallyShowDlss: true,
        ),
      ),
      generationSessionPersistenceEnabledProvider.overrideWithValue(true),
    ],
  );
  DesktopAppShutdownService.addCleanupHandler(
    DragExportFileStore.instance.clear,
  );
  DesktopAppShutdownService.addCleanupHandler(
    () => DatabaseManager.instance.dispose(),
  );
  // 队列索引要等 Splash 的迁移步骤结束后才能读取
  ReplicationQueueStartupGate.close();
  AppLogger.i('Calling runApp; database warmup has not started', 'Main');
  runApp(
    UncontrolledProviderScope(
      container: container,
      child: AppBootstrap(
        onWarmupComplete: () {
          _scheduleDeferredStartup(container, launchedAt);
        },
      ),
    ),
  );

  WidgetsBinding.instance.addPostFrameCallback((_) {
    AppLogger.i('Flutter first frame completed', 'Main');
    if (desktopWindow != null) {
      unawaited(desktopWindow.show());
    }
  });
}
