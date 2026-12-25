import 'dart:typed_data';

import '../../../infrastructure/gateway/local_composition.dart';
import 'lora_selection.dart';

enum CreationLoraAvailability { available, needsCondition, incompatible }

final class LoraResourceChanged extends FormatException {
  LoraResourceChanged(this.id, this.displayName) : super('LoRA 资源版本已变更：$id');

  final String id;
  final String? displayName;

  static LoraResourceChanged? check(
    LocalLora selection,
    LocalConditionOption? option,
  ) {
    final previous = selection.resourceVersion;
    final latest = option?.resourceVersion;
    if (previous == null || latest == null || previous == latest) return null;
    final name = option!.name.trim();
    return LoraResourceChanged(
      selection.id,
      name.isEmpty || name == selection.id || name == option.resourceId
          ? null
          : name,
    );
  }
}

final class CreationLoraChoice {
  const CreationLoraChoice({
    required this.id,
    required this.option,
    required this.availability,
    String? reason,
    this.resourceChange,
    this.requiredRole,
  }) : _reason = reason;

  final String id;
  final LocalConditionOption? option;
  final CreationLoraAvailability availability;
  final String? _reason;
  final LoraResourceChanged? resourceChange;
  final String? requiredRole;

  String? get reason => resourceChange?.message ?? _reason;
  bool get canAdd => availability == CreationLoraAvailability.available;

  static CreationLoraChoice evaluate({
    required String id,
    required LocalComposition? capability,
    required LocalConditions conditions,
    required List<LoraSelection> selections,
    required bool agent,
    bool ready = true,
  }) {
    final option = capability?.loras[id];
    CreationLoraChoice result(
      CreationLoraAvailability availability, {
      String? reason,
      String? role,
    }) => CreationLoraChoice(
      id: id,
      option: option,
      availability: availability,
      reason: reason,
      requiredRole: role,
    );
    if (!ready) {
      return result(
        CreationLoraAvailability.incompatible,
        reason: '当前创作已变更或电脑未连接',
      );
    }
    if (capability == null || option == null || (agent && !option.agent)) {
      return result(
        CreationLoraAvailability.incompatible,
        reason: 'LoRA 不可用：$id',
      );
    }

    final existing = selections.where((item) => item.id == id).firstOrNull;
    final change = existing == null
        ? null
        : LoraResourceChanged.check(existing.configuration, option);
    if (change != null) {
      return CreationLoraChoice(
        id: id,
        option: option,
        availability: CreationLoraAvailability.incompatible,
        resourceChange: change,
      );
    }
    final entry =
        existing?.configuration ??
        LocalLora(id, option.initial, option.clip ? option.initial : null);
    final active = [
      for (final item in selections)
        if (item.id == id) entry else if (item.enabled) item.configuration,
      if (existing == null) entry,
    ];
    LocalConditions compose(List<LocalReference> references) => LocalConditions(
      references: references,
      loras: active,
      upscaler: conditions.upscaler,
      upscaleInputs: conditions.upscaleInputs,
    );
    final current = compose(conditions.references);
    final conflict = current.conflict(capability, agent: agent);
    if (conflict == null) return result(CreationLoraAvailability.available);

    // 只用于能力预演，不产生上传或写入。补齐参考用途后仍要通过全部组合约束。
    final roles = conditions.references.map((item) => item.role).toSet();
    final needed = {
      for (final item in active)
        if (capability.loras[item.id]?.requiredRole case final role?
            when !roles.contains(role))
          role,
    };
    if (needed.any((role) => !capability.roles.containsKey(role))) {
      return result(CreationLoraAvailability.incompatible, reason: conflict);
    }
    final missingImage = conditions.references.any(
      (item) => switch (item.image) {
        Uint8List(isNotEmpty: true) ||
        {'resource': String(isNotEmpty: true)} => false,
        _ => true,
      },
    );
    if (needed.isNotEmpty || missingImage) {
      const previewResource = {'resource': 'creation-preview'};
      final withReferences = compose([
        for (final item in conditions.references)
          LocalReference(item.id, item.role, item.strength, previewResource),
        for (final (index, role) in needed.indexed)
          LocalReference(
            'creation-preview-reference-$index',
            role,
            capability.roles[role]!.initial,
            previewResource,
          ),
      ]);
      if (withReferences.conflict(capability, agent: agent) == null) {
        return result(
          CreationLoraAvailability.needsCondition,
          reason: conflict,
          role: needed.firstOrNull,
        );
      }
    }
    return result(CreationLoraAvailability.incompatible, reason: conflict);
  }
}
