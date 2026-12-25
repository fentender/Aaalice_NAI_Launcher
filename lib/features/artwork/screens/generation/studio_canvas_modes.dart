import 'package:flutter/material.dart';

import '../../../../design_system/page_top_bar.dart';
import '../../../../design_system/theme/theme_extension.dart';
import '../../../../shared/utils/localization_extension.dart';
import '../../../agent/agent_chat/widgets/agent_chat_entry_button.dart';
import '../../../agent/agent_chat/widgets/agent_chat_panel.dart';
import 'studio_canvas_layout.dart';

PreferredSizeWidget canvasAgentBar(
  BuildContext context, {
  required String title,
  required VoidCallback close,
}) => PageTopBar.workspace(
  context: context,
  leading: BackButton(onPressed: close),
  title: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
  actions: [CanvasModeSwitch(agent: true, onSwitch: close)],
);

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
    final theme = Theme.of(context);
    final l = context.l10n;
    final compact =
        MediaQuery.sizeOf(context).width < 350 ||
        MediaQuery.textScalerOf(context).scale(14) > 17;
    Widget option(bool assistant, String label, Widget icon) {
      final selected = agent == assistant;
      return Semantics(
        selected: selected,
        button: true,
        label: label,
        child: InkWell(
          key: ValueKey(
            assistant
                ? 'generation-assistant-action'
                : 'generation-manual-action',
          ),
          borderRadius: BorderRadius.circular(16),
          onTap: selected ? null : onSwitch,
          child: SizedBox(
            width: compact
                ? 44
                : assistant
                ? 78
                : 56,
            height: 44,
            child: AnimatedContainer(
              margin: const EdgeInsets.symmetric(vertical: 5, horizontal: 2),
              duration: MediaQuery.disableAnimationsOf(context)
                  ? Duration.zero
                  : const Duration(milliseconds: 180),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(14),
                color: selected ? theme.colorScheme.primaryContainer : null,
              ),
              alignment: Alignment.center,
              child: compact
                  ? Tooltip(message: label, child: icon)
                  : Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        if (assistant) ...[
                          SizedBox.square(
                            dimension: 15,
                            child: FittedBox(child: icon),
                          ),
                          const SizedBox(width: 3),
                        ],
                        Flexible(
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            child: ExcludeSemantics(
                              child: Text(
                                label,
                                style: theme.textTheme.labelLarge?.copyWith(
                                  color: selected
                                      ? theme.colorScheme.onPrimaryContainer
                                      : theme.colorScheme.onSurfaceVariant,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
            ),
          ),
        ),
      );
    }

    return Material(
      color: theme.colorScheme.surfaceContainer,
      borderRadius: BorderRadius.circular(18),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          option(
            false,
            l.settings_manual,
            const Icon(Icons.tune_rounded, size: 19),
          ),
          option(true, l.nav_agent, const AgentChatEntryButton.indicator()),
        ],
      ),
    );
  }
}

/// Both hosts own their image and manual controls. Chat owns one continuous draft.
class StudioCanvasModes extends StatefulWidget {
  const StudioCanvasModes({
    super.key,
    required this.agent,
    required this.keyboard,
    required this.preview,
    required this.minimumPreviewHeight,
    required this.manual,
    this.controlsKey,
    this.artwork,
    this.artworkStatus,
  });

  final bool agent;
  final bool keyboard;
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
  double _fraction = .5;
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
              .clamp(260.0, double.infinity)
              .clamp(0.0, available);
    return SizedBox(
      height: panelHeight,
      child: Column(
        children: [
          if (!widget.keyboard)
            GestureDetector(
              key: const ValueKey('generation-agent-resize'),
              behavior: HitTestBehavior.opaque,
              onVerticalDragUpdate: (event) => setState(() {
                _fraction = (_fraction - event.delta.dy / height).clamp(
                  .35,
                  .78,
                );
              }),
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
