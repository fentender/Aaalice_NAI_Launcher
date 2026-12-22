import '../../../agent/agent_chat/widgets/agent_chat_entry_button.dart';
import '../../../../shared/themes/core/input_surface_style.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../../shared/utils/localization_extension.dart';
import '../../../../core/utils/decoded_image_size.dart';
import '../../../../shared/widgets/common/card_action_buttons.dart';
import '../../../generation/providers/generation/generation_view_state_provider.dart';
import '../../../generation/providers/generation/local_generation_controller.dart';
import '../../../generation/screens/generation/widgets/creation_controls.dart';
import '../../../generation/screens/generation/widgets/creation_action_row.dart';
import '../../../generation/screens/generation/widgets/computer_progress.dart';
import '../../../generation/screens/generation/widgets/local_generation_panel.dart';
import '../../../../shared/widgets/common/image_card_action.dart';
import '../../../../shared/widgets/common/image_card_context_menu.dart';
import '../../../../shared/widgets/common/selectable_image_card.dart';
import '../../../model_catalog/model_selection.dart';
import '../../../prompt/schemes/prompt_scheme_sheet.dart';
import '../../../model_catalog/screens/model_showroom.dart';
import 'reference_images.dart';
import '../../../generation/providers/generation/image_workflow_controller.dart';
import '../../../generation/data/models/image/image_params.dart';
import '../../../generation/providers/image_generation_provider.dart';
import 'creation_actions.dart';
import '../../../generation/services/image_workflow_launcher.dart';
import '../../../generation/screens/generation/mobile_generation_controller.dart';
import '../../../generation/screens/generation/services/generation_save_service.dart';
import 'creation_home.dart';
import 'studio_canvas_task_status.dart';
import 'studio_inpaint.dart';
import '../../../generation/screens/generation/mobile_generation_view_data.dart';
import '../../../generation/widgets/common/anlas_cost_badge.dart';

class StudioDock extends ConsumerWidget {
  const StudioDock({
    super.key,
    required this.controller,
    required this.onShuffle,
    required this.data,
  });
  final VoidCallback onShuffle;
  final MobileGenerationViewData data;
  final MobileGenerationController controller;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = context.l10n;
    final pc = ref.watch(localGenerationProvider);
    final colors = Theme.of(context).colorScheme;
    final executing = data.isExecuting(pc);
    final controlsLocked = executing || pc.hasJob;
    return Material(
      key: const ValueKey('studio-composer'),
      color: Theme.of(context).colorScheme.surfaceContainer,
      borderRadius: BorderRadius.circular(18),
      child: Padding(
        padding: const EdgeInsets.all(8),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            CanvasContext(
              openParameters: controller.openParameterDrawer,
              onEditPrompt: controller.openPromptEditor,
            ),
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Material(
                color: inputSurfaceFillColor(colors),
                borderRadius: BorderRadius.circular(14),
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  key: const ValueKey('canvas-instruction'),
                  onTap: controller.openCanvasAssistant,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(minHeight: 48),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      child: Row(
                        children: [
                          const AgentChatEntryButton.indicator(),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              l.creation_chatHint,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 14,
                                color: colors.onSurfaceVariant,
                              ),
                            ),
                          ),
                          const SizedBox(width: 6),
                          Icon(
                            Icons.north_east,
                            size: 18,
                            color: colors.onSurfaceVariant,
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
            Row(
              children: [
                SizedBox.square(
                  dimension: 48,
                  child: IconButton.filledTonal(
                    key: const ValueKey('canvas-shuffle'),
                    tooltip: l.studio_shuffle,
                    onPressed: controlsLocked ? null : onShuffle,
                    style: IconButton.styleFrom(
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14),
                      ),
                    ),
                    icon: const Icon(Icons.casino_outlined),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: CanvasParameters.action(
                    busy: controlsLocked,
                    action: _CanvasSubmit(controller: controller, data: data),
                  ),
                ),
              ],
            ),
            CanvasTaskStatus(
              busy: executing,
              computer: pc,
              waitingForConnection: pc.restoringConnection,
              busyMessage: data.batchStatus.isPreparing ? l.common_loading : null,
              idleMessage: data.cooldownRemainingSeconds > 0 && !pc.usesComputer
                  ? l.generation_cooldownRemaining(
                      data.cooldownRemainingSeconds,
                    )
                  : null,
            ),
            if (pc.trackingAgent) const AgentComputerProgress(),
          ],
        ),
      ),
    );
  }
}

class _CanvasSubmit extends ConsumerWidget {
  const _CanvasSubmit({required this.controller, required this.data});

  final MobileGenerationController controller;
  final MobileGenerationViewData data;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final pc = ref.watch(localGenerationProvider);
    if (pc.hasJob && !pc.busy) {
      return const LocalCanvasRecoveryActions(compact: true);
    }
    final workflow = ref.watch(imageWorkflowControllerProvider);
    final params = ref.watch(generationParamsNotifierProvider);
    final l = context.l10n;
    final canCancel =
        pc.canCancel ||
        data.isLauncherGenerating ||
        data.batchStatus.isPreparing;
    final active = data.isExecuting(pc);
    final login = !pc.usesComputer && data.requiresLogin;
    final hasWorkflow =
        pc.connected &&
        pc.canvasDraft(pc.canvasOperation(workflow, params)) != null;
    final canGenerate =
        !active &&
        !pc.hasJob &&
        !pc.restoringConnection &&
        (pc.usesComputer
            ? hasWorkflow
            : login || data.cooldownRemainingSeconds == 0);
    final batch = data.batchStatus;
    final showCost = !pc.usesComputer && !login && !data.isUpscaleMode;
    return CreationSubmitButton(
      key: const ValueKey('studio-generate'),
      onPressed: canCancel
          ? pc.canCancel
                ? pc.cancel
                : controller.cancelGeneration
          : canGenerate
          ? () => controller.generate(context)
          : null,
      icon: canCancel
          ? Icons.stop_circle_outlined
          : login
          ? Icons.login
          : Icons.auto_awesome,
      label: canCancel
          ? l.common_cancel
          : login
          ? l.auth_login
          : l.generation_generate,
      busy: active || pc.restoringConnection,
      reserveAccessory: showCost,
      accessory:
          canCancel &&
              batch.currentImage > 0 &&
              batch.totalImages > batch.currentImage
          ? IconButton(
              tooltip: l.generation_skipCurrentBatch,
              onPressed: controller.skipCurrentRequest,
              icon: const Icon(Icons.skip_next),
            )
          : !active && showCost
          ? const AnlasCostBadge(isGenerating: false)
          : null,
    );
  }
}

class CanvasImageActions extends ConsumerStatefulWidget {
  const CanvasImageActions({
    super.key,
    required this.image,
    required this.menu,
    required this.details,
    required this.overlay,
  });
  final bool overlay;
  final GeneratedImage image;
  final ImageCardMenuAnchor menu;
  final VoidCallback details;
  @override
  ConsumerState<CanvasImageActions> createState() => _CanvasImageActionsState();
}

class _CanvasImageActionsState extends ConsumerState<CanvasImageActions> {
  bool saving = false;
  Future<void> favorite(GeneratedImage image) async {
    setState(() => saving = true);
    try {
      await toggleCreationFavorite(ref, image);
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  Future<void> edit(GeneratedImage image, {bool check = false}) =>
      openCreation(context, ref, image, checking: check);

  Future<void> local(GeneratedImage image) async {
    await editStudioImage(context, ref, image);
  }

  void more(BuildContext anchor) {
    final l = context.l10n;
    final image = widget.image;
    final comparing = ref.read(generationComparisonEnabledProvider);
    final actions = [
      if (image.canSave)
        ImageCardAction(
          id: ImageCardActionId.saveAsScheme,
          icon: Icons.bookmark_border,
          label: l.scheme_save,
          invoke: () => saveResultAsScheme(
            context,
            image,
            batch: ref.read(imageGenerationNotifierProvider).batchFor(image),
          ),
        ),
      ImageCardAction(
        id: ImageCardActionId.viewDetail,
        icon: Icons.info_outline,
        label: l.detail_imageDetails,
        invoke: widget.details,
      ),
      if (image.canCompareWithSource)
        ImageCardAction(
          id: ImageCardActionId.compare,
          label: l.generation_imageComparison,
          icon: comparing ? Icons.check : Icons.compare,
          invoke: () => ref
              .read(generationComparisonEnabledProvider.notifier)
              .setEnabled(!comparing),
        ),
      if (image.canUseAsGenerationInput) ...[
        ImageCardAction(
          id: ImageCardActionId.favorite,
          icon: Icons.favorite_border,
          label: l.studio_favorite,
          enabled: !saving,
          invoke: () => favorite(image),
        ),
        if (studioInpaintDraft(ref.read(localGenerationProvider)) != null)
          ImageCardAction(
            id: ImageCardActionId.edit,
            icon: Icons.gesture,
            label: l.studio_local,
            invoke: () => local(image),
          ),
      ],
      ImageCardAction(
        id: ImageCardActionId.checkPrompt,
        icon: Icons.auto_awesome_outlined,
        label: l.studio_check,
        invoke: () => edit(image, check: true),
      ),
      for (final action in widget.menu.actionsFor(image.id))
        if (action.id != ImageCardActionId.save ||
            !image.canUseAsGenerationInput)
          action,
      if (displayTarget(ref.read(localGenerationProvider), image)
          case final model?)
        ImageCardAction(
          id: ImageCardActionId.setModelDisplay,
          icon: Icons.dashboard_customize_outlined,
          label: l.showroom_setDisplay,
          invoke: () async {
            if (!mounted || !identical(widget.image, image)) return;
            await editModelDisplay(context, model, image: image);
          },
        ),
    ];
    ImageCardContextMenu.show(
      context: context,
      position: (anchor.findRenderObject()! as RenderBox).localToGlobal(
        Offset.zero,
      ),
      actions: actions,
    );
  }

  @override
  Widget build(BuildContext context) {
    final image = widget.image;
    final l = context.l10n;
    final saved = image.filePath != null;
    Widget button(ImageCardAction action) {
      if (widget.overlay) {
        return ImageCardOverlayActionButton(
          config: action,
          extent: 48,
          iconSize: 24,
        );
      }
      return Expanded(
        child: TextButton(
          key: action.key,
          onPressed: action.invoke,
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(action.icon, size: 18),
                const SizedBox(width: 6),
                Text(action.label),
              ],
            ),
          ),
        ),
      );
    }

    return Flex(
      direction: widget.overlay ? Axis.vertical : Axis.horizontal,
      mainAxisSize: widget.overlay ? MainAxisSize.min : MainAxisSize.max,
      children: [
        if (image.canUseAsGenerationInput)
          button(
            ImageCardAction(
              key: const ValueKey('creation-image-save'),
              id: ImageCardActionId.save,
              icon: saved ? Icons.inventory_2 : Icons.inventory_2_outlined,
              iconColor: saved ? const Color(0xffffda97) : null,
              label: saved
                  ? l.onlineGallery_savedLocally
                  : l.creation_saveImage,
              invoke: () async {
                await GenerationSaveService.saveImages(context, ref, [image]);
              },
            ),
          ),
        button(
          ImageCardAction(
            key: const ValueKey('creation-image-edit'),
            id: ImageCardActionId.edit,
            icon: Icons.edit_outlined,
            label: l.common_edit,
            invoke: () => edit(image),
          ),
        ),
        Builder(
          builder: (anchor) => button(
            ImageCardAction(
              key: const ValueKey('creation-image-more'),
              id: ImageCardActionId.more,
              icon: Icons.more_horiz,
              label: l.nav_more,
              invoke: () => more(anchor),
            ),
          ),
        ),
      ],
    );
  }
}

class CanvasContext extends ConsumerStatefulWidget {
  const CanvasContext({
    super.key,
    required this.openParameters,
    this.onEditPrompt,
  });
  final VoidCallback? onEditPrompt;
  final VoidCallback openParameters;
  @override
  ConsumerState<CanvasContext> createState() => _CanvasContextState();
}

class _CanvasContextState extends ConsumerState<CanvasContext> {
  int referenceCapacity(
    LocalGenerationController pc,
    ImageWorkflowState workflow,
    ImageParams params,
  ) => workflow.mode == ImageWorkflowMode.base
      ? referenceLimit(
          pc,
          pc.usesComputer ? pc.selection : '',
          params,
          preferred: pc.usesComputer
              ? pc.canvasDraft('img2img')?.model.id
              : null,
        )
      : 0;

  Future<void> reference() async {
    final pc = ref.read(localGenerationProvider);
    final params = ref.read(generationParamsNotifierProvider);
    final workflow = ref.read(imageWorkflowControllerProvider);
    final model = pc.selection;
    final limit = referenceCapacity(pc, workflow, params);
    if (limit > 0) {
      final result = await pickReferences(
        ref,
        limit: limit,
        current: [if (params.sourceImage case final source?) source],
        stillCurrent: () =>
            mounted &&
            model == pc.selection &&
            ref.read(generationParamsNotifierProvider) == params &&
            ref.read(imageWorkflowControllerProvider) == workflow &&
            referenceCapacity(pc, workflow, params) == limit,
      );
      if (result != null && mounted) {
        ImageWorkflowLauncher.openImageToImage(ref, result.single);
      }
      return;
    }

    final l = context.l10n;
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(l.studio_ref),
        content: Text(
          pc.usesComputer && !pc.connected
              ? l.localImage_offline
              : l.localImageUnsupportedOperation,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(l.common_close),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final pc = ref.watch(localGenerationProvider);
    final workflow = ref.watch(imageWorkflowControllerProvider);
    final p = ref.watch(generationParamsNotifierProvider);
    final draft = pc.usesComputer
        ? pc.canvasDraft(pc.canvasOperation(workflow, p))
        : null;
    final source = workflow.mode == ImageWorkflowMode.base
        ? p.sourceImage
        : null;

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        CanvasParameters(
          openPrecision: widget.onEditPrompt == null
              ? null
              : widget.openParameters,
          onEditPrompt: widget.onEditPrompt,
          reference: ReferenceButton(
            count: source == null ? 0 : 1,
            onPressed: referenceCapacity(pc, workflow, p) > 0
                ? reference
                : null,
          ),
        ),
        if (source != null)
          ReferenceStrip(
            images: [source],
            sourceSize: DecodedImageSize.readDeclaredSize(source),
            onReplace: (_) => reference(),
            onRemove: (_) => ref
                .read(imageWorkflowControllerProvider.notifier)
                .clearSourceImage(),
          ),

        if (workflow.isInpaint && draft?.model.canvas?.operation == 'inpaint')
          TextButton(
            onPressed: () =>
                setState(() => draft.strictMask = !draft.strictMask),
            child: Text(draft!.strictMask ? l.studio_strict : l.studio_blend),
          ),
      ],
    );
  }
}
