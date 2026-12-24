import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../shared/utils/localization_extension.dart';
import '../artwork/canvas_prompt_state.dart';
import '../generation/data/datasources/remote/local_image_api.dart';
import '../generation/providers/generation/creation_parameters.dart';
import '../generation/providers/generation/image_workflow_controller.dart';
import '../generation/providers/generation/local_generation_controller.dart';
import '../generation/providers/generation/local_workflow_draft.dart';
import '../generation/providers/image_generation_provider.dart';
import '../generation/data/models/image/image_params.dart';

/// 以公开模型身份和本次操作确定工作流，同操作优先沿用指定的工作流。
LocalImageModel? matchWorkflow(
  LocalGenerationController pc,
  String id,
  String operation, {
  String? preferred,
}) {
  final choices = pc.models.where(
    (w) => w.canvas?.model == id && w.canvas?.operation == operation,
  );
  return choices.where((w) => w.id == preferred).firstOrNull ??
      choices.firstOrNull;
}

/// 画布只绑定图生图的单个 image 输入。角色参考和 Vibe 有各自独立的协议。
int referenceLimit(
  LocalGenerationController computer,
  String? model, {
  String? preferred,
}) {
  if (model == null || model.isEmpty) return 0;
  if (!computer.connected) return 0;
  final workflow = matchWorkflow(
    computer,
    model,
    'img2img',
    preferred: preferred,
  );
  return workflow?.canvas?.bindings['image'] == null ? 0 : 1;
}

/// 精选图只携带画布提示词和可编辑的标量生成参数。原回执、父图和媒体留在本机。
class DisplayRecipe {
  const DisplayRecipe(this.workflow, this.inputs);
  final LocalImageModel workflow;
  final Map<String, Object> inputs;

  static final _privateKey = RegExp(
    r'pass(word)?|api_?key|token|secret|credential|path',
    caseSensitive: false,
  );
  static final _privateText = RegExp(
    r'://|[a-z]:[/\\]|\\\\|(?:^|[\s(])(?:~/|/\w)|\bbearer\s|data:\w+/',
    caseSensitive: false,
  );

  factory DisplayRecipe.fromReceipt(
    LocalGenerationReceipt receipt,
    LocalImageModel workflow,
    String connectionCode,
  ) {
    final canvas = workflow.canvas!;
    final parameters = CreationParameters.local(workflow, const {});
    final inputs = <String, Object>{};
    for (final field in workflow.inputs) {
      final key = field['id'] as String;
      if (field['display'] == 'hidden' ||
          field['count'] != null ||
          _privateKey.hasMatch(key)) {
        continue;
      }
      final role = canvas.bindings['prompt'] == key
          ? 'prompt'
          : canvas.bindings['negative_prompt'] == key
          ? 'negative_prompt'
          : null;
      final value = role != null
          ? receipt.inputs[receipt.canvas!.bindings[role]]
          : field['random_seed'] == true && receipt.seed != null
          ? receipt.seed
          : receipt.inputs[key];
      if (value == null) continue;
      if (value is String &&
          (_privateText.hasMatch(value) ||
              connectionCode.isNotEmpty && value.contains(connectionCode))) {
        continue;
      }
      if (role != null) {
        if (value is String &&
            (field['required'] != true || value.trim().isNotEmpty)) {
          inputs[key] = value;
        }
      } else if (key == 'creation_mode' &&
          workflow.creationModes.containsKey(value)) {
        inputs[key] = value as String;
      } else if (field['type'] != 'text' && parameters.valid(key, value)) {
        inputs[key] = value as Object;
      }
    }
    return DisplayRecipe(workflow, inputs);
  }

  String? prompt(String role) =>
      inputs[workflow.canvas!.bindings[role]] as String?;

  CreationParameters apply(CreationParameters target) {
    final fields = <String, Object>{
      for (final entry in inputs.entries)
        if (target.valid(entry.key, entry.value) &&
            !(target.fixedSize &&
                CreationParameters.dimensions.contains(entry.key)))
          entry.key: entry.value,
    };
    if (!fields.containsKey('width') || !fields.containsKey('height')) {
      fields.remove('width');
      fields.remove('height');
    }
    final tier = inputs['creation_mode'];
    return target.change(
      fields,
      tier: target.modes.containsKey(tier) ? tier as String : null,
    );
  }
}

/// Agent 切换模型请求。`explicitLocked` 仅包含用户本轮明确要求覆盖的锁字段；
/// `tier`/`aspect`/`patch` 表示 Agent 在本轮显式传入的目标参数，不兼容时必须拒绝并请求用户确认。
class ModelSwitchRequest {
  const ModelSwitchRequest({
    required this.modelId,
    this.tier,
    this.aspect,
    this.patch = const {},
    this.explicitLocked = const {},
  });

  final String modelId;
  final String? tier;
  final String? aspect;
  final Map<String, Object> patch;
  final Set<String> explicitLocked;
}

class ModelSwitchOutcome {
  const ModelSwitchOutcome._({
    required this.ok,
    this.code,
    this.message,
    this.details = const {},
    this.parameters,
    this.autoAdjusted = const [],
    this.modelId,
    this.workflowId,
  });

  factory ModelSwitchOutcome.ok({
    CreationParameters? parameters,
    List<Map<String, Object?>> autoAdjusted = const [],
    String? modelId,
    String? workflowId,
  }) => ModelSwitchOutcome._(
    ok: true,
    parameters: parameters,
    autoAdjusted: autoAdjusted,
    modelId: modelId,
    workflowId: workflowId,
  );

  factory ModelSwitchOutcome.error(
    String code,
    String message, {
    Map<String, Object?> details = const {},
  }) => ModelSwitchOutcome._(
    ok: false,
    code: code,
    message: message,
    details: details,
  );

  final bool ok;
  final String? code;
  final String? message;
  final Map<String, Object?> details;
  final CreationParameters? parameters;
  final List<Map<String, Object?>> autoAdjusted;
  final String? modelId;
  final String? workflowId;
}

/// Agent 通过当前画布入口切换模型。该操作不弹手动确认框，兼容性裁决由
/// [ModelChange.resolveForAgent] 完成，成功前不改动当前画布。
Future<ModelSwitchOutcome> selectCanvasModelForAgent({
  required LocalGenerationController pc,
  required ImageWorkflowState workflow,
  required ImageParams input,
  required bool Function() mounted,
  required ImageWorkflowState Function() currentWorkflow,
  required ImageParams Function() currentParameters,
  required ModelSwitchRequest request,
  required bool Function() current,
  String? preferredWorkflowId,
}) async {
  if (!current()) {
    return ModelSwitchOutcome.error(
      'target_changed',
      'The current generation target changed before the model switch started.',
    );
  }
  final selection = pc.selection;
  final operation = pc.canvasOperation(workflow, input);
  if (pc.busy || pc.hasJob) {
    return ModelSwitchOutcome.error(
      'generation_busy',
      'The computer is busy. Finish the current generation before switching models.',
    );
  }
  if (!pc.connected) {
    return ModelSwitchOutcome.error(
      'computer_offline',
      'Connect the generation computer before switching models.',
    );
  }
  if (workflow.isEnhance ||
      workflow.isUpscale ||
      workflow.focusedInpaintEnabled ||
      workflow.isOutpaint) {
    return ModelSwitchOutcome.error(
      'unsupported_target',
      'The current canvas operation does not support Agent model switching.',
    );
  }
  if (pc.canvasLocks.contains('model') &&
      pc.selection != request.modelId &&
      !request.explicitLocked.contains('model')) {
    return ModelSwitchOutcome.error(
      'model_locked',
      'The current canvas model is locked. Unlock it before switching models.',
      details: {
        'locked': ['model'],
      },
    );
  }
  if (request.modelId.startsWith('#')) {
    if (operation != 'txt2img' ||
        !pc.canvasChoices.containsKey(request.modelId)) {
      return ModelSwitchOutcome.error(
        'model_unavailable',
        'The requested model is unavailable for text-to-image generation.',
        details: {'model': request.modelId, 'operation': operation},
      );
    }
    await pc.selectCanvas(request.modelId);
    final actualWorkflow = pc.canvasDraft(operation);
    final actualParameters = actualWorkflow?.parameters.withLocks(
      pc.canvasLocks,
    );
    if (!mounted() ||
        pc.selection != request.modelId ||
        actualWorkflow == null ||
        actualParameters == null ||
        currentWorkflow() != workflow ||
        currentParameters() != input ||
        pc.canvasOperation(currentWorkflow(), currentParameters()) !=
            operation) {
      return ModelSwitchOutcome.error(
        'target_changed',
        'The canvas target changed before the model switch was confirmed.',
      );
    }
    return ModelSwitchOutcome.ok(
      modelId: pc.selection,
      workflowId: actualWorkflow.model.id,
      parameters: actualParameters,
    );
  }
  final before = pc.canvasParameters(workflow, input);
  final beforeDraft = pc.canvasDraft(operation);
  final local = matchWorkflow(
    pc,
    request.modelId,
    operation,
    preferred: preferredWorkflowId,
  );
  if (local == null || !local.agentRunnable) {
    return ModelSwitchOutcome.error(
      'model_unavailable',
      'The requested model is unavailable for the current operation.',
      details: {'model': request.modelId, 'operation': operation},
    );
  }
  final destination = LocalWorkflowDraft(local).parameters;
  final resolved = ModelChange.resolveForAgent(
    before,
    destination,
    locks: pc.canvasLocks,
    request: request,
  );
  if (!resolved.ok) return resolved;
  Future<void> rollback() async {
    if (!mounted() ||
        currentParameters() != input ||
        currentWorkflow() != workflow ||
        pc.selection != request.modelId ||
        selection == null) {
      return;
    }
    if (beforeDraft != null && before != null) {
      pc.selectWorkflow(operation, beforeDraft.model.id);
      final restored = pc.canvasDraft(operation);
      if (restored != null) pc.applyParameters(restored, before);
    }
    await pc.selectCanvas(selection);
  }

  if (!current() ||
      currentParameters() != input ||
      currentWorkflow() != workflow ||
      pc.selection != selection) {
    return ModelSwitchOutcome.error(
      'target_changed',
      'The current generation target changed before the model switch was applied.',
    );
  }
  await pc.selectCanvas(request.modelId);
  if (!mounted() ||
      currentParameters() != input ||
      currentWorkflow() != workflow ||
      pc.selection != request.modelId) {
    await rollback();
    return ModelSwitchOutcome.error(
      'target_changed',
      'The current generation target changed before the model switch was applied.',
    );
  }
  final nextDraft = pc.canvasDraft(operation);
  if (nextDraft == null || nextDraft.model.id != local.id) {
    await rollback();
    return ModelSwitchOutcome.error(
      'target_changed',
      'The selected workflow did not match the requested model.',
    );
  }
  pc.selectWorkflow(operation, local.id);
  pc.applyParameters(nextDraft, resolved.parameters!);
  final actualParameters = pc.canvasParameters(workflow, input);
  if (!mounted() ||
      currentParameters() != input ||
      currentWorkflow() != workflow ||
      pc.selection != request.modelId ||
      pc.canvasDraft(operation)?.model.id != local.id ||
      actualParameters == null ||
      jsonEncode(actualParameters.encode()) !=
          jsonEncode(resolved.parameters!.encode())) {
    await rollback();
    return ModelSwitchOutcome.error(
      'target_changed',
      'The canvas target changed before the model switch was confirmed.',
    );
  }
  return ModelSwitchOutcome.ok(
    parameters: actualParameters,
    autoAdjusted: resolved.autoAdjusted,
    modelId: pc.selection,
    workflowId: local.id,
  );
}

/// 先在目标的合法值域内计算迁移结果，确认前不改任一侧草稿。
class ModelChange {
  ModelChange(this.parameters, this.conflicts, this.blocked);
  final CreationParameters parameters;
  final Set<String> conflicts;
  final bool blocked;

  static Object? _parameterValue(CreationParameters? p, String key) {
    if (p == null) return null;
    return switch (key) {
      'mode' => p.mode,
      'ratio' =>
        p.ratio ??
            (p.width != null && p.height != null
                ? '${p.width}x${p.height}'
                : null),
      _ => p.values[key],
    };
  }

  static Map<String, Object?> _fieldConstraints(
    CreationParameters target,
    String key,
  ) {
    if (key == 'mode') {
      return {'allowed_modes': target.modes.keys.toList()};
    }
    if (key == 'ratio') {
      return {
        'fixed_size': target.fixedSize,
        if (!target.fixedSize) 'allowed_ratios': target.sizes.keys.toList(),
      };
    }
    final field = target.fields[key];
    if (field == null) return {'supported': false};
    return {
      if (field['type'] != null) 'type': field['type'],
      if (field['choices'] != null) 'choices': field['choices'],
      if (field['min'] != null) 'min': field['min'],
      if (field['max'] != null) 'max': field['max'],
      if (field['step'] != null) 'step': field['step'],
      if (field['default'] != null) 'default': field['default'],
    };
  }

  /// Agent 专用的兼容性裁决：
  /// - 不兼容且未锁定、且本轮未显式指定的旧参数：自动采用目标模型推荐/默认值，并在 `autoAdjusted` 中报告。
  /// - 不兼容但已锁定（未在 `explicitLocked` 中点名），或本轮显式指定了不兼容参数：拒绝切换并返回明细要求用户确认。
  static ModelSwitchOutcome resolveForAgent(
    CreationParameters? from,
    CreationParameters destination, {
    required Set<String> locks,
    ModelSwitchRequest? request,
    bool omitsCharacters = false,
  }) {
    final explicitLocked = request?.explicitLocked ?? const <String>{};
    final effectiveFrom = from?.withLocks(locks);
    final base = prepare(
      effectiveFrom,
      destination.withLocks(locks),
      omitsCharacters: omitsCharacters,
    );
    final blocking = <Map<String, Object?>>[];
    final autoAdjusted = <Map<String, Object?>>[];

    final explicitFieldKeys = <String>{
      if (request?.tier != null) 'mode',
      if (request?.aspect != null) 'ratio',
      if (request != null) ...request.patch.keys,
    };

    for (final key in base.conflicts) {
      final lockKey = CreationParameters.lockFor(key);
      final isLocked =
          locks.contains(lockKey) && !explicitLocked.contains(lockKey);
      if (isLocked) {
        blocking.add({
          'field': key,
          'reason': 'locked_parameter_incompatible',
          'locked': true,
          'current': _parameterValue(effectiveFrom, key),
          'target_default': _parameterValue(base.parameters, key),
          ..._fieldConstraints(destination, key),
        });
      } else if (!explicitFieldKeys.contains(key)) {
        autoAdjusted.add({
          'field': key,
          'from': _parameterValue(effectiveFrom, key),
          'to': _parameterValue(base.parameters, key),
          'reason': 'incompatible_with_target_model',
        });
      }
    }

    var resolved = base.parameters;
    if (request != null &&
        (request.tier != null ||
            request.aspect != null ||
            request.patch.isNotEmpty)) {
      try {
        resolved = resolved.change(
          request.patch,
          tier: request.tier,
          aspect: request.aspect,
          agent: true,
          explicit: explicitLocked,
        );
      } on FormatException catch (e) {
        final key = e.message;
        final lockKey = CreationParameters.lockFor(key);
        final isLocked =
            locks.contains(lockKey) && !explicitLocked.contains(lockKey);
        final requestedValue = switch (key) {
          'mode' => request.tier,
          'ratio' => request.aspect,
          _ => request.patch[key] ?? _parameterValue(effectiveFrom, key),
        };
        blocking.add({
          'field': key,
          'reason': isLocked
              ? 'locked_parameter_incompatible'
              : 'explicit_parameter_incompatible',
          'locked': isLocked,
          'requested': requestedValue,
          'target_default': _parameterValue(base.parameters, key),
          ..._fieldConstraints(destination, key),
        });
      }
    }

    if (blocking.isNotEmpty) {
      final fields = blocking.map((item) => item['field']).join(', ');
      final hasLocked = blocking.any((item) => item['locked'] == true);
      return ModelSwitchOutcome.error(
        'model_switch_conflict',
        hasLocked
            ? 'Cannot switch model because locked parameters are incompatible: $fields.'
            : 'Cannot switch model because explicitly specified parameters are incompatible: $fields.',
        details: {
          'blocking_conflicts': blocking,
          if (autoAdjusted.isNotEmpty) 'auto_adjusted_preview': autoAdjusted,
          'suggestion': hasLocked
              ? 'Ask the user whether to unlock or adjust the conflicting parameters ($fields) before retrying the switch with explicit_locked.'
              : 'Ask the user to confirm adjusting the conflicting parameters ($fields) or omit them to use the target model defaults.',
        },
      );
    }

    return ModelSwitchOutcome.ok(
      parameters: resolved,
      autoAdjusted: autoAdjusted,
    );
  }

  static ModelChange prepare(
    CreationParameters? from,
    CreationParameters destination, {
    bool omitsCharacters = false,
  }) {
    final conflicts = <String>{if (omitsCharacters) 'characters'};
    if (from == null) return ModelChange(destination, conflicts, false);
    final fields = <String, Object>{};
    final locks = from.locks;
    var target = destination.withLocks(const {});
    if (from.mode case final String mode) {
      if (target.modes.containsKey(mode)) {
        target = target.change(const {}, tier: mode);
      } else if (mode != 'daily' || locks.contains('mode')) {
        conflicts.add('mode');
      }
    }
    if (!from.fixedSize && from.width != null && from.height != null) {
      final w = from.width!, h = from.height!;
      final recommended = target.sizes[from.ratio];
      // 原来使用推荐画幅时，按相同比例取新工作流的推荐像素。自定义和锁定尺寸优先保留。
      if (from.mode != null &&
          !from.adjusted &&
          target.mode != null &&
          recommended != null &&
          !locks.contains('ratio')) {
        fields.addAll({'width': recommended.$1, 'height': recommended.$2});
      } else if (!target.fixedSize && target.validSize(w, h)) {
        fields.addAll({'width': w, 'height': h});
      } else if (recommended != null) {
        fields.addAll({'width': recommended.$1, 'height': recommended.$2});
        conflicts.add('ratio');
      } else if (from.ratio != target.ratio &&
          (!target.fixedSize ||
              locks.contains('ratio') ||
              from.width != from.defaults['width'] ||
              from.height != from.defaults['height'])) {
        conflicts.add('ratio');
      }
    }
    const shared = {'batch_size', 'seed', 'strength', 'denoise', 'noise'};
    for (final entry in from.values.entries) {
      final key = entry.key;
      if (CreationParameters.dimensions.contains(key)) continue;
      // 同名的工作流专属字段未必有相同语义。只迁移跨模型共用的画面选择。
      if (!shared.contains(key) && from.fields[key]?['random_seed'] != true) {
        if (locks.contains(key) && entry.value != target.values[key]) {
          conflicts.add(key);
        }
        continue;
      }
      if (target.valid(key, entry.value)) {
        fields[key] = entry.value;
      } else if (locks.contains(key) || entry.value != from.defaults[key]) {
        conflicts.add(key);
      }
    }
    final next = target.change(fields).withLocks(locks);
    return ModelChange(next, conflicts, conflicts.any(locks.contains));
  }

  Future<bool> confirm(BuildContext? context) async {
    if (conflicts.isEmpty) return true;
    if (context == null) return false;
    final l = context.l10n;
    final names = conflicts.map(
      (key) => switch (key) {
        'ratio' => l.creation_ratio,
        'characters' => l.studio_character,
        'seed' => l.generation_seed,
        _ => parameters.fields[key]?['name'] ?? key,
      },
    );
    if (blocked) {
      return unavailable(context, '${l.studio_locked} · ${names.join('、')}');
    }
    return await showDialog<bool>(
          context: context,
          builder: (dialog) => AlertDialog(
            content: Text(l.showroom_conflict(names.join('、'))),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialog, false),
                child: Text(l.common_cancel),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(dialog, true),
                child: Text(l.showroom_choose),
              ),
            ],
          ),
        ) ==
        true;
  }

  static Future<bool> unavailable(
    BuildContext? context, [
    String? reason,
  ]) async {
    if (context != null) {
      await showDialog<void>(
        context: context,
        builder: (dialog) => AlertDialog(
          content: Text(reason ?? context.l10n.showroom_unsupported),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialog),
              child: Text(context.l10n.common_close),
            ),
          ],
        ),
      );
    }
    return false;
  }
}

Future<bool> selectCanvasModel(
  WidgetRef ref,
  String id, {
  BuildContext? context,
  required bool Function() current,
  VoidCallback? onApplied,
  DisplayRecipe? recipe,
}) async {
  final pc = ref.read(localGenerationProvider);
  final source = pc.selection;
  final input = ref.read(generationParamsNotifierProvider);
  final flow = ref.read(imageWorkflowControllerProvider);
  final operation = pc.canvasOperation(flow, input);
  if (pc.busy || pc.hasJob || !current()) return false;
  if (id.startsWith('#')) {
    if (operation != 'txt2img' || !pc.canvasChoices.containsKey(id)) {
      return ModelChange.unavailable(context);
    }
    await pc.selectCanvas(id);
    return true;
  }
  final before = pc.canvasParameters(flow, input);
  final original = pc.canvasDraft(operation);
  if (recipe != null && source != id && pc.canvasLocks.contains('model')) {
    return ModelChange.unavailable(context, context?.l10n.studio_locked);
  }
  final workflow = matchWorkflow(
    pc,
    id,
    operation,
    preferred: recipe?.workflow.id ?? original?.model.id,
  );
  if (workflow == null || flow.focusedInpaintEnabled || flow.isOutpaint) {
    return ModelChange.unavailable(context);
  }
  final destination = LocalWorkflowDraft(workflow).parameters;
  final change = ModelChange.prepare(
    before,
    destination.withLocks(pc.canvasLocks),
  );
  CreationParameters parameters;
  try {
    parameters = recipe?.apply(change.parameters) ?? change.parameters;
  } on FormatException {
    return ModelChange.unavailable(context, context?.l10n.studio_locked);
  }
  final recipePositive = recipe?.prompt('prompt');
  final recipeNegative = recipe?.prompt('negative_prompt');
  if (recipePositive != null || recipeNegative != null) {
    final check = ref
        .read(canvasPromptProvider.notifier)
        .checkPromptsEdit(
          positive: recipePositive,
          negative: recipeNegative,
          includeFixed: false,
          protectIncomplete: false,
        );
    if (check.violation != null) {
      return ModelChange.unavailable(context, context?.l10n.studio_locked);
    }
  }
  if (!await change.confirm(context)) return false;
  if (!current() ||
      pc.busy ||
      pc.hasJob ||
      pc.selection != source ||
      ref.read(generationParamsNotifierProvider) != input ||
      ref.read(imageWorkflowControllerProvider) != flow ||
      !pc.models.contains(workflow)) {
    return false;
  }
  final save = pc.selectCanvas(id);
  pc.selectWorkflow(operation, workflow.id);
  pc.applyParameters(pc.canvasDraft(operation)!, parameters);
  if (recipePositive != null || recipeNegative != null) {
    final check = ref
        .read(canvasPromptProvider.notifier)
        .checkPromptsEdit(
          positive: recipePositive,
          negative: recipeNegative,
          includeFixed: false,
          protectIncomplete: false,
        );
    if (check.draft != null) {
      ref.read(canvasPromptProvider.notifier).commit(check.draft!);
    }
  }
  onApplied?.call();
  await save;
  return true;
}

Future<void> recordModelUse(String id) async {
  final prefs = await SharedPreferences.getInstance();
  final recent = prefs.getStringList('studio.recent') ?? [];
  await prefs.setStringList('studio.recent', [
    id,
    ...recent.where((e) => e != id).take(19),
  ]);
}
