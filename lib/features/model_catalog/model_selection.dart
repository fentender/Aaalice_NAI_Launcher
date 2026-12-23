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

/// 先在目标的合法值域内计算迁移结果，确认前不改任一侧草稿。
class ModelChange {
  ModelChange(this.parameters, this.conflicts, this.blocked);
  final CreationParameters parameters;
  final Set<String> conflicts;
  final bool blocked;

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
