import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart';
import '../../features/prompt/autocomplete/cooccurrence_data_pack_provider.dart';
import '../../features/library/cache/gallery_cache_manager.dart';
import '../../features/library/cache/local_gallery_thumbnail_provider.dart';
import '../../infrastructure/network/proxy_settings_provider.dart';
import '../../core/utils/app_background_return.dart';
import '../../core/utils/app_lifecycle_visibility.dart';
import '../../core/utils/app_logger.dart';
import '../../infrastructure/platform/platform_capabilities.dart';
import '../../core/services/interactive_work_gate.dart';
import '../../features/settings/providers/cloud_sync/cloud_sync_provider_wiring.dart';
import '../../desktop/presentation/mcp/providers/mcp_server_notifier.dart';
import '../../desktop/presentation/providers/krita/krita_bridge_notifier.dart';
import '../../features/generation/providers/image_generation_provider.dart';
import '../../features/queue/providers/queue_execution_provider.dart';

/// 全局副作用挂载层
///
/// 只负责启动需要常驻的 provider 监听，不让它们把根部 MaterialApp 一起拖着重建。
class AppBootstrapEffects extends ConsumerStatefulWidget {
  final Widget child;
  final ProviderListenable<dynamic>? kritaBridge;
  final ProviderListenable<dynamic>? mcpServer;
  final ProviderListenable<dynamic>? cooccurrenceDataPack;
  final Future<void> Function()? cloudSyncLifecycle;

  const AppBootstrapEffects({
    super.key,
    required this.child,
    this.kritaBridge,
    this.mcpServer,
    this.cooccurrenceDataPack,
    this.cloudSyncLifecycle,
  });

  @override
  ConsumerState<AppBootstrapEffects> createState() =>
      _AppBootstrapEffectsState();
}

class _AppBootstrapEffectsState extends ConsumerState<AppBootstrapEffects>
    with WidgetsBindingObserver {
  ProviderSubscription<dynamic>? _kritaBridgeSubscription;
  ProviderSubscription<dynamic>? _mcpServerSubscription;
  ProviderSubscription<dynamic>? _cooccurrenceDataPackSubscription;
  ProviderSubscription<QueueExecutionState>? _queueBackgroundPause;
  bool _cloudSyncLifecycleRunning = false;
  final AppBackgroundReturnTracker _backgroundReturn =
      AppBackgroundReturnTracker();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final usesTestOverrides =
          widget.kritaBridge != null ||
          widget.mcpServer != null ||
          widget.cooccurrenceDataPack != null;
      if (usesTestOverrides) {
        _mountInjectedEffects();
      } else {
        unawaited(_mountProductionIdleEffects());
      }
      unawaited(_restoreCloudBackupConnection());
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final visible = AppLifecycleVisibility.isVisible(state);
    final returnedToView = _backgroundReturn.returnedToView(state);
    LocalGalleryThumbnailProvider.setAppLifecycleState(state);

    if (state == AppLifecycleState.resumed &&
        PlatformCapabilities.current.isDesktop) {
      ref.read(proxySettingsNotifierProvider.notifier).refreshSystemProxy();
    }

    if (returnedToView) {
      unawaited(_restoreCloudBackupConnection());
      unawaited(_resumeQueueAfterBackground());
    } else if (!visible) {
      unawaited(_persistAndPauseForBackground());
    }
  }

  void _mountInjectedEffects() {
    if (widget.kritaBridge != null ||
        PlatformCapabilities.current.supportsKritaBridge) {
      _kritaBridgeSubscription = ref.listenManual(
        widget.kritaBridge ?? kritaBridgeNotifierProvider,
        (_, __) {},
      );
    }
    if (widget.mcpServer != null ||
        PlatformCapabilities.current.supportsMcpServer) {
      _mcpServerSubscription = ref.listenManual(
        widget.mcpServer ?? mcpServerNotifierProvider,
        (_, __) {},
      );
    }
    _cooccurrenceDataPackSubscription = ref.listenManual(
      widget.cooccurrenceDataPack ?? cooccurrenceDataPackStartupProvider,
      (_, __) {},
    );
  }

  Future<void> _mountProductionIdleEffects() async {
    await _runProductionIdleEffect(
      'Krita bridge',
      minimumDelay: const Duration(seconds: 10),
      action: () async {
        if (!mounted || !PlatformCapabilities.current.supportsKritaBridge) {
          return;
        }
        _kritaBridgeSubscription = ref.listenManual(
          kritaBridgeNotifierProvider,
          (_, __) {},
        );
      },
    );
    await _runProductionIdleEffect(
      'MCP server',
      minimumDelay: const Duration(seconds: 10),
      action: () async {
        if (!mounted || !PlatformCapabilities.current.supportsMcpServer) {
          return;
        }
        _mcpServerSubscription = ref.listenManual(
          mcpServerNotifierProvider,
          (_, __) {},
        );
      },
    );
    await _runProductionIdleEffect(
      'co-occurrence data pack',
      action: () async {
        if (!mounted) return;
        _cooccurrenceDataPackSubscription = ref.listenManual(
          cooccurrenceDataPackStartupProvider,
          (_, __) {},
        );
        await ref.read(cooccurrenceDataPackStartupProvider.future);
      },
    );
  }

  Future<void> _runProductionIdleEffect(
    String name, {
    Duration minimumDelay = Duration.zero,
    required Future<void> Function() action,
  }) async {
    try {
      await InteractiveWorkGate.instance.runWhenIdle(
        minimumDelay: minimumDelay,
        priority: InteractiveWorkPriority.maintenance,
        action: action,
      );
    } catch (error, stackTrace) {
      AppLogger.e('$name initialization failed', error, stackTrace, 'Startup');
    }
  }

  // 等待期间根组件可能已卸载，之后不能再读 ref，句柄要在第一个 await 之前取好
  Future<void> _persistAndPauseForBackground() async {
    final generationParams = ref.read(
      generationParamsNotifierProvider.notifier,
    );
    final imageGeneration = ref.read(imageGenerationNotifierProvider.exists)
        ? ref.read(imageGenerationNotifierProvider.notifier)
        : null;

    await _pauseQueueForBackground();
    await generationParams.saveGenerationState();
    await imageGeneration?.flushGenerationHistory();
  }

  Future<void> _pauseQueueForBackground() async {
    if (_queueBackgroundPause != null) return;
    final queueState = ref.read(queueExecutionNotifierProvider);
    if (!queueState.isRunning && !queueState.isReady) return;

    // 根层在面板静音时仍跟踪恢复和停止，避免回来时接管其他入口的暂停。
    late final ProviderSubscription<QueueExecutionState> backgroundPause;
    backgroundPause = ref.listenManual(queueExecutionNotifierProvider, (
      _,
      next,
    ) {
      if (!next.isPaused || next.pausedForFailure) {
        _releaseQueueBackgroundPause(backgroundPause);
      }
    });
    _queueBackgroundPause = backgroundPause;
    await ref.read(queueExecutionNotifierProvider.notifier).pause();
  }

  Future<void> _resumeQueueAfterBackground() async {
    final backgroundPause = _queueBackgroundPause;
    if (backgroundPause == null) return;
    _releaseQueueBackgroundPause(backgroundPause);
    await ref.read(queueExecutionNotifierProvider.notifier).resume();
  }

  void _releaseQueueBackgroundPause(
    ProviderSubscription<QueueExecutionState> backgroundPause,
  ) {
    backgroundPause.close();
    if (identical(_queueBackgroundPause, backgroundPause)) {
      _queueBackgroundPause = null;
    }
  }

  Future<void> _restoreCloudBackupConnection() async {
    if (_cloudSyncLifecycleRunning) return;
    _cloudSyncLifecycleRunning = true;
    try {
      final override = widget.cloudSyncLifecycle;
      if (override != null) {
        await override();
        return;
      }

      if (!mounted) return;
      await ref.read(cloudSyncApplicationServiceProvider).restorePersisted();
    } catch (error) {
      AppLogger.w(
        'Cloud backup connection restore failed: $error',
        'CloudSync',
      );
    } finally {
      _cloudSyncLifecycleRunning = false;
    }
  }

  @override
  void didHaveMemoryPressure() {
    PaintingBinding.instance.imageCache
      ..clear()
      ..clearLiveImages();
    unawaited(
      GalleryCacheManager().clearL1MemoryCache().catchError((Object error) {
        AppLogger.w(
          'Failed to release gallery memory after system pressure: $error',
          'AppLifecycle',
        );
      }),
    );
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _kritaBridgeSubscription?.close();
    _mcpServerSubscription?.close();
    _cooccurrenceDataPackSubscription?.close();
    _queueBackgroundPause?.close();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      InteractiveActivityObserver(child: widget.child);
}
