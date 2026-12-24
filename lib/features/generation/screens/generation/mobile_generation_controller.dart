import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/constants/storage_keys.dart';
import '../../../../infrastructure/storage/local_storage_service.dart';
import '../../presentation/providers/image_card_selection_provider.dart';
import '../../../../shared/providers/layout_state_provider.dart';
import '../../../../shared/providers/mobile_shell_overlay_provider.dart';
import '../../../prompt/providers/prompt_maximize_provider.dart';
import '../../../../shared/widgets/common/drag_claim_notification.dart';
import 'handlers/generation_action_handlers.dart';
import '../../providers/generation/local_generation_controller.dart';
import 'mobile_generation_view_data.dart';
import '../../../artwork/screens/generation/studio_editor.dart';
import '../../../prompt/domain/studio_draft.dart';
import '../../../agent/agent_chat/widgets/workspace_assistant.dart';
import '../../../creation/application/canvas_model_operations.dart';

class MobileGenerationController extends ChangeNotifier
    with WidgetsBindingObserver {
  MobileGenerationController(this.ref)
    : shellOverlayNotifier = ref.read(
        mobileShellOverlayNotifierProvider.notifier,
      ) {
    WidgetsBinding.instance.addObserver(this);
    _promptMaximizeSubscription = ref.listenManual(
      promptMaximizeNotifierProvider,
      (_, maximized) {
        // 跳转其他分支时，外壳会直接退出最大化。
        if (!maximized) _setOverlay(MobileShellOverlay.promptEditor, false);
      },
    );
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
  late final ProviderSubscription<bool> _promptMaximizeSubscription;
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

  Future<void> _openAssistant(
    String? target, {
    required bool fullScreen,
  }) async {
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
    final computer = ref.read(localGenerationProvider);
    if (computer.restoringConnection) {
      await computer.restore();
      if (_disposed ||
          !context.mounted ||
          computer.phase == LocalPhase.failed) {
        return;
      }
    }
    CanvasModelEdit? reviewed;
    if (ref.read(studioReviewProvider).preflight) {
      reviewed = ref.read(canvasModelOperationsProvider).beginEdit();
      final confirmed = await confirmStudioPrompt(context, ref, reviewed.input);
      if (!confirmed || _disposed || !context.mounted || !reviewed.current) {
        return;
      }
    }
    await submitComputerGeneration(
      context,
      ref,
      reviewed: reviewed,
      closePromptEditor: ref.read(promptMaximizeNotifierProvider)
          ? closePromptEditor
          : null,
    );
  }

  Future<void> addCurrentPromptToQueue(BuildContext context) =>
      enqueueComputerGeneration(context, ref);

  @override
  void dispose() {
    _promptMaximizeSubscription.close();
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
