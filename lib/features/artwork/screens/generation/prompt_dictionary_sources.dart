import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/constants/model_capabilities.dart';
import '../../../../shared/themes/creation_theme.dart';
import '../../../../shared/utils/localization_extension.dart';
import '../../../generation/providers/generation/image_workflow_controller.dart';
import '../../../generation/providers/generation/local_generation_controller.dart';
import '../../../generation/providers/image_generation_provider.dart';
import '../../../prompt/data/models/prompt/random_preset.dart';
import '../../../prompt/providers/random_preset_provider.dart';
import '../../../prompt/screens/prompt_config/prompt_config_screen.dart';
import '../../../prompt/widgets/prompt/random_manager/random_config_l10n.dart';
import '../../studio_library.dart';

final dictionaryModelProvider = Provider.autoDispose<String?>((ref) {
  final params = ref.watch(generationParamsNotifierProvider);
  final computer = ref.watch(localGenerationProvider);
  if (!computer.usesComputer) return params.model;
  final workflow = ref.watch(imageWorkflowControllerProvider);
  return computer
      .canvasDraft(computer.canvasOperation(workflow, params))
      ?.model
      .canvas
      ?.model;
});

bool supportsOfficialDictionary(String? model) =>
    ModelCapabilityRegistry.tryOf(model ?? '')?.randomPromptProfile != null;

String dictionaryName(BuildContext context, RandomPreset preset) {
  final l = context.l10n;
  if (preset.id == StudioLibrary.template.id) return l.studio_defaultLibrary;
  if (preset.isDefault) return l.dictionary_official;
  return l.presetDisplayName(preset);
}

Iterable<RandomPreset> dictionaryLibraries(RandomPresetState state) sync* {
  yield StudioLibrary.template;
  yield* state.presets;
}

Route<T> dictionaryRoute<T>(BuildContext context, Widget page) {
  final theme = CreationTheme.of(context);
  return MaterialPageRoute<T>(
    builder: (_) => Theme(data: theme, child: page),
  );
}

/// 通过明确的词库 ID 编辑和预览，不切换生成页的选中词库。
Future<void> openDictionaryRules(WidgetRef ref, RandomPreset preset) async {
  final ctx = ref.context;
  await Navigator.of(
    ctx,
    rootNavigator: true,
  ).push(dictionaryRoute<void>(ctx, DictionaryRulesPage(presetId: preset.id)));
}

class DictionaryRulesPage extends ConsumerWidget {
  const DictionaryRulesPage({super.key, this.presetId});
  final String? presetId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(randomPresetNotifierProvider);
    final preset = state.presetFor(presetId);
    final model = ref.watch(dictionaryModelProvider);
    final l = context.l10n;
    return Theme(
      data: CreationTheme.of(context),
      child:
          state.isLoading ||
              preset == null ||
              (preset.isDefault && !supportsOfficialDictionary(model))
          ? Scaffold(
              appBar: AppBar(title: Text(l.dictionary_rules)),
              body: Center(
                child: state.isLoading
                    ? const CircularProgressIndicator()
                    : Text(
                        state.error ??
                            (preset == null
                                ? l.studioPicker_failed
                                : l.dictionary_officialHint),
                      ),
              ),
            )
          : PromptConfigScreen(
              key: ValueKey(preset.id),
              presetId: preset.id,
              scopedLibrary: dictionaryName(context, preset),
              previewModel: model,
            ),
    );
  }
}

class DictionarySearch extends StatelessWidget {
  const DictionarySearch({
    super.key,
    required this.hint,
    required this.onChanged,
    this.controller,
  });
  final String hint;
  final ValueChanged<String> onChanged;
  final TextEditingController? controller;

  @override
  Widget build(BuildContext context) => TextField(
    controller: controller,
    decoration: InputDecoration(
      hintText: hint,
      prefixIcon: const Icon(Icons.search),
    ),
    onChanged: onChanged,
  );
}
