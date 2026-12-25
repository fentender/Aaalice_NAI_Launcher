import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../infrastructure/gateway/local_composition.dart';
import '../../application/canvas_prompt_state.dart';
import '../../../prompt/domain/studio_draft.dart';
import '../../../model_catalog/model_selection.dart';
import '../../../model_catalog/model_recommendations.dart';
import '../../../generation/providers/generation/preview_selection_provider.dart';
import '../../../generation/providers/image_generation_provider.dart';
import '../../../generation/providers/generation/lora_suggestions.dart';
import '../../../agent/agent/agent_types.dart';
import '../../application/canvas_model_operations.dart';
import 'creation_command.dart';
import 'canvas_agent_tool_plan.dart';

final class CanvasAgentCreationEdits {
  const CanvasAgentCreationEdits._(
    this._operations,
    this._prompts,
    this._baseline,
    this._current,
    this._capture,
  );

  final CanvasModelOperations _operations;
  final CanvasPromptNotifier _prompts;
  final CanvasModelEdit Function() _baseline;
  final bool Function() _current;
  final void Function() _capture;
  CanvasModelEdit get baseline => _baseline();
  bool get current => _current() && baseline.computer.canPrepareForeground;

  Future<CreationEditResult> changeLoras(
    List<LoraSelection> selections, {
    LoraSuggestions? suggestions,
    bool Function()? stillCurrent,
  }) {
    final bound = baseline;
    final known = {
      for (final item in bound.selectedLoras) item.id: item.configuration,
    };
    return _operations.applyLoras(
      baseline: bound,
      selections: [
        for (final entry in selections)
          if (known[entry.id] case final previous?)
            LoraSelection(
              LocalLora(
                entry.id,
                entry.modelStrength,
                entry.clipStrength,
                resourceId: previous.resourceId,
                resourceVersion: previous.resourceVersion,
              ),
              enabled: entry.enabled,
            )
          else
            entry,
      ],
      current: () => current && stillCurrent?.call() != false,
      agent: true,
      suggestions: suggestions,
      onCommitted: _capture,
    );
  }

  Future<String?> changeTagRandom({
    int field = 0,
    int? group,
    int? seed,
    bool Function()? stillCurrent,
  }) {
    bool valid() => current && stillCurrent?.call() != false;
    if (!valid() || field < 0 || field >= baseline.prompt.fields.length) {
      return Future.value(null);
    }
    return _prompts.drawRandom(
      field: field,
      group: group,
      seed: seed,
      current: valid,
      onCommitted: _capture,
    );
  }
}

/// 画布指令捕获生成配置。浏览到的历史图不作为参数来源。
CreationCommand? canvasCommand(
  WidgetRef ref,
  String instruction, {
  required bool Function() mounted,
  required void Function() updated,
  void Function(CanvasCreationChange)? onChanged,
  List<Uint8List> references = const [],
  List<AgentTool> Function(CanvasAgentCreationEdits)? buildCanvasTools,
  List<AgentTool>? onlyTools,
  void Function(List<SuggestedModel>)? recommend,
}) {
  final operations = ref.read(canvasModelOperationsProvider);
  var edit = operations.beginEdit();
  final beforeCommand = edit;
  final pc = edit.computer;
  final workflow = edit.flow;
  final container = ProviderScope.containerOf(ref.context, listen: false);
  final previewRevision = container
      .read(generationPreviewSelectionProvider.notifier)
      .revision;
  final operation = edit.operation;
  if (workflow.isEnhance || workflow.isUpscale || edit.before == null) {
    return null;
  }
  final canvasPrompts = ref.read(canvasPromptProvider.notifier);
  bool samePreview() => identical(
    container.read(generationPreviewSelectionProvider.notifier).revision,
    previewRevision,
  );
  bool current() => mounted() && edit.current && samePreview();
  bool capture([CanvasModelEdit? committed]) {
    if (!mounted()) return false;
    edit = committed ?? operations.beginEdit();
    onChanged?.call(
      operations.creationChange(beforeCommand, edit, attached: samePreview),
    );
    updated();
    return current();
  }

  final options = ModelOptions(
    pc,
    operation,
    localAllowed: !workflow.focusedInpaintEnabled && !workflow.isOutpaint,
  );
  CreationCommand? command;
  final created = CreationCommand(
    onlyTools: onlyTools,
    canvasTools: onlyTools == null
        ? buildCanvasTools?.call(
                CanvasAgentCreationEdits._(
                  operations,
                  canvasPrompts,
                  () => edit,
                  () => current() && (command?.available ?? true),
                  capture,
                ),
              ) ??
              const []
        : const [],
    allowsCanvasEnqueue: onlyTools == null,
    options: onlyTools == null ? options : null,
    recommend: recommend,
    instruction: instruction,
    references: references,
    current: current,
    parameters: () => edit.before,
    describe: () {
      final locked = canvasPrompts.lockedSummary();
      return {
        'target': 'canvas',
        'model': edit.selection,
        'operation': operation,
        'positive': edit.input.prompt,
        'negative': edit.input.negativePrompt,
        'locked_terms': locked.all,
        'locked_positive_terms': locked.positive,
        'locked_negative_terms': locked.negative,
      };
    },
    apply: (next) async {
      if (!current()) return false;
      pc.canvas.applyParameters(edit.original!, next);
      return capture();
    },
    prepareModelSwitch: (request, requestedLocks, applied) {
      final preparation = operations.planCanvasAgentEdit(
        baseline: edit,
        request: ModelSwitchRequest(
          modelId: request.modelId,
          tier: request.tier,
          aspect: request.aspect,
          patch: request.patch,
          explicitLocked: requestedLocks,
        ),
      );
      return canvasAgentToolPlan(
        operations,
        preparation,
        current: current,
        onCommitted: capture,
        complete: (result, _) async {
          await recordModelUse(result.outcome.modelId!);
          return applied();
        },
      );
    },
    editPrompt: (positive, negative) async {
      if (!current()) return false;
      final applied = canvasPrompts.applyAgentEdit(
        positive: positive,
        negative: negative,
      );
      if (!applied.ok) {
        throw LockedTermsException(applied.violation!);
      }
      return capture();
    },
    generate: (signal) {
      final task = GenerationTask();
      return CreationCommand.run(
        task,
        signal,
        () => operations.submitCanvas(
          baseline: edit,
          current: current,
          task: task,
          agent: true,
        ),
      );
    },
  );
  command = created;
  return created;
}
