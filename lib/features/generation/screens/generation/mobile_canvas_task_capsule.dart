import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../app/shell/shell_panel.dart';
import '../../../../shared/utils/localization_extension.dart';
import '../../../queue/data/models/queue/replication_task_status.dart';
import '../../../queue/providers/queue_execution_provider.dart';
import '../../../queue/providers/replication_queue_provider.dart';
import '../../providers/generation/local_generation_controller.dart';

enum _TaskStatus { idle, waiting, running, paused, failed, completed }

final _canvasQueue = Provider((ref) {
  final queue = ref.watch(replicationQueueNotifierProvider);
  final execution = ref.watch(queueExecutionNotifierProvider);
  final computer = ref.watch(localGenerationProvider);
  final count = queue.unfinishedTaskCount;
  final blocked =
      execution.stopNotice != null ||
      execution.pausedForFailure ||
      queue.queueUnreadable ||
      queue.executionUnreadable ||
      queue.failedTasksUnreadable ||
      (computer.queueTask != null && computer.hasJob && !computer.busy);
  final running =
      execution.isRunning &&
      (computer.phase == LocalPhase.running ||
          computer.phase == LocalPhase.downloading ||
          computer.phase == LocalPhase.saving) &&
      queue.tasks.any(
        (task) =>
            task.id == computer.queueTask &&
            task.status == ReplicationTaskStatus.running,
      );
  final status = switch ((
    blocked,
    count > 0,
    execution.isPaused,
    running,
    queue.hasFailedTasks,
  )) {
    (true, _, _, _, _) => _TaskStatus.failed,
    (_, true, true, _, _) => _TaskStatus.paused,
    (_, true, _, true, _) => _TaskStatus.running,
    (_, true, _, _, _) => _TaskStatus.waiting,
    (_, _, _, _, true) => _TaskStatus.failed,
    _ => _TaskStatus.idle,
  };
  return (status: status, count: count, blocked: blocked, queue: queue);
});

/// 同一画板内保留计时。队列负责记录任务和保存结果，胶囊只呈现瞬时反馈。
class MobileCanvasTaskCapsule extends ConsumerStatefulWidget {
  const MobileCanvasTaskCapsule({
    super.key,
    required this.hitRegionKey,
    required this.preview,
  });

  final GlobalKey hitRegionKey;
  final Widget Function(double actionTopInset) preview;

  @override
  ConsumerState<MobileCanvasTaskCapsule> createState() =>
      _MobileCanvasTaskCapsuleState();
}

class _MobileCanvasTaskCapsuleState
    extends ConsumerState<MobileCanvasTaskCapsule> {
  static const _displayTime = Duration(seconds: 2);
  Timer? _collapse;
  _TaskStatus? _announcement;

  @override
  void dispose() {
    _collapse?.cancel();
    super.dispose();
  }

  void _expand({_TaskStatus? announcement}) {
    _collapse?.cancel();
    setState(() => _announcement = announcement);
    _collapse = Timer(_displayTime, () {
      setState(() {
        _collapse = null;
        _announcement = null;
      });
    });
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(_canvasQueue, (previous, next) {
      if (previous == null ||
          previous.queue.isLoading ||
          next.queue.isLoading) {
        return;
      }
      final old = previous.queue;
      final queue = next.queue;
      final newFailure =
          !identical(old.failedTasks, queue.failedTasks) &&
          queue.failedTasks.any(
            (task) => !old.failedTasks.any((past) => past.id == task.id),
          );
      if (newFailure || next.blocked && !previous.blocked) {
        _expand(announcement: _TaskStatus.failed);
      } else if (next.count == 0 &&
          !next.blocked &&
          previous.count > 0 &&
          queue.completedTasks.lastOrNull?.id !=
              old.completedTasks.lastOrNull?.id &&
          queue.completedTasks.isNotEmpty) {
        _expand(announcement: _TaskStatus.completed);
      } else if (queue.savedEnqueueRevision > old.savedEnqueueRevision ||
          next.status == _TaskStatus.paused && previous.status != next.status) {
        if (next.status != _TaskStatus.idle) _expand();
      }
    });
    final value = ref.watch(_canvasQueue);
    final status = switch ((_announcement, value.status)) {
      (_TaskStatus.completed, _) when value.count == 0 && !value.blocked =>
        _TaskStatus.completed,
      (_TaskStatus.failed, final current) when current != _TaskStatus.idle =>
        _TaskStatus.failed,
      _ => value.status,
    };
    final visible = status != _TaskStatus.idle;
    return Stack(
      fit: StackFit.expand,
      children: [
        widget.preview(visible ? 50 : 4),
        if (visible)
          PositionedDirectional(
            top: 6,
            end: 11,
            child: _capsule(
              context,
              status,
              value.count,
              value.queue.failedCount,
            ),
          ),
      ],
    );
  }

  Widget _capsule(
    BuildContext context,
    _TaskStatus status,
    int unfinished,
    int failed,
  ) {
    final expanded = _collapse != null;
    final count = unfinished > 0 ? unfinished : failed;
    final l = context.l10n;
    final (icon, label, color) = switch (status) {
      _TaskStatus.running => (
        Icons.equalizer_rounded,
        l.generation_canvasRunning,
        const Color(0xff72e6ba),
      ),
      _TaskStatus.paused => (
        Icons.pause_rounded,
        l.queue_paused,
        const Color(0xffffd369),
      ),
      _TaskStatus.waiting => (
        Icons.schedule_rounded,
        l.queue_pending,
        const Color(0xffffd369),
      ),
      _TaskStatus.failed => (
        Icons.error_outline_rounded,
        l.queue_failed,
        const Color(0xffffa6a6),
      ),
      _ => (Icons.check_rounded, l.queue_completed, Colors.white),
    };
    final description = count == 0
        ? '${l.queue_management} · $label'
        : '${l.queue_management} · $label · $count';
    return KeyedSubtree(
      key: widget.hitRegionKey,
      child: Tooltip(
        message: description,
        excludeFromSemantics: true,
        child: Semantics(
          button: true,
          liveRegion: expanded,
          label: description,
          child: InkWell(
            key: const ValueKey('generation-task-capsule'),
            borderRadius: BorderRadius.circular(24),
            onTap: () {
              FocusManager.instance.primaryFocus?.unfocus();
              ref.read(shellPanelProvider.notifier).open(ShellPanel.queue);
            },
            child: ExcludeSemantics(
              child: ConstrainedBox(
                constraints: const BoxConstraints(
                  minWidth: 53,
                  minHeight: 44,
                  maxWidth: 170,
                ),
                child: Center(
                  widthFactor: 1,
                  child: _animateWidth(
                    context,
                    Container(
                      height: 32,
                      constraints: const BoxConstraints(minWidth: 53),
                      padding: const EdgeInsets.symmetric(horizontal: 9),
                      decoration: BoxDecoration(
                        color: const Color(0xeb292932),
                        border: Border.all(color: const Color(0xff555560)),
                        borderRadius: BorderRadius.circular(18),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        mainAxisAlignment: MainAxisAlignment.center,
                        spacing: 6,
                        children: [
                          if (status == _TaskStatus.running)
                            _RunningMark(color: color)
                          else
                            Icon(icon, size: 16, color: color),
                          if (expanded || status == _TaskStatus.completed)
                            Flexible(
                              child: FittedBox(
                                fit: BoxFit.scaleDown,
                                child: Text(
                                  label,
                                  key: const ValueKey(
                                    'generation-task-capsule-status',
                                  ),
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                            ),
                          if (count > 0 && status != _TaskStatus.completed)
                            Container(
                              padding: expanded
                                  ? const EdgeInsets.symmetric(horizontal: 5)
                                  : EdgeInsets.zero,
                              decoration: expanded
                                  ? BoxDecoration(
                                      color: Colors.white12,
                                      borderRadius: BorderRadius.circular(6),
                                    )
                                  : null,
                              child: FittedBox(
                                fit: BoxFit.scaleDown,
                                child: Text(
                                  '$count',
                                  key: const ValueKey(
                                    'generation-task-capsule-count',
                                  ),
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

Widget _animateWidth(BuildContext context, Widget child) {
  if (MediaQuery.disableAnimationsOf(context)) return child;
  return AnimatedSize(
    alignment: Alignment.centerRight,
    duration: const Duration(milliseconds: 160),
    curve: Curves.easeOut,
    child: child,
  );
}

class _RunningMark extends StatefulWidget {
  const _RunningMark({required this.color});

  final Color color;

  @override
  State<_RunningMark> createState() => _RunningMarkState();
}

class _RunningMarkState extends State<_RunningMark> {
  Timer? _beat;
  int _phase = 0;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context) ||
        !TickerMode.valuesOf(context).enabled) {
      _beat?.cancel();
      _beat = null;
    } else {
      _beat ??= Timer.periodic(const Duration(milliseconds: 460), (_) {
        setState(() => _phase = (_phase + 1) % 3);
      });
    }
  }

  @override
  void dispose() {
    _beat?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => SizedBox(
    width: 16,
    height: 18,
    child: Row(
      mainAxisAlignment: MainAxisAlignment.center,
      spacing: 2,
      children: [
        for (var i = 0; i < 3; i++)
          AnimatedContainer(
            width: 3,
            height: const [8.0, 15.0, 11.0][(i + _phase) % 3],
            duration: MediaQuery.disableAnimationsOf(context)
                ? Duration.zero
                : const Duration(milliseconds: 160),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(2),
              color: widget.color,
            ),
          ),
      ],
    ),
  );
}
