import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../artwork_repository.dart';
import '../../../../shared/utils/localization_extension.dart';
import '../../../creation/presentation/condition_feedback.dart';
import '../../../creation/application/image_workflow_controller.dart';
import '../../../../core/utils/decoded_image_size.dart';
import '../../../generation/providers/generation/local_generation_controller.dart';
import '../../../generation/providers/generation/local_workflow_draft.dart';
import '../../../generation/providers/image_generation_provider.dart';
import '../../../../app/composition/workflows/image_workflow_launcher.dart';
import '../../../../design_system/feedback/app_toast.dart';
import '../../../generation/widgets/image_editor/image_editor_screen.dart';
import '../../../generation/widgets/image_editor/workspace/inpaint_action_panel.dart';
import '../../../generation/screens/generation/widgets/computer_progress.dart';
import 'studio_button.dart';
import 'studio_editor.dart';
import '../../../prompt/domain/studio_draft.dart';
import '../../../agent/agent/llm_types.dart';
import '../../../agent/agent_chat/widgets/creation_status.dart';
import '../../../agent/agent_chat/widgets/workspace_assistant.dart';
import '../../../creation/agent_chat/services/creation_command.dart';
import '../../agent_chat/services/inpaint_suggestions_tool.dart';
import '../../../agent/agent_chat/providers/agent_chat_notifier.dart';
import '../../../creation/domain/creation_parameters.dart';
import '../../../creation/domain/lora_selection.dart';
import '../../../generation/screens/generation/widgets/creation_controls.dart';
import '../../../generation/screens/generation/widgets/parameter_menu.dart';
import '../../../generation/utils/inpaint_mask_utils.dart';
import '../../../prompt/utils/prompt_edit_document.dart';
import '../../../model_catalog/model_selection.dart';
import 'result_comparison.dart';

LocalWorkflowDraft? studioInpaintDraft(LocalGenerationController pc) {
  final draft = pc.canvas.canvasDraft('inpaint');
  return draft?.model.canvas?.operation == 'inpaint' ? draft : null;
}

/// 画布保存回生成参数，作品只带回当前版本的选区。
Future<({Uint8List mask, bool strict})?> editStudioImage(
  BuildContext context,
  WidgetRef ref,
  GeneratedImage image, {
  StudioWork? project,
  StudioDraft? prompt,
}) async {
  final pc = ref.read(localGenerationProvider);
  final canvas = studioInpaintDraft(pc);
  final pairing = pc.pairingTarget;
  final connection = pc.agentConnectionIdentity;
  final work = project ?? await ref.read(artworkRepositoryProvider).load(image);
  bool sameComputer() =>
      pc.pairingTarget == pairing &&
      identical(pc.agentConnectionIdentity, connection);
  if (!context.mounted || !sameComputer()) return null;
  final progress = project?.progress;
  final source = project?.progress?.reference ?? image.bytes;
  final model = project == null
      ? canvas?.model
      : matchWorkflow(pc.models, work.selected ?? '', 'inpaint');
  if (model == null && project == null) {
    await ImageWorkflowLauncher.openInpaint(context, ref, image.bytes);
    return null;
  }
  final params = ref.read(generationParamsNotifierProvider);
  final initial = project != null
      ? project.progress?.mask
      : identical(params.sourceImage, image.bytes)
      ? params.maskImage
      : null;
  final draft = model == null ? null : LocalWorkflowDraft(model);
  if (project == null && draft != null) {
    draft.applyParameters(canvas!.parameters);
  }
  final canvasConditions = pc.canvas.conditions;
  if (draft != null && model != null) {
    final conditions = project == null
        ? canvasConditions
        : ArtworkVersion(
            project,
            prompt ?? work.draft,
            model,
            pairing: pairing,
          ).conditions;
    draft.conditions = conditions.loras
        .map(LoraSelection.new)
        .withPublishedResources(model.composition)
        .forConditions(conditions)
        .frozen();
  }
  final result = await Navigator.of(context, rootNavigator: true)
      .push<ImageEditorResult>(
        MaterialPageRoute(
          builder: (routeContext) => _Retouch(
            work: work,
            source: source,
            initial: initial,
            strict: initial == null
                ? true
                : project?.progress?.strict ?? canvas?.strictMask ?? true,
            prompt: prompt ?? work.draft,
            draft: draft,
            current: () =>
                context.mounted &&
                sameComputer() &&
                (project == null
                    ? studioInpaintDraft(pc) == canvas &&
                          identical(pc.canvas.conditions, canvasConditions) &&
                          ref.read(generationParamsNotifierProvider) == params
                    : identical(project.progress, progress) &&
                          (model == null ||
                              matchWorkflow(
                                    pc.models,
                                    work.selected ?? '',
                                    'inpaint',
                                  ) ==
                                  model)),
          ),
        ),
      );
  if (!context.mounted || result == null) return null;
  final mask = result.maskImage!;
  if (project == null) {
    final workflow = ref.read(imageWorkflowControllerProvider.notifier);
    workflow.replaceSourceImage(image.bytes);
    ImageWorkflowLauncher.applyInpaintEditorResult(workflow, result, mask);
    canvas!.strictMask = draft!.strictMask;
    pc.canvas.applyParameters(canvas, draft.parameters);
  }
  return (mask: mask, strict: draft?.strictMask ?? true);
}

class _Retouch extends ConsumerStatefulWidget {
  const _Retouch({
    required this.work,
    required this.source,
    required this.initial,
    required this.prompt,
    required this.draft,
    required this.current,
    required this.strict,
  });
  final StudioWork work;
  final Uint8List source;
  final bool strict;
  final Uint8List? initial;
  final StudioDraft prompt;
  final LocalWorkflowDraft? draft;
  final bool Function() current;

  @override
  ConsumerState<_Retouch> createState() => _RetouchState();
}

class _RetouchState extends ConsumerState<_Retouch> {
  final input = TextEditingController();
  late StudioDraft prompt = widget.prompt;
  late CreationParameters? parameters = widget.draft?.parameters;
  late bool strict = widget.strict;
  bool render = false;
  bool asking = false;
  GenerationTask? task;
  String? reply;
  List<String> suggestions = const [];
  int selectionRevision = 0;
  bool Function()? canAdopt;
  VoidCallback? _releaseArtworkChat;

  void selectionChanged() {
    selectionRevision++;
    if (reply == null && suggestions.isEmpty) return;
    setState(() {
      reply = null;
      suggestions = const [];
      canAdopt = null;
    });
  }

  GeneratedImage get image => widget.work.image;

  @override
  void dispose() {
    _releaseArtworkChat?.call();
    input.dispose();
    super.dispose();
  }

  Future<bool> accept(ImageEditorResult result) async {
    final l = context.l10n;
    final mask = result.maskImage;
    final submit = render;
    render = false;
    final draft = widget.draft;
    final parameterSnapshot = parameters;
    final promptSnapshot = prompt;
    final strictSnapshot = strict;
    final editRevision = selectionRevision;
    final pc = ref.read(localGenerationProvider);
    ComputerWorkflowTarget? binding;
    if (submit && draft != null) {
      try {
        binding = pc.captureWorkflow(draft.model);
      } on FormatException catch (error) {
        AppToast.warning(context, error.message);
        return false;
      }
    }
    if (mask == null || !await InpaintMaskUtils.hasMaskedPixelsAsync(mask)) {
      if (mounted) AppToast.warning(context, l.studio_maskHint);
      return false;
    }
    if (!mounted) return false;
    final original = DecodedImageSize.readDeclaredSize(widget.source);
    if (!widget.current() ||
        result.hasOutpaintChanges ||
        result.focusOutpaint != null ||
        result.hasSourceImageChanges ||
        original != (result.outputWidth, result.outputHeight)) {
      AppToast.warning(context, l.studio_originalSize);
      return false;
    }
    bool stillCurrent() =>
        mounted &&
        widget.current() &&
        selectionRevision == editRevision &&
        identical(parameters, parameterSnapshot) &&
        identical(prompt, promptSnapshot) &&
        strict == strictSnapshot;
    if (!stillCurrent()) return false;
    if (draft != null) {
      draft.strictMask = strict;
      draft.applyParameters(parameters!);
    }
    if (!submit) return task == null;
    if (binding == null || pc.busy || pc.hasJob || task != null) {
      AppToast.warning(
        context,
        pc.connected ? l.studio_unavailable : l.localImage_offline,
      );
      return false;
    }
    if (pc.canvas.conditionConflict(draft!.model, draft.conditions)
        case final conflict?) {
      AppToast.warning(context, conditionFeedback(l, conflict));
      return false;
    }
    final LocalWorkflowRequest request;
    try {
      request = draft.snapshot({
        'image': widget.source,
        'mask': mask,
        'prompt': promptSnapshot.effectiveFields.first,
        'negative_prompt': promptSnapshot == widget.prompt
            ? PromptEditDocument.effectiveText(widget.work.record.fields[1])
            : promptSnapshot.effectiveFields[1],
      });
    } on FormatException catch (error) {
      AppToast.warning(context, error.message);
      return false;
    }
    final outcome = await submitArtworkOperation(
      ProviderScope.containerOf(context, listen: false),
      widget.work,
      request,
      workflow: binding,
      stillCurrent: stillCurrent,
      onTask: (value) => setState(() => task = value),
    );
    if (!mounted) return false;
    setState(() => task = null);
    if (outcome is GenerationRunCompleted && outcome.images.isNotEmpty) {
      await compareResult(context, image, outcome.images.first);
      if (mounted) Navigator.of(context).pop();
    } else if (outcome is GenerationRunFailed) {
      AppToast.warning(context, outcome.errorMessage);
    } else if (outcome is! GenerationRunCancelled) {
      AppToast.warning(context, l.studio_unavailable);
    }
    return false;
  }

  Future<void> chat() async {
    final target = artworkTarget(image.id);
    final chat = ref.read(agentChatNotifierProvider.notifier);
    if (!await activateChat(ref, target) || !mounted || !widget.current()) {
      return;
    }
    if (chat.activeTarget != target) return;
    _releaseArtworkChat?.call();
    _releaseArtworkChat = chat.bindArtworkChat(target, () {
      if (!mounted || !widget.current() || task != null) return null;
      return suggestionCommand('');
    });
    openCanvasChat(context);
  }

  Future<void> editPrompt() async {
    final result = await Navigator.of(context).push<StudioDraft>(
      MaterialPageRoute(
        builder: (_) => StudioEditor(
          work: widget.work,
          initial: prompt,
          openChat: chat,
          promptOnly: true,
        ),
      ),
    );
    if (mounted && result != null) setState(() => prompt = result);
  }

  Future<void> ask() async {
    final goal = input.text.trim();
    final revision = selectionRevision;
    final original = prompt;
    if (asking || goal.isEmpty || task != null) return;
    final l = context.l10n;
    setState(() => asking = true);
    try {
      final target = artworkTarget(image.id);
      final chat = ref.read(agentChatNotifierProvider.notifier);
      if (!await activateChat(ref, target)) return;
      if (!mounted ||
          chat.activeTarget != target ||
          selectionRevision != revision ||
          prompt != original ||
          !widget.current()) {
        return;
      }
      final state = ref.read(agentChatNotifierProvider);
      if (!state.routeReady ||
          state.status == AgentChatRunStatus.running ||
          chat.hasComposerDraft) {
        AppToast.warning(
          context,
          state.routeReady ? l.studio_composer : l.studio_localOnly,
        );
        return;
      }
      final command = suggestionCommand(goal);
      setState(() {
        suggestions = const [];
        reply = l.creation_working;
      });
      final failure = await dispatchCreation(ref, command);
      if (!command.current()) return;
      final last = ref
          .read(agentChatNotifierProvider)
          .messages
          .whereType<AssistantMessage>()
          .lastOrNull;
      setState(() {
        reply = failure ?? last?.text;
        if (failure == null && input.text.trim() == goal) input.clear();
      });
    } finally {
      if (mounted) setState(() => asking = false);
    }
  }

  CreationCommand suggestionCommand(String goal) {
    final original = prompt;
    final revision = selectionRevision;
    final session = ref.read(agentChatNotifierProvider).activeSessionId;
    bool current() =>
        mounted &&
        revision == selectionRevision &&
        original == prompt &&
        task == null &&
        widget.current() &&
        ref.read(agentChatNotifierProvider).activeSessionId == session;

    return CreationCommand(
      instruction: goal,
      scopedInstructions:
          'Suggest changes to the selected region only. Call suggest_local_prompts '
          'with short candidate positive prompts. Never submit.\n'
          'Image: ${image.id}, draft: ${jsonEncode(original.effectiveFields)}\n',
      current: current,
      onlyTools: [
        inpaintSuggestionsTool(
          label: context.l10n.studio_adopt,
          current: current,
          showSuggestions: (values) {
            setState(() {
              canAdopt = current;
              suggestions = values;
            });
          },
        ),
      ],
      describe: () => {'image': image.id},
      parameters: () => parameters,
      apply: (_) async => false,
      editPrompt: (_, _) async => false,
      generate: (_) async => const GenerationCancelledBeforeStart(),
    );
  }

  Widget options(CreationParameters p) {
    final l = context.l10n;
    void change(CreationParameters next) => setState(() => parameters = next);
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: [
          ParameterMenu(
            button: (toggle) => TextButton.icon(
              onPressed: toggle,
              iconAlignment: IconAlignment.end,
              icon: const Icon(Icons.expand_more, size: 16),
              label: Text(strict ? l.studio_strict : l.studio_blend),
            ),
            content: (close) => Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final mode in [true, false])
                  ListTile(
                    title: Text(mode ? l.studio_strict : l.studio_blend),
                    trailing: strict == mode ? const Icon(Icons.check) : null,
                    onTap: () {
                      close();
                      setState(() => strict = mode);
                    },
                  ),
              ],
            ),
          ),
          for (final id in ['strength', 'denoise'])
            if (p.values[id] is num)
              ParameterMenu(
                button: (toggle) => TextButton.icon(
                  onPressed: toggle,
                  iconAlignment: IconAlignment.end,
                  icon: const Icon(Icons.expand_more, size: 16),
                  label: Text('${l.vibe_strength} ${p.values[id]}'),
                ),
                content: (_) =>
                    CreationStrength(parameters: p, id: id, changed: change),
              ),
          TextButton(onPressed: editPrompt, child: Text(l.promptToken_prompt)),
          IconButton(
            tooltip: l.creation_precision,
            icon: const Icon(Icons.tune),
            onPressed: () async {
              final next = await editPrecision(
                context,
                p,
                previousSeed: image.computerReceipt?.seed,
              );
              if (mounted && next != null) change(next);
            },
          ),
        ],
      ),
    );
  }

  Widget actions(VoidCallback? export) {
    final l = context.l10n;
    return Padding(
      padding: const EdgeInsets.fromLTRB(10, 0, 10, 6),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (task != null) ...[
            if (ref.watch(localGenerationProvider).progress
                case final progress?)
              ComputerProgressBar(progress)
            else
              const LinearProgressIndicator(),
            TextButton(onPressed: task!.cancel, child: Text(l.agentChat_stop)),
          ] else ...[
            if (parameters case final p?) options(p),
            if (reply != null)
              Text(reply!, maxLines: 4, overflow: TextOverflow.ellipsis),
            if (suggestions.isNotEmpty)
              Wrap(
                children: [
                  for (final item in suggestions)
                    ActionChip(
                      label: Text(item),
                      onPressed: () {
                        if (canAdopt?.call() != true) return;
                        final next = prompt.replaceField(0, item);
                        if (next == null) {
                          AppToast.warning(context, l.studio_protected);
                        } else {
                          setState(() {
                            prompt = next;
                            suggestions = const [];
                          });
                        }
                      },
                    ),
                ],
              ),
            CreationInput(
              controller: input,
              hint: l.workspace_askMask,
              send: ask,
            ),
            Row(
              children: [
                Expanded(
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: CanvasAssistant(
                      target: artworkTarget(image.id),
                      open: chat,
                    ),
                  ),
                ),
                Expanded(
                  child: StudioButton(
                    onPressed: export == null || asking
                        ? null
                        : () {
                            render = parameters != null;
                            export();
                          },
                    child: Text(
                      parameters == null
                          ? l.workspace_saveMask
                          : l.editor_toolGroupInpaint,
                    ),
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) => InpaintActionPanel(
    actions: actions,
    assistant: const GeneralAssistant(),
    accept: accept,
    prepareSave: () => render = false,
    selectionChanged: selectionChanged,
    child: ImageEditorScreen(
      initialImage: widget.source,
      preserveSourceSize: true,
      existingMask: widget.initial,
      title: context.l10n.img2img_inpaint,
      mode: ImageEditorMode.inpaint,
    ),
  );
}
