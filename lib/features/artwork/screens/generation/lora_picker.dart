import 'package:flutter/material.dart';

import '../../../../design_system/collection_controls.dart';
import '../../../../design_system/layouts/adaptive_presenter.dart';
import '../../../../shared/utils/localization_extension.dart';
import '../../../../infrastructure/gateway/local_composition.dart';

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
