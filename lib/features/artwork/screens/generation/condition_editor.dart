import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../../../../design_system/layouts/adaptive_presenter.dart';
import '../../../../design_system/layouts/content_sized_adaptive_form.dart';
import '../../../../design_system/components/themed_button.dart';
import '../../../../shared/utils/localization_extension.dart';
import '../../../../design_system/components/themed_dropdown.dart';
import '../../../../infrastructure/gateway/local_composition.dart';
import '../../../../infrastructure/gateway/local_image_api.dart';
import '../../../../infrastructure/gateway/local_model_resource.dart';
import '../../../creation/domain/creation_parameters.dart';
import '../../../creation/domain/lora_selection.dart';
import '../../../generation/providers/generation/local_workflow_draft.dart';
import '../../../generation/providers/generation/lora_suggestions.dart';
import '../../../model_catalog/screens/lora_recommendations.dart';
import 'reference_images.dart';
import 'lora_picker.dart';

class GenerationConditionsButton extends StatelessWidget {
  const GenerationConditionsButton({super.key, required this.onPressed});

  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) => ThemedButton(
    style: ThemedButtonStyle.text,
    onPressed: onPressed,
    icon: const Icon(Icons.tune),
    label: Text(context.l10n.composition_title),
  );
}

/// 只计算一次编辑产生的改动，由画布或作品校验目标后应用。
final class GenerationConditionEdits {
  const GenerationConditionEdits(this.conditions, this.suggestions, this.loras);

  final LocalConditions conditions;
  final LoraSuggestions suggestions;
  final List<LoraSelection>? loras;
}

typedef _ConditionDraft = ({
  LocalConditions conditions,
  List<LoraSelection>? loras,
});

Future<GenerationConditionEdits?> prepareConditionEdits(
  BuildContext context,
  LocalImageModel? model,
  List<LocalImageModel> catalog,
  LocalConditions current, {
  required Iterable<LocalModelResource> resources,
  required CreationParameters? parameters,
  List<LoraSelection>? selections,
}) async {
  final suggestions = LoraSuggestions(
    resources,
    parameters,
    options: model?.composition?.loras.values ?? const [],
  );
  final edited = await _openConditionEditor(
    context,
    model,
    catalog,
    current,
    suggestions: suggestions,
    selections: selections,
  );
  return edited == null
      ? null
      : GenerationConditionEdits(
          edited.conditions.frozen(),
          suggestions,
          edited.loras,
        );
}

Future<LocalConditions?> editConditions(
  BuildContext context,
  LocalImageModel? model,
  List<LocalImageModel> catalog,
  LocalConditions current, {
  LoraSuggestions? suggestions,
}) async => (await _openConditionEditor(
  context,
  model,
  catalog,
  current,
  suggestions: suggestions,
))?.conditions;

Future<_ConditionDraft?> _openConditionEditor(
  BuildContext context,
  LocalImageModel? model,
  List<LocalImageModel> catalog,
  LocalConditions current, {
  LoraSuggestions? suggestions,
  List<LoraSelection>? selections,
}) => AdaptivePresenter.showForm<_ConditionDraft>(
  context: context,
  title: context.l10n.composition_title,
  dialogWidth: 540,
  builder: (_, scroll) => _ConditionEditor(
    model: model,
    catalog: catalog,
    initial: current,
    suggestions: suggestions,
    selections: selections,
    scroll: scroll,
  ),
);

class _ConditionEditor extends ConsumerStatefulWidget {
  const _ConditionEditor({
    required this.model,
    required this.catalog,
    required this.initial,
    required this.suggestions,
    required this.selections,
    required this.scroll,
  });

  final LocalImageModel? model;
  final List<LocalImageModel> catalog;
  final LocalConditions initial;
  final LoraSuggestions? suggestions;
  final List<LoraSelection>? selections;
  final ScrollController scroll;

  @override
  ConsumerState<_ConditionEditor> createState() => _ConditionEditorState();
}

class _ConditionEditorState extends ConsumerState<_ConditionEditor> {
  late final references = widget.initial.references.toList();
  late final loras =
      widget.selections?.map((item) => item.configuration).toList() ??
      widget.initial.loras.toList();
  late final _paused = {
    for (final item in widget.selections ?? const <LoraSelection>[])
      if (!item.enabled) item.id,
  };
  final _modelStrengths = <String, TextEditingController>{};
  late String? upscaler = widget.initial.upscaler;
  late Map<String, Object?> settings = {...widget.initial.upscaleInputs};
  LocalComposition? get capability => widget.model?.composition;

  LocalConditions get value => LocalConditions(
    references: List.unmodifiable(references),
    loras: List.unmodifiable(loras.where((item) => !_paused.contains(item.id))),
    upscaler: upscaler,
    upscaleInputs: Map.unmodifiable(settings),
  );

  // 允许保存待补图的草稿。编辑数字时的 NaN 和无穷值不能进入可持久化的作品。
  bool get _numbersComplete =>
      references.every((r) => r.strength.isFinite) &&
      loras.every((l) => l.model.isFinite && (l.clip?.isFinite ?? true)) &&
      settings.values.whereType<num>().every((v) => v.isFinite);

  @override
  void dispose() {
    for (final controller in _modelStrengths.values) {
      controller.dispose();
    }
    super.dispose();
  }

  Future<void> _pickImage([LocalReference? previous]) async {
    final selected = await pickReferences(
      ref,
      limit: 1,
      current: const [],
      stillCurrent: () => mounted,
    );
    if (!mounted || selected == null) return;
    setState(() {
      if (previous != null) {
        references[references.indexOf(previous)] = LocalReference(
          previous.id,
          previous.role,
          previous.strength,
          selected.single,
        );
      } else {
        final role = _availableRoles.first;
        references.add(
          LocalReference(
            const Uuid().v4(),
            role.id,
            role.initial,
            selected.single,
          ),
        );
      }
    });
  }

  Iterable<LocalConditionOption> get _availableRoles =>
      (capability?.roles.values ?? const <LocalConditionOption>[]).where(
        (role) =>
            references.where((r) => r.role == role.id).length < role.limit,
      );

  List<LocalConditionOption> get _availableLoras {
    final selected = loras.map((item) => item.id).toSet();
    final hasFaceId = selected.any(
      (id) =>
          !_paused.contains(id) &&
          capability?.loras[id]?.requiredRole == 'subject',
    );
    return [
      for (final option
          in capability?.loras.values ?? const <LocalConditionOption>[])
        if (!selected.contains(option.id) &&
            !(hasFaceId && option.requiredRole == 'subject'))
          option,
    ];
  }

  Future<void> _addLora(List<LocalConditionOption> choices) async {
    final option = await pickLora(context, choices);
    if (!mounted || option == null) return;
    setState(
      () => loras.add(
        LocalLora(
          option.id,
          option.initial,
          option.clip ? option.initial : null,
          resourceId: option.resourceId,
          resourceVersion: option.resourceVersion,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final model = widget.model;
    final loraChoices = _availableLoras;
    final conflict =
        value.conflict(capability) ??
        (model == null ? null : upscaleConflict(model, value, widget.catalog));
    return ContentSizedAdaptiveForm(
      scrollController: widget.scroll,
      content: [
        if (conflict != null)
          Text(
            conflict,
            style: TextStyle(color: Theme.of(context).colorScheme.error),
          ),
        for (final (index, image) in references.indexed)
          _reference(index, image),
        TextButton.icon(
          onPressed:
              references.length < (capability?.referenceLimit ?? 0) &&
                  _availableRoles.isNotEmpty
              ? _pickImage
              : null,
          icon: const Icon(Icons.add_photo_alternate_outlined),
          label: Text(l.composition_addReference),
        ),
        for (final (index, lora) in loras.indexed) _lora(index, lora),
        if (loraChoices.isNotEmpty &&
            value.loras.length < capability!.loraLimit)
          ThemedButton(
            style: ThemedButtonStyle.text,
            onPressed: () => _addLora(loraChoices),
            icon: const Icon(Icons.add),
            label: Text(l.composition_addLora),
          ),
        ..._upscaleControls(model),
      ],
      footer: Align(
        alignment: AlignmentDirectional.centerEnd,
        child: Wrap(
          spacing: 8,
          children: [
            ThemedButton(
              style: ThemedButtonStyle.text,
              onPressed: () => Navigator.pop(context),
              label: Text(l.common_cancel),
            ),
            ThemedButton(
              onPressed: _numbersComplete
                  ? () => Navigator.pop(context, (
                      conditions: value,
                      loras: widget.selections == null
                          ? null
                          : List<LoraSelection>.unmodifiable([
                              for (final item in loras)
                                LoraSelection(
                                  item,
                                  enabled: !_paused.contains(item.id),
                                ),
                            ]),
                    ))
                  : null,
              label: Text(l.common_apply),
            ),
          ],
        ),
      ),
    );
  }

  Widget _reference(int index, LocalReference image) {
    final l = context.l10n;
    final roles = capability?.roles ?? const <String, LocalConditionOption>{};
    final choice = roles[image.role];
    return Column(
      key: ValueKey(image.id),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 8,
      children: [
        if (image.image case final Uint8List bytes)
          ReferenceStrip(
            images: [bytes],
            startIndex: index,
            onRemove: (_) => setState(() => references.removeAt(index)),
            onReplace: (_) => _pickImage(image),
          )
        else
          TextButton(
            onPressed: () => _pickImage(image),
            child: Text(l.composition_selectImage),
          ),
        _choice(
          l.composition_role,
          image.role,
          {
            for (final role in [..._availableRoles, if (choice != null) choice])
              role.id: role.name,
          },
          (id) {
            final role = roles[id]!;
            setState(
              () => references[index] = LocalReference(
                image.id,
                id,
                role.initial,
                image.image,
              ),
            );
          },
        ),
        _strength(l.composition_strength, image.strength, choice, (strength) {
          setState(
            () => references[index] = LocalReference(
              image.id,
              image.role,
              strength,
              image.image,
            ),
          );
        }),
        _order(references, index, remove: image.image is! Uint8List),
      ],
    );
  }

  Widget _lora(int index, LocalLora lora) {
    final l = context.l10n;
    final option = capability?.loras[lora.id];
    final paused = _paused.contains(lora.id);
    final selection = widget.suggestions;
    final tips = selection?.forLora(lora.id);
    final controller = _modelStrengths.putIfAbsent(
      lora.id,
      () => TextEditingController(text: lora.model.toString()),
    );
    void changeStrength(num strength) => setState(
      () => loras[index] = LocalLora(
        lora.id,
        strength,
        lora.clip,
        resourceId: lora.resourceId,
        resourceVersion: lora.resourceVersion,
      ),
    );
    final requirements = option == null
        ? ''
        : loraRequirements(context, option);
    return Column(
      key: ValueKey(lora.id),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 8,
      children: [
        if (widget.selections == null)
          Text(
            option?.name ?? lora.id,
            style: Theme.of(context).textTheme.titleSmall,
          )
        else
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(option?.name ?? lora.id),
            subtitle: Text(paused ? l.common_disabled : l.common_enabled),
            value: !paused,
            onChanged: (enabled) => setState(() {
              if (enabled) {
                _paused.remove(lora.id);
              } else {
                _paused.add(lora.id);
                selection?.remove(lora.id);
              }
            }),
          ),
        if (requirements.isNotEmpty) Text(requirements),
        _strength(
          l.composition_modelStrength,
          lora.model,
          option,
          changeStrength,
          controller: controller,
        ),
        if (option?.clip == true || lora.clip != null)
          _strength(l.composition_clipStrength, lora.clip, option, (strength) {
            setState(
              () => loras[index] = LocalLora(
                lora.id,
                lora.model,
                strength,
                resourceId: lora.resourceId,
                resourceVersion: lora.resourceVersion,
              ),
            );
          }),
        if (!paused && selection != null && tips != null && option != null)
          LoraRecommendationPanel(
            id: lora.id,
            tips: tips,
            editor: (selection: selection, update: setState),
            useStrength: tips.strength != null && option.accepts(tips.strength!)
                ? (value) {
                    controller.text = value.toString();
                    changeStrength(value);
                  }
                : null,
          ),
        _order(loras, index, remove: true),
      ],
    );
  }

  List<Widget> _upscaleControls(LocalImageModel? model) {
    final l = context.l10n;
    final options = model == null || capability == null
        ? const <LocalImageModel>[]
        : postUpscalers(model, widget.catalog);
    if (options.isEmpty && upscaler == null) return const [];
    final selected = options
        .where((item) => item.canvas!.model == upscaler)
        .singleOrNull;
    return [
      _choice(
        l.composition_postUpscale,
        upscaler ?? '',
        {
          '': l.common_disabled,
          for (final option in options)
            option.canvas!.model: option.canvas!.name,
        },
        (id) {
          if ((upscaler ?? '') == id) return;
          setState(() {
            upscaler = id.isEmpty ? null : id;
            settings = {};
          });
        },
      ),
      if (selected != null) ...[
        if (selected.fixedScale case final scale?) Text('$scale×'),
        for (final field in postUpscaleFields(selected))
          KeyedSubtree(
            // 普通编辑沿用同一组输入框，恢复默认值会替换整组 settings。
            key: ValueKey((upscaler, field['id'], settings)),
            child: _upscaleField(field),
          ),
        if (settings.isNotEmpty)
          TextButton(
            onPressed: () => setState(() => settings = {}),
            child: Text(l.composition_resetUpscale),
          ),
      ],
    ];
  }

  Widget _upscaleField(Map<String, dynamic> field) {
    final name = field['name'] as String;
    final id = field['id'] as String;
    final current = settings[id] ?? field['default'];
    void save(Object? value) => setState(() => settings[id] = value);
    return switch (field['type']) {
      'choice' => _choice(name, current as String?, {
        for (final item in (field['choices'] as List).cast<String>())
          item: item,
      }, save),
      'boolean' => SwitchListTile(
        contentPadding: EdgeInsets.zero,
        title: Text(name),
        value: current == true,
        onChanged: save,
      ),
      final type => TextFormField(
        initialValue: current?.toString(),
        keyboardType: type == 'text'
            ? TextInputType.text
            : const TextInputType.numberWithOptions(
                decimal: true,
                signed: true,
              ),
        decoration: InputDecoration(labelText: name),
        onChanged: (value) => save(switch (type) {
          'integer' => int.tryParse(value) ?? value,
          'number' => num.tryParse(value) ?? value,
          _ => value,
        }),
      ),
    };
  }

  Widget _choice(
    String title,
    String? selected,
    Map<String, String> options,
    ValueChanged<String> change,
  ) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Text(title),
      ThemedDropdown<String>(
        value: selected,
        items: [
          if (selected != null && !options.containsKey(selected))
            DropdownMenuItem(
              value: selected,
              enabled: false,
              child: Text(selected),
            ),
          for (final entry in options.entries)
            DropdownMenuItem(value: entry.key, child: Text(entry.value)),
        ],
        onChanged: options.isEmpty ? null : (value) => change(value!),
      ),
    ],
  );

  Widget _strength(
    String label,
    num? strength,
    LocalConditionOption? option,
    ValueChanged<num> change, {
    TextEditingController? controller,
  }) => TextFormField(
    key: ValueKey((label, option?.id)),
    controller: controller,
    initialValue: controller == null ? strength?.toString() : null,
    keyboardType: const TextInputType.numberWithOptions(
      decimal: true,
      signed: true,
    ),
    decoration: InputDecoration(
      labelText: label,
      helperText: option == null ? null : '${option.min} – ${option.max}',
    ),
    onChanged: (value) => change(num.tryParse(value) ?? double.nan),
  );

  Widget _order<T>(List<T> items, int index, {required bool remove}) {
    final l = context.l10n;
    void move(int to) =>
        setState(() => items.insert(to, items.removeAt(index)));
    return Wrap(
      children: [
        IconButton(
          tooltip: l.layer_moveUp,
          onPressed: index == 0 ? null : () => move(index - 1),
          icon: const Icon(Icons.arrow_upward),
        ),
        IconButton(
          tooltip: l.layer_moveDown,
          onPressed: index == items.length - 1 ? null : () => move(index + 1),
          icon: const Icon(Icons.arrow_downward),
        ),
        if (remove)
          IconButton(
            tooltip: l.common_delete,
            onPressed: () => setState(() {
              if (items.removeAt(index) case LocalLora(:final id)) {
                widget.suggestions?.remove(id);
                _paused.remove(id);
                _modelStrengths.remove(id)?.dispose();
              }
            }),
            icon: const Icon(Icons.close),
          ),
      ],
    );
  }
}
