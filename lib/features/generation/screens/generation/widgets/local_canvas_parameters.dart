import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../../shared/utils/localization_extension.dart';
import '../../../../creation/application/image_workflow_controller.dart';
import '../../../providers/generation/local_generation_controller.dart';
import '../../../providers/image_generation_provider.dart';
import '../../../../../design_system/components/themed_dropdown.dart';
import '../../../../../design_system/components/elevated_card.dart';
import '../../../../model_catalog/screens/model_showroom.dart';

import '../../../../agent/agent_chat/widgets/creation_status.dart';
import 'creation_controls.dart';
import '../../../../agent/agent_chat/widgets/workspace_assistant.dart';
import '../../../../artwork/screens/generation/studio_dock.dart';
import '../../../../../design_system/layouts/adaptive_presenter.dart';
import '../../../../../infrastructure/gateway/local_composition.dart';
import '../../../../creation/presentation/generation_summary.dart';
import 'generation_param_sections.dart';
import 'img2img_panel.dart';
import 'local_generation_panel.dart';
import 'local_workflow_form.dart';

class DesktopCanvasParameters extends ConsumerStatefulWidget {
  const DesktopCanvasParameters({super.key});

  @override
  ConsumerState<DesktopCanvasParameters> createState() =>
      _DesktopCanvasParametersState();
}

class _DesktopCanvasParametersState
    extends ConsumerState<DesktopCanvasParameters> {
  final input = TextEditingController();
  CanvasReply? status;

  @override
  void dispose() {
    input.dispose();
    super.dispose();
  }

  void chat() => openCanvasChat(context);

  void send() => sendCanvasInstruction(
    ref,
    input,
    (message) => setState(() => status = message),
    fallback: (_) async {
      if (await activateChat(ref, newImageTarget) && mounted) chat();
    },
  );

  @override
  Widget build(BuildContext context) {
    final pc = ref.watch(localGenerationProvider);
    final workflow = ref.watch(imageWorkflowControllerProvider);
    final params = ref.watch(generationParamsNotifierProvider);
    final available =
        !workflow.isEnhance &&
        !workflow.isUpscale &&
        pc.canvas
                .canvasDraft(pc.canvas.canvasOperation(workflow, params))
                ?.model
                .canvas !=
            null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: ModelSwitcher(
                openChat: () async {
                  if (await activateChat(ref, null) && context.mounted) chat();
                },
              ),
            ),
            const GeneralAssistant(),
          ],
        ),
        const SizedBox(height: 8),
        CanvasContext(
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
        if (status != null) CreationStatus.canvas(status!, open: chat),
        if (available) ...[
          CreationInput(
            controller: input,
            hint: context.l10n.creation_newHint,
            send: () {
              if (input.text.trim().isNotEmpty) send();
            },
          ),
          Align(
            alignment: Alignment.centerLeft,
            child: CanvasAssistant(target: newImageTarget, open: chat),
          ),
        ],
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
    final alternatives = computer.canvas.canvasWorkflows(operation);
    final chooseVersion =
        alternatives.isNotEmpty && (alternatives.length > 1 || draft == null);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 12,
      children: [
        ParamSectionTitle(context.l10n.localImage_pc),
        if (chooseVersion)
          ThemedDropdown<String>(
            value: draft?.model.id,
            hintText: context.l10n.composition_chooseWorkflow,
            items: [
              for (final model in alternatives)
                DropdownMenuItem(
                  value: model.id,
                  child: Text(model.name, overflow: TextOverflow.ellipsis),
                ),
            ],
            onChanged: computer.busy || computer.hasJob
                ? null
                : (id) => computer.canvas.selectWorkflow(operation, id!),
          ),
        if (draft == null)
          Text(
            computer.connected
                ? alternatives.isEmpty
                      ? context.l10n.localImageUnsupportedOperation
                      : context.l10n.composition_chooseWorkflow
                : context.l10n.localImage_offline,
          )
        else ...[
          GenerationSummary.fromWorkflow(
            workflow: draft.model,
            parameters: draft.parameters.withLocks(computer.canvas.canvasLocks),
            conditions: operation == 'upscale'
                ? const LocalConditions()
                : computer.canvas.conditions,
            catalog: computer.models,
            operation: operation,
            strictMask: draft.strictMask,
            showWorkflowName: !chooseVersion,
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
