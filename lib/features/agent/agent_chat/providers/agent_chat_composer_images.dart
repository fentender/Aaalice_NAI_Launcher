import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/pending_agent_chat_image.dart';

final agentChatComposerImagesProvider =
    NotifierProvider<
      AgentChatComposerImages,
      Map<String, List<PendingAgentChatImage>>
    >(AgentChatComposerImages.new);

/// 原始附件只留在当前进程，按会话隔离，供所有输入表面共享。
class AgentChatComposerImages
    extends Notifier<Map<String, List<PendingAgentChatImage>>> {
  @override
  Map<String, List<PendingAgentChatImage>> build() => const {};

  void setImages(String session, List<PendingAgentChatImage> images) {
    if (session.isEmpty ||
        listEquals(state[session] ?? const <PendingAgentChatImage>[], images)) {
      return;
    }
    state = Map<String, List<PendingAgentChatImage>>.unmodifiable({
      for (final entry in state.entries)
        if (entry.key != session) entry.key: entry.value,
      if (images.isNotEmpty)
        session: List<PendingAgentChatImage>.unmodifiable(images),
    });
  }
}
