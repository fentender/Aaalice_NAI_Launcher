import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' as ui;

import '../../agent/llm_types.dart';
import '../../../prompt/data/models/prompt_assistant/prompt_assistant_models.dart';
import '../../../prompt/prompt_assistant/models/assistant_model_capability.dart';
import 'agent_chat_inline_image_policy.dart';

enum CreationImageError implements Exception { vision, tooLarge, invalid }

bool acceptsCreationImages(ProviderConfig provider, String model) =>
    provider.allowImageInput &&
    provider.protocol.supportsImagePayload &&
    AssistantModelCatalog.catalogProfile(
          provider: provider,
          model: model,
        )?.imageInput ==
        true;

/// 创作指令按画布的编号发送，正文里提及图片的顺序不改变附件顺序。
Future<List<ImageContent>> creationImages(List<Uint8List> references) async {
  final images = <ImageContent>[];
  for (final bytes in references) {
    final check = AgentChatInlineImagePolicy.check(bytes);
    if (check is AgentChatInlineImageRejected) {
      throw check.reason == AgentChatInlineImageRejection.tooLarge
          ? CreationImageError.tooLarge
          : CreationImageError.invalid;
    }
    // 旧草稿可能只有有效的文件头。提交前确认每张原件都能解码。
    try {
      final codec = await ui.instantiateImageCodec(
        bytes,
        targetWidth: 8,
        targetHeight: 8,
      );
      try {
        final frame = await codec.getNextFrame();
        frame.image.dispose();
      } finally {
        codec.dispose();
      }
    } on Exception {
      // dart:ui 编解码器仅以 Exception 报告无效编码或损坏帧。
      throw CreationImageError.invalid;
    }
    images.add(
      ImageContent(
        source: ImageSource.base64(
          mimeType: (check as AgentChatInlineImageAccepted).mimeType,
          base64Data: base64Encode(bytes),
        ),
      ),
    );
  }
  return images;
}
