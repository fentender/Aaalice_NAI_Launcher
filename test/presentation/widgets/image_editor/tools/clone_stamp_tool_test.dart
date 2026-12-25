import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nai_launcher/features/generation/widgets/image_editor/tools/tool_setting_rows.dart';

import '../image_editor_workspace_harness.dart';
import 'tool_panel_matrix.dart';

void main() {
  testWidgets('不透明度以百分比显示，调整后写回工具', (tester) async {
    await pumpEditorWorkspace(
      tester,
      viewSize: const Size(1180, 760),
      toolId: 'clone_stamp',
    );

    tester.semantics.decrease(toolSliderSemantics('Opacity'));
    await tester.pump();

    expect(
      find.descendant(
        of: find.byType(ToolSettingRows),
        matching: find.text('95%'),
      ),
      findsOneWidget,
    );
  });
}
