import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter/scheduler.dart';
import 'package:go_router/go_router.dart';

import '../../core/platform/platform_capabilities.dart';
import '../../core/services/interactive_work_gate.dart';
import '../../features/settings/shortcuts/default_shortcuts.dart';
import '../../core/utils/app_logger.dart';
import '../../shared/utils/localization_extension.dart';
import '../../shared/adaptive/window_size_class.dart';
import '../../features/agent/agent_chat/widgets/agent_question_notifications.dart';
import '../../features/settings/data/services/auth_provider.dart';
import '../../desktop/presentation/providers/dlss_provider.dart';
import '../../features/prompt/providers/prompt_maximize_provider.dart';
import '../../shared/widgets/app_branch_visibility.dart';
import '../../shared/widgets/drop/global_drop_handler.dart';
import '../../mobile/presentation/widgets/drop/incoming_image_share_handler.dart';
import '../../features/settings/widgets/shortcuts/editable_text_focus.dart';
import '../../features/settings/widgets/shortcuts/shortcut_aware_widget.dart';
import '../../features/settings/widgets/shortcuts/shortcut_help_dialog.dart';
import '../../mobile/presentation/router/android_root_back_guard.dart';
import '../../shared/router/app_branch.dart';
import '../../shared/router/app_routes.dart';
import '../../shared/widgets/common/app_toast.dart';
import 'desktop_shell.dart';
import 'mobile_shell.dart';
import 'shell_panels_overlay.dart';

export 'desktop_shell.dart' show DesktopShell;
export 'mobile_shell.dart' show MobileShell;
export 'shell_panels_overlay.dart'
    show ShellPanel, ShellPanelNotifier, shellPanelProvider;

/// 主布局 Shell - 包含导航 (StatefulShellRoute 版本)
///
/// 已访问分支统一保留 Element/Navigator 状态；隐藏分支通过 TickerMode
/// 与 AppBranchVisibility 暂停动画和主动后台工作。
class MainShell extends ConsumerStatefulWidget {
  final StatefulNavigationShell navigationShell;
  final List<Widget> children;

  const MainShell({
    super.key,
    required this.navigationShell,
    required this.children,
  });

  @override
  ConsumerState<MainShell> createState() => _MainShellState();
}

class _MainShellState extends ConsumerState<MainShell> {
  int? _previousIndex;
  AppBranch _library = AppBranch.localGallery;

  void _trackLibrary(int index) {
    if (index == AppBranch.localGallery.index ||
        index == AppBranch.onlineGallery.index) {
      _library = AppBranch.values[index];
    }
  }

  final Set<int> _visitedBranchIndices = <int>{};
  bool _authPromptVisible = false;
  final GlobalKey _contentKey = GlobalKey(debugLabel: 'main-shell-content');
  final GlobalKey _panelOverlayKey = GlobalKey(
    debugLabel: 'main-shell-panel-overlay',
  );
  final Map<int, bool> _branchCanHandlePop = <int, bool>{};
  final Map<int, bool> _branchHasNestedRoute = <int, bool>{};
  final Map<int, FocusScopeNode> _branchFocusScopes = <int, FocusScopeNode>{};
  ProviderSubscription<AuthPromptRequest?>? _authPromptSubscription;
  late final TimingsCallback _frameTimingsCallback;
  Timer? _navigationTraceTimer;
  int? _tracedBranchIndex;
  int _tracedFrameCount = 0;
  int _slowFrameCount = 0;
  int _firstBuildMicros = 0;
  int _firstTotalMicros = 0;
  int _maxBuildMicros = 0;
  int _maxRasterMicros = 0;
  int _maxTotalMicros = 0;

  @override
  void initState() {
    super.initState();
    _previousIndex = widget.navigationShell.currentIndex;
    _trackLibrary(widget.navigationShell.currentIndex);
    _visitedBranchIndices.add(widget.navigationShell.currentIndex);
    FocusManager.instance.addListener(_handlePrimaryFocusChange);
    _frameTimingsCallback = _recordNavigationFrameTimings;
    if (PlatformCapabilities.operatingSystem.supportsDlssEnhancement) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) ref.read(dlssProvider);
      });
    }
    if (kDebugMode) {
      SchedulerBinding.instance.addTimingsCallback(_frameTimingsCallback);
    }
    _authPromptSubscription = ref.listenManual<AuthPromptRequest?>(
      authPromptRequestProvider,
      (previous, next) {
        if (next == null || next.id == previous?.id) return;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _showAuthPrompt(next);
        });
        // Krita、MCP 等外部请求发布提示时界面可能静止，没有下一帧对话框就弹不出来
        WidgetsBinding.instance.ensureVisualUpdate();
      },
      fireImmediately: true,
    );
    if (kDebugMode) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          _beginNavigationTrace(
            widget.navigationShell.currentIndex,
            duration: const Duration(seconds: 4),
          );
        }
      });
    }
  }

  @override
  void dispose() {
    _navigationTraceTimer?.cancel();
    if (kDebugMode) {
      SchedulerBinding.instance.removeTimingsCallback(_frameTimingsCallback);
    }
    _authPromptSubscription?.close();
    FocusManager.instance.removeListener(_handlePrimaryFocusChange);
    for (final scope in _branchFocusScopes.values) {
      scope.dispose();
    }
    super.dispose();
  }

  FocusScopeNode _branchFocusScope(int index) => _branchFocusScopes.putIfAbsent(
    index,
    () => FocusScopeNode(
      debugLabel: 'MainShell branch ${AppBranch.values[index].name}',
      traversalEdgeBehavior: TraversalEdgeBehavior.parentScope,
    ),
  );

  // IndexedStack 排除隐藏分支的焦点、外壳面板关闭后焦点会退到分支之上，只接管这种退回
  void _handlePrimaryFocusChange() {
    final primaryFocus = FocusManager.instance.primaryFocus;
    final branchScope = _branchFocusScopes[widget.navigationShell.currentIndex];
    if (primaryFocus == null ||
        branchScope == null ||
        branchScope.hasFocus ||
        !branchScope.ancestors.contains(primaryFocus)) {
      return;
    }
    _restoreBranchFocus(branchScope);
  }

  void _restoreBranchFocus(FocusScopeNode branchScope) {
    FocusNode target = branchScope;
    while (target is FocusScopeNode) {
      final focusedChild = target.focusedChild;
      if (focusedChild == null || !focusedChild.canRequestFocus) break;
      target = focusedChild;
    }
    // 不回到输入框，否则手机上会重新弹出键盘；停在它的作用域，由页面收回焦点
    final textScope = isEditableTextNode(target) ? target.enclosingScope : null;
    if (textScope != null) {
      textScope.requestScopeFocus();
    } else {
      target.requestFocus();
    }
  }

  @override
  void didUpdateWidget(MainShell oldWidget) {
    super.didUpdateWidget(oldWidget);
    final currentIndex = widget.navigationShell.currentIndex;
    if (_previousIndex != currentIndex) {
      _visitedBranchIndices.add(currentIndex);
      _beginNavigationTrace(currentIndex);
    }

    if (_previousIndex == AppBranch.generation.index &&
        currentIndex != AppBranch.generation.index) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted ||
            widget.navigationShell.currentIndex == AppBranch.generation.index) {
          return;
        }
        ref.read(promptMaximizeNotifierProvider.notifier).setMaximized(false);
      });
    }
    _previousIndex = currentIndex;
    _trackLibrary(currentIndex);
  }

  void _beginNavigationTrace(
    int branchIndex, {
    Duration duration = const Duration(milliseconds: 350),
  }) {
    InteractiveWorkGate.instance.markInteraction();
    if (!kDebugMode) return;
    // Rapid navigation replaces the sample instead of synchronously printing
    // the previous one from the next branch's build frame.
    _navigationTraceTimer?.cancel();
    _navigationTraceTimer = null;
    _tracedBranchIndex = branchIndex;
    _tracedFrameCount = 0;
    _slowFrameCount = 0;
    _firstBuildMicros = 0;
    _firstTotalMicros = 0;
    _maxBuildMicros = 0;
    _maxRasterMicros = 0;
    _maxTotalMicros = 0;
    _navigationTraceTimer = Timer(duration, _finishNavigationTrace);
  }

  void _recordNavigationFrameTimings(List<FrameTiming> timings) {
    if (_tracedBranchIndex == null) return;
    for (final timing in timings) {
      _tracedFrameCount++;
      final buildMicros = timing.buildDuration.inMicroseconds;
      final rasterMicros = timing.rasterDuration.inMicroseconds;
      final totalMicros = timing.totalSpan.inMicroseconds;
      if (_tracedFrameCount == 1) {
        _firstBuildMicros = buildMicros;
        _firstTotalMicros = totalMicros;
      }
      if (totalMicros > 16667) _slowFrameCount++;
      if (totalMicros > 80000) {
        final branch = AppBranch.values[_tracedBranchIndex!];
        AppLogger.w(
          'Slow navigation frame ${branch.name}: '
              'sequence=$_tracedFrameCount '
              'build=${(buildMicros / 1000).toStringAsFixed(2)}ms '
              'raster=${(rasterMicros / 1000).toStringAsFixed(2)}ms '
              'total=${(totalMicros / 1000).toStringAsFixed(2)}ms',
          'NavigationPerformance',
        );
      }
      if (buildMicros > _maxBuildMicros) _maxBuildMicros = buildMicros;
      if (rasterMicros > _maxRasterMicros) _maxRasterMicros = rasterMicros;
      if (totalMicros > _maxTotalMicros) _maxTotalMicros = totalMicros;
    }
  }

  void _finishNavigationTrace() {
    final branchIndex = _tracedBranchIndex;
    if (branchIndex == null) return;
    _navigationTraceTimer?.cancel();
    _navigationTraceTimer = null;
    _tracedBranchIndex = null;
    final branch = AppBranch.values[branchIndex];
    AppLogger.i(
      'Branch navigation ${branch.name}: frames=$_tracedFrameCount, '
          'slow=$_slowFrameCount, '
          'firstBuild=${(_firstBuildMicros / 1000).toStringAsFixed(2)}ms, '
          'firstTotal=${(_firstTotalMicros / 1000).toStringAsFixed(2)}ms, '
          'maxBuild=${(_maxBuildMicros / 1000).toStringAsFixed(2)}ms, '
          'maxRaster=${(_maxRasterMicros / 1000).toStringAsFixed(2)}ms, '
          'maxTotal=${(_maxTotalMicros / 1000).toStringAsFixed(2)}ms',
      'NavigationPerformance',
    );
  }

  @override
  Widget build(BuildContext context) {
    final currentIndex = widget.navigationShell.currentIndex;
    // 同一次返回会通知根路由上所有 PopScope，面板已消费时不能再弹分支
    final shellPanelOpen = ref.watch(
      shellPanelProvider.select((panel) => panel != null),
    );

    final contentStack = IndexedStack(
      index: currentIndex,
      children: widget.children.asMap().entries.map((entry) {
        final index = entry.key;
        final child = entry.value;
        final isActive = index == currentIndex;
        final branchNavigator =
            widget.navigationShell.route.branches[index].navigatorKey;

        // 只在首次访问时挂载分支，避免启动时构建全部页面；挂载后始终
        // 保留 Element/Navigator/滚动状态，隐藏时暂停动画及后台工作。
        final branchContent = _visitedBranchIndices.contains(index)
            ? FocusScope(
                node: _branchFocusScope(index),
                child: AppBranchVisibility(
                  isVisible: isActive,
                  child: TickerMode(enabled: isActive, child: child),
                ),
              )
            : const SizedBox.shrink();

        // 分支根页面中的 PopScope 不能直接接收根 Router 的系统返回。
        // 由 Shell 把当前分支的返回能力提升到根路由，再交还对应 Navigator。
        return NotificationListener<NavigationNotification>(
          onNotification: (notification) {
            _recordBranchNavigationState(
              index,
              canHandlePop: notification.canHandlePop,
              branchNavigator: branchNavigator,
            );
            return false;
          },
          child: NavigatorPopHandler<void>(
            enabled: isActive,
            onPopWithResult: (_) {
              if (isActive && !shellPanelOpen) {
                branchNavigator.currentState?.maybePop();
              }
            },
            child: branchContent,
          ),
        );
      }).toList(),
    );

    // 外部拖放只在系统提供桌面拖放会话时挂载，避免触控平台创建无效通道。
    final dropEnabledContent =
        PlatformCapabilities.current.supportsExternalFileDrop
        ? GlobalDropHandler(child: contentStack)
        : PlatformCapabilities.operatingSystem.isAndroid
        ? IncomingImageShareHandler(child: contentStack)
        : contentStack;

    final globalShortcuts = <String, VoidCallback>{
      for (final entry in globalNavigationShortcutBranches.entries)
        entry.key: () => widget.navigationShell.goBranch(entry.value.index),
      ShortcutIds.showShortcutHelp: () {
        ShortcutHelpDialog.show(context);
      },
      ShortcutIds.toggleQueue: () {
        ref.read(shellPanelProvider.notifier).toggle(ShellPanel.queue);
      },
    };

    final shortcutEnabledContent = KeyedSubtree(
      key: _contentKey,
      child: ShortcutAwareWidget(
        contextType: ShortcutContext.global,
        shortcuts: globalShortcuts,
        autofocus: true,
        child: dropEnabledContent,
      ),
    );

    return AgentQuestionNotifications(
      child: LayoutBuilder(
        builder: (context, constraints) {
          final mediaQuery = MediaQuery.of(context);
          final safeUsableWidth =
              (constraints.maxWidth - mediaQuery.padding.horizontal)
                  .clamp(0.0, double.infinity)
                  .toDouble();
          final sizeClass = WindowSizeClass.fromWidth(safeUsableWidth);
          final branchCanHandlePop = _branchCanHandlePop[currentIndex] ?? false;
          final branchHasNestedRoute =
              _branchHasNestedRoute[currentIndex] ?? false;
          return AndroidRootBackGuard(
            enabled:
                PlatformCapabilities.current.isAndroid &&
                !shellPanelOpen &&
                !branchCanHandlePop &&
                mediaQuery.viewInsets.bottom == 0 &&
                ModalRoute.isCurrentOf(context) != false,
            resetKey: currentIndex,
            onExitHint: () =>
                AppToast.info(context, context.l10n.router_backAgainToExit),
            child: sizeClass.isExpandedOrWider
                ? DesktopShell(
                    library: _library,
                    navigationShell: widget.navigationShell,
                    content: shortcutEnabledContent,
                    panelOverlayKey: _panelOverlayKey,
                  )
                : MobileShell(
                    library: _library,
                    navigationShell: widget.navigationShell,
                    branchHasNestedRoute: branchHasNestedRoute,
                    content: shortcutEnabledContent,
                    panelOverlayKey: _panelOverlayKey,
                  ),
          );
        },
      ),
    );
  }

  void _recordBranchNavigationState(
    int index, {
    required bool canHandlePop,
    required GlobalKey<NavigatorState> branchNavigator,
  }) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final navigator = branchNavigator.currentState;
      var hasNestedRoute = false;
      if (navigator != null) {
        // DrawerController adds a LocalHistoryEntry to the root route, which
        // makes Navigator.canPop() return true even though no sub-page was
        // pushed. Inspect the top route without popping anything.
        navigator.popUntil((route) {
          hasNestedRoute = route is PageRoute && !route.isFirst;
          return true;
        });
      }
      if (_branchCanHandlePop[index] == canHandlePop &&
          _branchHasNestedRoute[index] == hasNestedRoute) {
        return;
      }
      setState(() {
        _branchCanHandlePop[index] = canHandlePop;
        _branchHasNestedRoute[index] = hasNestedRoute;
      });
    });
  }

  Future<void> _showAuthPrompt(AuthPromptRequest request) async {
    if (_authPromptVisible) return;
    _authPromptVisible = true;
    try {
      final details = switch (request.reason) {
        AuthPromptReason.imageGeneration =>
          context.l10n.auth_loginRequiredImageGeneration,
        AuthPromptReason.queueExecution =>
          context.l10n.auth_loginRequiredQueueExecution,
        AuthPromptReason.directorTools =>
          context.l10n.auth_loginRequiredDirectorTools,
        AuthPromptReason.novelAiUpscale =>
          context.l10n.auth_loginRequiredNovelAiUpscale,
        AuthPromptReason.kritaBridge =>
          context.l10n.auth_loginRequiredKritaBridge,
        AuthPromptReason.vibeEncoding =>
          context.l10n.auth_loginRequiredVibeEncoding,
        AuthPromptReason.sessionExpired => context.l10n.api_error_401_hint,
      };
      final openLogin = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: Text(context.l10n.auth_login),
          content: Text(details),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: Text(context.l10n.common_cancel),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: Text(context.l10n.settings_goToLogin),
            ),
          ],
        ),
      );
      if (openLogin == true && mounted) {
        context.push(AppRoutes.login);
      }
    } finally {
      ref.read(authPromptRequestProvider.notifier).consume(request.id);
      _authPromptVisible = false;
      final pending = ref.read(authPromptRequestProvider);
      if (pending != null && mounted) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _showAuthPrompt(pending);
        });
      }
    }
  }
}
