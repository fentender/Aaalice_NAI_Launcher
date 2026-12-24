import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../design_system/page_top_bar.dart';
import '../../../../design_system/components/local_menu_anchor.dart';
import '../../../../shared/utils/localization_extension.dart';
import '../../../../shared/widgets/app_branch_visibility.dart';
import '../../../../design_system/layouts/window_size_class.dart';
import 'widgets/creation_controls.dart';
import '../../../settings/providers/image_save_settings_provider.dart';
import '../../../../shared/widgets/common/owned_scroll_controller.dart';
import 'mobile_generation_controller.dart';
import '../../../agent/agent_chat/widgets/agent_chat_entry_button.dart';
import '../../../model_catalog/screens/model_showroom.dart';
import '../../providers/image_generation_provider.dart';
import 'mobile_generation_view_data.dart';
import 'widgets/history_panel.dart';
import 'widgets/local_generation_panel.dart';
import '../../providers/generation/local_generation_controller.dart';
import '../../../creation/application/image_workflow_controller.dart';
import 'widgets/parameter_panel.dart';

class MobileGenerationChrome extends ConsumerWidget {
  const MobileGenerationChrome({
    super.key,
    required this.controller,
    required this.data,
    required this.historyViewport,
    required this.body,
  });

  final MobileGenerationController controller;
  final MobileGenerationViewData data;
  final OwnedViewportOffset historyViewport;
  final Widget body;

  PreferredSizeWidget? _buildAppBar(BuildContext context, double width) {
    if (controller.agentOpen || data.isPromptMaximized) return null;
    return PageTopBar.workspace(
      context: context,
      toolbarHeight: AppBarTheme.of(context).toolbarHeight ?? kToolbarHeight,
      titleSpacing: 12,
      automaticallyImplyLeading: false,
      title: ModelSwitcher(
        openChat: controller.openGeneralAssistant,
        compact: true,
      ),
      actions: [
        AgentChatEntryButton(onPressed: controller.openGeneralAssistant),
        Consumer(
          builder: (context, ref, _) => LocalMenuAnchor(
            key: const ValueKey('studio-tools'),
            active: AppBranchVisibility.of(context),
            menuChildren: _settings(context, ref, width),
            builder: (context, menu, _) => IconButton(
              icon: const Icon(Icons.tune_rounded),
              tooltip: context.l10n.creation_generationSettings,
              onPressed: () => menu.isOpen ? menu.close() : menu.open(),
            ),
          ),
        ),
        IconButton(
          key: const ValueKey('generation-history-drawer-action'),
          icon: const Icon(Icons.history_rounded),
          onPressed: controller.openHistoryDrawer,
          tooltip: context.l10n.generation_history,
        ),
      ],
    );
  }

  Widget? _buildParameterDrawer(BuildContext context) {
    if (data.isPromptMaximized || controller.agentOpen) return null;
    return Drawer(
      key: const ValueKey('generation-parameters-drawer'),
      width: precisionPanelWidth(context),
      child: CanvasParameters.precision(
        closePrecision: controller.closeParameterDrawer,
      ),
    );
  }

  Widget? _buildHistoryDrawer(BuildContext context) {
    if (data.isPromptMaximized || controller.agentOpen) return null;
    return Drawer(
      key: const ValueKey('generation-history-drawer'),
      width: (AdaptiveWindowMetrics.of(context).usableSize.width * 0.9).clamp(
        0.0,
        520.0,
      ),
      child: SafeArea(
        child: HistoryPanel(
          onClose: controller.closeHistoryDrawer,
          viewportOffset: historyViewport,
        ),
      ),
    );
  }

  List<Widget> _settings(BuildContext context, WidgetRef ref, double width) {
    final l = context.l10n;
    final pc = ref.watch(localGenerationProvider);
    final workflow = ref.watch(imageWorkflowControllerProvider);
    final params = ref.watch(generationParamsNotifierProvider);
    final operation = pc.canvas.canvasOperation(workflow, params);
    final draft = pc.canvas.canvasDraft(operation);
    final alternatives = pc.canvas.canvasWorkflows(operation);
    final showWorkflow =
        draft?.needsWorkflowForm == true ||
        alternatives.length > 1 ||
        (draft == null && alternatives.isNotEmpty);
    return [
      MenuItemButton(
        leadingIcon: const Icon(Icons.computer_rounded),
        onPressed: () => LocalGenerationButton.open(context, ref),
        child: Text(l.localImage_title),
      ),
      if (showWorkflow)
        MenuItemButton(
          onPressed: () => showDialog<void>(
            context: context,
            builder: (_) => Dialog(
              child: SizedBox(
                width: precisionPanelWidth(context),
                child: const ParameterPanel(),
              ),
            ),
          ),
          leadingIcon: const Icon(Icons.account_tree_outlined),
          child: Text(draft?.model.name ?? l.generation_paramsSettings),
        ),
      Consumer(
        builder: (context, ref, _) {
          final enabled = ref.watch(
            imageSaveSettingsNotifierProvider.select((s) => s.autoSave),
          );
          final change = ref
              .read(imageSaveSettingsNotifierProvider.notifier)
              .setAutoSave;
          return MenuItemButton(
            key: const ValueKey('generation-auto-save'),
            closeOnActivate: false,
            leadingIcon: const Icon(Icons.save_alt_rounded),
            trailingIcon: Switch(value: enabled, onChanged: change),
            onPressed: () => change(!enabled),
            child: Text(l.creation_autoSave),
          );
        },
      ),
      if (data.showRandomTools)
        Consumer(
          builder: (context, ref, _) {
            final enabled = ref.watch(randomPromptModeProvider);
            final toggle = ref.read(randomPromptModeProvider.notifier).toggle;
            return MenuItemButton(
              key: const ValueKey('generation-random-mode'),
              closeOnActivate: false,
              leadingIcon: const Icon(Icons.casino_outlined),
              trailingIcon: Switch(value: enabled, onChanged: (_) => toggle()),
              onPressed: toggle,
              child: Text(l.randomMode_title),
            );
          },
        ),
    ];
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final canTune =
        CanvasParameters.availableParameters(
          ref.watch(localGenerationProvider),
          ref.watch(imageWorkflowControllerProvider),
          ref.watch(generationParamsNotifierProvider),
        )?.hasPrecisionFields ==
        true;
    return LayoutBuilder(
      builder: (context, box) => Scaffold(
        key: controller.scaffoldKey,
        drawer: _buildParameterDrawer(context),
        onDrawerChanged: controller.handleDrawerChanged,
        drawerEnableOpenDragGesture: canTune && !data.keyboardVisible,
        drawerEdgeDragWidth: precisionDrawerDragWidth(context),
        endDrawer: _buildHistoryDrawer(context),
        onEndDrawerChanged: controller.handleDrawerChanged,
        appBar: _buildAppBar(context, box.maxWidth),
        body: body,
      ),
    );
  }
}
