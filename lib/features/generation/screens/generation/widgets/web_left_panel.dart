import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:nai_launcher/shared/utils/localization_extension.dart';
import '../../../providers/generation/local_generation_controller.dart';
import '../../../../../shared/providers/layout_state_provider.dart';
import '../../../../character/widgets/character/inline_character_section.dart';
import '../../../../gallery/widgets/raster_cache/raster_cache_boundary.dart';
import 'collapsed_panel.dart';
import 'generation_controls/generation_controls.dart';
import 'generation_workspace_header.dart';
import 'img2img_panel.dart';
import 'local_canvas_parameters.dart';
import 'precise_reference_panel.dart';
import '../../../../prompt/screens/generation/widgets/prompt_input.dart';
import '../../../../prompt/screens/generation/widgets/prompt_input_controller.dart';
import '../../../../prompt/screens/generation/widgets/reverse_prompt_panel.dart';
import 'unified_reference_panel.dart';

/// 官网式布局左栏
///
/// 共享画布快捷操作，提示词和参考工具沿用一体式滚动列。
class WebLeftPanel extends ConsumerStatefulWidget {
  final ValueNotifier<bool> negativeModeNotifier;
  final PromptInputController promptInputController;
  final GlobalKey promptInputKey;
  final bool isResizing;

  const WebLeftPanel({
    super.key,
    required this.negativeModeNotifier,
    required this.promptInputController,
    required this.promptInputKey,
    this.isResizing = false,
  });

  @override
  ConsumerState<WebLeftPanel> createState() => _WebLeftPanelState();
}

class _WebLeftPanelState extends ConsumerState<WebLeftPanel> {
  static const double _expandedContentMinWidth = 319;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final layoutState = ref.watch(layoutStateNotifierProvider);

    final width = layoutState.webLeftPanelExpanded
        ? layoutState.webLeftPanelWidth
        : 40.0;
    final decoration = BoxDecoration(
      color: theme.colorScheme.surface,
      border: Border(right: BorderSide(color: theme.dividerColor, width: 1)),
    );

    final child = LayoutBuilder(
      builder: (context, constraints) {
        // AnimatedContainer 会先切换业务状态，再逐帧过渡实际宽度。
        // 只有当前帧真正容得下完整内容时才构建展开态，避免其内部所有
        // Row 在 40px 附近仍按桌面侧栏排版。
        final showExpandedContent =
            layoutState.webLeftPanelExpanded &&
            constraints.maxWidth >= _expandedContentMinWidth;
        if (showExpandedContent) {
          return KeyedSubtree(
            key: const ValueKey('web-left-panel-expanded-content'),
            child: _buildExpanded(context, theme),
          );
        }
        return CollapsedPanel(
          key: const ValueKey('web-left-panel-compact-content'),
          icon: Icons.edit_note,
          label: context.l10n.generation_params,
          onTap: () => ref
              .read(layoutStateNotifierProvider.notifier)
              .setWebLeftPanelExpanded(true),
        );
      },
    );

    // Keep the same subtree while dragging: replacing the container reparents
    // the keyed prompt and its active OverlayPortal during layout.
    return RasterCacheBoundary(
      child: AnimatedContainer(
        duration: widget.isResizing || MediaQuery.disableAnimationsOf(context)
            ? Duration.zero
            : const Duration(milliseconds: 200),
        width: width,
        decoration: decoration,
        child: child,
      ),
    );
  }

  Widget _buildExpanded(BuildContext context, ThemeData theme) {
    final computer = ref.watch(localGenerationProvider);
    final usesComputer = computer.usesComputer;

    return Column(
      children: [
        GenerationWorkspaceHeader(
          key: const ValueKey('web-generation-workspace-header'),
          onCollapse: () => ref
              .read(layoutStateNotifierProvider.notifier)
              .setWebLeftPanelExpanded(false),
        ),

        Expanded(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const DesktopCanvasParameters(),
                const SizedBox(height: 10),

                // 提示词：随内容自由增高（官网式）
                PromptInputWidget(
                  key: widget.promptInputKey,
                  controller: widget.promptInputController,
                  autoGrow: true,
                  showMaximizeButton: false,
                  negativeModeNotifier: widget.negativeModeNotifier,
                ),
                const SizedBox(height: 10),

                // 角色区：内联在主提示词正下方（官网式，内容常显）
                if (!usesComputer) const InlineCharacterSection(),
                const SizedBox(height: 10),

                // 功能面板：反推 / 图生图 / 风格迁移 / 精准参考
                const ReversePromptPanel(),
                const SizedBox(height: 8),
                if (usesComputer)
                  const LocalCanvasParameters()
                else ...[
                  const Img2ImgPanel(),
                  const SizedBox(height: 8),
                  const UnifiedReferencePanel(),
                  const SizedBox(height: 8),
                  const PreciseReferencePanel(),
                ],
              ],
            ),
          ),
        ),

        // 钉底生成控制条（压扁）
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          decoration: BoxDecoration(
            color: theme.colorScheme.surface.withValues(alpha: 0.5),
            border: Border(
              top: BorderSide(color: theme.dividerColor, width: 1),
            ),
          ),
          child: const GenerationControls(compact: true),
        ),
      ],
    );
  }
}
