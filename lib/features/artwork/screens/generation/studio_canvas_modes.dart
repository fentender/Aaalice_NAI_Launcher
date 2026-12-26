import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart';

import '../../../../design_system/theme/theme_extension.dart';
import '../../../../shared/utils/localization_extension.dart';
import '../../../agent/agent_chat/widgets/agent_chat_panel.dart';
import 'studio_canvas_layout.dart';

class CanvasModeSwitch extends StatelessWidget {
  const CanvasModeSwitch({
    super.key,
    required this.agent,
    required this.onSwitch,
  });

  final bool agent;
  final VoidCallback onSwitch;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final current = agent ? l.nav_agent : l.settings_manual;
    final destination = agent ? l.settings_manual : l.nav_agent;
    final colors = Theme.of(context).colorScheme;
    return IconButton(
      key: ValueKey(
        agent ? 'generation-manual-action' : 'generation-assistant-action',
      ),
      icon: const Icon(Icons.tune_rounded, size: 19),
      selectedIcon: const Icon(Icons.auto_awesome, size: 19),
      isSelected: agent,
      style: IconButton.styleFrom(
        minimumSize: const Size.square(44),
        visualDensity: VisualDensity.standard,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        backgroundColor: agent ? colors.primaryContainer : null,
        foregroundColor: agent
            ? colors.onPrimaryContainer
            : colors.onSurfaceVariant,
      ),
      tooltip: l.canvas_switchMode(current, destination),
      onPressed: onSwitch,
    );
  }
}

/// Both hosts own their image and manual controls. Chat owns one continuous draft.
class StudioCanvasModes extends StatefulWidget {
  const StudioCanvasModes({
    super.key,
    required this.agent,
    required this.keyboard,
    required this.onExitAgent,
    required this.preview,
    required this.minimumPreviewHeight,
    required this.manual,
    this.controlsKey,
    this.artwork,
    this.artworkStatus,
  });

  final bool agent;
  final bool keyboard;
  final VoidCallback onExitAgent;
  final Widget preview;
  final double Function(BuildContext, double) minimumPreviewHeight;
  final Widget manual;
  final Key? controlsKey;
  final ArtworkChatTarget? artwork;
  final Widget? artworkStatus;

  @override
  State<StudioCanvasModes> createState() => _StudioCanvasModesState();
}

class _StudioCanvasModesState extends State<StudioCanvasModes> {
  static const double _minimumFraction = .35;
  static const double _minimumHeight = 260;

  double _fraction = .5;
  double _resizeDistance = 0;
  late bool _opened = widget.agent;

  @override
  void didUpdateWidget(StudioCanvasModes oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.agent) _opened = true;
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, bounds) {
      final theme = Theme.of(context).appTheme;
      final agent = widget.agent;
      return StudioCanvasLayout(
        minimumPreviewHeight: agent
            ? (_, _) => 96
            : widget.minimumPreviewHeight,
        preview: widget.preview,
        composer: TweenAnimationBuilder<double>(
          key: widget.controlsKey,
          duration: MediaQuery.disableAnimationsOf(context)
              ? Duration.zero
              : theme.normalDuration,
          curve: theme.standardCurve,
          tween: Tween(end: agent ? 1 : 0),
          builder: (context, progress, child) => Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              _panel(1 - progress, !agent, widget.manual),
              if (child != null) _panel(progress, agent, child),
            ],
          ),
          child: _opened ? _conversation(bounds.maxHeight) : null,
        ),
      );
    },
  );

  // A running command may outlive a mode change. Keep the panel, not its focus.
  Widget _panel(double fraction, bool active, Widget panel) => Visibility(
    visible: fraction > 0,
    maintainState: true,
    child: IgnorePointer(
      ignoring: !active,
      child: ExcludeFocus(
        excluding: !active,
        child: ClipRect(
          child: Align(
            alignment: Alignment.bottomCenter,
            heightFactor: fraction,
            child: Opacity(opacity: fraction, child: panel),
          ),
        ),
      ),
    ),
  );

  Widget _conversation(double height) {
    final available = (height - 20).clamp(0.0, height);
    final panelHeight = widget.keyboard
        ? available
        : (height * _fraction)
              .clamp(_minimumHeight, double.infinity)
              .clamp(0.0, available);
    return SizedBox(
      height: panelHeight,
      child: Column(
        children: [
          if (!widget.keyboard)
            GestureDetector(
              key: const ValueKey('generation-agent-resize'),
              behavior: HitTestBehavior.opaque,
              dragStartBehavior: DragStartBehavior.down,
              onVerticalDragStart: (_) => _resizeDistance = 0,
              onVerticalDragUpdate: (event) {
                _resizeDistance += event.delta.dy;
                setState(() {
                  _fraction = (_fraction - event.delta.dy / height).clamp(
                    _minimumFraction,
                    .78,
                  );
                });
              },
              onVerticalDragEnd: (event) {
                final atMinimum =
                    _fraction == _minimumFraction ||
                    height * _fraction <= _minimumHeight;
                if (_resizeDistance >= 24 &&
                    ((event.primaryVelocity ?? 0) >= 900 || atMinimum)) {
                  widget.onExitAgent();
                }
              },
              child: SizedBox(
                width: double.infinity,
                height: 24,
                child: Center(
                  child: Container(
                    width: 40,
                    height: 4,
                    decoration: BoxDecoration(
                      color: Theme.of(context).colorScheme.outlineVariant,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
              ),
            ),
          Expanded(
            child: AgentChatPanel(
              key: const ValueKey('generation-agent-chat-panel'),
              generationCanvas: true,
              artwork: widget.artwork,
              artworkStatus: widget.artworkStatus,
            ),
          ),
        ],
      ),
    );
  }
}
