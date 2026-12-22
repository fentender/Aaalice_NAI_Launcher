import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../shared/themes/creation_theme.dart';
import '../../../../shared/utils/localization_extension.dart';
import '../../../../shared/adaptive/window_size_class.dart';
import 'widgets/creation_controls.dart';
import '../../providers/generation/image_generation_selectors.dart';
import '../../../settings/providers/image_save_settings_provider.dart';
import '../../../settings/widgets/anlas/anlas_balance_chip.dart';
import '../../../settings/widgets/anlas/opus_usage_chip.dart';
import '../../widgets/common/anlas_cost_badge.dart';
import '../../../../shared/widgets/common/owned_scroll_controller.dart';
import '../../../../shared/widgets/common/themed_button.dart';
import '../../../../shared/widgets/common/themed_scaffold.dart';
import '../../../gallery/widgets/raster_cache/raster_cache_boundary.dart';
import 'mobile_generation_controller.dart';
import '../../../model_catalog/screens/model_showroom.dart';
import '../../providers/image_generation_provider.dart';
import '../../../artwork/screens/generation/studio_button.dart';
import 'mobile_generation_view_data.dart';
import 'widgets/history_panel.dart';
import 'widgets/local_generation_panel.dart';
import '../../providers/generation/local_generation_controller.dart';
import '../../providers/generation/image_workflow_controller.dart';
import 'widgets/parameter_panel.dart';
import 'widgets/generation_controls/generate_button.dart';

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
    return AppBar(
      titleSpacing: 12,
      automaticallyImplyLeading: false,
      title: ModelSwitcher(openChat: controller.openAgentChat, compact: true),
      actions: [
        CanvasParameters.settings(
          (precision) => Consumer(
            builder: (context, ref, _) => MenuAnchor(
              key: const ValueKey('studio-tools'),
              crossAxisUnconstrained: false,
              menuChildren: _settings(context, ref, width, precision),
              builder: (context, menu, _) => IconButton(
                icon: const Icon(Icons.tune_rounded),
                tooltip: context.l10n.creation_generationSettings,
                onPressed: menu.open,
              ),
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
    final theme = Theme.of(context);
    return Drawer(
      key: const ValueKey('generation-parameters-drawer'),
      width: (AdaptiveWindowMetrics.of(context).usableSize.width * 0.9).clamp(
        0.0,
        520.0,
      ),
      child: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 6, 12, 6),
              child: Row(
                children: [
                  IconButton(
                    onPressed: controller.closeParameterDrawer,
                    icon: const Icon(Icons.arrow_back_rounded),
                    tooltip: MaterialLocalizations.of(
                      context,
                    ).backButtonTooltip,
                    constraints: const BoxConstraints.tightFor(
                      width: 48,
                      height: 48,
                    ),
                  ),
                  const SizedBox(width: 4),
                  Expanded(
                    child: Text(
                      context.l10n.generation_paramsSettings,
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            Divider(height: 1, color: theme.dividerColor),
            const Expanded(child: ParameterPanel()),
          ],
        ),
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

  List<Widget> _settings(
    BuildContext context,
    WidgetRef ref,
    double width,
    Widget? precision,
  ) {
    final l = context.l10n;
    final pc = ref.watch(localGenerationProvider);
    final operation = pc.canvasOperation(
      ref.watch(imageWorkflowControllerProvider),
      ref.watch(generationParamsNotifierProvider),
    );
    final draft = pc.usesComputer ? pc.canvasDraft(operation) : null;
    final showWorkflow =
        draft != null &&
        (draft.needsWorkflowForm || pc.canvasWorkflows(operation).length > 1);
    const divider = Divider(height: 9, indent: 12, endIndent: 12);
    return [
      MenuItemButton(
        leadingIcon: const Icon(Icons.computer_rounded),
        onPressed: () => LocalGenerationButton.open(context, ref),
        child: Text(l.localImage_title),
      ),
      if (!pc.usesComputer)
        ConstrainedBox(
          key: const ValueKey('studio-tools-content'),
          constraints: BoxConstraints(maxWidth: width - 32),
          child: const Padding(
            padding: EdgeInsets.symmetric(horizontal: 12),
            child: Wrap(
              key: ValueKey('generation-mobile-balance-group'),
              spacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                OpusUsageChip(compact: true),
                AnlasBalanceChip(compact: true),
              ],
            ),
          ),
        ),
      divider,
      ?precision,
      if (showWorkflow)
        MenuItemButton(
          onPressed: controller.openParameterDrawer,
          leadingIcon: const Icon(Icons.account_tree_outlined),
          child: Text(draft.model.name),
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

  Widget? _buildBottomBar(BuildContext context, WidgetRef ref) {
    if (data.keyboardVisible || controller.agentOpen) return null;
    final theme = Theme.of(context);
    final computer = ref.watch(localGenerationProvider);
    final usesComputer = computer.usesComputer;
    if (!data.showTaskBar(computer)) {
      return null;
    }
    return SafeArea(
      top: false,
      child: RasterCacheBoundary(
        child: Container(
          key: const ValueKey('generation-mobile-bottom-bar'),
          padding: const EdgeInsets.fromLTRB(12, 2, 12, 7),
          decoration: BoxDecoration(
            color: theme.colorScheme.surface,
            border: Border(top: BorderSide(color: theme.dividerColor)),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (usesComputer || computer.hasJob || computer.trackingAgent)
                const LocalCanvasTaskStatus(),
              const SizedBox(height: 2),
              _MobileGenerateButton(
                isGenerating: data.isGenerating || computer.busy,
                showCancel: computer.canCancel || data.isLauncherGenerating,
                batchStatus: data.batchStatus,
                cooldownRemainingSeconds: usesComputer
                    ? 0
                    : data.cooldownRemainingSeconds,
                onGenerate: () => controller.generate(context),
                onCancel: computer.canCancel
                    ? computer.cancel
                    : controller.cancelGeneration,
                onSkipCurrent: controller.skipCurrentRequest,
                showCost: !data.isUpscaleMode && !usesComputer,
                requiresLogin:
                    data.requiresLogin && !usesComputer && !computer.busy,
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return Theme(
      data: CreationTheme.of(context),
      child: LayoutBuilder(
        builder: (context, box) => ThemedScaffold(
          scaffoldKey: controller.scaffoldKey,
          drawer: _buildParameterDrawer(context),
          endDrawer: _buildHistoryDrawer(context),
          appBar: _buildAppBar(context, box.maxWidth),
          body: body,
          bottomNavigationBar: _buildBottomBar(context, ref),
        ),
      ),
    );
  }
}

class _MobileGenerateButton extends StatelessWidget {
  const _MobileGenerateButton({
    required this.isGenerating,
    required this.showCancel,
    required this.batchStatus,
    required this.cooldownRemainingSeconds,
    required this.onGenerate,
    required this.onCancel,
    required this.onSkipCurrent,
    required this.showCost,
    required this.requiresLogin,
  });

  final bool isGenerating;
  final bool showCancel;
  final GenerationButtonViewData batchStatus;
  final int cooldownRemainingSeconds;
  final VoidCallback onGenerate;
  final VoidCallback onCancel;
  final VoidCallback onSkipCurrent;
  final bool showCost;
  final bool requiresLogin;

  bool get _canSkipCurrentBatch =>
      showCancel &&
      batchStatus.currentImage > 0 &&
      batchStatus.totalImages > batchStatus.currentImage;

  /// 已提交但还没开跑，此时按钮必须立刻反馈，否则点击会被静默吞掉。
  bool get _isPreparing => batchStatus.isPreparing;

  bool get _showCancelAction => showCancel || _isPreparing;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cancelTheme = theme.copyWith(
      colorScheme: theme.colorScheme.copyWith(
        primary: theme.colorScheme.errorContainer,
        onPrimary: theme.colorScheme.onErrorContainer,
        primaryContainer: theme.colorScheme.error,
        onPrimaryContainer: theme.colorScheme.onError,
      ),
    );
    // Krita 占用时启动器自身没有可取消的任务，只能转圈禁用等待。
    final isLoading = isGenerating && !_showCancelAction;
    final primaryButton = AnimatedTheme(
      data: _showCancelAction ? cancelTheme : theme,
      duration: MediaQuery.disableAnimationsOf(context)
          ? Duration.zero
          : const Duration(milliseconds: 160),
      curve: Curves.easeOut,
      child: StudioButton(
        finish: _showCancelAction ? StudioFinish.soft : StudioFinish.gold,
        onPressed: _showCancelAction
            ? onCancel
            : requiresLogin
            ? onGenerate
            : isGenerating || cooldownRemainingSeconds > 0
            ? null
            : onGenerate,
        child: isLoading
            ? const GenerateButtonSpinner()
            : IndexedStack(
                index: _showCancelAction ? 1 : 0,
                alignment: Alignment.center,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      if (!isLoading) ...[
                        Icon(
                          requiresLogin
                              ? Icons.login_rounded
                              : cooldownRemainingSeconds > 0
                              ? Icons.hourglass_bottom_outlined
                              : Icons.auto_fix_high_rounded,
                        ),
                        const SizedBox(width: 8),
                      ],
                      Flexible(
                        child: Text(
                          showCancel
                              ? context.l10n.generation_generate
                              : requiresLogin
                              ? context.l10n.auth_login
                              : isGenerating
                              ? context.l10n.generation_generating
                              : cooldownRemainingSeconds > 0
                              ? context.l10n.generation_cooldownRemaining(
                                  cooldownRemainingSeconds,
                                )
                              : context.l10n.generation_generate,
                          textAlign: TextAlign.center,
                        ),
                      ),
                      if (showCost && !requiresLogin)
                        AnlasCostBadge(isGenerating: isLoading),
                    ],
                  ),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      if (_isPreparing)
                        const GenerateButtonSpinner()
                      else
                        const Icon(Icons.stop_circle_outlined),
                      const SizedBox(width: 8),
                      Flexible(
                        child: Text(
                          context.l10n.common_cancel,
                          textAlign: TextAlign.center,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
      ),
    );
    if (!_canSkipCurrentBatch) return primaryButton;
    final progress = '${batchStatus.currentImage}/${batchStatus.totalImages}';
    final skipButton = ThemedButton(
      onPressed: onSkipCurrent,
      icon: const Icon(Icons.skip_next),
      label: Text(
        '${context.l10n.generation_skipCurrentBatch} $progress',
        textAlign: TextAlign.center,
      ),
      style: ThemedButtonStyle.outlined,
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        final largeText = MediaQuery.textScalerOf(context).scale(1) > 1.3;
        if (largeText || constraints.maxWidth < 440) {
          return Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              SizedBox(width: double.infinity, child: skipButton),
              const SizedBox(height: 8),
              SizedBox(width: double.infinity, child: primaryButton),
            ],
          );
        }
        return Row(
          children: [
            Expanded(child: skipButton),
            const SizedBox(width: 8),
            Expanded(child: primaryButton),
          ],
        );
      },
    );
  }
}
