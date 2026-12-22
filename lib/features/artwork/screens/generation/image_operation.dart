import 'dart:async';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';
import '../../../../core/constants/api_constants.dart';
import '../../../../shared/themes/creation_theme.dart';
import '../../../../shared/themes/core/input_surface_style.dart';
import '../../../../shared/themes/core/layered_surface_style.dart';
import '../../../../shared/utils/localization_extension.dart';
import '../../../../shared/widgets/common/app_toast.dart';
import '../../../agent/agent_chat/services/generation_anlas_estimator.dart';
import '../../../agent/agent_chat/services/image_upscale_service.dart';
import '../../../agent/agent/agent_types.dart';
import '../../../agent/agent_chat/providers/agent_chat_notifier.dart';
import '../../../agent/agent_chat/services/creation_command.dart';
import '../../../agent/agent_chat/widgets/creation_status.dart';
import '../../../agent/agent_chat/widgets/workspace_assistant.dart';
import '../../../generation/screens/generation/widgets/computer_progress.dart';
import '../../../generation/screens/generation/services/generation_save_service.dart';
import '../../../generation/data/datasources/remote/local_image_api.dart';
import '../../../generation/data/models/image/image_params.dart';
import '../../../generation/providers/generation/creation_parameters.dart';
import '../../../generation/providers/generation/derivative_image_adopter.dart';
import '../../../generation/providers/generation/image_upscale_coordinator.dart';
import '../../../generation/providers/generation/local_generation_controller.dart';
import '../../../generation/providers/generation/local_workflow_draft.dart';
import '../../../generation/providers/image_generation_provider.dart';
import '../../../generation/screens/generation/widgets/creation_controls.dart';
import '../../../generation/screens/generation/widgets/parameter_menu.dart';
import '../../../generation/services/anlas_calculator.dart';
import '../../../generation/utils/enhance_request_plan.dart';
import '../../../settings/providers/subscription_billing.dart';
import '../../../settings/providers/subscription_provider.dart';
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
      builder: (context) => Theme(
        data: CreationTheme.of(context),
        child: _ImageOperation(work: work, enhance: enhance),
      ),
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
  late final computer = ref.read(localGenerationProvider).usesComputer;
  late final pc = ref.read(localGenerationProvider);
  late final prompts = TextEditingController(
    text: widget.work.draft.effectiveFields.first,
  );
  late LocalImageModel? model = pc.canvasDraft(operation)?.model;
  late CreationParameters? parameters = model == null
      ? null
      : LocalWorkflowDraft(model!).parameters;
  int level = EnhanceLevels.defaultLevel;
  double factor = 1;
  GenerationTask? task;
  bool running = false;
  String? failure;
  bool expanded = false;
  String? status;
  final input = TextEditingController();
  String get target => artworkTarget(source.id);

  GeneratedImage get source => widget.work.image;
  String get operation => enhance ? 'enhance' : 'upscale';
  List<LocalImageModel> get models => pc.canvasWorkflows(operation);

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

  ImageParams get enhanced {
    final base =
        widget.work.draft.novelVersion(source, widget.work.metadata) ??
        ImageParams(model: ref.read(generationParamsNotifierProvider).model);
    final plan = EnhanceRequestPlan.resolve(
      capabilities: base.capabilities,
      sourceWidth: source.width,
      sourceHeight: source.height,
      level: level,
      factor: factor,
      maxScale: false,
    );
    return base.copyWith(
      sourceImage: source.bytes,
      action: ImageGenerationAction.img2img,
      maskImage: null,
      prompt: prompts.text,
      negativePrompt: widget.work.draft.effectiveFields[1],
      width: plan.width,
      height: plan.height,
      noise: plan.noise,
      strength: plan.strength,
      isEnhanceRequest: true,
      upscaledEnhance: plan.maxScale,
      nSamples: 1,
    );
  }

  int cost(SubscriptionBillingView billing) => enhance
      ? GenerationAnlasEstimator.estimateWithBilling(
          enhanced,
          requestCount: 1,
          batchSize: 1,
          billing: billing,
        )
      : ImageUpscaleService.novelAiCost(source.bytes, billing);

  Future<GeneratedImage?> executeComputer(bool agent) async {
    if (!pc.connected ||
        !models.contains(model) ||
        agent && !model!.agentRunnable) {
      failure = context.l10n.studio_unavailable;
      return null;
    }
    final draft = LocalWorkflowDraft(model!)..applyParameters(parameters!);
    final request = draft.snapshot({
      'image': source.bytes,
      'prompt': prompts.text,
      'negative_prompt': widget.work.draft.effectiveFields[1],
    });
    final outcome = await submitArtworkOperation(
      ProviderScope.containerOf(context, listen: false),
      widget.work,
      request,
      agent: agent,
      onTask: (value) => setState(() => task = value),
    );
    if (outcome is GenerationRunFailed) failure = outcome.errorMessage;
    if (mounted && outcome is GenerationRejected) failure = outcome.errorCode;
    return outcome is GenerationRunCompleted
        ? outcome.images.firstOrNull
        : null;
  }

  Future<GeneratedImage?> executeCloud(AbortSignal? signal) async {
    final l = context.l10n;
    final billing = await ref
        .read(subscriptionNotifierProvider.notifier)
        .freshBillingView();
    throwIfAborted(signal);
    if (!mounted || pc.usesComputer) return null;
    final quote = cost(billing);
    if (quote == AnlasCalculator.invalidCost) return null;
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(enhance ? l.workspace_enhance : l.workspace_upscale),
        content: Text('NovelAI · $quote Anlas'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(l.common_cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(l.common_confirm),
          ),
        ],
      ),
    );
    throwIfAborted(signal);
    if (!mounted ||
        pc.usesComputer ||
        confirm != true ||
        quote != cost(ref.read(subscriptionBillingViewProvider))) {
      return null;
    }
    final container = ProviderScope.containerOf(context, listen: false);
    final store = ref.read(artworkRepositoryProvider).store;
    final entry = store.find(source.id);
    final project = entry?.token ?? const Uuid().v4();
    final revision = entry?.revision ?? 0;
    GeneratedImage? adopted;
    if (enhance) {
      final version = widget.work.version(widget.work.draft, pc);
      final run = GenerationTask(GenerationChannel.novelAI, creation: project);
      setState(() => task = run);
      final outcome = await ref
          .read(imageGenerationNotifierProvider.notifier)
          .generateArtwork(enhanced, version.fixed, task: run);
      if (outcome is GenerationRunCompleted) {
        adopted = outcome.images.firstOrNull;
      }
      if (outcome is GenerationRunFailed) failure = outcome.errorMessage;
    } else {
      final cancel = CancelToken();
      setState(
        () =>
            task = GenerationTask(GenerationChannel.novelAI)
              ..bindCancel(cancel.cancel),
      );
      final result = await ref
          .read(imageUpscaleCoordinatorProvider)
          .execute(
            ImageUpscaleRequest(source: source.bytes, cancelToken: cancel),
            adopt: (output) async {
              adopted = await container
                  .read(derivativeImageAdopterProvider)
                  .adopt(
                    result: ImageUpscaleService.carrySourceMetadata(
                      source.bytes,
                      output.bytes,
                    ),
                    source: source.bytes,
                  );
            },
          );
      if (result is ImageUpscaleRejected) {
        failure = result.detail ?? l.studio_unavailable;
      }
    }
    if (adopted != null && store.enabled) {
      if (entry == null || entry.pending) await store.accept(source, project);
      await store.append(source.id, project, revision, [adopted!]);
    }
    return adopted;
  }

  Future<GenerationOutcome> execute({
    bool agent = false,
    AbortSignal? signal,
  }) async {
    if (running || computer != pc.usesComputer) return const GenerationBusy();
    void stop(String? reason) => task?.cancel();
    throwIfAborted(signal);
    signal?.addListener(stop);
    setState(() {
      running = true;
      failure = null;
    });
    try {
      final result = await (computer
          ? executeComputer(agent)
          : executeCloud(signal));
      if (result != null) {
        if (mounted) unawaited(showResult(result));
        return GenerationRunCompleted(images: [result]);
      }
      if (failure != null) return GenerationRunFailed(failure!);
      return const GenerationRunCancelled();
    } on DioException catch (error) {
      if (!CancelToken.isCancel(error)) rethrow;
      return const GenerationRunCancelled();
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
    final selection = (model, parameters, enhance, level, factor, prompts.text);
    if (goal.isEmpty ||
        running ||
        !await activateChat(ref, target) ||
        !mounted) {
      return;
    }
    final chat = ref.read(agentChatNotifierProvider);
    final l = context.l10n;
    if (!chat.routeReady ||
        chat.status == AgentChatRunStatus.running ||
        chat.composerText.isNotEmpty) {
      AppToast.warning(
        context,
        chat.routeReady ? l.studio_composer : l.studio_localOnly,
      );
      return;
    }
    bool current() =>
        mounted &&
        !running &&
        pc.usesComputer == computer &&
        selection ==
            (model, parameters, enhance, level, factor, prompts.text) &&
        ref.read(agentChatNotifierProvider).activeSessionId ==
            chat.activeSessionId;
    if (!current() || goal != input.text.trim()) return;
    final command = CreationCommand(
      instruction: goal,
      fixedOperation: operation,
      current: current,
      describe: () => {
        'source': source.id,
        'workflow': computer ? model?.id : 'NovelAI',
        if (computer) 'parameters': parameters?.values,
        if (!computer && enhance) 'level': level,
        if (!computer) 'scale': enhance ? factor : 2,
      },
      parameters: () => parameters,
      apply: (_) async => false,
      editPrompt: (_, _) async => false,
      estimate: (estimator) async =>
          computer ? 0 : cost(await estimator.freshBilling()),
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
          ParameterChoice<bool>(
            value: enhance,
            options: {false: l.workspace_upscale, true: l.workspace_enhance},
            changed: (value) => setState(() {
              enhance = value;
              select(pc.canvasDraft(operation)?.model);
            }),
          ),
          if (computer && model != null && models.contains(model))
            ParameterChoice<LocalImageModel>(
              value: model!,
              options: {for (final m in models) m: m.canvas!.name},
              changed: (m) => setState(() => select(m)),
            )
          else if (!computer)
            const Text('NovelAI'),
          if (computer && model?.fixedScale != null)
            Text('${model!.fixedScale}×')
          else if (computer && scale != null && current is num)
            ParameterChoice<num>(
              value: current,
              options: scaleChoices(p!, current),
              changed: (v) =>
                  setState(() => parameters = p.change({'scale': v})),
            )
          else if (!computer && enhance) ...[
            ParameterChoice<int>(
              value: level,
              options: {
                for (
                  int n = EnhanceLevels.minLevel;
                  n <= EnhanceLevels.maxLevel;
                  n++
                )
                  n: '${l.img2img_enhanceMagnitude} $n',
              },
              changed: (v) => setState(() => level = v),
            ),
            ParameterChoice<double>(
              value: factor,
              options: {
                for (final n in EnhanceScales.availableFactors(
                  sourceWidth: source.width,
                  sourceHeight: source.height,
                ))
                  n: '$n×',
              },
              changed: (v) => setState(() => factor = v),
            ),
          ] else if (!computer)
            const Text(' 2×'),
          if (computer && p != null)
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
    final quote = computer
        ? null
        : cost(ref.watch(subscriptionBillingViewProvider));
    final available = computer
        ? pc.connected && models.contains(model)
        : quote != AnlasCalculator.invalidCost;
    final scale = computer
        ? model?.fixedScale ?? parameters?.values['scale'] as num?
        : 2;
    final size = !computer && enhance
        ? (enhanced.width, enhanced.height)
        : scale == null
        ? null
        : ((source.width * scale).round(), (source.height * scale).round());
    return Scaffold(
      appBar: AppBar(
        centerTitle: true,
        title: Text(enhance ? l.workspace_enhance : l.workspace_upscale),
        actions: [
          GeneralAssistant(artwork: target),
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
                          computer && !pc.connected
                              ? l.localImage_offline
                              : l.localImageUnsupportedOperation,
                        ),
                      if (failure != null) Text(failure!),
                      if (running && computer && pc.progress != null)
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
                                title: enhance
                                    ? l.workspace_enhance
                                    : l.workspace_upscale,
                                open: () => openCanvasChat(context),
                                onTarget: () =>
                                    setState(() => expanded = !expanded),
                              ),
                            ),
                          ),
                          if (quote != null && available)
                            Flexible(child: Text('$quote Anlas')),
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
