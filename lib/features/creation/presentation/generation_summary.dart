import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../../../infrastructure/gateway/local_composition.dart';
import '../../../infrastructure/gateway/local_image_api.dart';
import '../../../shared/utils/localization_extension.dart';
import '../../generation/providers/generation/local_workflow_draft.dart';
import '../domain/creation_parameters.dart';

/// 只读摘要使用调用方捕获的参数，不读取当前画布或恢复媒体。
final class GenerationSummaryData {
  GenerationSummaryData({
    this.target,
    this.computer,
    this.model,
    this.workflow,
    this.version,
    this.definitionRevision,
    this.operation,
    this.strictMask,
    this.batchSize,
    Map<String, Object?> parameters = const {},
    LocalConditions conditions = const LocalConditions(),
    List<String> outputs = const [],
    Set<String>? locks,
  }) : parameters = _scalars(parameters),
       conditions = LocalConditions(
         references: List.unmodifiable(
           conditions.references.map(
             (item) => LocalReference(item.id, item.role, item.strength, null),
           ),
         ),
         loras: List.unmodifiable(conditions.loras),
         upscaler: conditions.upscaler,
         upscaleInputs: _scalars(conditions.upscaleInputs),
       ),
       outputs = List.unmodifiable(outputs),
       locks = locks == null ? null : Set.unmodifiable(locks);

  factory GenerationSummaryData.fromSnapshot(
    Map<String, dynamic> computer, {
    String? model,
    String? target,
    Set<String>? locks,
  }) {
    final inputs =
        (computer['inputs'] as Map?)?.cast<String, Object?>() ??
        const <String, Object?>{};
    final operationVersion = computer['version'];
    final version = operationVersion is Map
        ? operationVersion['revision']
        : operationVersion;
    final pairing = computer['computer'] as String?;
    final scope = target ?? computer['target'] as String?;
    return GenerationSummaryData(
      target: pairing == null ? null : scope,
      computer: pairing ?? scope,
      model:
          model ??
          computer['model'] as String? ??
          (operationVersion is Map
              ? operationVersion['model'] as String?
              : null),
      workflow: computer['workflow'] as String?,
      version: version as String? ?? computer['operation_revision'] as String?,
      definitionRevision:
          computer['definitionRevision'] as String? ??
          computer['definition_revision'] as String?,
      operation:
          computer['operation'] as String? ??
          (operationVersion is Map
              ? operationVersion['operation'] as String?
              : null),
      strictMask: (computer['strictMask'] ?? computer['strict_mask']) as bool?,
      batchSize: switch (computer['batch_size'] ?? inputs['batch_size']) {
        final int value => value,
        _ => null,
      },
      parameters: _samplingInputs(inputs, {
        computer['promptField'],
        computer['negativeField'],
      }),
      conditions: LocalConditions.fromJson(
        computer['conditions'] as Map? ?? const {},
      ),
      outputs:
          (computer['outputs'] as List?)?.whereType<String>().toList() ??
          const [],
      locks:
          locks ??
          (computer['locked_changes'] as Map?)?.keys
              .whereType<String>()
              .toSet(),
    );
  }

  factory GenerationSummaryData.fromReceipt(LocalGenerationReceipt receipt) =>
      GenerationSummaryData(
        model: receipt.canvas?.name,
        workflow: receipt.workflowName,
        version: receipt.operationVersion?.revision,
        operation: receipt.canvas?.operation,
        batchSize: switch (receipt.inputs['batch_size']) {
          final int value => value,
          _ => null,
        },
        parameters: {
          ..._samplingInputs(
            receipt.inputs,
            receipt.canvas?.bindings.values.toSet() ?? const {},
          ),
          if (receipt.seed case final seed?) 'seed': seed,
        },
        conditions: receipt.conditions,
        outputs: receipt.outputs,
      );

  final String? target, computer, model, workflow, version;
  final String? definitionRevision, operation;
  final bool? strictMask;
  final int? batchSize;
  final Map<String, Object?> parameters;
  final LocalConditions conditions;
  final List<String> outputs;
  final Set<String>? locks;

  static Map<String, Object?> _samplingInputs(
    Map<String, Object?> inputs, [
    Set<Object?> promptFields = const {},
  ]) => {
    for (final entry in inputs.entries)
      if (!promptFields.contains(entry.key) &&
          entry.key != 'prompt' &&
          entry.key != 'negative_prompt')
        entry.key: entry.value,
  };

  static Map<String, Object?> _scalars(Map<String, Object?> values) =>
      Map.unmodifiable({
        for (final MapEntry(:key, :value) in values.entries)
          if (_scalarText(value) case final text?) key: text,
      });

  static String? _scalarText(Object? value) => switch (value) {
    String(isNotEmpty: true) || num() || bool() => value.toString(),
    List(isNotEmpty: true)
        when value is! Uint8List &&
            value.every(
              (item) => item is String || item is num || item is bool,
            ) =>
      value.join(', '),
    _ => null,
  };
}

class GenerationSummary extends StatelessWidget {
  const GenerationSummary({
    super.key,
    required this.data,
    this.showParameters = true,
    this.showIdentity = true,
    this.parameterLabels = const {},
    this.referenceLabels = const {},
    this.loraLabels = const {},
    this.upscaleLabel,
  });

  factory GenerationSummary.fromWorkflow({
    required LocalImageModel workflow,
    required CreationParameters parameters,
    required LocalConditions conditions,
    required List<LocalImageModel> catalog,
    String? computer,
    String? definitionRevision,
    String? operation,
    bool? strictMask,
    bool showWorkflowName = true,
    bool showParameters = true,
  }) {
    final upscale = conditions.upscaler == null
        ? null
        : postUpscalers(workflow, catalog)
              .where(
                (candidate) => candidate.canvas!.model == conditions.upscaler,
              )
              .singleOrNull;
    final upscaleFields = upscale == null
        ? const <Map<String, dynamic>>[]
        : postUpscaleFields(upscale);
    final composition = workflow.composition;
    return GenerationSummary(
      showParameters: showParameters,
      data: GenerationSummaryData(
        computer: computer,
        workflow: showWorkflowName ? workflow.name : null,
        version: workflow.operationVersion?.revision,
        definitionRevision: definitionRevision,
        operation: operation ?? workflow.canvas?.operation,
        strictMask: strictMask,
        batchSize: parameters.values['batch_size'] as int?,
        locks: parameters.locks,
        parameters: {
          for (final entry in parameters.values.entries)
            if (parameters.fields.containsKey(entry.key))
              entry.key: entry.value,
        },
        conditions: LocalConditions(
          references: conditions.references,
          loras: conditions.loras,
          upscaler: conditions.upscaler,
          upscaleInputs: {
            for (final field in upscaleFields)
              if (field case {'id': final String id, 'default': final fallback})
                if (fallback != null) id: fallback,
            ...conditions.upscaleInputs,
          },
        ),
      ),
      parameterLabels: {
        for (final field in [...parameters.fields.values, ...upscaleFields])
          if (field case {'id': final String id, 'name': final String name})
            id: name,
      },
      referenceLabels: {
        for (final option
            in composition?.roles.values ?? const <LocalConditionOption>[])
          option.id: option.name,
      },
      loraLabels: {
        for (final option
            in composition?.loras.values ?? const <LocalConditionOption>[])
          option.id: option.name,
      },
      upscaleLabel: upscale?.canvas?.name,
    );
  }

  final GenerationSummaryData data;
  final bool showParameters, showIdentity;
  final Map<String, String> parameterLabels, referenceLabels, loraLabels;
  final String? upscaleLabel;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final style = Theme.of(context).textTheme.bodyMedium;
    final entries = [
      if (showIdentity) ...[
        if (data.target case final target?) ('', target),
        if (data.computer case final computer?) (l.localImage_pc, computer),
        if (data.model case final model?) (l.generation_model, model),
        if (data.workflow case final workflow? when workflow != data.model)
          (l.composition_chooseWorkflow, workflow),
        if (data.operation case final operation?)
          (
            '',
            switch (operation) {
              'txt2img' => l.studio_labels.split(',')[0],
              'img2img' => l.studio_labels.split(',')[1],
              'inpaint' => l.studio_labels.split(',')[2],
              'upscale' => l.studio_labels.split(',')[3],
              'img2video' => l.registry_imageToVideo,
              '3d' => '3D',
              _ => operation,
            },
          ),
        if (data.version case final version?) (l.currentVersion, version),
        if (data.definitionRevision case final revision?
            when revision != data.version)
          (l.currentVersion, revision),
        if (data.operation == 'inpaint' && data.strictMask != null)
          ('', data.strictMask! ? l.studio_strict : l.studio_blend),
        if (data.batchSize case final count?) (l.batchSize_title, '$count'),
      ],
      for (final (index, ref) in data.conditions.references.indexed)
        (
          l.creation_imageNumber(index + 1),
          '${referenceLabels[ref.role] ?? ref.role} · ${l.composition_strength} ${ref.strength}',
        ),
      for (final item in data.conditions.loras)
        (
          'LoRA',
          [
            loraLabels[item.id] ?? item.id,
            '${l.composition_modelStrength} ${item.model}',
            if (item.clip case final clip?)
              '${l.composition_clipStrength} $clip',
          ].join(' · '),
        ),
      if (data.conditions.upscaler case final upscaler?) ...[
        (l.composition_postUpscale, upscaleLabel ?? upscaler),
        for (final entry in data.conditions.upscaleInputs.entries)
          (parameterLabels[entry.key] ?? entry.key, '${entry.value}'),
      ],
      if (showParameters)
        for (final entry in data.parameters.entries)
          if (entry.key != 'batch_size' || data.batchSize == null)
            (parameterLabels[entry.key] ?? entry.key, '${entry.value}'),
    ];
    final locked = data.locks;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      spacing: 4,
      children: [
        for (final (label, value) in entries)
          Text.rich(
            TextSpan(
              children: [
                if (label.isNotEmpty)
                  TextSpan(
                    text: '$label · ',
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                TextSpan(text: value),
              ],
            ),
            style: style,
          ),
        if (showParameters && data.outputs.isNotEmpty)
          Text(data.outputs.join(' · '), style: style),
        if (locked != null && locked.isNotEmpty)
          Text(
            '${l.studio_locked} · ${locked.map((id) => parameterLabels[id] ?? id).join(' · ')}',
            style: style,
          ),
      ],
    );
  }
}
