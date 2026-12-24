import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../agent/agent/agent_types.dart';
import '../../../creation/application/canvas_prompt_state.dart';
import '../../../generation/providers/generation/generation_params_notifier.dart';
import '../../../generation/providers/generation/local_generation_controller.dart';
import '../../../creation/agent_chat/services/creation_command.dart';
import '../../../agent/agent_chat/services/defined_agent_tool.dart';

/// 提示词工具集。
///
/// 通过注入的 [Ref] 读写现有 Riverpod providers，任何改动都会即时
/// 反映到生成页 UI。
class PromptToolbox {
  PromptToolbox(this._ref);

  final Ref _ref;

  List<AgentTool> tools() {
    return [
      DefinedAgentTool(
        name: 'get_prompt_state',
        label: 'Get Prompt State',
        description:
            'Read the current positive and negative prompts, along with all '
            'locked/protected terms that must be preserved verbatim.',
        parameters: const {
          'type': 'object',
          'properties': <String, dynamic>{},
          'required': <String>[],
        },
        executeFn: (_, __) async {
          final params = _ref.read(generationParamsNotifierProvider);
          final locked = _ref
              .read(canvasPromptProvider.notifier)
              .lockedSummary();
          return agentToolJsonResult({
            'model': _ref.read(localGenerationProvider).canvas.selection,
            'positive_prompt': params.prompt,
            'negative_prompt': params.negativePrompt,
            'locked_terms': locked.all,
            'locked_positive_terms': locked.positive,
            'locked_negative_terms': locked.negative,
          });
        },
      ),
      DefinedAgentTool(
        name: 'set_positive_prompt',
        label: 'Set Positive Prompt',
        description:
            'Write the main positive prompt. mode: "replace" '
            '(default), "append" (add at the end), or "prepend" (add at the '
            'beginning). Follow the selected workflow’s prompt syntax. '
            'All locked/protected terms must be preserved verbatim; edits that '
            'remove or modify locked terms or locked groups are rejected with '
            'locked_terms_violation.',
        parameters: const {
          'type': 'object',
          'properties': {
            'text': {
              'type': 'string',
              'description': 'The prompt text or tags to write.',
            },
            'mode': {
              'type': 'string',
              'enum': ['replace', 'append', 'prepend'],
              'description': 'How to apply the text. Default: replace.',
            },
          },
          'required': ['text'],
        },
        executeFn: (_, params) async =>
            _setPrompt(positive: true, args: params),
      ),
      DefinedAgentTool(
        name: 'set_negative_prompt',
        label: 'Set Negative Prompt',
        description:
            'Write the canvas negative prompt. mode: '
            '"replace" (default), "append", or "prepend". '
            'All locked/protected terms must be preserved verbatim; edits that '
            'remove or modify locked terms or locked groups are rejected with '
            'locked_terms_violation.',
        parameters: const {
          'type': 'object',
          'properties': {
            'text': {
              'type': 'string',
              'description': 'The negative prompt text or tags to write.',
            },
            'mode': {
              'type': 'string',
              'enum': ['replace', 'append', 'prepend'],
              'description': 'How to apply the text. Default: replace.',
            },
          },
          'required': ['text'],
        },
        executeFn: (_, params) async =>
            _setPrompt(positive: false, args: params),
      ),
    ];
  }

  Future<AgentToolResult> _setPrompt({
    required bool positive,
    required Map<String, dynamic> args,
  }) async {
    final text = (args['text'] as String?)?.trim() ?? '';
    if (text.isEmpty) {
      return agentToolError(
        'invalid_prompt_text',
        'Parameter "text" must be a non-empty string.',
      );
    }
    final mode = (args['mode'] as String?) ?? 'replace';
    final params = _ref.read(generationParamsNotifierProvider);
    final current = positive ? params.prompt : params.negativePrompt;
    final combined = combinePromptText(current, text, mode);

    final result = _ref
        .read(canvasPromptProvider.notifier)
        .applyAgentEdit(
          positive: positive ? combined : null,
          negative: positive ? null : combined,
        );
    if (!result.ok) {
      return lockedTermsError(result.violation!);
    }
    return agentToolJsonResult({
      'ok': true,
      positive ? 'positive_prompt' : 'negative_prompt': positive
          ? result.positive
          : result.negative,
    });
  }
}

/// 按 NAI 逗号分隔习惯合并提示词文本。
String combinePromptText(String current, String addition, String mode) {
  final cur = current.trim();
  final add = addition.trim();
  switch (mode) {
    case 'append':
      if (cur.isEmpty) {
        return add;
      }
      return '$cur, $add';
    case 'prepend':
      if (cur.isEmpty) {
        return add;
      }
      return '$add, $cur';
    default:
      return add;
  }
}
