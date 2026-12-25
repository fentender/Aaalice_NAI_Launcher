import 'package:nai_launcher/features/agent/agent/llm_types.dart';
import 'package:nai_launcher/features/agent/agent_chat/providers/agent_chat_notifier.dart';
import 'package:nai_launcher/features/creation/agent_chat/services/creation_command.dart';

/// Capture the editor's real command at the conversation boundary, without an LLM.
mixin ArtworkChatCapture on AgentChatNotifier {
  CreationCommand? command;
  String? sentText;
  CreationCommand? Function()? _create;

  @override
  void Function() bindArtworkChat(
    String target,
    CreationCommand? Function() create,
  ) {
    _create = () => activeTarget == target ? create() : null;
    return () => _create = null;
  }

  @override
  Future<bool> sendContent(
    List<UserContent> content, {
    bool followUp = false,
    Future<void> Function()? onAccepted,
  }) async {
    sentText = UserMessage(content: content).text;
    command = _create?.call();
    if (command == null) return false;
    await onAccepted?.call();
    return true;
  }
}
