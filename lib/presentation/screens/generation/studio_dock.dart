import 'dart:ui';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../core/utils/localization_extension.dart';
import '../../adaptive/adaptive_presenter.dart';
import '../../agent_chat/providers/agent_chat_notifier.dart';
import '../../agent_chat/widgets/agent_chat_entry_button.dart';
import '../../agent_chat/widgets/agent_chat_panel.dart';
import '../../providers/character_prompt_provider.dart';
import '../../providers/generation/preview_selection_provider.dart';
import '../../providers/generation/studio_draft.dart';
import '../../providers/generation/local_generation_controller.dart';
import '../../providers/generation/local_workflow_draft.dart';
import '../../providers/generation/image_workflow_controller.dart';
import '../../providers/image_generation_provider.dart';
import '../../providers/local_gallery_provider.dart';
import '../../services/image_workflow_launcher.dart';
import '../../widgets/character/mobile_character_manager_sheet.dart';
import '../../widgets/common/app_toast.dart';
import 'mobile_generation_controller.dart';
import 'services/generated_image_file_link.dart';
import 'services/generation_save_service.dart';
import 'studio_editor.dart';
import 'studio_inpaint.dart';
import '../../../core/cache/local_file_image.dart';
import 'studio_button.dart';
import 'mobile_generation_view_data.dart';
import '../../widgets/common/anlas_cost_badge.dart';

class StudioDock extends ConsumerStatefulWidget {
  const StudioDock({super.key, required this.controller, required this.data});
  final MobileGenerationViewData data;
  final MobileGenerationController controller;
  @override
  ConsumerState<StudioDock> createState() => _StudioDockState();
}

class _StudioDockState extends ConsumerState<StudioDock> {
  final input = TextEditingController();
  bool saving = false;
  MobileGenerationController get controller => widget.controller;

  @override
  void dispose() {
    input.dispose();
    super.dispose();
  }

  Future<void> favorite(GeneratedImage image) async {
    final gallery = ref.read(localGalleryNotifierProvider.notifier);
    setState(() => saving = true);
    try {
      final linked = await GeneratedImageFileLink.ensureSaved(
        ref,
        image,
        context.l10n,
      );
      final added = await gallery.toggleFavorite(linked.path);
      if (mounted) {
        AppToast.success(
          context,
          added ? context.l10n.toast_favorited : context.l10n.toast_unfavorited,
        );
        GenerationSaveService.showSystemGalleryFailure(context, linked);
      }
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  Future<void> characters() async {
    ref.read(selectedCharacterIdProvider.notifier).clear();
    await AdaptivePresenter.showForm<void>(
      context: context,
      title: context.l10n.prompt_characterPrompts,
      dialogWidth: 560,
      builder: (_, scroll) =>
          MobileCharacterManagerSheet(scrollController: scroll),
    );
    if (!mounted) return;
    ref.read(selectedCharacterIdProvider.notifier).clear();
    final pc = ref.read(localGenerationProvider);
    if (pc.usesComputer &&
        !pc.includeCharacters &&
        ref
            .read(characterPromptNotifierProvider)
            .characters
            .any((c) => c.enabled)) {
      final l = context.l10n;
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(l.studio_includeCharacters),
          content: Text(l.studio_pcScope),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: Text(l.common_cancel),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(l.common_confirm),
            ),
          ],
        ),
      );
      if (confirmed == true && mounted) pc.useCharacters(true);
    }
  }

  Future<void> review(GeneratedImage? image, String instruction) async {
    final chat = ref.read(agentChatNotifierProvider.notifier);
    final p = ref.read(generationParamsNotifierProvider);
    final pc = ref.read(localGenerationProvider);
    final workflow = ref.read(imageWorkflowControllerProvider);
    final model = pc.usesComputer ? pc.selection : p.model;
    final work = image == null ? null : await StudioWork.load(ref, image);
    final record = work?.metadata;
    final doc = work?.draft;
    if (!mounted) return;
    final message = [
      if (image != null)
        'imageId: ${image.id} · ${image.width}×${image.height}',
      if (image?.computerReceipt case final receipt?)
        'workflow: ${receipt.workflow} · seed: ${receipt.seed}',
      if (record != null) ...[
        'recorded model: ${record.effectiveModel ?? context.l10n.studio_unknown} · seed: ${record.seed ?? context.l10n.studio_unknown}',
        'recorded (+): ${record.prompt}',
        'recorded (-): ${record.negativePrompt}',
      ],
      if (doc != null) ...[
        if (StudioDraft.partial(image!)) context.l10n.studio_partial,
        if (work!.localEdit)
          'local instruction: ${work.instruction.fields.first}',
        if (work.parent case final parent?)
          'parent (+): ${parent.positive}\nparent (-): ${parent.negative}',
        for (final e in doc.fields.asMap().entries)
          'draft scope ${e.key ~/ 2} ${e.key.isEven ? "+" : "-"}: ${e.value}',
        for (final w in doc.words)
          if (doc.locked(w) || work.fixed(w))
            'locked scope ${w.field ~/ 2} ${w.field.isEven ? "+" : "-"}: ${w.span.raw}',
      ] else ...[
        'draft model: $model · ${workflow.mode.name}',
        'draft (+): ${p.prompt}',
        'draft (-): ${p.negativePrompt}',
      ],
      instruction,
    ].join('\n');
    await chat.ensureInitialized();
    if (!mounted) return;
    final prior = ref.read(agentChatNotifierProvider).composerText;
    if (prior.isNotEmpty) {
      AppToast.warning(context, context.l10n.studio_composer);
      return;
    }
    chat.setComposerText(message);
    input.clear();
    controller.openAgentChat();
  }

  Future<void> edit(GeneratedImage image, {bool check = false}) async {
    final work = await StudioWork.load(ref, image);
    if (!mounted) return;
    await Navigator.of(context, rootNavigator: true).push(
      MaterialPageRoute<void>(
        builder: (_) => StudioEditor(
          work: work,
          checking: check,
          openChat: () => Navigator.of(context, rootNavigator: true).push(
            MaterialPageRoute<void>(
              builder: (ctx) => Scaffold(
                body: SafeArea(
                  child: AgentChatPanel(
                    fullScreen: true,
                    onClose: () => Navigator.pop(ctx),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Future<void> local(GeneratedImage image) async {
    final message = await editStudioImage(context, ref, image);
    if (mounted && message != null) await review(image, message);
  }

  Future<void> reference(GeneratedImage? image) async {
    final pc = ref.read(localGenerationProvider);
    final source = ref.read(generationParamsNotifierProvider).sourceImage;
    final unsupported =
        pc.usesComputer &&
        pc.canvasDraft('img2img')?.model.canvas?.operation != 'img2img';
    if (source == null && !unsupported) {
      if (image == null) {
        controller.openParameterDrawer();
      } else {
        ImageWorkflowLauncher.openImageToImage(ref, image.bytes);
      }
      return;
    }

    final l = context.l10n;
    final alternatives = {
      for (final m in pc.models)
        if (m.canvas?.operation == 'img2img') m.canvas!.name,
    };
    final remove = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(l.studio_ref),
        content: unsupported
            ? Text(
                [
                  pc.connected
                      ? l.localImageUnsupportedOperation
                      : l.localImage_offline,
                  if (alternatives.isNotEmpty)
                    '${l.img2img_title} · ${alternatives.join('、')}',
                ].join('\n'),
              )
            : null,
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(l.common_cancel),
          ),
          if (source != null)
            TextButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(l.img2img_removeImage),
            ),
          FilledButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(l.generation_paramsSettings),
          ),
        ],
      ),
    );
    if (!mounted || remove == null) return;
    if (remove) {
      ref.read(imageWorkflowControllerProvider.notifier).clearSourceImage();
    } else {
      controller.openParameterDrawer();
    }
  }

  Widget ratio(LocalWorkflowDraft? draft) {
    final l = context.l10n;
    final pc = ref.watch(localGenerationProvider);
    final p = ref.watch(generationParamsNotifierProvider);
    final workflow = ref.watch(imageWorkflowControllerProvider);
    LocalWorkflowField? dimension(String id) => draft?.editableFields
        .where((f) => f.id == id && f.type == 'integer' && f.count == 1)
        .firstOrNull;
    int? pixels(LocalWorkflowField? field) =>
        int.tryParse((field?.valueAt(0) ?? field?.defaultAt(0)).toString());
    final w = dimension('width');
    final h = dimension('height');
    final adjustable = pc.usesComputer
        ? w != null && h != null && !draft!.strictMask
        : !workflow.isUpscale &&
              !workflow.isEnhance &&
              !workflow.focusedInpaintEnabled;
    // 电脑接收原始字节，不能用 NovelAI 导入时适配到网格的请求尺寸。
    final original =
        p.sourceImage != null &&
        !adjustable &&
        (pc.usesComputer ||
            workflow.isUpscale ||
            workflow.focusedInpaintEnabled);
    final (width, height) = original
        ? (workflow.sourceImageWidth, workflow.sourceImageHeight)
        : pc.usesComputer
        ? (pixels(w), pixels(h))
        : (p.width, p.height);
    final divisor = width != null && height != null && width > 0 && height > 0
        ? width.gcd(height)
        : null;
    final value = divisor == null
        ? '—'
        : '${width! ~/ divisor}:${height! ~/ divisor}';
    final label = Padding(
      padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 4),
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Text(
          '${original ? l.editor_original : l.studio_next} $value${adjustable ? ' ▾' : ''}',
        ),
      ),
    );
    if (!adjustable) {
      if (original && pc.usesComputer && draft == null) {
        return TextButton.icon(
          style: TextButton.styleFrom(padding: EdgeInsets.zero),
          onPressed: () => reference(null),
          icon: const Icon(Icons.warning_amber, size: 16),
          label: label,
        );
      }
      return label;
    }
    return PopupMenuButton<(int, int)>(
      onSelected: (size) {
        if (pc.usesComputer) {
          setState(() {
            w!.setValue(0, size.$1);
            h!.setValue(0, size.$2);
          });
        } else {
          ref
              .read(generationParamsNotifierProvider.notifier)
              .updateSize(size.$1, size.$2, persist: false);
        }
      },
      itemBuilder: (_) => [
        for (final size in const [(832, 1216), (1024, 1024), (1216, 832)])
          PopupMenuItem(value: size, child: Text('${size.$1} × ${size.$2}')),
      ],
      child: label,
    );
  }

  Widget shortcut(
    String label,
    IconData icon,
    VoidCallback? tap, {
    Key? key,
    Widget? avatar,
  }) {
    return Expanded(
      child: Tooltip(
        message: label,
        child: InkWell(
          key: key,
          onTap: tap,
          borderRadius: BorderRadius.circular(14),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 7, horizontal: 2),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                avatar ?? Icon(icon, size: 21),
                FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    label,
                    maxLines: 1,
                    style: const TextStyle(fontSize: 12),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final state = ref.watch(
      imageGenerationNotifierProvider.select((s) => s.panelImages),
    );
    final selected = ref.watch(generationPreviewSelectionProvider);
    final image =
        state.findImageById(selected) ?? state.displayImages.singleOrNull;
    final p = ref.watch(generationParamsNotifierProvider);
    final pc = ref.watch(localGenerationProvider);
    final workflow = ref.watch(imageWorkflowControllerProvider);
    final draft = pc.usesComputer
        ? pc.canvasDraft(pc.canvasOperation(workflow, p))
        : null;
    final ime =
        widget.data.keyboardVisible || View.of(context).viewInsets.bottom > 0;

    final short =
        ime ||
        MediaQuery.sizeOf(context).height < 420 ||
        MediaQuery.textScalerOf(context).scale(1) > 2;
    final character = ref
        .watch(characterPromptNotifierProvider)
        .characters
        .where((c) => c.enabled)
        .firstOrNull;
    final source = p.sourceImage;
    return ClipRRect(
      borderRadius: BorderRadius.circular(21),
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 14, sigmaY: 14),
        child: Material(
          color: const Color(0xe126272c),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (!short) ...[
                Row(
                  children: [
                    if (image != null && image.canUseAsGenerationInput) ...[
                      shortcut(
                        l.studio_favorite,
                        Icons.favorite_border,
                        saving ? null : () => favorite(image),
                      ),
                      shortcut(
                        l.common_save,
                        Icons.save_alt,
                        () => GenerationSaveService.saveImages(context, ref, [
                          image,
                        ]),
                      ),
                      shortcut(
                        l.studio_mask,
                        Icons.gesture,
                        () => local(image),
                      ),
                    ],
                    if (image != null) ...[
                      shortcut(
                        l.common_edit,
                        Icons.edit_outlined,
                        () => edit(image),
                      ),
                      shortcut(
                        l.studio_check,
                        Icons.auto_awesome_outlined,
                        () => edit(image, check: true),
                      ),
                    ],
                    shortcut(
                      l.studio_global,
                      Icons.notes,
                      controller.openPromptEditor,
                      key: const ValueKey(
                        'generation-collapsed-prompt-launcher',
                      ),
                    ),
                  ],
                ),
                Material(
                  color: const Color(0xff33343a),
                  borderRadius: BorderRadius.circular(16),
                  child: Row(
                    children: [
                      Expanded(
                        child: TextButton.icon(
                          style: TextButton.styleFrom(
                            padding: const EdgeInsets.symmetric(horizontal: 4),
                          ),
                          onPressed: characters,
                          icon: character?.thumbnailPath == null
                              ? const Icon(Icons.person_outline)
                              : CircleAvatar(
                                  radius: 13,
                                  backgroundImage: LocalFileImage.withCacheSize(
                                    character!.thumbnailPath!,
                                    cacheWidth: 80,
                                  ),
                                ),
                          label: Text(
                            pc.usesComputer && !pc.includeCharacters
                                ? l.studio_character
                                : character?.name ?? l.studio_character,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ),
                      Expanded(
                        child: TextButton.icon(
                          style: TextButton.styleFrom(
                            padding: const EdgeInsets.symmetric(horizontal: 4),
                          ),
                          onPressed: () => reference(image),
                          icon: source == null
                              ? const Icon(Icons.add_photo_alternate_outlined)
                              : ClipRRect(
                                  borderRadius: BorderRadius.circular(6),
                                  child: Image.memory(
                                    source,
                                    width: 26,
                                    height: 26,
                                    cacheWidth: 76,
                                    fit: BoxFit.cover,
                                  ),
                                ),
                          label: FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Text(l.studio_ref, maxLines: 1),
                          ),
                        ),
                      ),
                      if (workflow.isInpaint &&
                          draft?.model.canvas?.operation == 'inpaint')
                        Flexible(
                          child: TextButton(
                            style: TextButton.styleFrom(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 4,
                              ),
                            ),
                            onPressed: () => setState(
                              () => draft.strictMask = !draft.strictMask,
                            ),
                            child: FittedBox(
                              fit: BoxFit.scaleDown,
                              child: Text(
                                draft!.strictMask
                                    ? l.studio_strict
                                    : l.studio_blend,
                              ),
                            ),
                          ),
                        ),
                      Expanded(child: ratio(draft)),
                    ],
                  ),
                ),
              ],
              Row(
                // 键盘开合会增减快捷行和行内按钮，两级都需要保持编辑器身份。
                key: const ValueKey('studio-composer'),
                children: [
                  AgentChatEntryButton(onPressed: controller.openAgentChat),
                  if (short)
                    IconButton(
                      key: const ValueKey(
                        'generation-collapsed-prompt-launcher',
                      ),
                      tooltip: l.promptToken_prompt,
                      onPressed: controller.openPromptEditor,
                      icon: const Icon(Icons.notes),
                    ),
                  Expanded(
                    key: const ValueKey('studio-instruction'),
                    child: ConstrainedBox(
                      constraints: BoxConstraints(maxHeight: short ? 48 : 108),
                      child: TextField(
                        controller: input,
                        minLines: 1,
                        maxLines: short ? 1 : 3,
                        decoration: InputDecoration(
                          border: InputBorder.none,
                          isDense: true,
                          hintMaxLines: 1,
                          hintText: l.studio_assistant,
                          hintStyle: const TextStyle(fontSize: 14),
                        ),
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: l.studio_confirm,
                    onPressed: () {
                      if (input.text.trim().isEmpty) {
                        controller.openAgentChat();
                      } else {
                        review(image, input.text.trim());
                      }
                    },
                    icon: const Icon(Icons.send_outlined),
                  ),
                  if (!ime &&
                      MediaQuery.orientationOf(context) ==
                          Orientation.portrait &&
                      !widget.data.isGenerating &&
                      !widget.data.batchStatus.isPreparing &&
                      !pc.busy &&
                      !pc.hasJob &&
                      pc.error == null &&
                      pc.phase != LocalPhase.offline)
                    Padding(
                      padding: const EdgeInsets.only(right: 5),
                      child: Tooltip(
                        key: const ValueKey('studio-generate'),
                        message: !pc.usesComputer && widget.data.requiresLogin
                            ? l.auth_login
                            : l.generation_generate,
                        child: StudioButton(
                          onPressed:
                              !pc.usesComputer &&
                                  widget.data.cooldownRemainingSeconds > 0
                              ? null
                              : () => controller.generate(context),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                !pc.usesComputer && widget.data.requiresLogin
                                    ? Icons.login
                                    : Icons.auto_fix_high_rounded,
                              ),
                              if ((MediaQuery.sizeOf(context).width >= 350 ||
                                      (pc.usesComputer &&
                                          MediaQuery.sizeOf(context).width >=
                                              310)) &&
                                  MediaQuery.textScalerOf(context).scale(1) <
                                      1.6)
                                Text(
                                  !pc.usesComputer && widget.data.requiresLogin
                                      ? l.auth_login
                                      : l.generation_generate,
                                  style: const TextStyle(fontSize: 13),
                                ),
                              if (!pc.usesComputer &&
                                  !widget.data.requiresLogin &&
                                  !widget.data.isUpscaleMode)
                                const AnlasCostBadge(isGenerating: false),
                            ],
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
    );
  }
}
