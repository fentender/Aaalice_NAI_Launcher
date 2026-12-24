import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../../infrastructure/platform/image_file_picker.dart';
import '../../../../../design_system/layouts/adaptive_presenter.dart';
import '../../../../../design_system/layouts/content_sized_adaptive_form.dart';
import '../../../../../shared/utils/localization_extension.dart';
import '../../../providers/generation/local_workflow_draft.dart';
import '../../../utils/nai_resolution_adapter.dart';
import '../../../providers/image_generation_provider.dart';
import '../../../../../design_system/feedback/app_toast.dart';
import '../../../../../design_system/components/themed_dropdown.dart';
import 'generation_param_sections.dart';

/// 在画布参数面板中编辑工作流未绑定到画布的字段。
class LocalWorkflowForm extends ConsumerStatefulWidget {
  const LocalWorkflowForm({
    super.key,
    required this.draft,
    this.supplemental = false,
  });
  final bool supplemental;

  final LocalWorkflowDraft draft;

  static Future<void> openVideoSettings(
    BuildContext context,
    LocalWorkflowDraft draft,
  ) => AdaptivePresenter.showForm<void>(
    context: context,
    title: context.l10n.registry_videoSettings,
    dialogWidth: 540,
    builder: (_, scroll) => ContentSizedAdaptiveForm(
      scrollController: scroll,
      content: [LocalWorkflowForm(draft: draft)],
    ),
  );

  @override
  ConsumerState<LocalWorkflowForm> createState() => _LocalWorkflowFormState();
}

class _LocalWorkflowFormState extends ConsumerState<LocalWorkflowForm> {
  bool _advanced = false;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final inputs = widget.draft.editableFields.where(
      (field) =>
          !widget.supplemental ||
          field.count > 1 ||
          {'image', 'video', 'mask'}.contains(field.type),
    );
    final outputs = widget.draft.model.outputs;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 12,
      children: [
        if (widget.draft.model.fixedScale case final factor?)
          _dimensions(factor),
        for (final input in inputs.where((i) => !i.advanced)) _field(input),
        if (inputs.any((i) => i.advanced)) ...[
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: ParamSectionTitle(l.generation_advancedOptions),
            trailing: Icon(_advanced ? Icons.expand_less : Icons.expand_more),
            onTap: () => setState(() => _advanced = !_advanced),
          ),
          if (_advanced)
            for (final input in inputs.where((i) => i.advanced)) _field(input),
        ],
        if (outputs.length > 1) ...[
          ParamSectionTitle(l.workflowImport_outputSection),
          for (final output in outputs) _output(output),
        ],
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
      value: widget.draft.includesOutput(id),
      onChanged: (checked) =>
          setState(() => widget.draft.selectOutput(id, checked!)),
    );
  }

  Widget _field(LocalWorkflowField input) {
    final field = input.definition;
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

  Widget _dimensions(num factor) {
    final source = ref.watch(
      generationParamsNotifierProvider.select((p) => p.sourceImage),
    );
    final size = source == null
        ? null
        : NaiResolutionAdapter.readImageSize(source);
    return Text(
      size == null
          ? '$factor×'
          : '${size.$1} × ${size.$2} → ${(size.$1 * factor).round()} × ${(size.$2 * factor).round()}',
    );
  }

  Widget _control(LocalWorkflowField input, int index) {
    final value = input.valueAt(index);
    final fallback = input.defaultAt(index);
    if (input.definition
        case {
          'min': final num min,
          'max': final num max,
          'step': final num step,
        }
        when widget.draft.model.canvas?.operation == 'upscale' &&
            input.id == 'scale' &&
            step > 0 &&
            (max - min) / step <= 32) {
      final factor = num.tryParse((value ?? fallback).toString());

      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 6,
            children: [
              for (var i = 0; i <= ((max - min) / step).round(); i++)
                ChoiceChip(
                  label: Text('${min + i * step}×'),
                  selected: factor == min + i * step,
                  onSelected: (_) =>
                      setState(() => input.setValue(index, min + i * step)),
                ),
            ],
          ),
          if (factor != null) _dimensions(factor),
        ],
      );
    }
    switch (input.type) {
      case 'boolean':
        return Align(
          alignment: AlignmentDirectional.centerStart,
          child: Switch(
            value: (value ?? fallback ?? false) as bool,
            onChanged: (v) => setState(() => input.setValue(index, v)),
          ),
        );
      case 'choice':
        final choices = (input.definition['choices'] as List).cast<String>();
        return ThemedDropdown<String>(
          value: (value ?? fallback) as String?,
          hintText: context.l10n.common_select,
          items: [
            for (final choice in choices)
              DropdownMenuItem(
                value: choice,
                child: Text(choice, overflow: TextOverflow.ellipsis),
              ),
          ],
          onChanged: (v) => setState(() => input.setValue(index, v)),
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
              input.setValue(index, !text && raw.trim().isEmpty ? null : raw),
        );
    }
  }

  Widget _mediaInput(LocalWorkflowField input, int index) {
    final l = context.l10n;
    final bytes = input.valueAt(index) as Uint8List?;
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
        if (input.filenameAt(index) case final String filename) Text(filename),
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

  Future<void> _pick(LocalWorkflowField input, int index) async {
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

  void _setMedia(
    LocalWorkflowField input,
    int index,
    Uint8List? bytes, [
    String? name,
  ]) => setState(() => widget.draft.setMedia(input, index, bytes, name));
}
