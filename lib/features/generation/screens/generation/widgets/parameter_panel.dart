import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../providers/generation/local_generation_controller.dart';
import '../../../../character/widgets/character/inline_character_section.dart';
import 'img2img_panel.dart';
import 'local_canvas_parameters.dart';
import 'precise_reference_panel.dart';
import '../../../../prompt/screens/generation/widgets/reverse_prompt_panel.dart';
import 'unified_reference_panel.dart';

/// 桌面画布与移动端专项工作流入口。
class ParameterPanel extends ConsumerWidget {
  const ParameterPanel({super.key, this.showCharacterEditor = false});

  /// 经典桌面侧栏承载角色编辑；移动端通过独立角色管理界面进入。
  final bool showCharacterEditor;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final pc = ref.watch(localGenerationProvider);
    return ListView(
      padding: const EdgeInsets.all(12),
      children: [
        if (showCharacterEditor) const DesktopCanvasParameters(),
        if (showCharacterEditor && !pc.usesComputer)
          const InlineCharacterSection(),
        if (pc.usesComputer)
          const LocalCanvasParameters()
        else ...const [
          ReversePromptPanel(),
          SizedBox(height: 8),
          Img2ImgPanel(),
          SizedBox(height: 8),
          UnifiedReferencePanel(),
          PreciseReferencePanel(),
        ],
      ],
    );
  }
}
