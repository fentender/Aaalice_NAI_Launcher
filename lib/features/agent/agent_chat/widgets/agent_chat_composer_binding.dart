import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers/agent_chat_composer_images.dart';
import '../providers/agent_chat_notifier.dart';
import 'agent_chat_panel_controller.dart';

/// 文本编辑值和焦点属于输入表面，草稿文字及附件属于会话。
class AgentChatComposerBinding {
  AgentChatComposerBinding(this.ref, this.controller) {
    controller.inputController.addListener(_publish);
  }

  final WidgetRef ref;
  final AgentChatPanelController controller;
  String? _session;
  bool _syncing = false;
  String _lastText = '';
  List<PendingAgentChatImage> _lastImages = const [];

  void sync(AgentChatState state, {bool active = true}) {
    final session = active ? state.activeSessionId : null;
    _session = session;
    final images = ref.watch(
      agentChatComposerImagesProvider.select((images) => images[session]),
    );
    _syncing = true;
    try {
      controller.syncPendingImages(images ?? const []);
      controller.syncComposerText(active ? state.composerText : '');
      _lastText = controller.inputController.text;
      _lastImages = controller.pendingImages;
    } finally {
      _syncing = false;
    }
  }

  void _publish() {
    final session = _session;
    if (_syncing || session == null) return;
    final state = ref.read(agentChatNotifierProvider);
    if (state.activeSessionId != session || state.sessionTransitioning) {
      return;
    }
    final text = controller.inputController.text;
    final images = controller.pendingImages;
    if (text == _lastText && listEquals(images, _lastImages)) return;
    _lastText = text;
    _lastImages = images;
    ref
        .read(agentChatComposerImagesProvider.notifier)
        .setImages(session, images);
    ref.read(agentChatNotifierProvider.notifier).setComposerText(text);
  }

  void dispose() {
    controller.inputController.removeListener(_publish);
  }
}
