import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../design_system/collection_controls.dart';
import '../../../../design_system/components/compact_icon_button.dart';
import '../../../../design_system/components/themed_slider.dart';
import '../../../../design_system/feedback/app_toast.dart';
import '../../../../design_system/layouts/adaptive_presenter.dart';
import '../../../../shared/utils/localization_extension.dart';
import '../../../../infrastructure/gateway/local_composition.dart';
import '../../../../infrastructure/gateway/local_model_resource.dart';
import '../../../creation/application/canvas_model_operations.dart';
import '../../../creation/presentation/condition_feedback.dart';
import '../../../generation/providers/generation/local_generation_controller.dart';
import '../../../model_catalog/screens/lora_recommendations.dart';
import '../../../model_catalog/screens/model_showroom.dart';
import 'normal_canvas_images.dart';

Future<bool> openCanvasLoraPicker(
  BuildContext context, {
  Future<LocalReference?> Function(BuildContext)? pickSubject,
}) async {
  final operations = ProviderScope.containerOf(
    context,
    listen: false,
  ).read(canvasModelOperationsProvider);
  final baseline = operations.beginEdit();
  return await AdaptivePresenter.showPanel<bool>(
        context: context,
        title: 'LoRA',
        dialogWidth: 640,
        initialChildSize: .9,
        builder: (_, scroll) => _CanvasLoraPicker(
          operations: operations,
          baseline: baseline,
          pickSubject: pickSubject,
          scroll: scroll,
        ),
      ) ??
      false;
}

class _CanvasLoraPicker extends ConsumerStatefulWidget {
  const _CanvasLoraPicker({
    required this.operations,
    required this.baseline,
    required this.pickSubject,
    required this.scroll,
  });

  final CanvasModelOperations operations;
  final CanvasModelEdit baseline;
  final Future<LocalReference?> Function(BuildContext)? pickSubject;
  final ScrollController scroll;

  @override
  ConsumerState<_CanvasLoraPicker> createState() => _CanvasLoraPickerState();
}

class _CanvasLoraPickerState extends ConsumerState<_CanvasLoraPicker> {
  final _search = TextEditingController();
  late final _selected = [...widget.baseline.selectedLoras];
  late final _suggestions = widget.operations.loraSuggestionsFor(
    widget.baseline,
  );
  LocalReference? _subject;
  bool _applying = false;
  bool _picking = false;

  List<CreationLoraChoice> get _choices => widget.operations.loraChoices(
    widget.baseline,
    selections: _selected,
    subject: _subject,
  );

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _confirm() async {
    setState(() => _applying = true);
    try {
      final route = ModalRoute.of(context);
      final result = await widget.operations.applyLoras(
        baseline: widget.baseline,
        selections: _selected,
        suggestions: _suggestions,
        subject: _subject,
        current: () => mounted && route?.isCurrent == true,
      );
      if (!mounted || route?.isCurrent != true) return;
      if (result.status == CreationEditStatus.applied) {
        Navigator.of(context).pop(true);
      } else {
        AppToast.warning(
          context,
          result.localizedReason(context.l10n) ??
              context.l10n.showroom_unsupported,
        );
      }
    } finally {
      if (mounted) setState(() => _applying = false);
    }
  }

  Future<void> _add(CreationLoraChoice choice) async {
    if (_selected.any((entry) => entry.id == choice.id)) return;
    if (choice.requiredRole == 'subject') {
      if (_picking) return;
      final pick =
          widget.pickSubject ??
          (context) => pickCanvasSubjectReference(context, ref);
      setState(() => _picking = true);
      final LocalReference? reference;
      try {
        reference = await pick(context);
      } finally {
        if (mounted) setState(() => _picking = false);
      }
      if (!mounted || reference == null) return;
      setState(() => _subject = reference);
      choice = _choices.firstWhere((candidate) => candidate.id == choice.id);
    }
    if (!choice.canAdd) return;
    final option = choice.option!;
    setState(() {
      _selected.add(
        LoraSelection(
          LocalLora(
            option.id,
            option.initial,
            option.clip ? option.initial : null,
            resourceId: option.resourceId,
            resourceVersion: option.resourceVersion,
          ),
        ),
      );
    });
  }

  void _move(int index, int change) => setState(() {
    final item = _selected.removeAt(index);
    _selected.insert(index + change, item);
  });

  void _replace(int index, {bool? enabled, num? model, num? clip}) {
    final saved = _selected[index];
    setState(() {
      _selected[index] = LoraSelection(
        LocalLora(
          saved.id,
          model ?? saved.modelStrength,
          clip ?? saved.clipStrength,
          resourceId: saved.configuration.resourceId,
          resourceVersion: saved.configuration.resourceVersion,
        ),
        enabled: enabled ?? saved.enabled,
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final computer = ref.watch(localGenerationProvider);
    final resources = {
      for (final resource in computer.registry) resource.id: resource,
    };
    final choices = {for (final choice in _choices) choice.id: choice};
    final selectedIds = _selected.map((item) => item.id).toSet();
    final query = _search.text.trim().toLowerCase();
    final candidates = choices.values.where((choice) {
      final option = choice.option;
      final resource = resources[option?.resourceId ?? choice.id];
      return option != null &&
          (choice.canAdd ||
              choice.requiredRole == 'subject' ||
              selectedIds.contains(choice.id)) &&
          (option.name.toLowerCase().contains(query) ||
              (resource?.loraProfile?.displayName.toLowerCase().contains(
                    query,
                  ) ??
                  false) ||
              (resource?.recommendations?.triggerWords ?? const <String>[]).any(
                (phrase) => phrase.toLowerCase().contains(query),
              ));
    }).toList();
    final model = widget.baseline.selection;
    return Column(
      children: [
        Expanded(
          child: CustomScrollView(
            controller: widget.scroll,
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            slivers: [
              SliverPadding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                sliver: SliverList.list(
                  children: [
                    Text(
                      computer.canvasChoices[model] ?? model ?? l.studio_models,
                    ),
                    Text(
                      l.loraPicker_selectedCount(
                        _selected.length,
                        _selected.where((item) => item.enabled).length,
                      ),
                    ),
                    if (!computer.connected) Text(l.showroom_cachedOffline),
                    for (var index = 0; index < _selected.length; index++)
                      _selectedRow(
                        index,
                        choices[_selected[index].id],
                        resources[_selected[index].configuration.resourceId ??
                            choices[_selected[index].id]?.option?.resourceId ??
                            _selected[index].id],
                      ),
                    const Divider(),
                    CollectionSearchField(
                      controller: _search,
                      hintText: l.registry_searchLora,
                      clearTooltip: l.common_clear,
                      onChanged: (_) => setState(() {}),
                    ),
                  ],
                ),
              ),
              if (candidates.isEmpty)
                SliverToBoxAdapter(
                  child: ListTile(title: Text(l.showroom_empty)),
                )
              else
                SliverPadding(
                  padding: const EdgeInsets.all(12),
                  sliver: SliverGrid.builder(
                    gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
                      maxCrossAxisExtent: 160,
                      mainAxisExtent:
                          80 + MediaQuery.textScalerOf(context).scale(14) * 3,
                      crossAxisSpacing: 6,
                      mainAxisSpacing: 6,
                    ),
                    itemCount: candidates.length,
                    itemBuilder: (context, index) {
                      final choice = candidates[index];
                      final selected = selectedIds.contains(choice.id);
                      return OutlinedButton(
                        onPressed: selected || _applying || _picking
                            ? null
                            : () => _add(choice),
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            if (resources[choice.option?.resourceId ??
                                    choice.id]
                                case final resource?)
                              SizedBox(
                                height: 48,
                                child: LoraShowroomThumbnail(
                                  resource: resource,
                                ),
                              )
                            else
                              const Icon(Icons.add_photo_alternate_outlined),
                            Text(
                              selected
                                  ? '✓ ${choice.option!.name}'
                                  : choice.option!.name,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              textAlign: TextAlign.center,
                            ),
                            if (!selected && choice.requiredRole == 'subject')
                              Text(
                                l.loraPicker_addSubject,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                              ),
                          ],
                        ),
                      );
                    },
                  ),
                ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 6, 12, 12),
          child: Wrap(
            alignment: WrapAlignment.end,
            spacing: 8,
            children: [
              TextButton(
                onPressed: _applying ? null : () => Navigator.pop(context),
                child: Text(l.common_cancel),
              ),
              FilledButton(
                onPressed: _applying || _picking || !computer.connected
                    ? null
                    : _confirm,
                child: Text(l.common_confirm),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _selectedRow(
    int index,
    CreationLoraChoice? choice,
    LocalModelResource? resource,
  ) {
    final l = context.l10n;
    final entry = _selected[index];
    final option = choice?.option;
    final tips = _suggestions.forLora(entry.id);
    final name =
        resource?.loraProfile?.displayName ?? resource?.name ?? option?.name;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SwitchListTile(
              value: entry.enabled,
              title: Text(
                name == null ||
                        name.trim().isEmpty ||
                        name == entry.id ||
                        name == entry.configuration.resourceId
                    ? l.resourceShowroom_lora
                    : name,
              ),
              subtitle: switch (choice) {
                null || CreationLoraChoice(option: null) => Text(
                  l.loraPicker_unavailable,
                ),
                CreationLoraChoice(resourceChange: final error?) => Text(
                  conditionFeedback(l, error),
                ),
                CreationLoraChoice(reason: final reason?) => Text(reason),
                _ => null,
              },
              onChanged: _applying || (!entry.enabled && choice?.canAdd != true)
                  ? null
                  : (value) => _replace(index, enabled: value),
            ),
            if (option != null && option.max > option.min) ...[
              _strength(
                l.composition_modelStrength,
                entry.modelStrength,
                option,
                (value) => _replace(index, model: value),
              ),
              if (entry.clipStrength case final clip?)
                _strength(
                  l.composition_clipStrength,
                  clip,
                  option,
                  (value) => _replace(index, clip: value),
                ),
            ],
            Wrap(
              alignment: WrapAlignment.end,
              children: [
                CompactIconButton(
                  icon: Icons.arrow_upward,
                  tooltip: l.tagMode_movePrevious,
                  onPressed: index == 0 || _applying
                      ? null
                      : () => _move(index, -1),
                ),
                CompactIconButton(
                  icon: Icons.arrow_downward,
                  tooltip: l.tagMode_moveNext,
                  onPressed: index + 1 == _selected.length || _applying
                      ? null
                      : () => _move(index, 1),
                ),
                CompactIconButton(
                  icon: Icons.remove_circle_outline,
                  tooltip: l.common_delete,
                  onPressed: _applying
                      ? null
                      : () => setState(() {
                          _suggestions.remove(entry.id);
                          _selected.removeAt(index);
                        }),
                ),
              ],
            ),
            if (tips != null)
              LoraRecommendationPanel(
                id: entry.id,
                tips: tips,
                editor: (selection: _suggestions, update: setState),
                useStrength: option == null
                    ? null
                    : (strength) {
                        if (option.accepts(strength)) {
                          _replace(index, model: strength);
                        }
                      },
              ),
          ],
        ),
      ),
    );
  }

  Widget _strength(
    String label,
    num strength,
    LocalConditionOption option,
    ValueChanged<double> apply,
  ) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text('$label · ${strength.toStringAsFixed(2)}'),
      NamedSlider(
        label: label,
        valueText: (value) => value.toStringAsFixed(2),
        min: option.min.toDouble(),
        max: option.max.toDouble(),
        value: strength.clamp(option.min, option.max).toDouble(),
        onChanged: _applying ? null : apply,
      ),
    ],
  );
}

Future<LocalConditionOption?> pickLora(
  BuildContext context,
  List<LocalConditionOption> options,
) => AdaptivePresenter.showPicker<LocalConditionOption>(
  context: context,
  width: 540,
  builder: (_, scroll) => _LoraPicker(options: options, scroll: scroll),
);

String loraRequirements(BuildContext context, LocalConditionOption option) {
  final l = context.l10n;
  final stage = switch (option.stage) {
    'high' => l.registry_highNoise,
    'low' => l.registry_lowNoise,
    'both' => l.registry_bothStages,
    _ => null,
  };
  return [
    if (stage != null) stage,
    if (option.requiredRole == 'subject') l.registry_faceReference,
  ].join(' · ');
}

class _LoraPicker extends StatefulWidget {
  const _LoraPicker({required this.options, required this.scroll});
  final List<LocalConditionOption> options;
  final ScrollController scroll;

  @override
  State<_LoraPicker> createState() => _LoraPickerState();
}

class _LoraPickerState extends State<_LoraPicker> {
  final _search = TextEditingController();
  String _query = '';

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final matches = widget.options
        .where(
          (option) =>
              option.name.toLowerCase().contains(_query) ||
              option.id.toLowerCase().contains(_query),
        )
        .toList();
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.all(12),
          child: CollectionSearchField(
            labelText: l.registry_searchLora,
            hintText: l.registry_searchLora,
            clearTooltip: l.common_clear,
            controller: _search,
            onChanged: (value) =>
                setState(() => _query = value.trim().toLowerCase()),
          ),
        ),
        Expanded(
          child: ListView.builder(
            controller: widget.scroll,
            itemCount: matches.isEmpty ? 1 : matches.length,
            itemBuilder: (context, index) {
              if (matches.isEmpty) {
                return ListTile(title: Text(l.showroom_empty));
              }
              final option = matches[index];
              final hint = loraRequirements(context, option);
              return ListTile(
                title: Text(option.name),
                subtitle: hint.isEmpty ? null : Text(hint),
                onTap: () => Navigator.pop(context, option),
              );
            },
          ),
        ),
      ],
    );
  }
}
