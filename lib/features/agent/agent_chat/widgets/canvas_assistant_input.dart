import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../design_system/components/compact_icon_button.dart';
import '../../../../design_system/components/local_menu_anchor.dart';
import '../../../../design_system/components/themed_button.dart';
import '../../../../design_system/feedback/app_toast.dart';
import '../../../../design_system/layouts/adaptive_presenter.dart';
import '../../../../design_system/layouts/window_size_class.dart';
import '../../../../design_system/theme/core/layered_surface_style.dart';
import '../../../../design_system/theme/theme_extension.dart';
import '../../../../shared/utils/localization_extension.dart';
import '../../../../shared/utils/clipboard_image.dart';
import '../../../../infrastructure/gateway/local_composition.dart';
import '../../../artwork/screens/generation/normal_image_picker.dart';
import '../../../creation/application/canvas_model_operations.dart';
import '../../../creation/presentation/generation_summary.dart';
import '../../../library/widgets/image_picker_card/image_picker_result.dart';
import '../../agent/agent_types.dart';
import '../../agent/resources/agent_chat_resource_reference_codec.dart';
import '../providers/agent_chat_notifier.dart';
import '../providers/agent_chat_composer_images.dart';
import '../services/agent_chat_inline_image_policy.dart';
import 'agent_chat_composer_binding.dart';
import 'agent_chat_composer_image_input.dart';
import 'agent_chat_panel_controller.dart';
import 'agent_chat_panel_coordinator.dart';
import 'agent_chat_resource_widgets.dart';
import 'agent_resource_drop_region.dart';
import 'creation_status.dart';
import 'workspace_assistant.dart' show activateChat, newImageTarget;

bool hasUnsentCanvasAssistantDraft(WidgetRef ref) => ref
    .read(agentChatNotifierProvider.notifier)
    .hasComposerDraftForTarget(newImageTarget);

/// 快捷栏切换到聊天用途时仅附加草稿，不发消息或提交生成。
Future<bool> attachCanvasAssistantImages(
  WidgetRef ref,
  List<ImagePickerResult> files, {
  String? expectedSessionId,
}) async {
  final context = ref.context;
  final chat = ref.read(agentChatNotifierProvider.notifier);
  if (expectedSessionId == null) {
    if (!await activateChat(ref, newImageTarget) || !context.mounted) {
      return false;
    }
  }
  final state = ref.read(agentChatNotifierProvider);
  final session = state.activeSessionId;
  if (session.isEmpty ||
      state.sessionTransitioning ||
      chat.activeTarget != newImageTarget ||
      (expectedSessionId != null && expectedSessionId != session)) {
    return false;
  }
  final l10n = context.l10n;
  final existing =
      ref.read(agentChatComposerImagesProvider)[session] ??
      const <PendingAgentChatImage>[];
  final images = [...existing];
  for (final file in files) {
    switch (AgentChatInlineImagePolicy.check(file.bytes)) {
      case AgentChatInlineImageAccepted(:final mimeType):
        images.add(
          PendingAgentChatImage(
            name: file.fileName,
            bytes: file.bytes,
            mimeType: mimeType,
          ),
        );
      case AgentChatInlineImageRejected(:final reason):
        AppToast.error(context, switch (reason) {
          AgentChatInlineImageRejection.tooLarge =>
            l10n.agentChat_imageTooLarge(
              file.fileName,
              AgentChatInlineImagePolicy.maxMegabytes,
            ),
          AgentChatInlineImageRejection.unsupportedFormat =>
            l10n.agentChat_unsupportedImageFormat(file.fileName),
        });
    }
  }
  if (images.length == existing.length) return false;
  ref.read(agentChatComposerImagesProvider.notifier).setImages(session, images);
  return true;
}

class CanvasAssistantInput extends ConsumerStatefulWidget {
  const CanvasAssistantInput({
    super.key,
    required this.open,
    this.prepareImageUse,
  });

  final VoidCallback open;
  final ({
    List<NormalImageUse> uses,
    Future<bool> Function(NormalImageSelection) apply,
  })?
  Function()?
  prepareImageUse;

  @override
  ConsumerState<CanvasAssistantInput> createState() =>
      _CanvasAssistantInputState();
}

class _CanvasAssistantInputState extends ConsumerState<CanvasAssistantInput> {
  late final AgentChatPanelController _controller;
  late final AgentChatComposerBinding _draft;
  late final AgentChatPanelCoordinator _coordinator;
  late final _commands = _coordinator.commands(context);
  Future<bool>? _activation;
  bool _sending = false;
  bool _undoing = false;

  @override
  void initState() {
    super.initState();
    _controller = AgentChatPanelController();
    _draft = AgentChatComposerBinding(ref, _controller);
    _coordinator = AgentChatPanelCoordinator(
      ref: ref,
      controller: _controller,
      isMounted: () => mounted,
      restoreInputFocusAfterSending: false,
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        unawaited(
          ref.read(agentChatNotifierProvider.notifier).ensureInitialized(),
        );
      }
    });
  }

  @override
  void dispose() {
    _draft.dispose();
    _controller.dispose();
    super.dispose();
  }

  Future<bool> _activate() async {
    if (ref.read(agentChatNotifierProvider.notifier).activeTarget ==
        newImageTarget) {
      return true;
    }
    final pending = _activation;
    if (pending != null) return pending;
    final activation = _activation = activateChat(ref, newImageTarget);
    try {
      return await activation;
    } finally {
      _activation = null;
    }
  }

  Future<void> _open() async {
    if (!await _activate() || !mounted) return;
    _controller.inputFocus.unfocus();
    widget.open();
  }

  Future<void> _pickImages({
    bool clipboard = false,
    PendingAgentChatImage? existing,
  }) async {
    if (!await _activate() || !mounted) return;
    final session = ref.read(agentChatNotifierProvider).activeSessionId;
    final prepared = widget.prepareImageUse?.call();
    final images = <ImagePickerResult>[
      if (existing != null)
        ImagePickerResult(bytes: existing.bytes, fileName: existing.name),
    ];
    if (clipboard) {
      final file = await ref.read(clipboardFileReaderProvider)(
        logTag: 'CanvasAssistantPaste',
      );
      if (!mounted ||
          ref.read(agentChatNotifierProvider).activeSessionId != session) {
        return;
      }
      if (file == null) {
        AppToast.info(context, context.l10n.imagePicker_fileDataUnavailable);
        return;
      }
      images.add(ImagePickerResult(bytes: file.bytes, fileName: file.fileName));
    }
    final selection = await showNormalImagePicker(
      context,
      initialPurpose: NormalImagePurpose.assistant,
      generationUses: prepared?.uses ?? const [],
      images: images,
      allowMultiple: existing == null,
    );
    if (selection == null ||
        !mounted ||
        ref.read(agentChatNotifierProvider).activeSessionId != session) {
      return;
    }
    final applied =
        selection.generationUse != null && await prepared!.apply(selection);
    if (!mounted ||
        ref.read(agentChatNotifierProvider).activeSessionId != session) {
      return;
    }
    if (existing != null && applied && !selection.sendToAssistant) {
      final index = _controller.pendingImages.indexOf(existing);
      if (index >= 0) _controller.removePendingImage(index);
      return;
    }
    if (selection.sendToAssistant && mounted) {
      await attachCanvasAssistantImages(ref, [
        for (final image in selection.images)
          if (!identical(image.bytes, existing?.bytes)) image,
      ], expectedSessionId: session);
    }
  }

  Future<void> _send() async {
    if (_sending) return;
    final state = ref.read(agentChatNotifierProvider);
    if (!state.routeReady ||
        state.sessionTransitioning ||
        ref.read(agentChatNotifierProvider.notifier).activeTarget !=
            newImageTarget) {
      return;
    }
    setState(() => _sending = true);
    _controller.inputFocus.unfocus();
    try {
      await _commands.send();
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(agentChatNotifierProvider);
    final chat = ref.read(agentChatNotifierProvider.notifier);
    final active = chat.activeTarget == newImageTarget;
    final session = state.activeSessionId;
    _controller.attachOverlayContext(context);
    _draft.sync(state, active: active);
    final feedback = ref.watch(
      canvasAssistantRepliesProvider.select(
        (replies) => active ? replies[session] : null,
      ),
    );
    _coordinator.canvasStatus = (reply) => ref
        .read(canvasAssistantRepliesProvider.notifier)
        .setReply(session, reply);
    _coordinator.canvasChanged = (change) => ref
        .read(canvasAssistantRepliesProvider.notifier)
        .setChange(session, change);
    final theme = Theme.of(context);
    final l10n = context.l10n;
    final running = active && state.status == AgentChatRunStatus.running;
    final draftReady =
        active &&
        (state.composerText.trim().isNotEmpty ||
            _controller.pendingImages.isNotEmpty ||
            state.pendingResources.isNotEmpty);
    final canSend =
        draftReady &&
        state.routeReady &&
        !state.sessionTransitioning &&
        !running &&
        !_sending;

    return AgentResourceDropRegion(
      enabled: state.initialized,
      onDrop: (resource) async {
        if (await _activate() && mounted) {
          await _commands.addPendingResource(resource);
        }
      },
      onDropImages: (files) async {
        if (await _activate() && mounted) {
          await _commands.attachImageFiles(files);
        }
      },
      child: Material(
        color: controlSurfaceColor(theme.colorScheme),
        borderRadius: BorderRadius.circular(theme.appTheme.cardRadius),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            AgentChatImagePasteScope(
              onPasteImage: _commands.pasteClipboardImage,
              child: Focus(
                onKeyEvent: (_, event) {
                  if (event is! KeyDownEvent) return KeyEventResult.ignored;
                  if (event.logicalKey == LogicalKeyboardKey.escape &&
                      _controller.inputFocus.hasFocus) {
                    _controller.inputFocus.unfocus();
                    return KeyEventResult.handled;
                  }
                  return KeyEventResult.ignored;
                },
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    final compactEditor =
                        WindowSizeClass.fromWidth(
                          constraints.maxWidth,
                        ).isCompact &&
                        MediaQuery.textScalerOf(context).scale(14) >= 14 * 1.6;
                    return TextField(
                      key: const ValueKey('canvas-assistant-input'),
                      controller: _controller.inputController,
                      focusNode: _controller.inputFocus,
                      readOnly: !active || state.sessionTransitioning,
                      onTap: () async {
                        if (await _activate() && mounted) {
                          _controller.inputFocus.requestFocus();
                        }
                      },
                      onTapOutside: (_) => _controller.inputFocus.unfocus(),
                      contentInsertionConfiguration:
                          agentChatKeyboardImageInsertion(
                            _commands.attachImageFiles,
                          ),
                      minLines: compactEditor ? 1 : 2,
                      maxLines: compactEditor ? 2 : 4,
                      textInputAction: TextInputAction.newline,
                      decoration: InputDecoration(
                        hintText: l10n.canvasAssistant_hint,
                        hintMaxLines: 1,
                        filled: false,
                        border: InputBorder.none,
                        contentPadding: const EdgeInsets.fromLTRB(
                          12,
                          10,
                          12,
                          0,
                        ),
                      ),
                    );
                  },
                ),
              ),
            ),
            if (active &&
                (_controller.pendingImages.isNotEmpty ||
                    state.pendingResources.isNotEmpty))
              _attachments(state),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6),
              child: Row(
                children: [
                  LocalMenuAnchor(
                    menuChildren: [
                      MenuItemButton(
                        onPressed: _pickImages,
                        leadingIcon: const Icon(Icons.photo_library_outlined),
                        child: Text(l10n.agentChat_addAttachment),
                      ),
                      MenuItemButton(
                        onPressed: () => _pickImages(clipboard: true),
                        leadingIcon: const Icon(Icons.content_paste_rounded),
                        child: Text(l10n.common_paste),
                      ),
                    ],
                    builder: (_, menu, _) => CompactIconButton(
                      key: const ValueKey('canvas-assistant-attachments'),
                      icon: Icons.add_rounded,
                      tooltip: l10n.agentChat_addAttachment,
                      onPressed: () => menu.isOpen ? menu.close() : menu.open(),
                    ),
                  ),
                  const Spacer(),
                  CompactIconButton(
                    icon: Icons.open_in_full_rounded,
                    tooltip: l10n.canvasAssistant_openConversation,
                    onPressed: _open,
                  ),
                  CompactIconButton(
                    key: const ValueKey('canvas-assistant-send'),
                    icon: Icons.arrow_upward_rounded,
                    tooltip: l10n.agentChat_send,
                    isActive: canSend,
                    isLoading: _sending || running,
                    onPressed: canSend ? _send : null,
                  ),
                ],
              ),
            ),
            if (active) _feedback(state, feedback, running: running),
          ],
        ),
      ),
    );
  }

  Widget _attachments(AgentChatState state) {
    final images = _controller.pendingImages;
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.symmetric(horizontal: 8),
      child: Row(
        spacing: 4,
        children: [
          for (final (index, image) in images.indexed)
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                AgentChatPendingImageCard(
                  image: image,
                  compactLayout: true,
                  onRemove: () => _controller.removePendingImage(index),
                ),
                if (widget.prepareImageUse != null)
                  CompactIconButton(
                    icon: Icons.tune_rounded,
                    tooltip: context.l10n.canvasQuick_images,
                    onPressed: () => _pickImages(existing: image),
                  ),
              ],
            ),
          for (final (index, resource) in state.pendingResources.indexed)
            AgentChatPendingResourceCard(
              key: ValueKey(resource),
              reference: resource,
              loadPreview: () => _commands.resolveResourcePreview(resource),
              unavailable: state.unavailableResourceKeys.contains(
                AgentChatResourceReferenceCodec.encodeJson(resource),
              ),
              onRemove: () => _commands.removePendingResource(index),
              compactLayout: true,
            ),
        ],
      ),
    );
  }

  Widget _feedback(
    AgentChatState state,
    CanvasAssistantFeedback? feedback, {
    required bool running,
  }) {
    final l10n = context.l10n;
    final needsInput =
        state.approvalRequest != null || state.questionRequest != null;
    final answer = state.messages.lastOrNull;
    final change = feedback?.change;
    final reply = feedback?.reply;
    final message = needsInput
        ? l10n.agentChat_phaseAwaitingApproval
        : state.error.isNotEmpty
        ? state.error
        : change != null
        ? l10n.creation_updated
        : reply?.message ??
              (answer is AssistantMessage ? answer.text.trim() : '');
    if (message.isEmpty && !running) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 0, 6, 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            message.isEmpty ? l10n.creation_working : message,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: Theme.of(context).textTheme.bodySmall,
          ),
          if (change != null || needsInput)
            _feedbackActions(
              change,
              sessionId: state.activeSessionId,
              needsInput: needsInput,
              running: running,
            ),
        ],
      ),
    );
  }

  Widget _feedbackActions(
    CanvasCreationChange? change, {
    required String sessionId,
    required bool needsInput,
    required bool running,
  }) {
    final l10n = context.l10n;
    final open = ThemedButton(
      compact: true,
      style: ThemedButtonStyle.text,
      onPressed: _open,
      label: Text(
        needsInput
            ? l10n.common_confirm
            : l10n.canvasAssistant_openConversation,
      ),
    );
    if (change == null) return open;

    final changes = ThemedButton(
      compact: true,
      style: ThemedButtonStyle.text,
      onPressed: () => _showChanges(change),
      label: Text(l10n.canvasAssistant_showChanges),
    );
    final undo = ThemedButton(
      compact: true,
      style: ThemedButtonStyle.text,
      isLoading: _undoing,
      onPressed: running ? null : () => _undo(sessionId, change),
      label: Text(l10n.canvasAssistant_undo),
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        final minimumRowWidth =
            300 * (MediaQuery.textScalerOf(context).scale(14) / 14);
        if (constraints.maxWidth < minimumRowWidth) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [changes, undo, open],
          );
        }
        return Row(
          spacing: 4,
          children: [
            Expanded(flex: 4, child: changes),
            Expanded(flex: 3, child: undo),
            Expanded(flex: 5, child: open),
          ],
        );
      },
    );
  }

  Future<void> _undo(String session, CanvasCreationChange change) async {
    if (_undoing) return;
    setState(() => _undoing = true);
    final replies = ref.read(canvasAssistantRepliesProvider.notifier);
    try {
      if (await change.undo()) {
        replies.finishUndo(session, change);
      } else if (mounted) {
        AppToast.warning(context, context.l10n.canvasAssistant_undoConflict);
      }
    } finally {
      if (mounted) setState(() => _undoing = false);
    }
  }

  Future<void> _showChanges(CanvasCreationChange change) =>
      AdaptivePresenter.showPanel<void>(
        context: context,
        title: context.l10n.canvasAssistant_showChanges,
        builder: (context, scrollController) => ListView(
          controller: scrollController,
          padding: const EdgeInsets.all(16),
          children: [
            _CanvasChangeSnapshot(
              title: context.l10n.editor_original,
              snapshot: change.before,
            ),
            const SizedBox(height: 16),
            _CanvasChangeSnapshot(
              title: context.l10n.creation_updated,
              snapshot: change.after,
            ),
          ],
        ),
      );
}

class _CanvasChangeSnapshot extends StatelessWidget {
  const _CanvasChangeSnapshot({required this.title, required this.snapshot});

  final String title;
  final CanvasCreationSnapshot snapshot;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final fields = snapshot.prompt.effectiveFields;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 4,
      children: [
        Text(title, style: Theme.of(context).textTheme.titleMedium),
        GenerationSummary(
          data: GenerationSummaryData(
            model: snapshot.modelId,
            operation: snapshot.operation,
            parameters: snapshot.parameters?.values ?? const {},
            locks: snapshot.parameters?.locks,
            conditions: LocalConditions(
              references: snapshot.conditions.references,
              upscaler: snapshot.conditions.upscaler,
              upscaleInputs: snapshot.conditions.upscaleInputs,
            ),
          ),
        ),
        if (fields.isNotEmpty)
          SelectableText('${l10n.prompt_positivePrompt} · ${fields.first}'),
        if (fields.length > 1)
          SelectableText('${l10n.prompt_negativePrompt} · ${fields[1]}'),
        for (final lora in snapshot.loras)
          Text(
            [
              lora.id,
              '${l10n.composition_modelStrength} ${lora.modelStrength}',
              if (lora.clipStrength case final strength?)
                '${l10n.composition_clipStrength} $strength',
              if (!lora.enabled) l10n.common_disabled,
            ].join(' · '),
          ),
      ],
    );
  }
}
