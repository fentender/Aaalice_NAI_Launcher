import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:nai_launcher/core/storage/local_storage_service.dart';
import 'package:nai_launcher/features/generation/providers/generation/workflow_panel_reveal_provider.dart';
import 'package:nai_launcher/features/generation/services/image_workflow_launcher.dart';

import '../../helpers/memory_local_storage.dart';

void main() {
  test('助手从服务打开既有放大和增强工作流时请求呈现专业面板', () {
    final container = ProviderContainer(
      overrides: [
        localStorageServiceProvider.overrideWith((ref) => MemoryLocalStorage()),
      ],
    );
    addTearDown(container.dispose);
    final bytes = Uint8List.fromList(
      img.encodePng(img.Image(width: 4, height: 4)),
    );

    final launch = Provider(
      (ref) => (
        upscale: () => ImageWorkflowLauncher.openUpscaleFromRef(ref, bytes),
        enhance: () => ImageWorkflowLauncher.openEnhanceFromRef(ref, bytes),
      ),
    );
    container.read(launch).upscale();
    expect(container.read(workflowPanelRevealProvider), 1);
    container.read(launch).enhance();
    expect(container.read(workflowPanelRevealProvider), 2);
  });
}
