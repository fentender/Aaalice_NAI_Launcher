import 'dart:convert';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/platform/image_file_picker.dart';
import '../../../../core/utils/localization_extension.dart';
import '../../../../data/datasources/remote/local_image_api.dart';
import '../../../providers/image_generation_provider.dart';
import '../../../widgets/common/app_toast.dart';
import 'generation_param_sections.dart';

/// 按工作流声明建立独立编辑状态。未修改的可选值由电脑应用默认值。
class LocalWorkflowForm extends ConsumerStatefulWidget {
  const LocalWorkflowForm({
    super.key,
    required this.model,
    required this.onSubmit,
  });

  final LocalImageModel model;
  final void Function(Map<String, dynamic>, List<String>?) onSubmit;

  @override
  ConsumerState<LocalWorkflowForm> createState() => _LocalWorkflowFormState();
}

class _LocalWorkflowFormState extends ConsumerState<LocalWorkflowForm> {
  final _inputs = <_Input>[];
  final _outputs = <String>{};
  bool _advanced = false;

  @override
  void initState() {
    super.initState();
    for (final field in widget.model.inputs) {
      if (field['display'] == 'hidden') continue;
      final input = _Input(field);
      if (input.id == 'prompt' &&
          input.type == 'text' &&
          input.required &&
          input.count == 1) {
        input.values[0] = ref.read(generationParamsNotifierProvider).prompt;
      }
      _inputs.add(input);
    }
    for (final output in widget.model.outputs) {
      if (output['default'] == true) _outputs.add(output['id'] as String);
    }
  }

  void _submit() {
    final inputs = <String, dynamic>{};
    for (final input in _inputs) {
      try {
        final value = input.submission();
        if (value != null) inputs[input.id] = value;
      } on FormatException {
        if (input.advanced) setState(() => _advanced = true);
        AppToast.warning(
          context,
          '${input.name} · ${context.l10n.localImage_invalid}',
        );
        return;
      }
    }

    final useDefaults = widget.model.outputs.every(
      (output) => _outputs.contains(output['id']) == output['default'],
    );
    widget.onSubmit(inputs, useDefaults ? null : _outputs.toList());
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 12,
      children: [
        for (final input in _inputs.where((i) => !i.advanced)) _field(input),
        if (_inputs.any((i) => i.advanced)) ...[
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: ParamSectionTitle(l.generation_advancedOptions),
            trailing: Icon(_advanced ? Icons.expand_less : Icons.expand_more),
            onTap: () => setState(() => _advanced = !_advanced),
          ),
          if (_advanced)
            for (final input in _inputs.where((i) => i.advanced)) _field(input),
        ],
        if (widget.model.outputs.length > 1) ...[
          ParamSectionTitle(l.workflowImport_outputSection),
          for (final output in widget.model.outputs) _output(output),
        ],
        FilledButton.icon(
          onPressed: _outputs.isEmpty ? null : _submit,
          icon: const Icon(Icons.auto_awesome),
          label: Text(l.localImage_title),
        ),
      ],
    );
  }

  Widget _output(Map<String, dynamic> output) {
    final id = output['id'] as String;
    final description = output['description'] as String;
    return CheckboxListTile(
      contentPadding: EdgeInsets.zero,
      title: Text(output['name'] as String),
      subtitle: description.isEmpty ? null : Text(description),
      value: _outputs.contains(id),
      onChanged: (checked) => setState(() {
        if (checked!) {
          _outputs.add(id);
        } else {
          _outputs.remove(id);
        }
      }),
    );
  }

  Widget _field(_Input input) {
    final field = input.field;
    final description = field['description'] as String;
    final hints = [
      if (field['min'] case final num min)
        '${field['exclusive_min'] == true ? '>' : '≥'} $min',
      if (field['max'] case final num max) '≤ $max',
      if (field['step'] case final num step) 'Δ $step',
      if (field['random_seed'] == true)
        '-1 = ${context.l10n.generation_seedRandom}',
    ];
    return Column(
      key: ObjectKey(input),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 6,
      children: [
        Text('${input.name}${input.required ? ' *' : ''}'),
        if (description.isNotEmpty || hints.isNotEmpty)
          Text(
            [if (description.isNotEmpty) description, ...hints].join(' · '),
            style: Theme.of(context).textTheme.bodySmall,
          ),
        for (var index = 0; index < input.count; index++) ...[
          if (input.count > 1) Text('${index + 1} / ${input.count}'),
          _control(input, index),
        ],
      ],
    );
  }

  Widget _control(_Input input, int index) {
    final value = input.values[index];
    final fallback = input.defaultAt(index);
    switch (input.type) {
      case 'boolean':
        return Align(
          alignment: AlignmentDirectional.centerStart,
          child: Switch(
            value: (value ?? fallback ?? false) as bool,
            onChanged: (v) => setState(() => input.values[index] = v),
          ),
        );
      case 'choice':
        final choices = (input.field['choices'] as List).cast<String>();
        return DropdownButton<String>(
          value: (value ?? fallback) as String?,
          isExpanded: true,
          itemHeight: null,
          hint: Text(context.l10n.common_select),
          items: [
            for (final choice in choices)
              DropdownMenuItem(value: choice, child: Text(choice)),
          ],
          onChanged: (v) => setState(() => input.values[index] = v),
        );
      case 'image':
      case 'mask':
      case 'video':
        return _mediaInput(input, index);
      default:
        final text = input.type == 'text';
        return TextFormField(
          initialValue: value?.toString(),
          decoration: InputDecoration(hintText: fallback?.toString()),
          keyboardType: text
              ? TextInputType.multiline
              : TextInputType.numberWithOptions(
                  signed: true,
                  decimal: input.type == 'number',
                ),
          minLines: text ? 2 : 1,
          maxLines: text ? 6 : 1,
          onChanged: (raw) =>
              input.values[index] = !text && raw.trim().isEmpty ? null : raw,
        );
    }
  }

  Widget _mediaInput(_Input input, int index) {
    final l = context.l10n;
    final bytes = input.values[index] as Uint8List?;
    final current = ref.watch(
      imageGenerationNotifierProvider.select(
        (state) => state.currentImages.firstOrNull?.bytes,
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 6,
      children: [
        if (bytes != null && input.type != 'video')
          Image.memory(bytes, height: 120),
        if (input.files[index] case final String filename) Text(filename),
        Wrap(
          spacing: 8,
          children: [
            FilledButton.tonalIcon(
              onPressed: () => _pick(input, index),
              icon: Icon(
                input.type == 'video'
                    ? Icons.video_library
                    : Icons.photo_library,
              ),
              label: Text(
                input.type == 'video'
                    ? l.common_select
                    : bytes == null
                    ? l.img2img_uploadImage
                    : l.img2img_changeImage,
              ),
            ),
            if (input.type == 'image' && current != null)
              TextButton(
                onPressed: () => _setMedia(input, index, current),
                child: Text(l.localImage_current),
              ),
            if (bytes != null)
              TextButton(
                onPressed: () => _setMedia(input, index, null),
                child: Text(l.common_clear),
              ),
          ],
        ),
      ],
    );
  }

  Future<void> _pick(_Input input, int index) async {
    try {
      final result = input.type == 'video'
          ? await FilePicker.platform.pickFiles(
              type: FileType.custom,
              allowedExtensions: ['mp4', 'webm'],
              withData: true,
            )
          : await pickImageFiles(withData: true);
      if (!mounted || result == null) return;
      final file = result.files.single;
      _setMedia(input, index, file.bytes!, file.name);
    } on PlatformException catch (e) {
      if (mounted) {
        AppToast.error(context, context.l10n.comfyWorkflow_pickImageFailed(e));
      }
    }
  }

  void _setMedia(_Input input, int index, Uint8List? bytes, [String? name]) {
    setState(() {
      input.values[index] = bytes;
      input.files[index] = name;
      // 只有配置明确关联的蒙版随原图一起重置。
      for (final mask in _inputs) {
        if (mask.type == 'mask' && mask.field['same_size_as'] == input.id) {
          mask.values[index] = null;
          mask.files.remove(index);
        }
      }
    });
  }
}

/// 固定数量的输入按绑定顺序提交。标量的默认值可用于补全多值输入。
class _Input {
  _Input(this.field) {
    values = List<Object?>.filled(count, null);
  }

  final Map<String, dynamic> field;
  late final List<Object?> values;
  final files = <int, String?>{};

  String get id => field['id'] as String;
  String get name => field['name'] as String;
  String get type => field['type'] as String;
  int get count => field['count'] as int? ?? 1;
  bool get required => field['required'] as bool;
  bool get advanced => field['display'] == 'advanced';

  Object? defaultAt(int index) {
    final initial = field['default'];
    return initial is List ? initial[index] : initial;
  }

  Object? submission() {
    if (!required && values.every((value) => value == null)) return null;
    final items = <Object>[];
    for (var i = 0; i < count; i++) {
      final value = values[i] ?? defaultAt(i);
      final item = switch (type) {
        'boolean' => value ?? false,
        'integer' => int.tryParse(value.toString()),
        'number' => double.tryParse(value.toString()),
        'image' ||
        'mask' ||
        'video' => value is Uint8List ? {'base64': base64Encode(value)} : null,
        _ => value,
      };
      if (item == null ||
          (item is String && required && item.trim().isEmpty) ||
          (item is num && !item.isFinite)) {
        throw FormatException(id);
      }
      items.add(item);
    }
    return count == 1 ? items.single : items;
  }
}
