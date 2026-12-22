import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../../core/constants/storage_keys.dart';
import '../../../../core/platform/platform_capabilities.dart';
import '../../../../core/storage/local_storage_service.dart';
import '../../../../core/utils/app_logger.dart';
import '../../../../shared/utils/localization_extension.dart';
import '../../../queue/data/models/queue/replication_task.dart';
import '../../../queue/data/models/queue/replication_task_generation_snapshot.dart';
import '../../../settings/data/services/auth_provider.dart';
import '../../providers/generation/image_card_selection_provider.dart';
import '../../providers/generation/image_workflow_controller.dart';
import '../../providers/image_generation_provider.dart';
import '../../../../desktop/presentation/providers/krita/krita_bridge_notifier.dart';
import '../../../../shared/providers/layout_state_provider.dart';
import '../../../../shared/providers/mobile_shell_overlay_provider.dart';
import '../../../prompt/providers/prompt_maximize_provider.dart';
import '../../../queue/providers/replication_queue_provider.dart';
import '../../../../shared/widgets/common/app_toast.dart';
import '../../../../shared/widgets/common/drag_claim_notification.dart';
import '../../../queue/widgets/queue/enqueue_result_toast.dart';
import 'handlers/generation_action_handlers.dart';
import '../../providers/generation/local_generation_controller.dart';
import 'mobile_generation_view_data.dart';
import '../../../artwork/screens/generation/studio_editor.dart';
import '../../../artwork/studio_draft.dart';
import '../../../agent/agent_chat/widgets/workspace_assistant.dart';

class MobileGenerationController extends ChangeNotifier
    with WidgetsBindingObserver {
  MobileGenerationController(this.ref)
    : shellOverlayNotifier = ref.read(
        mobileShellOverlayNotifierProvider.notifier,
      ) {
    WidgetsBinding.instance.addObserver(this);
    final storage = ref.read(localStorageServiceProvider);
    showGestureHint =
        !(storage.getSetting<bool>(
              StorageKeys.mobileGenerationGestureHintCompleted,
              defaultValue: false,
            ) ??
            false);
    if (showGestureHint) {
      gestureHintTimer = Timer(gestureHintDuration, () {
        if (_disposed) return;
        showGestureHint = false;
        notifyListeners();
      });
    }
  }

  static const double verticalShortcutDistance = 88;
  static const double verticalShortcutVelocity = 900;
  static const double verticalShortcutMinimumFlingDistance = 24;
  static const double verticalAxisAdvantage = 1.35;
  static const double maximumDragFeedbackOffset = 44;
  static const Duration gestureHintDuration = Duration(milliseconds: 4500);

  final WidgetRef ref;
  final MobileShellOverlayNotifier shellOverlayNotifier;
  final GlobalKey<ScaffoldState> scaffoldKey = GlobalKey<ScaffoldState>();
  final FocusScopeNode agentFocusScope = FocusScopeNode(
    debugLabel: 'Mobile agent chat',
  );

  bool agentFullScreen = false;
  bool agentHalfScreen = false;
  bool _returnToAgentSheet = false;
  bool get agentOpen => agentFullScreen || agentHalfScreen;
  bool agentHasOpened = false;
  bool showGestureHint = false;
  bool keyboardVisible = false;
  bool workspacePointerActive = false;
  bool workspaceChildConsumedDrag = false;
  bool workspaceThresholdHapticSent = false;
  int? workspacePointer;
  Offset? workspacePointerStart;
  VelocityTracker? workspaceVelocityTracker;
  double workspaceDragFeedback = 0;
  Timer? gestureHintTimer;
  bool _disposed = false;

  @override
  void didChangeMetrics() {
    if (!_disposed) notifyListeners();
  }

  void updateKeyboardVisibility(bool visible) {
    keyboardVisible = visible;
  }

  void _setOverlay(MobileShellOverlay overlay, bool active) {
    shellOverlayNotifier.setActive(overlay, active);
  }

  void openPromptEditor() {
    FocusManager.instance.primaryFocus?.unfocus();
    _setOverlay(MobileShellOverlay.agentChat, false);
    _setOverlay(MobileShellOverlay.promptEditor, true);
    unawaited(
      ref.read(promptMaximizeNotifierProvider.notifier).setMaximized(true),
    );
  }

  void closePromptEditor() {
    FocusManager.instance.primaryFocus?.unfocus();
    _setOverlay(MobileShellOverlay.promptEditor, false);
    unawaited(
      ref.read(promptMaximizeNotifierProvider.notifier).setMaximized(false),
    );
  }

  Future<void> openCanvasAssistant() =>
      _openAssistant(newImageTarget, fullScreen: false);

  Future<void> openGeneralAssistant() => _openAssistant(null, fullScreen: true);

  Future<void> openAgentChat() =>
      _openAssistant(newImageTarget, fullScreen: true);

  Future<void> _openAssistant(String? target, {required bool fullScreen}) async {
    if (agentOpen || !await activateChat(ref, target) || _disposed) {
      return;
    }
    _showAgent(fullScreen: fullScreen);
  }

  void expandAgentChat() {
    _returnToAgentSheet = true;
    _showAgent(fullScreen: true);
  }

  void _showAgent({required bool fullScreen}) {
    FocusManager.instance.primaryFocus?.unfocus();
    _setOverlay(MobileShellOverlay.agentChat, true);
    agentHasOpened = true;
    agentFullScreen = fullScreen;
    agentHalfScreen = !fullScreen;
    notifyListeners();
  }

  void closeAgentChat() {
    FocusManager.instance.primaryFocus?.unfocus();
    _setOverlay(MobileShellOverlay.agentChat, false);
    _returnToAgentSheet = false;
    agentFullScreen = false;
    agentHalfScreen = false;
    notifyListeners();
  }

  bool canPopRoute(MobileGenerationViewData data) =>
      !data.keyboardVisible &&
      !data.isFixedTagsOverlayVisible &&
      !agentOpen &&
      !data.isPromptMaximized &&
      !_hasOpenDrawer &&
      !data.isSelectionMode;

  /// 按层级由上到下逐层退出，每次返回只退一层。
  void handleBack(MobileGenerationViewData data) {
    if (data.keyboardVisible) {
      FocusManager.instance.primaryFocus?.unfocus();
    } else if (data.isFixedTagsOverlayVisible) {
      unawaited(
        ref
            .read(layoutStateNotifierProvider.notifier)
            .setFixedTagsSidebarExpanded(false),
      );
    } else if (agentOpen) {
      handleAgentBack();
    } else if (data.isPromptMaximized) {
      closePromptEditor();
    } else if (scaffoldKey.currentState?.isDrawerOpen ?? false) {
      // 页面拦截返回时，Scaffold 的抽屉历史项需要通过关闭操作移除。
      closeParameterDrawer();
    } else if (data.isSelectionMode) {
      // 历史抽屉内可批选。先退出批选，再关闭抽屉。
      ref.read(generationImageCardSelectionProvider.notifier).exit();
    } else if (scaffoldKey.currentState?.isEndDrawerOpen ?? false) {
      closeHistoryDrawer();
    }
  }

  void handleAgentBack() {
    if (keyboardVisible) {
      agentFocusScope.unfocus();
    } else if (_returnToAgentSheet) {
      _returnToAgentSheet = false;
      _showAgent(fullScreen: false);
    } else {
      closeAgentChat();
    }
  }

  void openParameterDrawer() {
    FocusManager.instance.primaryFocus?.unfocus();
    scaffoldKey.currentState?.openDrawer();
  }

  void openHistoryDrawer() {
    FocusManager.instance.primaryFocus?.unfocus();
    scaffoldKey.currentState?.openEndDrawer();
  }

  void closeParameterDrawer() => scaffoldKey.currentState?.closeDrawer();
  void closeHistoryDrawer() => scaffoldKey.currentState?.closeEndDrawer();

  void handleDrawerChanged(bool _) => notifyListeners();

  bool get _hasOpenDrawer {
    final scaffold = scaffoldKey.currentState;
    return scaffold?.isDrawerOpen == true || scaffold?.isEndDrawerOpen == true;
  }

  bool _canStartWorkspaceShortcut(
    BuildContext context,
    PointerDownEvent event,
  ) {
    return !keyboardVisible &&
        !agentOpen &&
        !ref.read(promptMaximizeNotifierProvider) &&
        ref.read(mobileShellOverlayNotifierProvider).isEmpty &&
        (ModalRoute.of(context)?.isCurrent ?? true) &&
        !_hasOpenDrawer;
  }

  void handleWorkspacePointerDown(
    BuildContext context,
    PointerDownEvent event,
  ) {
    if (workspacePointer != null) {
      cancelWorkspacePointerFeedback();
      return;
    }
    if (!_canStartWorkspaceShortcut(context, event)) return;
    workspacePointer = event.pointer;
    workspacePointerStart = event.position;
    workspaceVelocityTracker = VelocityTracker.withKind(event.kind)
      ..addPosition(event.timeStamp, event.position);
    workspaceChildConsumedDrag = false;
    workspaceThresholdHapticSent = false;
    workspacePointerActive = true;
    notifyListeners();
  }

  void handleWorkspacePointerMove(PointerMoveEvent event) {
    if (!workspacePointerActive || event.pointer != workspacePointer) return;
    workspaceVelocityTracker?.addPosition(event.timeStamp, event.position);
    final delta = event.position - workspacePointerStart!;
    final vertical = delta.dy.abs();
    final hasVerticalAdvantage =
        vertical >= delta.dx.abs() * verticalAxisAdvantage;
    final nextFeedback = !workspaceChildConsumedDrag && hasVerticalAdvantage
        ? (delta.dy / 3).clamp(
            -maximumDragFeedbackOffset,
            maximumDragFeedbackOffset,
          )
        : 0.0;
    final reachedThreshold =
        !workspaceChildConsumedDrag &&
        hasVerticalAdvantage &&
        vertical >= verticalShortcutDistance;
    if (reachedThreshold && !workspaceThresholdHapticSent) {
      workspaceThresholdHapticSent = true;
      unawaited(HapticFeedback.lightImpact());
    }
    if (nextFeedback != workspaceDragFeedback) {
      workspaceDragFeedback = nextFeedback;
      notifyListeners();
    }
  }

  void handleWorkspacePointerUp(PointerUpEvent event) {
    if (!workspacePointerActive || event.pointer != workspacePointer) return;
    workspaceVelocityTracker?.addPosition(event.timeStamp, event.position);
    final delta = event.position - workspacePointerStart!;
    final velocity =
        workspaceVelocityTracker?.getVelocity().pixelsPerSecond.dy ?? 0;
    final hasVerticalAdvantage =
        delta.dy.abs() >= delta.dx.abs() * verticalAxisAdvantage;
    final distanceCommitted = delta.dy.abs() >= verticalShortcutDistance;
    final flingCommitted =
        delta.dy.abs() >= verticalShortcutMinimumFlingDistance &&
        velocity.abs() >= verticalShortcutVelocity &&
        velocity.sign == delta.dy.sign;
    final committed =
        !workspaceChildConsumedDrag &&
        hasVerticalAdvantage &&
        (distanceCommitted || flingCommitted);
    if (committed && !workspaceThresholdHapticSent) {
      workspaceThresholdHapticSent = true;
      unawaited(HapticFeedback.lightImpact());
    }
    _resetWorkspacePointer();
    if (!committed) return;
    completeGestureHint();
    if (delta.dy.isNegative) {
      unawaited(openAgentChat());
    } else {
      openPromptEditor();
    }
  }

  void handleWorkspacePointerCancel(PointerCancelEvent event) {
    if (event.pointer == workspacePointer) cancelWorkspacePointerFeedback();
  }

  void cancelWorkspacePointerFeedback() => _resetWorkspacePointer();

  void _resetWorkspacePointer() {
    workspacePointer = null;
    workspacePointerStart = null;
    workspaceVelocityTracker = null;
    workspacePointerActive = false;
    workspaceChildConsumedDrag = false;
    workspaceThresholdHapticSent = false;
    workspaceDragFeedback = 0;
    if (!_disposed) notifyListeners();
  }

  bool handleWorkspaceScrollNotification(ScrollNotification notification) {
    if (notification is ScrollStartNotification ||
        notification is ScrollUpdateNotification ||
        notification is OverscrollNotification) {
      _yieldWorkspaceShortcut();
    }
    return false;
  }

  bool handleWorkspaceDragClaimNotification(
    DragClaimNotification notification,
  ) {
    _yieldWorkspaceShortcut();
    return false;
  }

  void _yieldWorkspaceShortcut() {
    if (!workspacePointerActive || workspaceChildConsumedDrag) return;
    workspaceChildConsumedDrag = true;
    workspaceDragFeedback = 0;
    notifyListeners();
  }

  void completeGestureHint() {
    gestureHintTimer?.cancel();
    if (showGestureHint) {
      showGestureHint = false;
      notifyListeners();
    }
    unawaited(
      ref
          .read(localStorageServiceProvider)
          .setSetting(StorageKeys.mobileGenerationGestureHintCompleted, true),
    );
  }

  Future<void> generate(BuildContext context) async {
    if (ref.read(studioReviewProvider).preflight) {
      final confirmed = await confirmStudioPrompt(
        context,
        ref,
        ref.read(generationParamsNotifierProvider),
      );
      if (!confirmed || _disposed || !context.mounted) return;
    }
    final computer = ref.read(localGenerationProvider);
    if (computer.restoringConnection) {
      await computer.restore();
      if (_disposed ||
          !context.mounted ||
          computer.phase == LocalPhase.failed) {
        return;
      }
    }
    if (computer.usesComputer) {
      await submitComputerGeneration(
        context,
        ref,
        closePromptEditor: ref.read(promptMaximizeNotifierProvider)
            ? closePromptEditor
            : null,
      );
      return;
    }
    if (!ref.read(authNotifierProvider).isAuthenticated) {
      await context.pushNamed('login');
      return;
    }

    final params = ref.read(generationParamsNotifierProvider);
    if (PlatformCapabilities.current.supportsKritaBridge &&
        ref.read(kritaBridgeNotifierProvider).isBridgeGenerating) {
      AppToast.warning(context, context.l10n.toast_kritaBusy);
      return;
    }
    if (params.prompt.isEmpty) {
      AppToast.info(context, context.l10n.generation_pleaseInputPrompt);
      return;
    }
    await submitGenerationWithProtection(
      context,
      ref,
      closePromptEditor: ref.read(promptMaximizeNotifierProvider)
          ? closePromptEditor
          : null,
    );
  }

  void cancelGeneration() =>
      ref.read(imageGenerationNotifierProvider.notifier).cancel();

  void skipCurrentRequest() =>
      ref.read(imageGenerationNotifierProvider.notifier).skipCurrentRequest();

  Future<void> addCurrentPromptToQueue(BuildContext context) async {
    if (ref.read(localGenerationProvider).usesComputer) {
      await enqueueComputerGeneration(context, ref);
      return;
    }
    final params = ref.read(generationParamsNotifierProvider);
    if (params.prompt.isEmpty) {
      AppToast.info(context, context.l10n.generation_pleaseInputPrompt);
      return;
    }
    final queuedParams = params.copyWith(nSamples: 1);
    // 与立即生成时读取的聚焦状态一致，任务执行时不再借用生成页届时的状态
    final workflow = ref.read(imageWorkflowControllerProvider);
    final focused = QueuedFocusedInpaint(
      enabled: workflow.focusedInpaintEnabled,
      contextPadding: workflow.minimumContextMegaPixels,
      selectionRect: workflow.focusedSelectionRect,
      contextCrop: workflow.focusedContextCrop,
    );
    final batchSize = ref.read(imagesPerRequestProvider);
    // 编码期间布局切换可能销毁本控制器，入队仍须完成，之后不再读 ref
    final queue = ref.read(replicationQueueNotifierProvider.notifier);
    final generationSnapshot = await ReplicationTaskGenerationSnapshot.encode(
      queuedParams,
      batchSize: batchSize,
      focused: focused,
    );
    final task = ReplicationTask.create(
      prompt: params.prompt,
      negativePrompt: params.negativePrompt,
      applyNegativePrompt: true,
      characterPrompts: params.characters
          .map(
            (character) => ReplicationCharacterPromptSnapshot(
              prompt: character.prompt,
              negativePrompt: character.negativePrompt,
              positionX: params.useCoords ? character.positionX : null,
              positionY: params.useCoords ? character.positionY : null,
            ),
          )
          .toList(growable: false),
      generationSnapshot: generationSnapshot,
      source: ReplicationTaskSource.local,
      seed: params.seed,
      sampler: params.sampler,
      steps: params.steps,
      cfgScale: params.scale,
      model: params.model,
      width: params.width,
      height: params.height,
    );
    final EnqueueResult result;
    try {
      result = await queue.add(task);
    } catch (error, stackTrace) {
      AppLogger.e(
        'Failed to add the current prompt to the queue',
        '${error.runtimeType}',
        stackTrace,
        'MobileGeneration',
      );
      if (!_disposed && context.mounted) showEnqueueErrorToast(context);
      return;
    }
    if (_disposed || !context.mounted) return;
    showEnqueueResultToast(
      context,
      result,
      successMessage: context.l10n.queue_taskAdded,
    );
  }

  @override
  void dispose() {
    agentFocusScope.dispose();
    _disposed = true;
    gestureHintTimer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    // 宽度跨过桌面断点时，等旧移动布局卸载后再恢复外壳。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      shellOverlayNotifier.clearGenerationOverlays();
    });
    super.dispose();
  }
}
