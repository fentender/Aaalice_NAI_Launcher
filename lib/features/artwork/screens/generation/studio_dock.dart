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
import '../../../../shared/widgets/common/image_card_action.dart';
import '../../../../shared/widgets/common/image_card_context_menu.dart';
import '../../../../shared/widgets/common/selectable_image_card.dart';
import '../../../model_catalog/model_selection.dart';
import '../../../model_catalog/screens/model_showroom.dart';
import 'reference_images.dart';
import '../../../generation/providers/generation/image_workflow_controller.dart';
import '../../../generation/providers/image_generation_provider.dart';
import 'creation_actions.dart';
import '../../../generation/services/image_workflow_launcher.dart';
import '../../../generation/screens/generation/mobile_generation_controller.dart';
import '../../../generation/screens/generation/services/generation_save_service.dart';
import 'creation_home.dart';
import 'studio_inpaint.dart';
import 'studio_button.dart';
import '../../../generation/screens/generation/mobile_generation_view_data.dart';
import '../../../generation/widgets/common/anlas_cost_badge.dart';

class StudioDock extends ConsumerStatefulWidget {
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
  ConsumerState<StudioDock> createState() => _StudioDockState();
}

class _StudioDockState extends ConsumerState<StudioDock> {
  MobileGenerationController get controller => widget.controller;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final pc = ref.watch(localGenerationProvider);
    final colors = Theme.of(context).colorScheme;
    final ime =
        widget.data.keyboardVisible || View.of(context).viewInsets.bottom > 0;
    final login = !pc.usesComputer && widget.data.requiresLogin;
    final idle = !widget.data.showTaskBar(pc);
    final offline = pc.phase == LocalPhase.offline || !pc.connected;
    final issue = offline ? l.localImage_offline : pc.error;
    final showIssue =
        idle &&
        pc.usesComputer &&
        issue != null &&
        (!offline ||
            ref.watch(
              imageGenerationNotifierProvider.select(
                (state) =>
                    state.hasImages || state.status == GenerationStatus.error,
              ),
            ));
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (!ime && showIssue)
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: Text(
              issue,
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
        Material(
          key: const ValueKey('studio-composer'),
          color: Theme.of(context).colorScheme.surfaceContainer,
          borderRadius: BorderRadius.circular(18),
          child: Padding(
            padding: const EdgeInsets.all(8),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                CanvasContext(
                  splitControls: true,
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
                      child: IconButton.outlined(
                        key: const ValueKey('canvas-shuffle'),
                        tooltip: l.studio_shuffle,
                        onPressed: idle ? widget.onShuffle : null,
                        style: IconButton.styleFrom(
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(14),
                          ),
                          side: BorderSide(color: colors.outlineVariant),
                        ),
                        icon: const Icon(Icons.casino_outlined),
                      ),
                    ),
                    const SizedBox(width: 8),
                    if (idle)
                      Expanded(
                        child: StudioButton(
                          leading: const CanvasParameters.count(),
                          onPressed:
                              !pc.usesComputer &&
                                  widget.data.cooldownRemainingSeconds > 0
                              ? null
                              : () => controller.generate(context),
                          child: Tooltip(
                            key: const ValueKey('studio-generate'),
                            message: login
                                ? l.auth_login
                                : l.generation_generate,
                            child: FittedBox(
                              fit: BoxFit.scaleDown,
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    login ? Icons.login : Icons.auto_awesome,
                                    size: 18,
                                  ),
                                  const SizedBox(width: 6),
                                  Text(
                                    login
                                        ? l.auth_login
                                        : l.generation_generate,
                                    style: const TextStyle(fontSize: 15),
                                  ),
                                  if (!pc.usesComputer &&
                                      !login &&
                                      !widget.data.isUpscaleMode)
                                    const AnlasCostBadge(isGenerating: false),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ],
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
        return ImageCardOverlayActionButton(config: action, extent: 48);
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
              icon: saved
                  ? Icons.check_circle_outline
                  : Icons.add_to_photos_outlined,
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
    this.splitControls = false,
    this.onEditPrompt,
  });
  final VoidCallback? onEditPrompt;
  final VoidCallback openParameters;
  final bool splitControls;
  @override
  ConsumerState<CanvasContext> createState() => _CanvasContextState();
}

class _CanvasContextState extends ConsumerState<CanvasContext> {
  Future<void> reference() async {
    final pc = ref.read(localGenerationProvider);
    final params = ref.read(generationParamsNotifierProvider);
    final workflow = ref.read(imageWorkflowControllerProvider);
    final model = pc.selection;
    int capacity() => workflow.mode == ImageWorkflowMode.base
        ? referenceLimit(
            pc,
            pc.usesComputer ? model : '',
            params,
            preferred: pc.usesComputer
                ? pc.canvasDraft('img2img')?.model.id
                : null,
          )
        : 0;
    final limit = capacity();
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
            capacity() == limit,
      );
      if (result != null && mounted) {
        ImageWorkflowLauncher.openImageToImage(ref, result.single);
      }
      return;
    }

    final l = context.l10n;
    final alternatives = {
      for (final m in pc.models)
        if (m.canvas?.operation == 'img2img') m.canvas!.name,
    };
    final settings = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(l.studio_ref),
        content: Text(
          [
            !pc.usesComputer || pc.connected
                ? l.localImageUnsupportedOperation
                : l.localImage_offline,
            if (alternatives.isNotEmpty)
              '${l.img2img_title} · ${alternatives.join('、')}',
          ].join('\n'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(l.common_cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(l.generation_paramsSettings),
          ),
        ],
      ),
    );
    if (mounted && settings == true) widget.openParameters();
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
        if (source != null)
          ReferenceStrip(
            images: [source],
            sourceSize: DecodedImageSize.readDeclaredSize(source),
            onReplace: (_) => reference(),
            onRemove: (_) => ref
                .read(imageWorkflowControllerProvider.notifier)
                .clearSourceImage(),
          ),
        CanvasParameters(
          splitControls: widget.splitControls,
          onEditPrompt: widget.onEditPrompt,
          reference: ReferenceButton(
            count: source == null ? 0 : 1,
            onPressed: reference,
          ),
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
