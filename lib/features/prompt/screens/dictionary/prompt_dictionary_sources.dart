import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/constants/model_capabilities.dart';
import '../../../../design_system/page_top_bar.dart';
import '../../../../shared/utils/localization_extension.dart';
import '../../../../design_system/feedback/app_state_view.dart';
import '../../../creation/application/image_workflow_controller.dart';
import '../../../generation/providers/generation/local_generation_controller.dart';
import '../../../generation/providers/image_generation_provider.dart';
import '../../data/models/prompt/random_preset.dart';
import '../../providers/random_preset_provider.dart';
import '../prompt_config/prompt_config_screen.dart';
import '../../widgets/prompt/random_manager/random_config_l10n.dart';
import '../../application/studio_library.dart';

final dictionaryModelProvider = Provider.autoDispose<String?>((ref) {
  final params = ref.watch(generationParamsNotifierProvider);
  final computer = ref.watch(localGenerationProvider);
  final workflow = ref.watch(imageWorkflowControllerProvider);
  return computer.canvas
      .canvasDraft(computer.canvas.canvasOperation(workflow, params))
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

/// 通过明确的词库 ID 编辑和预览，不切换生成页的选中词库。
Future<void> openDictionaryRules(WidgetRef ref, RandomPreset preset) async {
  final ctx = ref.context;
  await Navigator.of(ctx, rootNavigator: true).push(
    MaterialPageRoute<void>(
      builder: (_) => DictionaryRulesPage(presetId: preset.id),
    ),
  );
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
    if (state.isLoading ||
        preset == null ||
        (preset.isDefault && !supportsOfficialDictionary(model))) {
      final failure =
          state.error ?? (preset == null ? l.studioPicker_failed : null);
      return Scaffold(
        appBar: PageTopBar(context: context, title: l.dictionary_rules),
        body: state.isLoading
            ? AppStateView.loading(title: l.common_loading)
            : failure != null
            ? AppStateView.error(title: failure)
            : AppStateView.empty(title: l.dictionary_officialHint),
      );
    }
    return PromptConfigScreen(
      key: ValueKey(preset.id),
      presetId: preset.id,
      scopedLibrary: dictionaryName(context, preset),
      previewModel: model,
    );
  }
}

const dictionaryPageInset = 14.0;

bool dictionaryUsesIconActions(BuildContext context) =>
    MediaQuery.sizeOf(context).width /
        (MediaQuery.textScalerOf(context).scale(14) / 14) <
    360;
const dictionaryCompactBreakpoint = 350.0;
const dictionaryMinGridCardWidth = 216.0;
const dictionaryCompactRowHeight = 76.0;
const dictionaryCardRadius = 15.0;
const dictionaryCompactCoverRadius = 10.0;

({int columns, double spacing, double aspectRatio, bool shortLandscape})
dictionaryGridMetrics(BuildContext context, double maxWidth, double maxHeight) {
  final compactWidth =
      MediaQuery.sizeOf(context).width <= dictionaryCompactBreakpoint;
  final spacing = compactWidth ? 9.0 : 12.0;
  final columns = math.max(
    2,
    (maxWidth + spacing) ~/ (dictionaryMinGridCardWidth + spacing),
  );
  final aspectRatio = compactWidth ? .71 : .75;
  final cardWidth = (maxWidth - (columns - 1) * spacing) / columns;
  final shortLandscape =
      MediaQuery.orientationOf(context) == Orientation.landscape &&
      maxHeight < cardWidth / aspectRatio;
  return (
    columns: columns,
    spacing: spacing,
    aspectRatio: aspectRatio,
    shortLandscape: shortLandscape,
  );
}

class DictionaryViewToggle extends StatelessWidget {
  const DictionaryViewToggle({
    super.key,
    required this.compact,
    required this.onPressed,
  });

  final bool compact;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final colors = Theme.of(context).colorScheme;
    return IconButton(
      tooltip: compact ? l.common_grid : l.common_list,
      onPressed: onPressed,
      icon: Icon(
        compact ? Icons.grid_view : Icons.format_list_bulleted,
        size: 20,
      ),
      style: IconButton.styleFrom(
        backgroundColor: colors.surfaceContainer,
        foregroundColor: colors.onSurface,
        fixedSize: const Size.square(40),
        minimumSize: const Size.square(40),
        padding: EdgeInsets.zero,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        visualDensity: VisualDensity.standard,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(11)),
      ),
    );
  }
}

class DictionaryCategoryButton extends StatelessWidget {
  const DictionaryCategoryButton({
    super.key,
    required this.tooltip,
    required this.onPressed,
  });

  final String tooltip;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Tooltip(
      message: tooltip,
      child: OutlinedButton.icon(
        onPressed: onPressed,
        icon: const Icon(Icons.tune, size: 16),
        label: Text(
          context.l10n.common_category,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        style: OutlinedButton.styleFrom(
          foregroundColor: colors.onSurface,
          backgroundColor: colors.surfaceContainerHigh,
          side: BorderSide(color: colors.onSurface.withValues(alpha: .16)),
          minimumSize: const Size(0, 32),
          padding: const EdgeInsets.symmetric(horizontal: 10),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          visualDensity: VisualDensity.standard,
          textStyle: Theme.of(context).textTheme.labelLarge?.copyWith(
            fontSize: 13,
            fontWeight: FontWeight.w600,
            height: 1.1,
          ),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(10),
          ),
        ),
      ),
    );
  }
}

class DictionaryDivider extends StatelessWidget {
  const DictionaryDivider({super.key});

  @override
  Widget build(BuildContext context) => Divider(
    height: 1,
    thickness: 0.7,
    indent: dictionaryPageInset,
    endIndent: dictionaryPageInset,
    color: Theme.of(context).colorScheme.onSurface.withValues(alpha: .14),
  );
}
