import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../shared/utils/localization_extension.dart';
import '../../infrastructure/gateway/local_image_api.dart';
import '../creation/application/canvas_model_operations.dart';
import '../generation/providers/generation/local_generation_controller.dart';
import 'display_recipe.dart';
import 'model_compatibility.dart';

export 'display_recipe.dart';
export 'model_compatibility.dart';

/// 原图使用工作流的 image 输入，参考条件由组合面板单独管理。
int referenceLimit(
  LocalGenerationController computer,
  String? model, {
  String? preferred,
}) {
  if (model == null || model.isEmpty) return 0;
  if (!computer.connected) return 0;
  final workflows = workflowChoices(
    computer.models,
    model,
    'img2img',
    preferred: preferred,
  );
  if (workflows.isNotEmpty) {
    return workflows.any((item) => item.canvas!.bindings['image'] != null)
        ? 1
        : 0;
  }
  return computer.models.any(
        (entry) =>
            entry.canvas?.model == model &&
            const {'img2video', 'upscale'}.contains(entry.canvas?.operation) &&
            entry.canvas?.bindings['image'] != null,
      )
      ? 1
      : 0;
}

Future<LocalImageModel?> chooseWorkflowVersion(
  BuildContext? context,
  List<LocalImageModel> choices,
) async {
  if (choices.length < 2 || context == null) return choices.singleOrNull;
  return showDialog<LocalImageModel>(
    context: context,
    builder: (dialog) => SimpleDialog(
      title: Text(dialog.l10n.composition_chooseWorkflow),
      children: [
        for (final choice in choices)
          SimpleDialogOption(
            onPressed: () => Navigator.pop(dialog, choice),
            child: Text(choice.name),
          ),
      ],
    ),
  );
}

extension ModelChangeConfirmation on ModelChange {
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
      return showUnavailableModel(
        context,
        '${l.studio_locked} · ${names.join('、')}',
      );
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
}

Future<bool> showUnavailableModel(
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

Future<bool> selectCanvasModel(
  WidgetRef ref,
  String id, {
  BuildContext? context,
  required bool Function() current,
  VoidCallback? onApplied,
  DisplayRecipe? recipe,
}) async {
  final result = await ref
      .read(canvasModelOperationsProvider)
      .selectModel(
        modelId: id,
        current: current,
        choose: (choices) => chooseWorkflowVersion(context, choices),
        confirm: (change) => change.confirm(context),
        recipe: recipe,
        onApplied: onApplied,
      );
  if (result == CanvasSelectionResult.applied) return true;
  if (context != null && !context.mounted) return false;
  if (!current()) return false;
  return switch (result) {
    CanvasSelectionResult.applied => true,
    CanvasSelectionResult.abandoned => false,
    CanvasSelectionResult.unavailable => showUnavailableModel(context),
    CanvasSelectionResult.locked => showUnavailableModel(
      context,
      context?.l10n.studio_locked,
    ),
  };
}

Future<void> recordModelUse(String id) async {
  final prefs = await SharedPreferences.getInstance();
  final recent = prefs.getStringList('studio.recent') ?? [];
  await prefs.setStringList('studio.recent', [
    id,
    ...recent.where((e) => e != id).take(19),
  ]);
}
