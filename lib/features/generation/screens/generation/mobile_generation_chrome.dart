import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../../app/routing/app_routes.dart';
import '../../../../design_system/page_top_bar.dart';
import '../../../../design_system/components/compact_icon_button.dart';
import '../../../../design_system/components/local_menu_anchor.dart';
import '../../../../shared/utils/localization_extension.dart';
import '../../../../shared/widgets/app_branch_visibility.dart';
import '../../../../design_system/layouts/window_size_class.dart';
import 'widgets/creation_controls.dart';
import '../../../prompt/widgets/prompt/normal_random_panel.dart';
import '../../../settings/providers/image_save_settings_provider.dart';
import '../../../../shared/widgets/common/owned_scroll_controller.dart';
import 'mobile_generation_controller.dart';
import '../../../artwork/screens/generation/studio_canvas_modes.dart';
import '../../../model_catalog/screens/model_showroom.dart';
import '../../providers/image_generation_provider.dart';
import 'mobile_generation_view_data.dart';
import 'widgets/history_panel.dart';
import 'widgets/local_generation_panel.dart';
import '../../providers/generation/local_generation_controller.dart';
import '../../../creation/application/image_workflow_controller.dart';
import '../../../artwork/screens/generation/studio_dock.dart';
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
    if (data.isPromptMaximized) return null;
    if (controller.agentMode) {
      return canvasAgentBar(
        context,
        title: context.l10n.nav_generate,
        close: controller.closeAgentChat,
      );
    }
    return PageTopBar.workspace(
      context: context,
      titleSpacing: 12,
      automaticallyImplyLeading: false,
      title: ModelSwitcher(openChat: controller.openAgentChat, compact: true),
      actions: [
        CanvasModeSwitch(agent: false, onSwitch: controller.openAgentChat),
        CompactIconButton(
          key: const ValueKey('generation-history-drawer-action'),
          icon: Icons.history_rounded,
          onPressed: controller.openHistoryDrawer,
          tooltip: context.l10n.generation_history,
        ),
        Consumer(
          builder: (context, ref, _) => LocalMenuAnchor(
            key: const ValueKey('studio-tools'),
            active: AppBranchVisibility.of(context),
            menuChildren: _settings(context, ref, width),
            builder: (context, menu, _) => CompactIconButton(
              icon: Icons.more_horiz,
              tooltip: context.l10n.common_moreActions,
              onPressed: () => menu.isOpen ? menu.close() : menu.open(),
            ),
          ),
        ),
      ],
    );
  }

  Widget? _buildParameterDrawer(BuildContext context) {
    if (data.isPromptMaximized) return null;
    return Drawer(
      key: const ValueKey('generation-parameters-drawer'),
      width: precisionPanelWidth(context),
      child: CanvasParameters.precision(
        closePrecision: controller.closeParameterDrawer,
      ),
    );
  }

  Widget? _buildHistoryDrawer(BuildContext context) {
    if (data.isPromptMaximized) return null;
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
    final showPrecision =
        CanvasParameters.availableParameters(
          pc,
          workflow,
          params,
        )?.hasPrecisionFields ==
        true;
    return [
      MenuItemButton(
        leadingIcon: const Icon(Icons.computer_rounded),
        onPressed: () => LocalGenerationButton.open(context, ref),
        child: Text(l.localImage_title),
      ),
      MenuItemButton(
        leadingIcon: const Icon(Icons.settings_outlined),
        onPressed: () =>
            context.push('${AppRoutes.settings}?section=generation'),
        child: Text(l.settings_generation),
      ),
      if (showPrecision)
        MenuItemButton(
          leadingIcon: const Icon(Icons.tune_rounded),
          onPressed: controller.openParameterDrawer,
          child: Text(l.creation_precision),
        ),
      if (draft?.model.postUpscaleField != null)
        MenuItemButton(
          leadingIcon: const Icon(Icons.auto_fix_high_outlined),
          onPressed: pc.canPrepareForeground
              ? () => openCanvasConditionOptions(context, ref)
              : null,
          child: Text(l.composition_postUpscale),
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
        MenuItemButton(
          key: const ValueKey('canvas-random-settings'),
          leadingIcon: const Icon(Icons.casino_outlined),
          onPressed: () => showNormalRandomPanel(context, ref),
          child: Text(l.shortcut_context_random_config),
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
        drawer: controller.agentMode ? null : _buildParameterDrawer(context),
        onDrawerChanged: controller.handleDrawerChanged,
        drawerEnableOpenDragGesture: canTune && !data.keyboardVisible,
        drawerEdgeDragWidth: precisionDrawerDragWidth(context),
        endDrawer: controller.agentMode ? null : _buildHistoryDrawer(context),
        onEndDrawerChanged: controller.handleDrawerChanged,
        appBar: _buildAppBar(context, box.maxWidth),
        // The shell already handles the top and sides. In chat it also hides
        // its navigation bar, so reserve the same bottom inset as StudioEditor.
        body: SafeArea(
          top: false,
          left: false,
          right: false,
          bottom: controller.agentMode,
          child: body,
        ),
      ),
    );
  }
}
