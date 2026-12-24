import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:nai_launcher/core/utils/app_logger.dart';
import 'package:nai_launcher/shared/utils/localization_extension.dart';
import 'package:nai_launcher/features/queue/data/models/queue/replication_task.dart';
import 'package:nai_launcher/l10n/app_localizations.dart';

import '../../../../design_system/page_top_bar.dart';
import '../../../../design_system/layouts/adaptive_presenter.dart';
import '../../../../design_system/layouts/interaction_policy.dart';
import '../../../../design_system/layouts/window_size_class.dart';
import '../../../generation/providers/image_generation_provider.dart';
import '../../providers/queue_execution_provider.dart';
import '../../providers/replication_queue_provider.dart';
import '../../../../shared/widgets/common/app_toast.dart';
import '../../../../design_system/feedback/app_state_view.dart';
import '../../../../shared/utils/single_line_text_width.dart';
import '../../../../shared/widgets/common/themed_confirm_dialog.dart';
import 'enqueue_result_toast.dart';
import 'execution_stats_panel.dart';
import 'task_list_item.dart';
import 'task_edit_dialog.dart';

/// 队列管理页面 - 紧凑精致的现代化设计
class QueueManagementPage extends ConsumerStatefulWidget {
  final VoidCallback? onClose;
  final VoidCallback? onQueueStarted;

  const QueueManagementPage({super.key, this.onClose, this.onQueueStarted});

  @override
  ConsumerState<QueueManagementPage> createState() =>
      _QueueManagementPageState();
}

class _QueueManagementPageState extends ConsumerState<QueueManagementPage>
    with SingleTickerProviderStateMixin {
  late TabController _tabController;

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 3, vsync: this);
  }

  @override
  void dispose() {
    _tabController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final queueState = ref.watch(replicationQueueNotifierProvider);
    final executionState = ref.watch(queueExecutionNotifierProvider);
    final currentPrompt = ref.watch(
      generationParamsNotifierProvider.select((params) => params.prompt),
    );
    final tabHeight = (MediaQuery.textScalerOf(context).scale(14) * 1.5 + 16)
        .clamp(48.0, double.infinity)
        .toDouble();

    return Scaffold(
      appBar: PageTopBar.workspace(
        context: context,
        title: PageTitle(l10n.queue_management),
        centerTitle: false,
        actions: [
          // 暂停/继续按钮
          if (executionState.isRunning ||
              executionState.isReady ||
              executionState.isPaused)
            _buildActionButton(
              icon: executionState.isPaused
                  ? Icons.play_arrow_rounded
                  : Icons.pause_rounded,
              tooltip: executionState.isPaused
                  ? l10n.queue_resume
                  : l10n.queue_pause,
              onPressed: () async {
                final queue = ref.read(queueExecutionNotifierProvider.notifier);
                if (!executionState.isPaused) {
                  await queue.pause();
                  return;
                }
                final result = await queue.resume();
                if (context.mounted) showQueueStartResult(context, result);
              },
              isHighlighted: executionState.isPaused,
            ),
          if (!queueState.isEmpty || queueState.failedTasks.isNotEmpty)
            _buildActionButton(
              icon: Icons.delete_sweep_rounded,
              tooltip: l10n.queue_clearQueue,
              onPressed: () => _confirmClearQueue(context),
            ),
          _buildActionButton(
            icon: Icons.close_rounded,
            tooltip: l10n.common_close,
            onPressed: widget.onClose,
          ),
          const SizedBox(width: 4),
        ],
        bottom: PreferredSize(
          preferredSize: Size.fromHeight(tabHeight),
          child: _buildTabBar(theme, l10n, queueState, tabHeight),
        ),
      ),
      body: LayoutBuilder(
        builder: (context, constraints) {
          final textScale = MediaQuery.textScalerOf(context).scale(14) / 14;
          final statsRatio = textScale > 1.3 ? 0.58 : 0.45;
          final proposedStatsHeight = constraints.maxHeight * statsRatio;
          final maxStatsHeight = constraints.maxHeight < 160
              ? constraints.maxHeight
              : proposedStatsHeight
                    .clamp(160.0, constraints.maxHeight)
                    .toDouble();
          return Column(
            children: [
              ConstrainedBox(
                constraints: BoxConstraints(maxHeight: maxStatsHeight),
                child: SingleChildScrollView(
                  child: ExecutionStatsPanel(
                    onQueueStarted: widget.onQueueStarted,
                    onAddCurrentTask:
                        currentPrompt.trim().isEmpty ||
                            queueState.isFull ||
                            queueState.queueUnreadable
                        ? null
                        : _addCurrentTask,
                  ),
                ),
              ),
              AnimatedSize(
                duration: MediaQuery.disableAnimationsOf(context)
                    ? Duration.zero
                    : const Duration(milliseconds: 200),
                curve: Curves.easeOutCubic,
                child: queueState.isSelectionMode
                    ? _buildBatchOperationBar(theme, l10n, queueState)
                    : const SizedBox.shrink(),
              ),
              Expanded(
                child: TabBarView(
                  controller: _tabController,
                  children: [
                    _buildPendingTab(theme, l10n, queueState),
                    _buildCompletedTab(theme, l10n, queueState),
                    _buildFailedTab(theme, l10n, queueState),
                  ],
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  /// 构建操作按钮
  Widget _buildActionButton({
    required IconData icon,
    required String tooltip,
    required VoidCallback? onPressed,
    bool isHighlighted = false,
  }) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 2),
      child: IconButton(
        icon: Icon(
          icon,
          color: isHighlighted
              ? theme.colorScheme.primary
              : onPressed == null
              ? theme.disabledColor
              : null,
        ),
        tooltip: tooltip,
        onPressed: onPressed,
        style: IconButton.styleFrom(
          backgroundColor: isHighlighted
              ? theme.colorScheme.primaryContainer.withValues(alpha: 0.5)
              : null,
        ),
      ),
    );
  }

  /// 构建Tab栏
  Widget _buildTabBar(
    ThemeData theme,
    AppLocalizations l10n,
    ReplicationQueueState queueState,
    double tabHeight,
  ) {
    final tabs = [
      (
        icon: Icons.queue_rounded,
        label: l10n.queue_pending,
        count: queueState.count,
        unreadable: queueState.queueUnreadable,
      ),
      (
        icon: Icons.check_circle_outline_rounded,
        label: l10n.queue_completed,
        count: queueState.completedCount,
        unreadable: false,
      ),
      (
        icon: Icons.error_outline_rounded,
        label: l10n.queue_failed,
        count: queueState.failedCount,
        unreadable: queueState.failedTasksUnreadable,
      ),
    ];
    final labelStyle =
        TabBarTheme.of(context).labelStyle ?? theme.textTheme.titleSmall;
    final widest = tabs
        .map((tab) {
          final labelWidth = singleLineTextWidth(
            context,
            tab.label,
            labelStyle,
          );
          final countWidth = tab.count == 0
              ? 0.0
              : 18 +
                    singleLineTextWidth(
                      context,
                      tab.count > 99 ? '99+' : tab.count.toString(),
                      const TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                      ),
                    );
          return labelWidth + countWidth + 40;
        })
        .reduce((left, right) => left > right ? left : right);

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final scrollable = constraints.maxWidth < widest * tabs.length;
          return TabBar(
            controller: _tabController,
            isScrollable: scrollable,
            tabAlignment: scrollable ? TabAlignment.start : null,
            labelPadding: const EdgeInsets.symmetric(horizontal: 8),
            indicatorSize: TabBarIndicatorSize.tab,
            dividerColor: Colors.transparent,
            tabs: [
              for (final tab in tabs)
                _buildTab(
                  icon: tab.icon,
                  label: tab.label,
                  count: tab.count,
                  theme: theme,
                  height: tabHeight,
                  unreadable: tab.unreadable,
                ),
            ],
          );
        },
      ),
    );
  }

  /// 构建Tab项
  Widget _buildTab({
    required IconData icon,
    required String label,
    required int count,
    required ThemeData theme,
    required double height,
    bool unreadable = false,
  }) {
    return Tab(
      height: height,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(
            unreadable ? Icons.warning_amber_rounded : icon,
            size: 18,
            color: unreadable ? theme.colorScheme.error : null,
          ),
          const SizedBox(width: 6),
          Text(label),
          if (count > 0) ...[
            const SizedBox(width: 6),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
              decoration: BoxDecoration(
                color: theme.colorScheme.primary.withValues(alpha: 0.15),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Text(
                count > 99 ? '99+' : count.toString(),
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  color: theme.colorScheme.primary,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  /// 构建批量操作栏
  Widget _buildBatchOperationBar(
    ThemeData theme,
    AppLocalizations l10n,
    ReplicationQueueState queueState,
  ) {
    final interactionPolicy = context.interactionPolicy;
    final selectedChip = Container(
      constraints: BoxConstraints(
        minHeight: interactionPolicy.minimumControlExtent,
      ),
      alignment: Alignment.center,
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: theme.colorScheme.primaryContainer.withValues(alpha: 0.5),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        l10n.queue_selectedCount(queueState.selectedCount),
        style: TextStyle(
          color: theme.colorScheme.primary,
          fontWeight: FontWeight.w500,
          fontSize: 13,
        ),
      ),
    );
    final actions = <Widget>[
      _buildCompactButton(
        label: l10n.queue_selectAll,
        onPressed: () =>
            ref.read(replicationQueueNotifierProvider.notifier).selectAll(),
      ),
      _buildCompactButton(
        label: l10n.queue_invertSelection,
        onPressed: () => ref
            .read(replicationQueueNotifierProvider.notifier)
            .invertSelection(),
      ),
      _buildCompactButton(
        label: l10n.queue_cancelSelection,
        onPressed: () => ref
            .read(replicationQueueNotifierProvider.notifier)
            .exitSelectionMode(),
      ),
      FilledButton.icon(
        onPressed: queueState.selectedCount == 0
            ? null
            : () => ref
                  .read(replicationQueueNotifierProvider.notifier)
                  .pinSelectedToTop(),
        icon: const Icon(Icons.vertical_align_top_rounded, size: 16),
        label: Text(l10n.queue_pinToTop),
        style: FilledButton.styleFrom(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          minimumSize: Size(0, interactionPolicy.minimumControlExtent),
        ),
      ),
      FilledButton.tonalIcon(
        onPressed: queueState.selectedCount == 0
            ? null
            : _confirmDeleteSelected,
        icon: const Icon(Icons.delete_rounded, size: 16),
        label: Text(l10n.queue_delete),
        style: FilledButton.styleFrom(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          minimumSize: Size(0, interactionPolicy.minimumControlExtent),
          backgroundColor: Colors.red.withValues(alpha: 0.12),
          foregroundColor: Colors.red,
        ),
      ),
    ];

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.5),
        border: Border(
          bottom: BorderSide(
            color: theme.dividerColor.withValues(alpha: 0.3),
            width: 0.5,
          ),
        ),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final canUseSingleRow = WindowSizeClass.fromWidth(
            constraints.maxWidth,
          ).isExpandedOrWider;
          if (canUseSingleRow) {
            return Row(children: [selectedChip, const Spacer(), ...actions]);
          }
          return Wrap(
            spacing: 6,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [selectedChip, ...actions],
          );
        },
      ),
    );
  }

  /// 构建紧凑按钮
  Widget _buildCompactButton({
    required String label,
    required VoidCallback onPressed,
  }) {
    final interactionPolicy = context.interactionPolicy;
    return TextButton(
      onPressed: onPressed,
      style: TextButton.styleFrom(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        minimumSize: Size(0, interactionPolicy.minimumControlExtent),
      ),
      child: Text(label),
    );
  }

  /// 构建等待中Tab
  Widget _buildPendingTab(
    ThemeData theme,
    AppLocalizations l10n,
    ReplicationQueueState queueState,
  ) {
    if (queueState.queueUnreadable) {
      return AppStateView.error(title: l10n.queue_storageReadFailed);
    }
    if (queueState.isEmpty) {
      return AppStateView.empty(
        icon: Icons.inbox_rounded,
        title: l10n.queue_empty,
        message: l10n.queue_emptyHint,
      );
    }

    return ReorderableListView.builder(
      buildDefaultDragHandles: false,
      padding: const EdgeInsets.symmetric(vertical: 8),
      itemCount: queueState.tasks.length,
      onReorderItem: (oldIndex, newIndex) {
        ref
            .read(replicationQueueNotifierProvider.notifier)
            .reorder(oldIndex, newIndex);
      },
      proxyDecorator: (child, index, animation) {
        return AnimatedBuilder(
          animation: animation,
          builder: (context, _) {
            final elevation = Tween<double>(
              begin: 0,
              end: 6,
            ).evaluate(animation);
            return Material(
              elevation: elevation,
              borderRadius: BorderRadius.circular(12),
              child: child,
            );
          },
        );
      },
      itemBuilder: (context, index) {
        final task = queueState.tasks[index];
        return TaskListItem(
          key: Key(task.id),
          task: task,
          index: index,
          isSelectionMode: queueState.isSelectionMode,
          isSelected: queueState.selectedTaskIds.contains(task.id),
          onTap: () => _showTaskDetails(task),
          onEdit: () => _editTask(task),
          onDelete: () => ref
              .read(replicationQueueNotifierProvider.notifier)
              .remove(task.id),
        );
      },
    );
  }

  /// 构建已完成Tab
  Widget _buildCompletedTab(
    ThemeData theme,
    AppLocalizations l10n,
    ReplicationQueueState queueState,
  ) {
    if (queueState.completedTasks.isEmpty) {
      return AppStateView.empty(
        icon: Icons.check_circle_outline_rounded,
        title: l10n.queue_noCompletedTasks,
      );
    }

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
          child: Align(
            alignment: AlignmentDirectional.centerEnd,
            child: TextButton.icon(
              onPressed: _confirmClearCompletedTasks,
              icon: const Icon(Icons.delete_sweep_rounded, size: 18),
              label: Text(l10n.queue_clearCompletedTasks),
              style: TextButton.styleFrom(
                foregroundColor: theme.colorScheme.error,
              ),
            ),
          ),
        ),
        Expanded(
          child: ListView.builder(
            padding: const EdgeInsets.symmetric(vertical: 8),
            itemCount: queueState.completedTasks.length,
            itemBuilder: (context, index) {
              final task = queueState
                  .completedTasks[queueState.completedTasks.length - 1 - index];
              return TaskListItem(
                key: Key(task.id),
                task: task,
                index: index,
                onTap: () => _showTaskDetails(task),
                onDelete: () => ref
                    .read(replicationQueueNotifierProvider.notifier)
                    .removeCompletedTask(task.id),
              );
            },
          ),
        ),
      ],
    );
  }

  /// 构建失败Tab
  Widget _buildFailedTab(
    ThemeData theme,
    AppLocalizations l10n,
    ReplicationQueueState queueState,
  ) {
    if (queueState.failedTasksUnreadable) {
      return AppStateView.error(title: l10n.queue_storageReadFailed);
    }
    if (queueState.failedTasks.isEmpty) {
      return AppStateView.empty(
        icon: Icons.sentiment_satisfied_rounded,
        title: l10n.queue_noFailedTasks,
      );
    }

    return Column(
      children: [
        // 清空按钮
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              TextButton.icon(
                onPressed: () => ref
                    .read(replicationQueueNotifierProvider.notifier)
                    .clearFailedTasks(),
                icon: const Icon(Icons.delete_sweep_rounded, size: 18),
                label: Text(l10n.queue_clearFailedTasks),
                style: TextButton.styleFrom(foregroundColor: Colors.red),
              ),
            ],
          ),
        ),
        Expanded(
          child: ListView.builder(
            padding: const EdgeInsets.symmetric(vertical: 8),
            itemCount: queueState.failedTasks.length,
            itemBuilder: (context, index) {
              final task = queueState.failedTasks[index];
              return FailedTaskListItem(task: task);
            },
          ),
        ),
      ],
    );
  }

  Future<void> _addCurrentTask() async {
    final prompt = ref.read(generationParamsNotifierProvider).prompt.trim();
    if (prompt.isEmpty) {
      AppToast.warning(context, context.l10n.generation_pleaseInputPrompt);
      return;
    }

    final EnqueueResult result;
    try {
      result = await ref
          .read(replicationQueueNotifierProvider.notifier)
          .addCurrentCanvas();
    } on FormatException catch (error) {
      if (mounted) showEnqueuePreparationToast(context, error);
      return;
    } catch (error, stackTrace) {
      AppLogger.e(
        'Failed to add the current prompt to the queue',
        '${error.runtimeType}',
        stackTrace,
        'Queue',
      );
      if (mounted) showEnqueueErrorToast(context);
      return;
    }
    if (!mounted) return;
    if (result.queuedTaskIds.isNotEmpty || result.startedTaskIds.isNotEmpty) {
      _tabController.animateTo(0);
    }
    showEnqueueResultToast(
      context,
      result,
      successMessage: context.l10n.queue_taskAdded,
    );
  }

  void _showTaskDetails(ReplicationTask task) {
    AdaptivePresenter.showPanel<void>(
      context: context,
      title: context.l10n.queue_taskDetails,
      builder: (context, scrollController) => QueueTaskDetailView(
        task: task,
        scrollController: scrollController,
        framed: false,
      ),
    );
  }

  void _editTask(ReplicationTask task) {
    TaskEditDialog.show(context: context, task: task);
  }

  Future<void> _confirmClearQueue(BuildContext context) async {
    final l10n = context.l10n;
    final confirmed = await ThemedConfirmDialog.show(
      context: context,
      title: l10n.queue_confirmClear,
      content: l10n.queue_clearQueueConfirm,
      confirmText: l10n.common_confirm,
      cancelText: l10n.common_cancel,
      type: ThemedConfirmDialogType.danger,
      icon: Icons.delete_sweep_outlined,
    );

    if (confirmed && mounted) {
      await ref.read(queueExecutionNotifierProvider.notifier).clearQueue();
    }
  }

  Future<void> _confirmClearCompletedTasks() async {
    final queueState = ref.read(replicationQueueNotifierProvider);
    if (queueState.completedTasks.isEmpty) return;

    final l10n = context.l10n;
    final confirmed = await ThemedConfirmDialog.show(
      context: context,
      title: l10n.common_confirmClear,
      content: l10n.common_clearAllItemsConfirm(
        queueState.completedTasks.length,
        l10n.queue_completedTasks,
      ),
      confirmText: l10n.common_confirm,
      cancelText: l10n.common_cancel,
      type: ThemedConfirmDialogType.danger,
      icon: Icons.delete_sweep_outlined,
    );

    if (confirmed && mounted) {
      ref.read(replicationQueueNotifierProvider.notifier).clearCompletedTasks();
    }
  }

  Future<void> _confirmDeleteSelected() async {
    final l10n = context.l10n;
    final selectedCount = ref
        .read(replicationQueueNotifierProvider)
        .selectedCount;
    final confirmed = await ThemedConfirmDialog.show(
      context: context,
      title: l10n.common_confirmDelete,
      content: l10n.queue_confirmDeleteSelected(selectedCount),
      confirmText: l10n.common_confirm,
      cancelText: l10n.common_cancel,
      type: ThemedConfirmDialogType.danger,
      icon: Icons.delete_outline,
    );

    if (confirmed && mounted) {
      await ref
          .read(replicationQueueNotifierProvider.notifier)
          .deleteSelected();
    }
  }
}
