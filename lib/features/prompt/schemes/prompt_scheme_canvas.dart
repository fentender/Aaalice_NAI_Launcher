import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/constants/api_constants.dart';
import '../../../shared/router/app_routes.dart';
import '../../../shared/utils/localization_extension.dart';
import '../../../shared/widgets/common/app_toast.dart';
import '../../artwork/screens/generation/creation_actions.dart';
import '../../generation/data/models/image/image_params.dart';
import '../../generation/providers/generation/image_workflow_controller.dart';
import '../../generation/providers/generation/local_generation_controller.dart';
import '../../generation/providers/generation/resolved_canvas_prompt_provider.dart';
import '../../generation/providers/image_generation_provider.dart';
import '../providers/prompt_maximize_provider.dart';
import 'prompt_scheme_sheet.dart';
import 'prompt_scheme_store.dart';

typedef _CanvasOptions = ({bool parameters, bool seed});

List<(String, String)> schemeParameterRows(
  BuildContext context,
  PromptScheme scheme,
) {
  final l = context.l10n;
  final p = scheme.settings;
  final workflow = scheme.workflow;
  final values = workflow?.values;
  final width = p?.width ?? values?['width'];
  final height = p?.height ?? values?['height'];
  final steps = p?.steps ?? values?['steps'];
  final scale = p?.scale ?? values?['cfg'] ?? values?['cfg_scale'];
  final modelId = p?.importableModel;
  final model =
      workflow?.name ??
      ImageModels.modelDisplayNames[modelId] ??
      modelId ??
      p?.model ??
      p?.source;
  return [
    if (model != null) (l.scheme_model, model),
    if (width != null && height != null) (l.scheme_size, '$width × $height'),
    if (steps != null) (l.generation_stepsLabel, '$steps'),
    if (scale != null) ('CFG', '$scale'),
    if (scheme.seed case final seed?) (l.generation_seed, '$seed'),
  ];
}

Future<void> openSchemeCanvas(
  BuildContext context,
  WidgetRef ref,
  PromptScheme scheme,
) async {
  final fields = scheme.draft.effectiveFields;
  if (fields.every((field) => field.trim().isEmpty)) {
    AppToast.info(context, context.l10n.scheme_noPrompt);
    return;
  }
  final options = scheme.hasParameters
      ? await showSchemeSheet<_CanvasOptions>(
          context,
          (_) => _CanvasSettings(scheme),
        )
      : (parameters: false, seed: false);
  if (options == null || !context.mounted) return;
  final l = context.l10n;
  final disableRandom = ref.read(randomPromptModeProvider);
  if (disableRandom &&
      !await confirmCreationAction(context, l.scheme_randomConfirm)) {
    return;
  }
  if (!context.mounted) return;
  final computer = ref.read(localGenerationProvider);
  if (computer.restoringConnection ||
      computer.busy ||
      computer.hasJob ||
      ref.read(imageGenerationNotifierProvider).isGenerating) {
    AppToast.warning(context, l.scheme_busy);
    return;
  }
  final workflow = options.parameters ? scheme.workflow : null;
  if (options.parameters && workflow == null) {
    AppToast.warning(context, l.scheme_unsupported);
    return;
  }
  if (workflow != null &&
      !computer.models.any((model) => model.id == workflow.id)) {
    AppToast.warning(context, l.scheme_unavailable);
    return;
  }
  if (!computer.acceptsSchemePrompt(
    workflow?.id,
    needsNegative: fields[1].isNotEmpty,
  )) {
    AppToast.warning(context, l.scheme_incompatible);
    return;
  }
  if (workflow != null) {
    try {
      await computer.restoreSchemeParameters(
        workflow,
        seed: options.seed ? scheme.seed : null,
      );
    } on FormatException {
      if (context.mounted) AppToast.warning(context, l.scheme_unsupported);
      return;
    }
    if (!context.mounted) return;
  }
  ref.read(imageWorkflowControllerProvider.notifier).enterBaseMode();
  if (disableRandom) ref.read(randomPromptModeProvider.notifier).set(false);
  ref.read(promptMaximizeNotifierProvider.notifier).setMaximized(false);
  final params = ref.read(generationParamsNotifierProvider);
  ref
      .read(resolvedCanvasPromptProvider.notifier)
      .useResolved(
        params.copyWith(
          prompt: fields[0],
          negativePrompt: fields[1],
          sourceImage: null,
          maskImage: null,
          action: ImageGenerationAction.generate,
          isOutpaint: false,
        ),
      );
  final router = GoRouter.of(context);
  Navigator.pop(context);
  router.go(AppRoutes.generation);
}

class _CanvasSettings extends StatefulWidget {
  const _CanvasSettings(this.scheme);
  final PromptScheme scheme;

  @override
  State<_CanvasSettings> createState() => _CanvasSettingsState();
}

class _CanvasSettingsState extends State<_CanvasSettings> {
  bool parameters = true;
  bool seed = false;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final rows = schemeParameterRows(context, widget.scheme);
    final summary = rows.takeWhile(
      (row) => row.$1 != 'CFG' && row.$1 != l.generation_seed,
    );
    return SchemeSheetBody(
      title: l.scheme_createSettings,
      children: [
        if (summary.isNotEmpty)
          Wrap(
            spacing: 11,
            runSpacing: 4,
            children: [
              for (final (index, row) in summary.indexed)
                Text(
                  '${index == 0 ? '' : '·  '}${row.$2}${row.$1 == l.generation_stepsLabel ? ' ${row.$1}' : ''}',
                  softWrap: false,
                  style: TextStyle(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
            ],
          ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(l.scheme_carry),
          value: parameters,
          onChanged: (value) => setState(() => parameters = value),
        ),
        if (parameters && widget.scheme.seed != null)
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(l.scheme_seed),
            subtitle: Text('${widget.scheme.seed}'),
            value: seed,
            onChanged: (value) => setState(() => seed = value),
          ),
        schemePrimaryButton(
          context,
          l.scheme_enter,
          () => Navigator.pop(context, (
            parameters: parameters,
            seed: parameters && seed,
          )),
        ),
      ],
    );
  }
}
