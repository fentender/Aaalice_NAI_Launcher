import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../../shared/utils/localization_extension.dart';
import '../../../../design_system/feedback/app_toast.dart';
import '../../../library/widgets/image_card/card_action_buttons.dart';
import '../../../generation/providers/generation/generation_view_state_provider.dart';
import '../../../generation/presentation/generation_lora_sample_action.dart';
import '../../../generation/providers/generation/local_generation_controller.dart';
import '../../../generation/screens/generation/widgets/creation_controls.dart';
import '../../../generation/screens/generation/widgets/local_generation_panel.dart';
import '../../../library/widgets/image_card/image_card_action.dart';
import '../../../library/widgets/image_card/image_card_context_menu.dart';
import '../../../library/widgets/image_card/selectable_image_card.dart';
import '../../../generation/screens/generation/widgets/local_workflow_form.dart';
import '../../../prompt/schemes/prompt_scheme_sheet.dart';
import '../../../prompt/widgets/prompt/normal_random_panel.dart';
import '../../../model_catalog/screens/model_showroom.dart';
import '../../../creation/application/canvas_model_operations.dart';
import '../../../creation/presentation/condition_feedback.dart';
import '../../../creation/application/image_workflow_controller.dart';
import 'condition_editor.dart';
import 'lora_picker.dart';
import 'normal_canvas_images.dart';
import '../../../generation/providers/image_generation_provider.dart';
import '../../../generation/screens/generation/mobile_generation_controller.dart';
import '../../../library/presentation/generation_save_service.dart';
import '../../../library/services/generated_image_file_link.dart';
import '../../../library/providers/local_gallery_provider.dart';
import '../../../../infrastructure/platform/platform_capabilities.dart';
import 'creation_home.dart';
import 'studio_inpaint.dart';
import '../../../generation/screens/generation/mobile_generation_view_data.dart';
import '../../../queue/providers/replication_queue_provider.dart';

class StudioDock extends ConsumerWidget {
  const StudioDock({super.key, required this.controller, required this.data});
  final MobileGenerationViewData data;
  final MobileGenerationController controller;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final pc = ref.watch(localGenerationProvider);
    final controlsLocked = (pc.hasJob && !pc.busy) || pc.restoringConnection;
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
              showRandomTools: data.showRandomTools,
            ),
            const SizedBox(height: 8),
            CanvasParameters.action(
              busy: controlsLocked,
              action: _CanvasSubmit(controller: controller),
            ),
          ],
        ),
      ),
    );
  }
}

class _CanvasSubmit extends ConsumerWidget {
  const _CanvasSubmit({required this.controller});

  final MobileGenerationController controller;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final pc = ref.watch(localGenerationProvider);
    final workflow = ref.watch(imageWorkflowControllerProvider);
    final params = ref.watch(generationParamsNotifierProvider);
    final cancel = pc.canCancel && pc.queueTask == null ? pc.cancel : null;
    final hasWorkflow =
        pc.connected &&
        pc.canvas.canvasDraft(pc.canvas.canvasOperation(workflow, params)) !=
            null;
    final recoveryPending = pc.hasJob && !pc.busy;
    final canGenerate =
        !pc.restoringConnection && !recoveryPending && hasWorkflow;
    final hasTasks = ref.watch(
      replicationQueueNotifierProvider.select(
        (queue) => queue.confirmedUnfinishedTasks.isNotEmpty,
      ),
    );
    return ValueListenableBuilder(
      valueListenable: controller.submission,
      builder: (context, feedback, _) => _buildButton(
        context,
        feedback,
        hasTasks: hasTasks,
        canGenerate: canGenerate,
        cancel: cancel,
      ),
    );
  }

  Widget _buildButton(
    BuildContext context,
    CanvasSubmissionFeedback feedback, {
    required bool hasTasks,
    required bool canGenerate,
    required VoidCallback? cancel,
  }) {
    final holding = feedback != CanvasSubmissionFeedback.idle;
    final l = context.l10n;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final (icon, label) = switch (feedback) {
      CanvasSubmissionFeedback.submitting => (
        Icons.more_horiz,
        l.generation_canvasSubmitting,
      ),
      CanvasSubmissionFeedback.submitted => (
        Icons.check,
        l.generation_canvasSubmitted,
      ),
      CanvasSubmissionFeedback.idle when !canGenerate && cancel != null => (
        Icons.stop_circle_outlined,
        l.common_cancel,
      ),
      CanvasSubmissionFeedback.idle when hasTasks => (
        Icons.add,
        l.generation_canvasAppend,
      ),
      _ => (Icons.auto_awesome, l.generation_generate),
    };
    final button = FilledButton(
      onPressed: holding
          ? null
          : canGenerate
          ? () => controller.generate(context)
          : cancel,
      style: FilledButton.styleFrom(
        padding: const EdgeInsets.symmetric(horizontal: 8),
        animationDuration: Duration.zero,
        disabledBackgroundColor: switch (feedback) {
          CanvasSubmissionFeedback.submitting =>
            dark ? const Color(0xff514568) : const Color(0xffe1d8f3),
          CanvasSubmissionFeedback.submitted =>
            dark ? const Color(0xffacebd6) : const Color(0xffcaefdb),
          _ => null,
        },
        disabledForegroundColor: switch (feedback) {
          CanvasSubmissionFeedback.submitting =>
            dark ? const Color(0xffede5ff) : const Color(0xff32294c),
          CanvasSubmissionFeedback.submitted => const Color(0xff113b2e),
          _ => null,
        },
      ),
      child: Semantics(
        liveRegion: holding,
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          spacing: 6,
          children: [
            Icon(icon, size: 18),
            Flexible(
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  label,
                  maxLines: 1,
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
              ),
            ),
          ],
        ),
      ),
    );
    return SizedBox(
      key: const ValueKey('studio-generate'),
      width: double.infinity,
      child: cancel != null && (canGenerate || holding)
          ? Row(
              children: [
                Expanded(
                  child: SizedBox(height: double.infinity, child: button),
                ),
                IconButton(
                  tooltip: l.generation_cancelGeneration,
                  onPressed: cancel,
                  icon: const Icon(Icons.stop_circle_outlined),
                ),
              ],
            )
          : button,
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
      await GenerationSaveService.toggleFavorite(ref, image);
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  Future<void> edit(GeneratedImage image, {bool check = false}) =>
      openCreation(context, image, checking: check);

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
        if (PlatformCapabilities.current.supportsSystemGalleryExport &&
            widget.overlay)
          ImageCardAction(
            id: ImageCardActionId.save,
            icon: Icons.inventory_2_outlined,
            label: l.creation_saveToApp,
            invoke: () =>
                GenerationSaveService.saveImages(context, ref, [image]),
          )
        else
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
      if (generationLoraSampleAction(
            context,
            ref.read(localGenerationProvider),
            image,
            current: () => mounted && identical(widget.image, image),
          )
          case final sample?)
        sample,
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
  Widget build(BuildContext context) => CanvasImageButtons(
    image: widget.image,
    overlay: widget.overlay,
    onEdit: () => edit(widget.image),
    onMore: more,
  );
}

final _favoriteState = FutureProvider.autoDispose.family<bool, String>((
  ref,
  path,
) {
  ref.watch(
    localGalleryNotifierProvider.select((state) => state.currentImages),
  );
  return ref.read(localGalleryNotifierProvider.notifier).isFavorite(path);
});

class CanvasImageButtons extends ConsumerStatefulWidget {
  const CanvasImageButtons({
    super.key,
    required this.image,
    required this.overlay,
    required this.onEdit,
    required this.onMore,
  });

  final GeneratedImage image;
  final bool overlay;
  final VoidCallback onEdit;
  final ValueChanged<BuildContext> onMore;

  @override
  ConsumerState<CanvasImageButtons> createState() => _CanvasImageButtonsState();
}

class _CanvasImageButtonsState extends ConsumerState<CanvasImageButtons> {
  bool _saving = false;
  bool _exporting = false;

  Future<void> _toggle(GeneratedImage image) async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      await GenerationSaveService.toggleFavorite(ref, image);
      if (!mounted) return;
      final path = GeneratedImageFileLink.latest(ref, image).filePath;
      if (path != null) ref.invalidate(_favoriteState(path));
    } catch (error) {
      if (mounted) {
        AppToast.error(context, context.l10n.image_saveFailed('$error'));
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _export(GeneratedImage image) async {
    if (_exporting) return;
    setState(() => _exporting = true);
    try {
      await GenerationSaveService.exportToSystemGallery(ref, image);
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final image = widget.image;
    final overlay = widget.overlay;
    final mobile =
        overlay && PlatformCapabilities.current.supportsSystemGalleryExport;
    final path = mobile
        ? GeneratedImageFileLink.latest(ref, image).filePath
        : image.filePath;
    final saved = path != null;
    final favorite =
        mobile && saved && ref.watch(_favoriteState(path)).value == true;
    Widget button(ImageCardAction action) {
      if (overlay) {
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
      direction: overlay ? Axis.vertical : Axis.horizontal,
      mainAxisSize: overlay ? MainAxisSize.min : MainAxisSize.max,
      children: [
        if (mobile && image.canUseAsGenerationInput) ...[
          button(
            ImageCardAction(
              key: const ValueKey('creation-image-favorite'),
              id: ImageCardActionId.favorite,
              icon: favorite ? Icons.favorite : Icons.favorite_border,
              iconColor: favorite ? const Color(0xffffda97) : null,
              label: favorite ? l.common_unfavorite : l.studio_favorite,
              enabled: !_saving,
              invoke: () => _toggle(image),
            ),
          ),
          button(
            ImageCardAction(
              key: const ValueKey('creation-image-export'),
              id: ImageCardActionId.export,
              icon: Icons.save_alt_rounded,
              label: l.localGallery_saveToSystemGallery,
              enabled: !_exporting,
              invoke: () => _export(image),
            ),
          ),
        ] else if (image.canUseAsGenerationInput)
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
            invoke: widget.onEdit,
          ),
        ),
        Builder(
          builder: (anchor) => button(
            ImageCardAction(
              key: const ValueKey('creation-image-more'),
              id: ImageCardActionId.more,
              icon: Icons.more_horiz,
              label: l.nav_more,
              invoke: () => widget.onMore(anchor),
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
    this.showRandomTools = false,
  });
  final VoidCallback? onEditPrompt;
  final VoidCallback openParameters;
  final bool showRandomTools;
  @override
  ConsumerState<CanvasContext> createState() => _CanvasContextState();
}

class _CanvasContextState extends ConsumerState<CanvasContext> {
  bool _drawingRandom = false;

  Future<void> _drawRandom() async {
    if (_drawingRandom) return;
    setState(() => _drawingRandom = true);
    try {
      await drawNormalCanvasRandom(
        context,
        ref,
        current: () {
          if (!mounted) return false;
          final pc = ref.read(localGenerationProvider);
          return pc.canEditCanvas;
        },
      );
    } finally {
      if (mounted) setState(() => _drawingRandom = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final pc = ref.watch(localGenerationProvider);
    final workflow = ref.watch(imageWorkflowControllerProvider);
    final p = ref.watch(generationParamsNotifierProvider);
    final draft = pc.canvas.canvasDraft(pc.canvas.canvasOperation(workflow, p));
    final video = draft?.model.canvas?.operation == 'img2video';
    final source =
        workflow.mode == ImageWorkflowMode.base ||
            workflow.mode == ImageWorkflowMode.inpaint
        ? p.sourceImage
        : null;
    final conditions = pc.canvas.conditions;
    final composition = draft?.model.composition;
    final editing = !pc.restoringConnection && (!pc.hasJob || pc.busy);
    final showConditions =
        draft?.model.canvas?.operation != 'upscale' &&
        (composition != null || !conditions.isEmpty);
    final conflict = showConditions
        ? pc.canvas.conditionConflict(draft?.model, conditions)
        : null;
    final missingReceiptMedia =
        (pc.canvas.receiptOperation == 'inpaint' && p.maskImage == null) ||
        (pc.canvas.receiptOperation == 'img2img' && source == null);
    final imageCount =
        conditions.references.length +
        (p.sourceImage == null ? 0 : 1) +
        (p.maskImage == null ? 0 : 1);
    final activeLoras = pc.canvas.selectedLoras.where((item) => item.enabled);
    final images = CreationShortcut(
      key: const ValueKey('canvas-quick-images'),
      label: '${l.canvasQuick_images} · $imageCount',
      icon: const Icon(Icons.image_outlined, size: 20),
      onPressed: editing ? () => showNormalCanvasImages(context, ref) : null,
    );
    final loras = CreationShortcut(
      key: const ValueKey('canvas-quick-loras'),
      label: 'LoRA · ${activeLoras.length}',
      icon: const Icon(Icons.layers_outlined, size: 20),
      onPressed:
          editing &&
              (composition?.loras.isNotEmpty == true ||
                  pc.canvas.selectedLoras.isNotEmpty)
          ? () => openCanvasLoraPicker(
              context,
              pickSubject: (pickerContext) =>
                  pickCanvasSubjectReference(pickerContext, ref),
            )
          : null,
    );
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (widget.onEditPrompt case final editPrompt?)
          CanvasParameters.shortcuts(
            busy: !editing,
            shortcuts: [
              images,
              CreationShortcut(
                key: const ValueKey('generation-collapsed-prompt-launcher'),
                label: l.canvasQuick_tags,
                icon: const Icon(Icons.sell_outlined, size: 20),
                onPressed: editPrompt,
              ),
              loras,
              _randomShortcut(editing),
            ],
          )
        else ...[
          CanvasParameters(openPrecision: widget.openParameters),
          Row(
            children: [
              Expanded(child: images),
              Expanded(child: loras),
              Expanded(
                child: CreationShortcut(
                  key: const ValueKey('canvas-shuffle'),
                  label: l.canvasRandom_title,
                  icon: const Icon(Icons.casino_outlined, size: 20),
                  onPressed: editing && widget.showRandomTools
                      ? () => showNormalRandomPanel(context, ref)
                      : null,
                ),
              ),
              if (draft?.model.postUpscaleField != null)
                Expanded(
                  child: CreationShortcut(
                    label: l.composition_postUpscale,
                    icon: const Icon(Icons.zoom_in, size: 20),
                    onPressed: editing
                        ? () => openCanvasConditionOptions(context, ref)
                        : null,
                  ),
                ),
            ],
          ),
        ],
        if (video)
          TextButton.icon(
            onPressed: editing
                ? () => LocalWorkflowForm.openVideoSettings(context, draft!)
                : null,
            icon: const Icon(Icons.video_settings_outlined),
            label: Text(l.registry_videoSettings),
          ),
        if (video &&
            pc.results.values.any(
              (items) => items.any((item) => item is LocalVideoOutput),
            ))
          const LocalCanvasResults(),
        if (conflict != null)
          Text(
            conditionFeedback(l, conflict),
            style: TextStyle(color: Theme.of(context).colorScheme.error),
          ),
        if (missingReceiptMedia)
          TextButton(
            onPressed: editing ? pc.canvas.clearReceiptOperation : null,
            child: Text(l.composition_restoreMedia),
          ),
        if (workflow.isInpaint &&
            draft != null &&
            draft.model.canvas?.operation == 'inpaint')
          TextButton(
            onPressed: editing
                ? () => setState(() => draft.strictMask = !draft.strictMask)
                : null,
            child: Text(draft.strictMask ? l.studio_strict : l.studio_blend),
          ),
      ],
    );
  }

  Widget _randomShortcut(bool editing) {
    final l = context.l10n;
    final automatic =
        widget.showRandomTools && ref.watch(randomPromptModeProvider);
    return CreationShortcut(
      key: const ValueKey('canvas-shuffle'),
      label: automatic
          ? '${l.canvasRandom_title} · ${l.canvasRandom_auto} · ${l.common_enabled}'
          : l.canvasRandom_title,
      shortLabel: automatic ? l.settings_auto : null,
      icon: Icon(
        Icons.casino_outlined,
        size: 20,
        color: automatic ? Theme.of(context).colorScheme.primary : null,
      ),
      onPressed: editing && widget.showRandomTools && !_drawingRandom
          ? _drawRandom
          : null,
    );
  }
}

Future<void> openCanvasConditionOptions(
  BuildContext context,
  WidgetRef ref,
) async {
  final pc = ref.read(localGenerationProvider);
  final operations = ref.read(canvasModelOperationsProvider);
  final baseline = operations.beginEdit();
  final draft = baseline.original;
  final model = draft?.model;
  final current = pc.canvas.conditions;
  final changes = await prepareConditionEdits(
    context,
    model,
    pc.models,
    current,
    resources: pc.registry,
    parameters: draft?.parameters.withLocks(pc.canvas.canvasLocks),
  );
  if (!context.mounted || changes == null) return;
  final result = await operations.editConditions(
    baseline: baseline,
    conditions: changes.conditions,
    suggestions: changes.suggestions,
    replaceActiveLoras: true,
    current: () => context.mounted,
  );
  if (!context.mounted) return;
  switch (result.status) {
    case CreationEditStatus.applied:
      break;
    case CreationEditStatus.locked:
      AppToast.warning(context, context.l10n.studio_protected);
    case CreationEditStatus.rejected:
      AppToast.warning(context, result.localizedReason(context.l10n)!);
    case CreationEditStatus.stale:
      AppToast.warning(context, context.l10n.localImageUnsupportedOperation);
  }
}
