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
      choices.singleOrNull;
}

/// 选入原图后可继续选择具体图生图工作流。
int referenceLimit(LocalGenerationController computer, String? model) {
  if (model == null || model.isEmpty) return 0;
  if (!computer.connected) return 0;
  return computer.models.any(
        (workflow) =>
            workflow.canvas?.model == model &&
            {
              'img2img',
              'img2video',
              'upscale',
            }.contains(workflow.canvas?.operation) &&
            workflow.canvas?.bindings['image'] != null,
      )
      ? 1
      : 0;
}

Future<LocalImageModel?> chooseWorkflow(
  BuildContext? context,
  LocalGenerationController computer,
  String model,
  String operation, {
  String? preferred,
}) async {
  final matching = matchWorkflow(
    computer,
    model,
    operation,
    preferred: preferred,
  );
  if (matching != null || context == null) return matching;
  final options = computer.models
      .where(
        (entry) =>
            entry.canvas?.model == model &&
            entry.canvas?.operation == operation,
      )
      .toList();
  if (options.isEmpty) {
    await ModelChange.unavailable(context);
    return null;
  }
  return showDialog<LocalImageModel>(
    context: context,
    builder: (dialog) => SimpleDialog(
      title: Text(dialog.l10n.composition_chooseWorkflow),
      children: [
        for (final option in options)
          SimpleDialogOption(
            onPressed: () => Navigator.pop(dialog, option),
            child: Text(option.name),
          ),
      ],
    ),
  );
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
    return target.change(fields);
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
      if (!target.fixedSize && target.validSize(w, h)) {
        fields.addAll({'width': w, 'height': h});
      } else if (!target.fixedSize && target.sizes[from.ratio] != null) {
        final size = target.sizes[from.ratio]!;
        fields.addAll({'width': size.$1, 'height': size.$2});
        conflicts.add('ratio');
      } else if (from.ratio != target.ratio &&
          (!target.fixedSize ||
              locks.contains('ratio') ||
              from.width != from.defaults['width'] ||
              from.height != from.defaults['height'])) {
        conflicts.add('ratio');
      }
    }
    for (final entry in from.values.entries) {
      final key = entry.key;
      if (CreationParameters.dimensions.contains(key)) continue;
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
        'steps' => l.generation_stepsLabel,
        'sampler' => l.generation_sampler,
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
  final operation = pc.canvasOperation(flow, input, model: id);
  if (pc.busy || pc.hasJob || !current()) return false;
  if (id.startsWith('#')) {
    if (operation != 'txt2img' || !pc.canvasChoices.containsKey(id)) {
      return ModelChange.unavailable(context);
    }
    pc.clearReceiptOperation();
    await pc.selectCanvas(id);
    return true;
  }
  final before = pc.canvasParameters(flow, input);
  final original = pc.canvasDraft(pc.canvasOperation(flow, input));
  if (recipe != null && source != id && pc.canvasLocks.contains('model')) {
    return ModelChange.unavailable(context, context?.l10n.studio_locked);
  }
  if (flow.focusedInpaintEnabled || flow.isOutpaint) {
    return ModelChange.unavailable(context);
  }
  final workflow = await chooseWorkflow(
    context,
    pc,
    id,
    operation,
    preferred: recipe?.workflow.id ?? original?.model.id,
  );
  if (context != null && !context.mounted) return false;
  if (workflow == null || !current()) return false;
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
  pc.clearReceiptOperation();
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
