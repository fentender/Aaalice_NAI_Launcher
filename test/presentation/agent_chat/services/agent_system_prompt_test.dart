import 'package:flutter_test/flutter_test.dart';
import 'package:nai_launcher/features/agent/data/models/agent/agent_settings.dart';
import 'package:nai_launcher/features/agent/agent_chat/services/agent_system_prompt.dart';

void main() {
  test('plain-language replacement retains current execution context', () {
    final prompt = buildAgentSystemPrompt(
      workspacePath: 'E:/exports',
      webAccessEnabled: false,
      skillBlock: '<available_skills>CURRENT_SKILL</available_skills>',
      customInstructions: '请用中文回答，先给结论。',
      mode: AgentSystemPromptMode.override,
    );
    expect(prompt, startsWith('请用中文回答，先给结论。\n\n'));
    expect(prompt, isNot(contains('You are the AI agent inside Aaalice')));
    expect(
      prompt,
      isNot(contains('Character identity and appearance research:')),
    );
    expect(prompt, contains('E:/exports'));
    expect(prompt, contains('CURRENT_SKILL'));
    expect(prompt, contains('Web access is disabled'));
    expect(prompt, contains('list_local_generation_capabilities'));
    expect(prompt, contains('application permission gate is authoritative'));
  });

  test('完全访问在自定义指令下也不额外要求用户确认队列', () {
    final prompt = buildAgentSystemPrompt(
      workspacePath: 'workspace',
      webAccessEnabled: false,
      skillBlock: '',
      skipApprovals: true,
      customInstructions: '请用中文。',
      mode: AgentSystemPromptMode.override,
    );
    expect(prompt, contains('without asking for confirmation'));
    expect(prompt, contains('prepare_generation_queue_execution'));
    expect(prompt, isNot(contains('After the user confirms this queue')));
  });

  test('runtime context refreshes without editing saved user text', () {
    const custom = '按我的风格回复。';
    final old = buildAgentSystemPrompt(
      workspacePath: '/old-device/exports',
      webAccessEnabled: false,
      skillBlock: 'OLD_SKILL',
      customInstructions: custom,
      mode: AgentSystemPromptMode.override,
    );
    final current = buildAgentSystemPrompt(
      workspacePath: '/new-device/exports',
      webAccessEnabled: true,
      skillBlock: 'NEW_SKILL',
      customInstructions: custom,
      mode: AgentSystemPromptMode.override,
    );
    expect(old, contains('/old-device/exports'));
    expect(current, startsWith(custom));
    expect(current, contains('/new-device/exports'));
    expect(current, contains('NEW_SKILL'));
    expect(current, isNot(contains('OLD_SKILL')));
    expect(current, isNot(contains('/old-device/exports')));
    expect(current, isNot(contains('Web access is disabled')));
    expect(current, contains('web_search returns'));
  });

  test(
    'character research is composed into the prompt and respects unavailable web access',
    () {
      final online = buildAgentSystemPrompt(
        workspacePath: 'workspace',
        webAccessEnabled: true,
        skillBlock: 'CUSTOM SKILL',
      );
      final offline = buildAgentSystemPrompt(
        workspacePath: 'workspace',
        webAccessEnabled: false,
        skillBlock: '',
      );
      final research = online.substring(
        online.indexOf('Character identity and appearance research:'),
      );
      expect(
        research.indexOf('web_search'),
        lessThan(research.indexOf('search_tags')),
      );
      expect(
        research.indexOf('search_tags'),
        lessThan(research.indexOf('browse_online_gallery')),
      );
      expect(research, contains('asks whether you know a named character'));
      expect(
        research,
        contains('not authorize editing prompts or generating an image'),
      );
      expect(online, contains('CUSTOM SKILL'));
      expect(offline, contains('Web access is disabled'));
      expect(offline, isNot(contains('First use web_search')));
      expect(online, contains('prepare_generation_queue_execution'));
      expect(online, contains('queue_preparation_id and confirmed: true'));
      expect(online, contains('approval UI for protected actions'));
    },
  );
  test('does not inspect or repeat direct generation output by default', () {
    final prompt = buildAgentSystemPrompt(
      workspacePath: 'C:/exports',
      webAccessEnabled: false,
      skillBlock: '',
    );

    expect(
      prompt,
      contains(
        'Images already delivered to chat do not need to be displayed again.',
      ),
    );
    expect(prompt, contains('Use the exact returned resource_ref'));
    expect(
      prompt,
      contains('the exact path for read. Never derive one from the other.'),
    );
  });

  test('distinguishes private inspection from user-visible display', () {
    final prompt = buildAgentSystemPrompt(
      workspacePath: 'C:/exports',
      webAccessEnabled: false,
      skillBlock: '',
    );

    expect(prompt, contains('inspect_images is private visual inspection'));
    expect(
      prompt,
      contains(
        'use display_images with resource_ref values and check user_visible',
      ),
    );
  });

  test('separates the persistent source-image slot from one-shot img2img', () {
    final prompt = buildAgentSystemPrompt(
      workspacePath: 'C:/exports',
      webAccessEnabled: false,
      skillBlock: '',
    );

    expect(prompt, contains('act on the canvas source slot'));
    expect(
      prompt,
      contains(
        'Bind each selected attachment, app resource_ref or computer resource explicitly.',
      ),
    );
    expect(prompt, contains('set_generation_source_image'));
    expect(prompt, contains('clear_generation_source_image'));
    expect(prompt, isNot(contains('update_generation_source_settings')));
  });
}
