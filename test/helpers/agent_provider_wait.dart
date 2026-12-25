import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nai_launcher/features/agent/agent_chat/providers/agent_chat_notifier.dart';
import 'package:nai_launcher/features/agent/agent_settings/providers/agent_settings_provider.dart';

import 'provider_wait.dart';

// 聊天初始化结束时设置可能还不能写入。需要两者的操作必须等各自就绪。
Future<void> waitForChatAndSettings(
  ProviderContainer container,
  ProviderListenable<AgentChatState> chat,
) async {
  await waitForProviderState(
    container,
    chat,
    (state) => state.initialized,
    'Agent 会话未完成初始化',
  );
  await waitForAgentSettings(container);
  expect(container.read(agentSettingsProvider).error, isEmpty);
}

Future<void> waitForAgentSettings(ProviderContainer container) =>
    waitForProviderState(
      container,
      agentSettingsProvider,
      (state) => state.initialized,
      'Agent 设置未完成初始化',
    );
