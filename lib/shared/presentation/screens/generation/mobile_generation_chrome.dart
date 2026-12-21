import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/utils/localization_extension.dart';
import '../../adaptive/window_size_class.dart';
import '../../agent_chat/widgets/agent_chat_entry_button.dart';
import '../../providers/generation/image_generation_selectors.dart';
import '../../themes/design_tokens.dart';
import '../../widgets/anlas/anlas_balance_chip.dart';
import '../../widgets/anlas/opus_usage_chip.dart';
import '../../widgets/common/anlas_cost_badge.dart';
import '../../widgets/common/owned_scroll_controller.dart';
import '../../widgets/common/themed_button.dart';
import '../../widgets/common/themed_scaffold.dart';
import '../../widgets/raster_cache/raster_cache_boundary.dart';
import 'mobile_generation_controller.dart';
import 'model_showroom.dart';
import 'widgets/preview_info_bar.dart';
import '../../providers/image_generation_provider.dart';
import '../../providers/generation/preview_selection_provider.dart';
import '../../providers/generation/generation_view_state_provider.dart';
import 'studio_button.dart';
import 'mobile_generation_gestures.dart';
import 'mobile_generation_view_data.dart';
import 'widgets/history_panel.dart';
import 'widgets/local_generation_panel.dart';
import '../../providers/generation/local_generation_controller.dart';
import 'widgets/parameter_panel.dart';
import 'widgets/generation_controls/generate_button.dart';
import 'widgets/generation_controls/random_mode_toggle.dart';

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

  PreferredSizeWidget? _buildAppBar(BuildContext context) {
    if (controller.agentFullScreen) return null;
    return AppBar(
      titleSpacing: 12,
      automaticallyImplyLeading: false,
      leading: data.isPromptMaximized
          ? IconButton(
              key: const ValueKey('generation-prompt-editor-close'),
              icon: const Icon(Icons.arrow_back_rounded),
              tooltip: context.l10n.toolbar_fullscreenEdit,
              onPressed: controller.closePromptEditor,
            )
          : null,
      title: data.isPromptMaximized
          ? MobileVerticalCloseGesture(
              key: const ValueKey('generation-prompt-editor-drag-handle'),
              closeDirection: AxisDirection.up,
              onClose: controller.closePromptEditor,
              child: _FullscreenHeaderTitle(
                label: context.l10n.promptToken_prompt,
              ),
            )
          : ModelSwitcher(openChat: controller.openAgentChat),
      actions: data.isPromptMaximized
          ? null
          : [
              MenuAnchor(
                key: const ValueKey('studio-tools'),
                menuChildren: [
                  const LocalGenerationButton(),
                  Consumer(
                    builder: (context, ref, _) {
                      final images = ref.watch(
                        imageGenerationNotifierProvider.select(
                          (s) => s.panelImages,
                        ),
                      );
                      final image =
                          images.findImageById(
                            ref.watch(generationPreviewSelectionProvider),
                          ) ??
                          images.displayImages.singleOrNull;
                      if (image == null) return const SizedBox.shrink();
                      return SizedBox(
                        width:
                            MediaQuery.sizeOf(context).width.clamp(0.0, 360.0) -
                            32,
                        child: PreviewInfoBar(
                          image: image,
                          comparisonEnabled: ref.watch(
                            generationComparisonEnabledProvider,
                          ),
                          onComparisonChanged: image.canCompareWithSource
                              ? (value) => ref
                                    .read(
                                      generationComparisonEnabledProvider
                                          .notifier,
                                    )
                                    .setEnabled(value)
                              : null,
                        ),
                      );
                    },
                  ),
                  Consumer(
                    builder: (context, ref, _) => _tools(
                      context,
                      ref.watch(localGenerationProvider).usesComputer,
                    ),
                  ),
                ],
                builder: (context, menu, _) => IconButton(
                  icon: const Icon(Icons.more_horiz),
                  onPressed: menu.open,
                ),
              ),
              IconButton(
                key: const ValueKey('generation-parameters-drawer-action'),
                icon: const Icon(Icons.tune_rounded),
                onPressed: controller.openParameterDrawer,
                tooltip: context.l10n.generation_paramsSettings,
              ),
              if (MediaQuery.orientationOf(context) == Orientation.landscape)
                AgentChatEntryButton(onPressed: controller.openAgentChat),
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
    if (data.isPromptMaximized || controller.agentFullScreen) return null;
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
    if (data.isPromptMaximized || controller.agentFullScreen) return null;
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

  Widget _tools(BuildContext context, bool usesComputer) => Padding(
    key: const ValueKey('studio-tools-content'),
    padding: const EdgeInsets.symmetric(horizontal: 8),
    child: Wrap(
      key: const ValueKey('generation-mobile-status-row'),
      alignment: WrapAlignment.spaceBetween,
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: 6,
      runSpacing: 6,
      children: [
        if (!usesComputer)
          const Wrap(
            key: ValueKey('generation-mobile-balance-group'),
            spacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              OpusUsageChip(compact: true),
              AnlasBalanceChip(compact: true),
            ],
          ),
        Row(
          key: const ValueKey('generation-mobile-queue-actions'),
          mainAxisSize: MainAxisSize.min,
          children: [
            if (data.showRandomTools)
              SizedBox.square(
                dimension: 44,
                child: RandomModeToggle(
                  enabled: data.randomModeEnabled,
                  compact: true,
                ),
              ),
            IconButton(
              key: const ValueKey('generation-add-current-to-queue'),
              style: IconButton.styleFrom(
                minimumSize: const Size.square(44),
                padding: EdgeInsets.zero,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                visualDensity: VisualDensity.standard,
              ),
              onPressed: () => controller.addCurrentPromptToQueue(context),
              icon: const Icon(Icons.playlist_add_rounded),
              tooltip: context.l10n.queue_addCurrentTask,
            ),
          ],
        ),
      ],
    ),
  );

  Widget? _buildBottomBar(BuildContext context, WidgetRef ref) {
    if (data.keyboardVisible || controller.agentFullScreen) return null;
    final theme = Theme.of(context);
    final computer = ref.watch(localGenerationProvider);
    final usesComputer = computer.usesComputer;
    if (!data.isPromptMaximized &&
        MediaQuery.orientationOf(context) == Orientation.portrait &&
        !data.isGenerating &&
        !data.batchStatus.isPreparing &&
        !computer.busy &&
        !computer.hasJob &&
        computer.error == null &&
        computer.phase != LocalPhase.offline) {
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
              if (data.isPromptMaximized) _tools(context, usesComputer),
              if (usesComputer || computer.hasJob)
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
    final theme = ThemeData.dark(useMaterial3: true);
    final palette =
        ColorScheme.fromSeed(
          seedColor: const Color(0xffefbd72),
          brightness: Brightness.dark,
        ).copyWith(
          primary: const Color(0xffffda97),
          surface: const Color(0xff191a1e),
          onSurface: const Color(0xfff9f3e9),
        );
    return Theme(
      data: theme.copyWith(
        colorScheme: palette,
        scaffoldBackgroundColor: palette.surface,
        appBarTheme: AppBarTheme(
          backgroundColor: palette.surface,
          foregroundColor: palette.onSurface,
        ),
      ),
      child: ThemedScaffold(
        scaffoldKey: controller.scaffoldKey,
        drawer: _buildParameterDrawer(context),
        endDrawer: _buildHistoryDrawer(context),
        appBar: _buildAppBar(context),
        body: body,
        bottomNavigationBar: _buildBottomBar(context, ref),
      ),
    );
  }
}

class _FullscreenHeaderTitle extends StatelessWidget {
  const _FullscreenHeaderTitle({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          width: 32,
          height: 3,
          decoration: BoxDecoration(
            color: Theme.of(
              context,
            ).colorScheme.onSurfaceVariant.withValues(alpha: 0.34),
            borderRadius: BorderRadius.circular(2),
          ),
        ),
        const SizedBox(height: DesignTokens.spacingXxs),
        Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
      ],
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
