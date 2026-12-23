import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/constants/api_constants.dart';
import '../../../core/constants/model_capabilities.dart';
import '../../../shared/router/app_routes.dart';
import '../../../shared/utils/localization_extension.dart';
import '../../../shared/widgets/common/app_toast.dart';
import '../../artwork/screens/generation/creation_actions.dart';
import '../../generation/data/models/image/image_params.dart';
import '../../generation/providers/generation/creation_parameters.dart';
import '../../generation/providers/generation/image_workflow_controller.dart';
import '../../generation/providers/generation/local_generation_controller.dart';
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
  final paramsProvider = generationParamsNotifierProvider;
  final current = ref.read(paramsProvider);
  final editor = ref.read(paramsProvider.notifier);
  const characters = <Never>[];
  var params = current;
  final workflow = options.parameters ? scheme.workflow : null;
  final saved = options.parameters ? scheme.settings : null;
  try {
    if (computer.usesComputer) {
      if (characters.length >
          ModelCapabilityRegistry.of(current.model).maxCharacters) {
        AppToast.warning(context, l.scheme_incompatible);
        return;
      }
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
        needsNegative:
            fields[1].isNotEmpty ||
            false,
        needsCharacters: false,
      )) {
        AppToast.warning(context, l.scheme_incompatible);
        return;
      }
      if (workflow != null) {
        await computer.restoreSchemeParameters(
          workflow,
          seed: options.seed ? scheme.seed : null,
        );
        if (!context.mounted) return;
      }
    } else if (options.parameters) {
      if (workflow != null) {
        AppToast.warning(context, l.scheme_unsupported);
        return;
      }
      final model = saved?.importableModel;
      if (model == null) {
        AppToast.warning(context, l.scheme_unavailable);
        return;
      }
      final record = saved!;
      if (model != current.model) {
        final defaults = ImageParams(model: model);
        params = current.copyWith(
          model: model,
          modelMode: defaults.modelMode,
          steps: defaults.steps,
          sampler: defaults.sampler,
          scale: defaults.scale,
          noiseSchedule: defaults.noiseSchedule,
          cfgRescale: defaults.cfgRescale,
        );
      }
      if (record.modelMode case final mode?) {
        params = params.copyWith(modelMode: mode);
      }
      final definitions = CreationParameters.cloud(
        params,
        count: params.nSamples,
      );
      final patch = <String, Object>{
        if (record.width case final width?) 'width': width,
        if (record.height case final height?) 'height': height,
        if (record.steps case final steps?) 'steps': steps,
        if (record.scale case final scale?) 'cfg': scale,
        if (record.cfgRescale case final value?) 'cfg_rescale': value,
        if (record.importableSampler case final sampler?) 'sampler': sampler,
        if (record.importableNoiseSchedule case final value?)
          'scheduler': value,
        if (record.smea case final value?) 'smea': value,
        if (record.smeaDyn case final value?) 'smea_dyn': value,
        if (record.varietyPlus case final value?) 'variety_plus': value,
        'seed': options.seed ? scheme.seed! : -1,
      };
      final fixed = params.resolveFixedSettings();
      if (!definitions.fields.containsKey('steps') &&
          patch['steps'] == fixed.steps) {
        patch.remove('steps');
      }
      if (!definitions.fields.containsKey('sampler') &&
          patch['sampler'] == fixed.effectiveSampler) {
        patch.remove('sampler');
      }
      if (!definitions.fields.containsKey('scheduler') &&
          patch['scheduler'] == fixed.noiseSchedule) {
        patch.remove('scheduler');
      }
      patch.removeWhere(
        (key, value) =>
            !definitions.fields.containsKey(key) &&
            ((key == 'smea' || key == 'smea_dyn' || key == 'variety_plus') &&
                    value == false ||
                key == 'cfg_rescale' && value == 0),
      );
      params = definitions.change(patch).applyTo(params);
    }
  } on FormatException {
    if (context.mounted) AppToast.warning(context, l.scheme_unsupported);
    return;
  }
  if (!computer.usesComputer &&
      characters.length >
          ModelCapabilityRegistry.of(params.model).maxCharacters) {
    AppToast.warning(context, l.scheme_incompatible);
    return;
  }
  ref.read(imageWorkflowControllerProvider.notifier).enterBaseMode();
  if (disableRandom) ref.read(randomPromptModeProvider.notifier).set(false);
  ref.read(promptMaximizeNotifierProvider.notifier).setMaximized(false);
  final resolved = params.copyWith(
    prompt: fields[0],
    negativePrompt: fields[1],
    sourceImage: null,
    maskImage: null,
    action: ImageGenerationAction.generate,
    isOutpaint: false,
  );
  editor.applyCreationParameters(resolved);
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
