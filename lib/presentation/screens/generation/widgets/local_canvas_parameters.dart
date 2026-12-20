import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/utils/localization_extension.dart';
import '../../../providers/generation/image_workflow_controller.dart';
import '../../../providers/generation/local_generation_controller.dart';
import '../../../providers/image_generation_provider.dart';
import '../../../widgets/common/themed_dropdown.dart';
import '../../../widgets/common/elevated_card.dart';
import '../../../widgets/generation/auto_save_toggle_chip.dart';
import 'generation_param_sections.dart';
import 'img2img_panel.dart';
import 'local_generation_panel.dart';
import 'local_workflow_form.dart';

class GenerationChannelSelector extends ConsumerWidget {
  const GenerationChannelSelector({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final computer = ref.watch(localGenerationProvider);
    final choices = computer.canvasChoices;
    final selected = computer.selection ?? '';
    return Row(
      children: [
        Expanded(
          child: ThemedDropdown<String>(
            key: ValueKey(selected),
            value: selected,
            items: [
              const DropdownMenuItem(value: '', child: Text('NovelAI')),
              if (selected.isNotEmpty && !choices.containsKey(selected))
                DropdownMenuItem(
                  value: selected,
                  child: Text(context.l10n.localImage_pc),
                ),
              for (final choice in choices.entries)
                DropdownMenuItem(
                  value: choice.key,
                  child: Text(
                    choice.value,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
            ],
            onChanged: computer.busy || computer.hasJob
                ? null
                : (value) => computer.selectCanvas(value!),
          ),
        ),
        const LocalGenerationButton(),
      ],
    );
  }
}

class LocalCanvasParameters extends ConsumerWidget {
  const LocalCanvasParameters({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final computer = ref.watch(localGenerationProvider);
    final params = ref.watch(generationParamsNotifierProvider);
    final workflow = ref.watch(imageWorkflowControllerProvider);
    final operation = computer.canvasOperation(workflow, params);
    final draft = computer.canvasDraft(operation);
    final alternatives = computer.canvasWorkflows(operation);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 12,
      children: [
        const ParamSectionTitle('ComfyUI'),
        if (draft == null)
          Text(
            computer.connected
                ? context.l10n.localImageUnsupportedOperation
                : context.l10n.localImage_offline,
          )
        else ...[
          if (alternatives.length > 1)
            ThemedDropdown<String>(
              value: draft.model.id,
              items: [
                for (final model in alternatives)
                  DropdownMenuItem(value: model.id, child: Text(model.name)),
              ],
              onChanged: computer.busy || computer.hasJob
                  ? null
                  : (id) => computer.selectWorkflow(operation, id!),
            )
          else
            Text(draft.model.name),
          ElevatedCard(
            padding: const EdgeInsets.all(12),
            child: LocalWorkflowForm(key: ObjectKey(draft), draft: draft),
          ),
        ],
        const AutoSaveToggleChip(),
        const Img2ImgPanel(),
        const LocalCanvasResults(),
      ],
    );
  }
}
