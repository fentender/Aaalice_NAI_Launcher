import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../shared/utils/localization_extension.dart';
import '../../../shared/widgets/common/app_toast.dart';
import '../../generation/data/datasources/remote/local_model_resource.dart';
import '../../generation/providers/generation/lora_suggestions.dart';

/// 资源页只读，条件编辑器中的选择在外层确认前留在本次草稿内。
class LoraRecommendationPanel extends StatelessWidget {
  const LoraRecommendationPanel({
    super.key,
    required this.id,
    required this.tips,
    this.editor,
    this.useStrength,
  });

  final String id;
  final LoraRecommendations tips;
  final ({LoraSuggestions selection, StateSetter update})? editor;
  final ValueChanged<num>? useStrength;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final edit = editor;
    final source = Uri.tryParse(tips.sourceUrl ?? '');
    return ExpansionTile(
      key: PageStorageKey('lora-tips-$id'),
      tilePadding: EdgeInsets.zero,
      expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
      title: Text(l.lora_suggestions),
      children: [
        if (tips.baseModel case final base?)
          Text('${l.lora_baseModel} · $base'),
        if (tips.triggerWords.isNotEmpty) ...[
          Text(l.lora_triggers, style: Theme.of(context).textTheme.titleSmall),
          if (edit != null)
            Text(l.lora_hint, style: Theme.of(context).textTheme.bodySmall),
          for (final phrase in tips.triggerWords)
            if (edit == null)
              SelectableText(phrase, key: PageStorageKey(('phrase', phrase)))
            else
              _choice(
                phrase,
                edit.selection.hasTrigger(id, phrase),
                () =>
                    edit.update(() => edit.selection.toggleTrigger(id, phrase)),
              ),
        ],
        if (tips.strength case final strength?)
          if (useStrength == null)
            Text('${l.composition_modelStrength} · $strength')
          else
            TextButton(
              onPressed: () => useStrength!(strength),
              child: Text(
                '${l.common_apply} · ${l.composition_modelStrength} $strength',
              ),
            ),
        ..._settings(context),
        if (tips.description case final description?)
          ExpansionTile(
            key: const PageStorageKey('author-notes'),
            tilePadding: EdgeInsets.zero,
            title: Text(l.lora_notes),
            expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SelectableText(
                description,
                key: const PageStorageKey('notes-text'),
              ),
            ],
          ),
        if (source != null &&
            source.scheme == 'https' &&
            const {'civitai.com', 'huggingface.co'}.contains(source.host))
          TextButton.icon(
            onPressed: () async {
              final opened = await launchUrl(
                source,
                mode: LaunchMode.externalApplication,
              );
              if (!opened && context.mounted) {
                AppToast.warning(context, l.cannotOpenUrl);
              }
            },
            icon: const Icon(Icons.open_in_new),
            label: Text(l.lora_source),
          ),
      ],
    );
  }

  List<Widget> _settings(BuildContext context) {
    final l = context.l10n;
    final edit = editor;
    final labels = {
      'steps': l.generation_stepsLabel,
      'cfg': l.generation_cfgScaleLabel,
      'sampler': l.generation_sampler,
      'scheduler': l.lora_scheduler,
    };
    final fields = <Widget>[];
    var available = 0;
    for (final entry in tips.parameters.entries) {
      final key = entry.key;
      final label = '${labels[key] ?? key} · ${entry.value}';
      if (edit == null || !edit.selection.canUse(key, entry.value)) {
        fields.add(Text(label));
      } else {
        available++;
        fields.add(
          _choice(
            label,
            edit.selection.selected(id, key),
            () => edit.update(() => edit.selection.toggleParameter(id, key)),
          ),
        );
      }
    }
    if (edit != null && available > 1) {
      fields.add(
        TextButton(
          onPressed: () =>
              edit.update(() => edit.selection.selectParameters(id)),
          child: Text(l.lora_applySettings),
        ),
      );
    }
    return fields;
  }

  Widget _choice(String text, bool selected, VoidCallback toggle) =>
      CheckboxListTile(
        contentPadding: EdgeInsets.zero,
        controlAffinity: ListTileControlAffinity.leading,
        title: Text(text),
        value: selected,
        onChanged: (_) => toggle(),
      );
}
