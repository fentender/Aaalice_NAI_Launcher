import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../prompt/prompt_assistant/providers/prompt_assistant_config_provider.dart';
import '../../../prompt/prompt_assistant/providers/web_access_provider.dart';
import '../../agent_settings/providers/agent_settings_provider.dart';
import '../../../generation/providers/generation/image_generation_selectors.dart';
import '../../../generation/providers/generation/preview_selection_provider.dart';
import '../../../generation/providers/image_generation_provider.dart';
import '../../agent/resources/agent_chat_resource_reference.dart';
import '../../../../design_system/components/ink_host.dart';
import '../providers/agent_chat_notifier.dart';
import '../providers/agent_chat_surface_registry.dart';
import 'agent_chat_composer.dart';
import 'agent_chat_composer_binding.dart';
import 'agent_chat_header.dart';
import '../../../../shared/utils/localization_extension.dart';
import '../../../generation/providers/generation/local_generation_controller.dart';
import '../../../generation/screens/generation/widgets/computer_progress.dart';
import '../../../generation/screens/generation/widgets/local_generation_panel.dart';
import 'workspace_assistant.dart';
import 'agent_chat_messages.dart';
import 'agent_chat_panel_controller.dart';
import 'agent_chat_panel_coordinator.dart';
import 'agent_chat_panel_view_data.dart';
import 'agent_chat_reading_preferences.dart';
import 'agent_resource_drop_region.dart';
import 'agent_chat_status.dart';
import 'agent_chat_question_card.dart';
import 'creation_status.dart';
import 'agent_chat_canvas_change_actions.dart';
import 'agent_chat_tool_resource_preview.dart';

final _agentChatViewportStoreProvider = Provider<AgentChatViewportStore>(
  (ref) => AgentChatViewportStore(),
);

/// The editor validates and binds the displayed version before each operation.
typedef ArtworkChatTarget = ({String imageId, Future<bool> Function() prepare});

/// Stable shell for the AI chat workspace.
///
/// Ephemeral editing, focus, scrolling, image and preview resources live in
/// [AgentChatPanelController]. Provider-facing operations live in
/// [AgentChatPanelCoordinator], while child widgets receive immutable data and
/// typed commands only.
class AgentChatPanel extends ConsumerStatefulWidget {
  const AgentChatPanel({
    super.key,
    this.onClose,
    this.onOpenSettings,
    this.fullScreen = false,
    this.generationCanvas = false,
    this.artwork,
    this.artworkStatus,
    this.onExpand,
    this.headerWrapper,
    this.onPopOut,
    this.onDock,
    this.focusRequest,
    this.backgroundColor,
  });

  final VoidCallback? onClose;
  final VoidCallback? onOpenSettings;
  final bool fullScreen;

  /// 由生成或作品画布在图片下方提供有界空间。
  final bool generationCanvas;
  final ArtworkChatTarget? artwork;
  final Widget? artworkStatus;
  final VoidCallback? onExpand;
  final Widget Function(Widget child)? headerWrapper;
  final VoidCallback? onPopOut;
  final VoidCallback? onDock;

  /// Moves keyboard focus to the composer when the host asks for it, even if
  /// the request was issued before this panel mounted.
  final AgentChatFocusRequest? focusRequest;

  /// Canvas behind the stacked layout; defaults to the page surface.
  final Color? backgroundColor;

  @override
  ConsumerState<AgentChatPanel> createState() => _AgentChatPanelState();
}

class _AgentChatPanelState extends ConsumerState<AgentChatPanel> {
  late final AgentChatPanelController _controller;
  late final AgentChatPanelCoordinator _coordinator;
  late final AgentChatComposerBinding _composerBinding;
  late final AgentChatPanelCommands _commands = _coordinator.commands(context);

  @override
  void initState() {
    super.initState();
    _controller = AgentChatPanelController(
      viewportStore: ref.read(_agentChatViewportStoreProvider),
      initialSessionId: ref.read(agentChatNotifierProvider).activeSessionId,
    )..addListener(_refresh);
    _composerBinding = AgentChatComposerBinding(ref, _controller);
    _coordinator = AgentChatPanelCoordinator(
      ref: ref,
      controller: _controller,
      isMounted: () => mounted,
      prepareCanvas: widget.generationCanvas ? _prepareCanvas : null,
    );
    widget.focusRequest?.addListener(_scheduleRequestedFocus);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(
        ref.read(agentChatNotifierProvider.notifier).ensureInitialized(),
      );
      _applyRequestedFocus();
    });
  }

  @override
  void didUpdateWidget(AgentChatPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.focusRequest != widget.focusRequest) {
      oldWidget.focusRequest?.removeListener(_scheduleRequestedFocus);
      widget.focusRequest?.addListener(_scheduleRequestedFocus);
      _scheduleRequestedFocus();
    }
  }

  void _refresh() {
    if (mounted) setState(() {});
  }

  // Hosts request focus in the frame that reveals them; waiting for layout
  // lets focus land on a composer that is already visible.
  void _scheduleRequestedFocus() {
    WidgetsBinding.instance.addPostFrameCallback((_) => _applyRequestedFocus());
  }

  void _applyRequestedFocus() {
    if (!mounted || widget.focusRequest?.consume() != true) return;
    _controller.inputFocus.requestFocus();
  }

  @override
  void dispose() {
    widget.focusRequest?.removeListener(_scheduleRequestedFocus);
    _controller.removeListener(_refresh);
    _composerBinding.dispose();
    _controller.dispose();
    super.dispose();
  }

  Future<bool> _prepareCanvas() async {
    final artwork = widget.artwork;
    if (artwork != null) {
      return await artwork.prepare() &&
          mounted &&
          widget.artwork?.imageId == artwork.imageId;
    }
    return ref.read(agentChatNotifierProvider.notifier).activeTarget ==
            newImageTarget ||
        await activateChat(ref, newImageTarget);
  }

  bool _selectCanvasResult(String id) {
    // 作品版本由编辑器管理，其他会话图片只打开详情，不修改新图画板。
    if (widget.artwork != null) return false;
    final image = ref.read(imageGenerationNotifierProvider).findImageById(id);
    if (image == null || image.kind != GeneratedImageKind.completed) {
      return false;
    }
    ref.read(generationPreviewSelectionProvider.notifier).select(id);
    return true;
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(agentChatNotifierProvider);
    final config = ref.watch(promptAssistantConfigProvider);
    final agentSettings = ref.watch(agentSettingsProvider);
    final webAccess = ref.watch(webAccessConfigProvider);
    final chat = ref.read(agentChatNotifierProvider.notifier);
    final canvas = widget.generationCanvas;
    final artwork = widget.artwork;
    final target = !canvas
        ? chat.activeTarget
        : artwork == null
        ? newImageTarget
        : artworkTarget(artwork.imageId);
    final usesGenerationImage = target == newImageTarget;
    final selectedId = usesGenerationImage
        ? ref.watch(generationPreviewSelectionProvider)
        : null;
    final currentCanvasId = usesGenerationImage
        ? ref.watch(
            imageGenerationNotifierProvider.select(
              (state) => selectCurrentCanvasImageId(state, selectedId),
            ),
          )
        : target?.startsWith('artwork:') == true
        ? target!.substring('artwork:'.length)
        : null;
    final currentCanvasReference = currentCanvasId == null
        ? null
        : AgentChatResourceReference(
            kind: AgentChatResourceKind.generatedImage,
            source: 'generation_history',
            resourceId: currentCanvasId,
          );
    _controller
      ..attachOverlayContext(context)
      ..observe(state);
    _composerBinding.sync(state);
    _coordinator.currentCanvasReference = currentCanvasReference;
    final session = state.activeSessionId;
    final feedback = canvas && usesGenerationImage
        ? ref.watch(
            canvasAssistantRepliesProvider.select(
              (replies) => replies[session],
            ),
          )
        : null;
    final commands = _commands;

    return LayoutBuilder(
      builder: (context, constraints) {
        final keyboardVisible = MediaQuery.viewInsetsOf(context).bottom > 0;
        final viewData = AgentChatPanelViewData(
          state: state,
          config: config,
          agentSettings: agentSettings,
          webAccess: webAccess,
          fullScreen: widget.fullScreen,
          generationCanvas: canvas,
          compactHeight: constraints.maxHeight <= 520 || keyboardVisible,
          width: constraints.maxWidth,
          height: constraints.maxHeight,
          onClose: widget.onClose,
          onOpenSettings: widget.onOpenSettings,
          headerWrapper: widget.headerWrapper,
          onExpand: widget.onExpand,
          onPopOut: widget.onPopOut,
          onDock: widget.onDock,
          currentCanvasReference: currentCanvasReference,
          target: target,
        );
        final useStackedLayout =
            canvas ||
            widget.fullScreen ||
            constraints.maxWidth < 600 ||
            viewData.compactHeight;
        final panel = AgentResourceDropRegion(
          onDrop: commands.addPendingResource,
          onDropImages: commands.attachImageFiles,
          enabled: state.initialized,
          child: useStackedLayout
              ? _MobileAgentChatLayout(
                  viewData: viewData,
                  commands: commands,
                  controller: _controller,
                  canvasStatus: artwork != null
                      ? widget.artworkStatus
                      : canvas
                      ? _CanvasActivity(
                          feedback: feedback,
                          sessionId: session,
                          controlsLocked: viewData.controlsLocked,
                        )
                      : null,
                  backgroundColor:
                      widget.backgroundColor ??
                      Theme.of(context).colorScheme.surface,
                )
              : _EmbeddedAgentChatLayout(
                  viewData: viewData,
                  commands: commands,
                  controller: _controller,
                ),
        );
        return AgentChatReadingPreferences(
          config: agentSettings.settings.chat,
          desktop: switch (Theme.of(context).platform) {
            TargetPlatform.windows ||
            TargetPlatform.macOS ||
            TargetPlatform.linux => true,
            _ => false,
          },
          child: SafeArea(
            top: !canvas && widget.onExpand == null,
            child: canvas
                ? CanvasResultPreview(
                    select: _selectCanvasResult,
                    compact: true,
                    selectedId: currentCanvasId,
                    child: panel,
                  )
                : panel,
          ),
        );
      },
    );
  }
}

class _EmbeddedAgentChatLayout extends StatelessWidget {
  const _EmbeddedAgentChatLayout({
    required this.viewData,
    required this.commands,
    required this.controller,
  });

  final AgentChatPanelViewData viewData;
  final AgentChatPanelCommands commands;
  final AgentChatPanelController controller;

  @override
  Widget build(BuildContext context) => Column(
    children: [
      AgentChatHeader(viewData: viewData, commands: commands),
      if (viewData.target == null && viewData.isEmpty) const _ServiceStatus(),
      Expanded(
        child: AgentChatMessages(
          viewData: viewData,
          commands: commands,
          controller: controller,
        ),
      ),
      AgentChatStatus(viewData: viewData, commands: commands),
      if (viewData.state.questionRequest case final request?)
        Expanded(
          flex: 2,
          child: Align(
            alignment: Alignment.bottomCenter,
            child: AgentChatQuestionCard(request: request),
          ),
        )
      else if (viewData.state.routeReady)
        AgentChatComposer(
          viewData: viewData,
          commands: commands,
          controller: controller,
        ),
    ],
  );
}

class _CanvasActivity extends ConsumerWidget {
  const _CanvasActivity({
    required this.feedback,
    required this.sessionId,
    required this.controlsLocked,
  });

  final CanvasAssistantFeedback? feedback;
  final String sessionId;
  final bool controlsLocked;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final pc = ref.watch(localGenerationProvider);
    final progress = ref.watch(
      imageGenerationNotifierProvider.select(
        (state) => state.isGenerating ? state.progress : null,
      ),
    );
    final choices = feedback?.reply?.candidates;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (pc.busy || pc.hasJob || pc.trackingAgent)
          const LocalCanvasTaskStatus()
        else ...[
          const AgentComputerProgress(),
          if (progress != null)
            LinearProgressIndicator(value: progress > 0 ? progress : null),
        ],
        if (choices != null && choices.current()) choices,
        if (feedback?.change case final change?)
          AgentChatCanvasChangeActions(
            key: ObjectKey(change),
            sessionId: sessionId,
            change: change,
            controlsLocked: controlsLocked,
          ),
      ],
    );
  }
}

class _MobileAgentChatLayout extends StatelessWidget {
  const _MobileAgentChatLayout({
    required this.viewData,
    required this.commands,
    required this.controller,
    required this.backgroundColor,
    required this.canvasStatus,
  });
  final Widget? canvasStatus;

  final AgentChatPanelViewData viewData;
  final AgentChatPanelCommands commands;
  final AgentChatPanelController controller;
  final Color backgroundColor;

  @override
  Widget build(BuildContext context) {
    return ColoredBox(
      key: const ValueKey('agent-chat-mobile-viewport'),
      color: backgroundColor,
      child: InkHost(
        child: Column(
          children: [
            AgentChatHeader(
              viewData: viewData,
              commands: commands,
              inputFocus: controller.inputFocus,
            ),
            if (!viewData.generationCanvas &&
                !viewData.compactHeight &&
                viewData.target == null &&
                viewData.isEmpty)
              const _ServiceStatus(),
            Expanded(
              child: LayoutBuilder(
                builder: (context, constraints) {
                  // 审批和错误在输入区上方独立滚动，软键盘打开时仍给输入留空间。
                  final statusFraction = viewData.generationCanvas
                      ? 0.4
                      : viewData.compactHeight
                      ? 0.24
                      : 0.38;
                  final statusMaxHeight =
                      (constraints.maxHeight * statusFraction).clamp(
                        0.0,
                        280.0,
                      );
                  return Column(
                    children: [
                      Expanded(
                        child: AgentChatMessages(
                          viewData: viewData,
                          commands: commands,
                          controller: controller,
                        ),
                      ),
                      _AgentChatStatusViewport(
                        key: const ValueKey(
                          'agent-chat-mobile-status-viewport',
                        ),
                        maxHeight: statusMaxHeight,
                        canvasStatus: canvasStatus,
                        viewData: viewData,
                        commands: commands,
                      ),
                      if (viewData.state.questionRequest case final request?)
                        Expanded(
                          flex: 2,
                          child: Align(
                            alignment: Alignment.bottomCenter,
                            child: AgentChatQuestionCard(request: request),
                          ),
                        )
                      else if (viewData.state.routeReady)
                        ConstrainedBox(
                          constraints: BoxConstraints(
                            maxHeight:
                                constraints.maxHeight *
                                (viewData.generationCanvas ? 0.58 : 0.82),
                          ),
                          child: _composer(),
                        ),
                    ],
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _composer() {
    // Keep the EditableText under the same element hierarchy when the IME
    // changes the available height. Swapping this wrapper only for the compact
    // layout detached the externally-owned FocusNode and dismissed Android's
    // keyboard immediately after it opened.
    return AgentChatComposer(
      viewData: viewData,
      commands: commands,
      controller: controller,
    );
  }
}

class _ServiceStatus extends ConsumerWidget {
  const _ServiceStatus();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final pc = ref.watch(localGenerationProvider);
    final l = context.l10n;
    return ListTile(
      dense: true,
      title: Text(l.localImage_title),
      subtitle: Text(
        pc.connected
            ? [l.studio_connected, ...pc.canvasChoices.values].join(' · ')
            : pc.paired
            ? l.localImage_paired
            : l.studio_offline,
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
      ),
      trailing: const LocalGenerationButton(),
    );
  }
}

class _AgentChatStatusViewport extends StatelessWidget {
  const _AgentChatStatusViewport({
    super.key,
    required this.maxHeight,
    this.canvasStatus,
    required this.viewData,
    required this.commands,
  });

  final double maxHeight;
  final Widget? canvasStatus;
  final AgentChatPanelViewData viewData;
  final AgentChatPanelCommands commands;

  @override
  Widget build(BuildContext context) => ConstrainedBox(
    constraints: BoxConstraints(maxHeight: maxHeight),
    child: SingleChildScrollView(
      primary: false,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          AgentChatStatus(
            viewData: viewData,
            commands: commands,
            showComputerProgress: canvasStatus == null,
          ),
          ?canvasStatus,
        ],
      ),
    ),
  );
}
