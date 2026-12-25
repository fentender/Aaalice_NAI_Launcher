import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../../design_system/theme/core/input_surface_style.dart';
import '../../../../design_system/theme/core/layered_surface_style.dart';
import '../../../../shared/utils/localization_extension.dart';
import '../../../../design_system/feedback/app_toast.dart';
import '../../../agent/agent/agent_types.dart';
import '../../../agent/agent_chat/providers/agent_chat_notifier.dart';
import '../../../creation/agent_chat/services/creation_command.dart';
import '../../../agent/agent_chat/widgets/creation_status.dart';
import '../../../agent/agent_chat/widgets/workspace_assistant.dart';
import '../../../generation/screens/generation/widgets/computer_progress.dart';
import '../../../library/presentation/generation_save_service.dart';
import '../../../../infrastructure/gateway/local_image_api.dart';
import '../../../creation/domain/creation_parameters.dart';
import '../../../generation/providers/generation/local_generation_controller.dart';
import '../../../generation/providers/generation/local_workflow_draft.dart';
import '../../../generation/providers/image_generation_provider.dart';
import '../../../generation/screens/generation/widgets/creation_controls.dart';
import '../../../generation/screens/generation/widgets/parameter_menu.dart';
import '../../artwork_repository.dart';
import 'result_comparison.dart';
import 'artwork_viewport.dart';
import 'studio_button.dart';

Future<void> openImageOperation(
  WidgetRef ref,
  GeneratedImage image, {
  bool enhance = false,
}) async {
  final navigator = Navigator.of(ref.context, rootNavigator: true);
  final work = await ref.read(artworkRepositoryProvider).load(image);
  if (!ref.context.mounted) return;
  await navigator.push<void>(
    MaterialPageRoute(
      builder: (_) => _ImageOperation(work: work, enhance: enhance),
    ),
  );
}

class _ImageOperation extends ConsumerStatefulWidget {
  const _ImageOperation({required this.work, required this.enhance});
  final StudioWork work;
  final bool enhance;
  @override
  ConsumerState<_ImageOperation> createState() => _ImageOperationState();
}

class _ImageOperationState extends ConsumerState<_ImageOperation> {
  late bool enhance = widget.enhance;
  late final pc = ref.read(localGenerationProvider);
  late final prompts = TextEditingController(
    text: widget.work.draft.effectiveFields.first,
  );
  late LocalImageModel? model = pc.canvas.canvasDraft(operation)?.model;
  late CreationParameters? parameters = model == null
      ? null
      : LocalWorkflowDraft(model!).parameters;
  GenerationTask? task;
  bool running = false;
  String? failure;
  bool expanded = false;
  String? status;
  final input = TextEditingController();
  String get target => artworkTarget(source.id);

  GeneratedImage get source => widget.work.image;
  String get operation => enhance ? 'enhance' : 'upscale';
  List<LocalImageModel> get models => pc.canvas.canvasWorkflows(operation);

  @override
  void dispose() {
    input.dispose();
    prompts.dispose();
    super.dispose();
  }

  void select(LocalImageModel? value) {
    model = value;
    parameters = value == null ? null : LocalWorkflowDraft(value).parameters;
    failure = null;
  }

  Future<GenerationOutcome> executeComputer(
    bool agent,
    AbortSignal? signal,
  ) async {
    final selected = model;
    final values = parameters;
    if (!pc.connected ||
        selected == null ||
        values == null ||
        !models.contains(selected) ||
        agent && !selected.agentRunnable) {
      return GenerationRejected(context.l10n.studio_unavailable);
    }
    final prompt = prompts.text;
    final ComputerWorkflowTarget binding;
    final LocalWorkflowRequest request;
    try {
      binding = pc.captureWorkflow(selected);
      final draft = LocalWorkflowDraft(selected)..applyParameters(values);
      request = draft.snapshot({
        'image': source.bytes,
        'prompt': prompt,
        'negative_prompt': widget.work.draft.effectiveFields[1],
      }, agent: agent);
    } on FormatException catch (error) {
      return GenerationRejected(error.message);
    }
    return submitArtworkOperation(
      ProviderScope.containerOf(context, listen: false),
      widget.work,
      request,
      agent: agent,
      workflow: binding,
      stillCurrent: () =>
          mounted &&
          signal?.aborted != true &&
          model == selected &&
          parameters == values &&
          prompts.text == prompt,
      onTask: (value) {
        setState(() => task = value);
        if (signal?.aborted == true) unawaited(value.cancel());
      },
    );
  }

  Future<GenerationOutcome> execute({
    bool agent = false,
    AbortSignal? signal,
  }) async {
    if (running) return const GenerationBusy();
    void stop(String? reason) {
      if (task case final active?) unawaited(active.cancel());
    }

    throwIfAborted(signal);
    signal?.addListener(stop);
    setState(() {
      running = true;
      failure = null;
    });
    try {
      final outcome = await executeComputer(agent, signal);
      switch (outcome) {
        case GenerationRunCompleted(:final images):
          if (mounted && images.isNotEmpty) unawaited(showResult(images.first));
        case GenerationRunFailed(:final errorMessage):
          failure = errorMessage;
        case GenerationRejected(:final errorCode):
          failure = errorCode;
        default:
          break;
      }
      return outcome;
    } on FormatException catch (error) {
      failure = error.message;
      return GenerationRunFailed(failure!);
    } finally {
      signal?.removeListener(stop);
      if (mounted) {
        setState(() {
          running = false;
          task = null;
        });
      }
    }
  }

  Future<void> showResult(GeneratedImage result) async {
    await compareResult(context, source, result);
    if (mounted) Navigator.pop(context);
  }

  Future<void> ask() async {
    final goal = input.text.trim();
    final selection = (model, parameters, enhance, prompts.text);
    if (goal.isEmpty ||
        running ||
        !await activateChat(ref, target) ||
        !mounted) {
      return;
    }
    final chat = ref.read(agentChatNotifierProvider);
    final notifier = ref.read(agentChatNotifierProvider.notifier);
    final l = context.l10n;
    if (!chat.routeReady ||
        chat.status == AgentChatRunStatus.running ||
        notifier.hasComposerDraft) {
      AppToast.warning(
        context,
        chat.routeReady ? l.studio_composer : l.studio_localOnly,
      );
      return;
    }
    bool current() =>
        mounted &&
        !running &&
        selection == (model, parameters, enhance, prompts.text) &&
        notifier.activeTarget == target &&
        ref.read(agentChatNotifierProvider).activeSessionId ==
            chat.activeSessionId;
    if (!current() || goal != input.text.trim()) return;
    final command = CreationCommand(
      instruction: goal,
      fixedOperation: operation,
      current: current,
      describe: () => {
        'source': source.id,
        'model': model?.canvas?.model,
        'operation': operation,
        'parameters': parameters?.values,
      },
      parameters: () => parameters,
      apply: (_) async => false,
      editPrompt: (_, _) async => false,
      generate: (signal) => execute(agent: true, signal: signal),
    );
    setState(() => status = l.creation_working);
    final error = await dispatchCreation(ref, command);
    if (!mounted) return;
    if (error == null && input.text.trim() == goal) input.clear();
    if (error != null) setState(() => status = error);
  }

  Map<num, String> scaleChoices(CreationParameters p, num current) {
    final options = <num, String>{};
    final field = p.fields['scale']!;
    if (field case {
      'min': final num min,
      'max': final num max,
      'step': final num step,
    } when step > 0 && max >= min) {
      final ticks = ((max - min) / step).round();
      for (var i = 0; i <= ticks; i++) {
        final value = min + i * step;
        if (p.valid('scale', value)) options[value] = '$value×';
      }
    }
    options[current] = '$current×';
    return options;
  }

  Widget controls() {
    final l = context.l10n;
    final p = parameters;
    final scale = p?.fields['scale'];
    final current = p?.values['scale'];
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: [
          if (pc.canvas.canvasWorkflows('enhance').isNotEmpty &&
              pc.canvas.canvasWorkflows('upscale').isNotEmpty)
            ParameterChoice<bool>(
              value: enhance,
              options: {false: l.workspace_upscale, true: l.workspace_enhance},
              changed: (value) => setState(() {
                enhance = value;
                select(pc.canvas.canvasDraft(operation)?.model);
              }),
            ),
          if (model != null && models.contains(model))
            ParameterChoice<LocalImageModel>(
              value: model!,
              options: {for (final m in models) m: m.canvas!.name},
              changed: (m) => setState(() => select(m)),
            ),
          if (model?.fixedScale != null)
            Text('${model!.fixedScale}×')
          else if (scale != null && current is num)
            ParameterChoice<num>(
              value: current,
              options: scaleChoices(p!, current),
              changed: (v) =>
                  setState(() => parameters = p.change({'scale': v})),
            ),
          if (p != null)
            IconButton(
              tooltip: l.creation_precision,
              icon: const Icon(Icons.tune),
              onPressed: () async {
                final next = await editPrecision(
                  context,
                  p,
                  previousSeed:
                      source.computerReceipt?.seed ??
                      widget.work.metadata?.seed,
                );
                if (mounted && next != null) setState(() => parameters = next);
              },
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    ref.watch(localGenerationProvider);
    final available = pc.connected && models.contains(model);
    final scale = model?.fixedScale ?? parameters?.values['scale'] as num?;
    final size = scale == null
        ? null
        : ((source.width * scale).round(), (source.height * scale).round());
    return Scaffold(
      appBar: AppBar(
        centerTitle: true,
        title: Text(enhance ? l.workspace_enhance : l.workspace_upscale),
        actions: [
          const GeneralAssistant(),
          PopupMenuButton<void>(
            icon: const Icon(Icons.more_horiz),
            itemBuilder: (_) => [
              PopupMenuItem(
                onTap: () =>
                    GenerationSaveService.saveImages(context, ref, [source]),
                child: Text(l.creation_saveImage),
              ),
            ],
          ),
        ],
      ),
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, box) => Column(
            children: [
              Expanded(child: ArtworkViewport(source)),
              Container(
                color: sectionSurfaceColor(Theme.of(context).colorScheme),
                constraints: BoxConstraints(maxHeight: box.maxHeight * .65),
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(12),
                  child: Column(
                    children: [
                      Text(
                        '${source.width} × ${source.height}${size == null ? "" : " → ${size.$1} × ${size.$2}"}',
                      ),
                      AbsorbPointer(absorbing: running, child: controls()),
                      if (enhance && available)
                        TextField(
                          controller: prompts,
                          enabled: !running,
                          decoration: InputDecoration(
                            labelText: l.promptToken_prompt,
                            filled: true,
                            fillColor: inputSurfaceFillColor(
                              Theme.of(context).colorScheme,
                            ),
                          ),
                        ),
                      if (!available)
                        Text(
                          !pc.connected
                              ? l.localImage_offline
                              : l.localImageUnsupportedOperation,
                        ),
                      if (failure != null) Text(failure!),
                      if (running && pc.progress != null)
                        ComputerProgressBar(pc.progress!)
                      else if (running)
                        LinearProgressIndicator(
                          value: task?.progress?.progress,
                        ),
                      if (status != null)
                        CreationStatus(
                          message: status!,
                          target: target,
                          open: () => openCanvasChat(context),
                        ),
                      if (expanded)
                        CreationInput(
                          controller: input,
                          hint: l.agentChat_inputHint,
                          send: ask,
                        ),
                      Row(
                        children: [
                          Expanded(
                            child: Align(
                              alignment: Alignment.centerLeft,
                              child: CanvasAssistant(
                                target: target,
                                open: () =>
                                    setState(() => expanded = !expanded),
                              ),
                            ),
                          ),
                          if (running && task != null)
                            TextButton(
                              onPressed: task!.cancel,
                              child: Text(l.agentChat_stop),
                            )
                          else
                            Expanded(
                              child: StudioButton(
                                onPressed: !available || running
                                    ? null
                                    : execute,
                                child: Text(
                                  failure != null
                                      ? l.common_retry
                                      : enhance
                                      ? l.img2img_enhance
                                      : l.image_upscale,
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
          ),
        ),
      ),
    );
  }
}
