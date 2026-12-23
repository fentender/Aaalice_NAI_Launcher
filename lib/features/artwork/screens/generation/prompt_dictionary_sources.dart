import 'dart:math' as math;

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

const dictionaryPageInset = 14.0;
const dictionaryCompactBreakpoint = 350.0;
const dictionaryMinGridCardWidth = 216.0;
const dictionaryCompactRowHeight = 76.0;
const dictionaryCardRadius = 15.0;
const dictionaryCompactCoverRadius = 10.0;

({int columns, double spacing, double aspectRatio, bool shortLandscape})
dictionaryGridMetrics(
  BuildContext context,
  double maxWidth,
  double maxHeight,
) {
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
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final radius = BorderRadius.circular(11);
    return TextField(
      controller: controller,
      onChanged: onChanged,
      style: const TextStyle(fontSize: 14),
      decoration: InputDecoration(
        hintText: hint,
        hintStyle: TextStyle(fontSize: 14, color: colors.onSurfaceVariant),
        prefixIcon: const Icon(Icons.search, size: 20),
        prefixIconColor: colors.onSurfaceVariant,
        prefixIconConstraints: const BoxConstraints.tightFor(
          width: 40,
          height: 40,
        ),
        constraints: const BoxConstraints(minHeight: 40),
        isDense: true,
        filled: true,
        fillColor: colors.surfaceContainer,
        border: OutlineInputBorder(
          borderRadius: radius,
          borderSide: BorderSide.none,
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: radius,
          borderSide: BorderSide.none,
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: radius,
          borderSide: BorderSide(
            color: colors.primary.withValues(alpha: .55),
            width: 1,
          ),
        ),
        contentPadding: const EdgeInsets.fromLTRB(0, 9, 12, 9),
      ),
    );
  }
}

class DictionaryActionButton extends StatelessWidget {
  const DictionaryActionButton({
    super.key,
    required this.tooltip,
    required this.label,
    required this.onPressed,
    this.icon = Icons.add,
    this.dropdown = false,
  });

  final String tooltip;
  final String label;
  final VoidCallback onPressed;
  final IconData icon;
  final bool dropdown;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final compact =
        MediaQuery.sizeOf(context).width <= dictionaryCompactBreakpoint;
    final content = compact
        ? Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 20),
              if (dropdown) const Icon(Icons.expand_more, size: 15),
            ],
          )
        : Row(
            mainAxisSize: MainAxisSize.min,
            spacing: 3,
            children: [
              Icon(icon, size: 18),
              Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w700,
                  height: 1.1,
                ),
              ),
              if (dropdown) const Icon(Icons.expand_more, size: 16),
            ],
          );
    return Tooltip(
      message: tooltip,
      child: FilledButton(
        onPressed: onPressed,
        style: FilledButton.styleFrom(
          backgroundColor: colors.primary,
          foregroundColor: colors.onPrimary,
          elevation: 0,
          minimumSize: Size(compact ? (dropdown ? 48 : 40) : 0, 40),
          padding: EdgeInsets.symmetric(
            horizontal: compact ? (dropdown ? 8 : 0) : (dropdown ? 10 : 12),
          ),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          visualDensity: VisualDensity.standard,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(11),
          ),
        ),
        child: content,
      ),
    );
  }
}

class DictionaryChip extends StatelessWidget {
  const DictionaryChip({
    super.key,
    required this.label,
    required this.selected,
    required this.onSelected,
  });

  final String label;
  final bool selected;
  final ValueChanged<bool> onSelected;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return FilterChip(
      label: Text(label),
      selected: selected,
      onSelected: onSelected,
      showCheckmark: false,
      elevation: 0,
      pressElevation: 0,
      shape: const StadiumBorder(),
      backgroundColor: colors.surfaceContainer,
      selectedColor: colors.primary.withValues(alpha: .14),
      side: selected
          ? BorderSide(color: colors.primary.withValues(alpha: .50))
          : BorderSide.none,
      labelStyle: TextStyle(
        fontSize: 13,
        fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
        color: selected ? colors.primary : colors.onSurfaceVariant,
      ),
      labelPadding: const EdgeInsets.symmetric(horizontal: 4),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
      visualDensity: const VisualDensity(horizontal: 0, vertical: -1),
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
