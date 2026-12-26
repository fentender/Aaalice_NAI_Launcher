import 'package:flutter_test/flutter_test.dart';
import 'package:nai_launcher/features/agent/data/models/agent/agent_settings.dart';
import 'package:nai_launcher/features/agent/agent_chat/services/agent_system_prompt.dart';

void main() {
  test(
    'override retains user instructions and runtime facts without a playbook',
    () {
      final prompt = buildAgentSystemPrompt(
        workspacePath: 'E:/exports',
        skillBlock: '<available_skills>CURRENT_SKILL</available_skills>',
        customInstructions: '请用中文回答，先给结论。',
        mode: AgentSystemPromptMode.override,
      );
      expect(prompt, startsWith('请用中文回答，先给结论。\n\n'));
      expect(prompt, contains('E:/exports'));
      expect(prompt, contains('CURRENT_SKILL'));
      expect(prompt, isNot(contains('list_local_generation_capabilities')));
      expect(prompt, isNot(contains('prepare_generation_queue_execution')));
      expect(prompt, isNot(contains('exactly three')));
    },
  );

  test(
    'default delegates tool choice and keeps specialized research optional',
    () {
      final prompt = buildAgentSystemPromptBody();
      expect(prompt, contains('Choose tools'));
      expect(prompt, contains('user’s language'));
      expect(prompt, isNot(contains('First use web_search')));
      expect(prompt, isNot(contains('get_prompt_state')));
      expect(prompt, isNot(contains('browse_online_gallery')));
    },
  );
}
