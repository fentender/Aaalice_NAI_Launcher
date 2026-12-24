import '../../infrastructure/gateway/local_image_api.dart';
import '../creation/domain/creation_parameters.dart';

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
