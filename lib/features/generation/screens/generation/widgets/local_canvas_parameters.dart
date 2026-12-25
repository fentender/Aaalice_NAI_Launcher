import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../../shared/utils/localization_extension.dart';
import '../../../../creation/application/image_workflow_controller.dart';
import '../../../providers/generation/local_generation_controller.dart';
import '../../../providers/image_generation_provider.dart';
import '../../../../../design_system/components/elevated_card.dart';
import '../../../../model_catalog/screens/model_showroom.dart';

import '../../../../agent/agent_chat/widgets/workspace_assistant.dart';
import '../../../../artwork/screens/generation/normal_canvas_images.dart';
import '../../../../artwork/screens/generation/studio_dock.dart';
import '../../../../../design_system/layouts/adaptive_presenter.dart';
import '../../../../../infrastructure/gateway/local_composition.dart';
import '../../../../creation/presentation/generation_summary.dart';
import 'generation_param_sections.dart';
import 'img2img_panel.dart';
import 'local_generation_panel.dart';
import 'local_workflow_form.dart';

class DesktopCanvasParameters extends ConsumerWidget {
  const DesktopCanvasParameters({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    void chat() => openCanvasChat(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(child: ModelSwitcher(openChat: chat)),
            CanvasAssistant(target: newImageTarget, open: chat),
          ],
        ),
        const SizedBox(height: 8),
        CanvasContext(
          showRandomTools: ref.watch(randomPromptToolsVisibilityProvider),
          openParameters: () => AdaptivePresenter.showForm<void>(
            context: context,
            title: context.l10n.generation_paramsSettings,
            dialogWidth: 480,
            builder: (_, scroll) => ListView(
              controller: scroll,
              shrinkWrap: true,
              children: const [LocalCanvasParameters()],
            ),
          ),
        ),
        CanvasAssistantInput(
          open: chat,
          prepareImageUse: () => prepareCanvasImageUse(ref),
        ),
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
    final operation = computer.canvas.canvasOperation(workflow, params);
    final draft = computer.canvas.canvasDraft(operation);
    final selectionError = draft?.model.selectionError;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 12,
      children: [
        ParamSectionTitle(context.l10n.localImage_pc),
        if (draft == null)
          Text(
            computer.connected
                ? context.l10n.localImageUnsupportedOperation
                : context.l10n.localImage_offline,
          )
        else ...[
          if (selectionError != null) Text(selectionError),
          GenerationSummary.fromWorkflow(
            workflow: draft.model,
            parameters: draft.parameters.withLocks(computer.canvas.canvasLocks),
            conditions: operation == 'upscale'
                ? const LocalConditions()
                : computer.canvas.conditions,
            catalog: computer.models,
            operation: operation,
            strictMask: draft.strictMask,
            showWorkflowName: false,
            showParameters: !draft.needsWorkflowForm,
          ),
          if (draft.needsWorkflowForm)
            ElevatedCard(
              padding: const EdgeInsets.all(12),
              child: Material(
                type: MaterialType.transparency,
                child: LocalWorkflowForm(
                  key: ObjectKey(draft),
                  draft: draft,
                  supplemental:
                      draft.model.canvas != null &&
                      operation != 'upscale' &&
                      operation != 'img2video',
                ),
              ),
            ),
        ],
        const Img2ImgPanel(),
        const LocalCanvasResults(),
      ],
    );
  }
}
