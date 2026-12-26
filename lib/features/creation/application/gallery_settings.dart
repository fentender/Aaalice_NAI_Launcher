import '../../../infrastructure/gateway/local_composition.dart';
import '../../../infrastructure/gateway/local_image_api.dart';
import '../../generation/providers/generation/local_workflow_draft.dart';
import '../../library/data/models/gallery/nai_image_metadata.dart';
import '../../library/data/services/metadata/comfy_generation_metadata.dart';
import '../../model_catalog/workflow_definition.dart';

/// 在独立草稿上核对可恢复项。用户选定前不触及画板、模型记忆或任务。
class GallerySettings {
  GallerySettings._(this.draft, this.positive, this.negative, this.missing);

  final LocalWorkflowDraft draft;
  final String? positive, negative;
  final Set<String> missing;

  static LocalWorkflowDraft receiptDraft(
    LocalImageModel model,
    LocalGenerationReceipt receipt, {
    Set<String>? missing,
  }) {
    final draft = LocalWorkflowDraft(model)
      ..restore(receipt, manualOnly: missing != null);
    if (!model.outputs.any(
      (output) => draft.includesOutput(output['id'] as String),
    )) {
      for (final output in model.outputs) {
        if (output['default'] == true) {
          draft.selectOutput(output['id'] as String, true);
        }
      }
    }
    final parameters = draft.parameters;
    if (receipt.seed case final seed? when seed >= 0) {
      final id = parameters.definition.seedField;
      if (id != null &&
          parameters.fields.containsKey(id) &&
          parameters.valid(id, seed)) {
        draft.applyParameters(parameters.change({id: seed}));
      } else if (missing != null) {
        missing.add('seed');
      } else if (parameters.fields.containsKey(id)) {
        throw const FormatException('seed');
      }
    }
    return draft;
  }

  factory GallerySettings.original(
    LocalImageModel model,
    LocalGenerationReceipt receipt,
    List<LocalImageModel> catalog,
  ) {
    final missing = <String>{};
    final draft = receiptDraft(model, receipt, missing: missing);
    final parameters = draft.parameters;
    final definition = parameters.definition;
    missing.addAll(draft.adjustedFields);
    for (final id in receipt.outputs) {
      if (!definition.outputs.containsKey(id)) missing.add(id);
    }
    for (final id in receipt.inputs.keys) {
      if (receipt.canvas?.bindings.containsValue(id) == true) continue;
      if (!definition.canManualWrite(id) &&
          receipt.inputs[id] != definition.inputs[id]?['default']) {
        missing.add(id);
      }
    }
    for (final field in definition.inputs.entries) {
      final id = field.key;
      if (!definition.canManualWrite(id)) continue;
      if (WorkflowDefinition.mediaTypes.contains(field.value['type']) ||
          (receipt.inputs[id] == null &&
              !(id == definition.seedField && receipt.seed != null) &&
              (field.value['required'] == true ||
                  parameters.fields.containsKey(id)))) {
        missing.add(field.value['name'] as String? ?? id);
      }
    }
    final tier = receipt.inputs['creation_mode'];
    if (tier != null &&
        model.creationModes.isNotEmpty &&
        !model.creationModes.containsKey(tier)) {
      missing.add('creation_mode');
    }
    final source = draft.conditions;
    final accepted = <LocalLora>[];
    for (final lora in source.loras) {
      final option = model.composition?.loras[lora.id];
      if (option == null ||
          (lora.resourceVersion != null &&
              option.resourceVersion != lora.resourceVersion) ||
          (lora.resourceId != null && option.resourceId != lora.resourceId) ||
          LocalConditions(
                loras: [...accepted, lora],
              ).conflict(model.composition) !=
              null) {
        missing.add('LoRA: ${lora.id}');
      } else {
        accepted.add(lora);
      }
    }
    for (final ref in source.references) {
      missing.add('${ref.role}: ${ref.id}');
    }
    final withUpscale = LocalConditions(
      loras: List.unmodifiable(accepted),
      upscaler: source.upscaler,
      upscaleInputs: source.upscaleInputs,
    );
    if (upscaleConflict(model, withUpscale, catalog) == null &&
        withUpscale.conflict(model.composition) == null) {
      draft.conditions = withUpscale;
    } else {
      missing.add(source.upscaler ?? 'post_upscale');
      draft.conditions = LocalConditions(loras: List.unmodifiable(accepted));
    }
    final texts = ComfyGenerationMetadata.boundPrompts(receipt);
    return GallerySettings._(draft, texts.positive, texts.negative, missing);
  }

  /// 跨工作流只传已知语义、且目标允许手动设置的值。不要按显示名猜模型或复用原图。
  factory GallerySettings.alternative(
    LocalImageModel model,
    NaiImageMetadata data,
    LocalGenerationReceipt? receipt,
  ) {
    final draft = LocalWorkflowDraft(model);
    final parameters = draft.parameters;
    final missing = <String>{};
    final values = <String, Object>{};
    void copy(Object? value, List<String> keys) {
      if (value == null) return;
      final key = keys.where(parameters.fields.containsKey).firstOrNull;
      if (key != null && parameters.valid(key, value)) {
        values[key] = value;
      } else {
        missing.add(keys.first);
      }
    }

    if (data.width != null || data.height != null) {
      if (parameters.showsResolution &&
          data.width != null &&
          data.height != null &&
          parameters.validSize(data.width!, data.height!)) {
        values['width'] = data.width!;
        values['height'] = data.height!;
      } else {
        missing.add('width × height');
      }
    }
    copy(data.seed, [parameters.definition.seedField ?? 'seed']);
    copy(data.steps, ['steps']);
    copy(data.scale, ['cfg', 'cfg_scale']);
    copy(data.sampler, ['sampler', 'sampler_name']);
    copy(data.noiseSchedule, ['scheduler']);
    if (data.mainNegativePrompt.isNotEmpty &&
        !model.canvas!.bindings.containsKey('negative_prompt')) {
      missing.add('negative_prompt');
    }
    if (receipt != null) {
      for (final lora in receipt.conditions.loras) {
        missing.add('LoRA: ${lora.id}');
      }
      for (final id in receipt.inputs.keys) {
        if (receipt.canvas?.bindings.containsValue(id) != true &&
            !const {
              'width',
              'height',
              'steps',
              'seed',
              'noise_seed',
              'cfg',
              'cfg_scale',
              'sampler',
              'sampler_name',
              'scheduler',
            }.contains(id)) {
          missing.add(id);
        }
      }
    }
    draft.applyParameters(parameters.change(values));
    final bound = receipt == null
        ? null
        : ComfyGenerationMetadata.boundPrompts(receipt);
    return GallerySettings._(
      draft,
      bound?.positive ?? (data.mainPrompt.isEmpty ? null : data.mainPrompt),
      bound?.negative ??
          (data.mainNegativePrompt.isEmpty ? null : data.mainNegativePrompt),
      missing,
    );
  }
}
