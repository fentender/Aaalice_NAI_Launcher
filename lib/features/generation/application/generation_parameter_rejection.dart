import '../../../infrastructure/gateway/local_image_api.dart';
import '../../model_catalog/model_compatibility.dart';

/// 只在纯参数预检阶段产生，表示修正字段后可以重新准备整组方案。
final class GenerationParameterRejection implements FormatException {
  GenerationParameterRejection(
    LocalImageModel workflow,
    this.field,
    this.message, {
    this.code = 'invalid_parameter',
    this.constraints = const {},
  }) : model = workflow.canvas?.model ?? workflow.id,
       operation =
           workflow.canvas?.operation ?? workflow.operationVersion?.operation;

  static void checkModelEdit(
    LocalImageModel model,
    ModelSwitchOutcome outcome,
  ) {
    if (outcome.ok) return;
    final conflicts = outcome.details['blocking_conflicts'];
    if (outcome.code == 'model_switch_conflict' &&
        conflicts is List<Map<String, Object?>> &&
        conflicts.isNotEmpty &&
        conflicts.every(
          (conflict) => conflict['reason'] == 'explicit_parameter_incompatible',
        )) {
      throw GenerationParameterRejection(
        model,
        conflicts.first['field'] as String,
        outcome.message!,
        constraints: {'conflicts': conflicts},
      );
    }
    throw FormatException(outcome.message!);
  }

  final String code, model, field;
  final String? operation;
  final Map<String, Object?> constraints;
  Map<String, Object?> get details => {
    'model': model,
    if (operation != null) 'operation': operation,
    'field': field,
    ...constraints,
  };
  @override
  final String message;
  @override
  int? get offset => null;
  @override
  Object? get source => null;
  @override
  String toString() => message;
}
