import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../agent/agent_types.dart';
import '../../agent/harness/env/dart_io_execution_env.dart';
import '../../agent/harness/harness_types.dart';
import '../../../artwork/canvas_prompt_state.dart';
import '../../../generation/providers/generation/generation_params_notifier.dart';
import '../../../generation/providers/generation/local_generation_controller.dart';
import 'creation_command.dart';
import 'defined_agent_tool.dart';
import '../../agent/harness/skills.dart';
import '../../agent/private_data_guard.dart';

/// 提示词工具集。
///
/// 通过注入的 [Ref] 读写现有 Riverpod providers，任何改动都会即时
/// 反映到生成页 UI。
class PromptToolbox {
  PromptToolbox(
    this._ref, {
    Map<String, HarnessSkill>? skills,
    List<SkillDiagnostic>? skillDiagnostics,
    Future<int> Function()? reloadSkills,
  }) : _skills = skills ?? const {},
       _skillDiagnostics = skillDiagnostics ?? const [],
       _reloadSkills = reloadSkills;

  final Ref _ref;
  final Map<String, HarnessSkill> _skills;
  final List<SkillDiagnostic> _skillDiagnostics;
  final Future<int> Function()? _reloadSkills;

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
          final locked = _ref.read(canvasPromptProvider.notifier).lockedSummary();
          return agentToolJsonResult({
            'model': _ref.read(localGenerationProvider).selection,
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
      if (_skills.isNotEmpty)
        DefinedAgentTool(
          name: 'read_skill',
          label: 'Read Skill',
          description:
              'Read the full instructions of an available skill '
              'listed in the system prompt. Returns the SKILL.md content.',
          parameters: const {
            'type': 'object',
            'properties': {
              'name': {'type': 'string', 'description': 'Skill name.'},
            },
            'required': ['name'],
          },
          executeFn: (_, params) => _readSkill(params),
        ),
      if (_skills.isNotEmpty)
        DefinedAgentTool(
          name: 'read_skill_resource',
          label: 'Read Skill Resource',
          description:
              'Read a text reference, template, or script belonging to an '
              'available skill. The relative path is strictly confined to '
              'that skill directory. Use offset and limit for long files.',
          parameters: const {
            'type': 'object',
            'properties': {
              'name': {'type': 'string', 'description': 'Skill name.'},
              'path': {
                'type': 'string',
                'description': 'Path relative to the skill directory.',
              },
              'offset': {
                'type': 'integer',
                'minimum': 0,
                'description': 'Zero-based starting line. Default 0.',
              },
              'limit': {
                'type': 'integer',
                'minimum': 1,
                'maximum': 1000,
                'description': 'Maximum lines to return, 1-1000. Default 200.',
              },
            },
            'required': ['name', 'path'],
          },
          executeFn: (_, params) => _readSkillResource(params),
        ),
      DefinedAgentTool(
        name: 'get_skill_diagnostics',
        label: 'Get Skill Diagnostics',
        description:
            'List warnings from the latest skill discovery pass, including '
            'invalid metadata and unreadable files.',
        parameters: const {
          'type': 'object',
          'properties': <String, dynamic>{},
          'required': <String>[],
        },
        executeFn: (_, __) async => agentToolJsonResult({
          'count': _skillDiagnostics.length,
          'diagnostics': [
            for (final diagnostic in _skillDiagnostics)
              {
                'code': diagnostic.code.name,
                'message': PrivateDataGuard.redactAbsolutePaths(
                  diagnostic.message,
                ),
                'path': _agentSafePath(diagnostic.path),
              },
          ],
        }),
      ),
      if (_reloadSkills != null)
        DefinedAgentTool(
          name: 'reload_skills',
          label: 'Reload Skills',
          description:
              'Rediscover skills from workspace and user-global directories. '
              'The refreshed inventory and tools apply to subsequent model '
              'turns.',
          parameters: const {
            'type': 'object',
            'properties': <String, dynamic>{},
            'required': <String>[],
          },
          executeFn: (_, __) async {
            final count = await _reloadSkills();
            final available = _skills.keys.toList()..sort();
            return agentToolJsonResult({
              'ok': true,
              'count': count,
              'skills': available,
              'diagnostic_count': _skillDiagnostics.length,
            });
          },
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
    // updatePrompt 内部在构建阶段可能延后写入，冲刷微任务队列后再回读。
    await Future<void>.delayed(Duration.zero);
    final applied = _ref.read(generationParamsNotifierProvider);
    return agentToolJsonResult({
      'ok': true,
      positive ? 'positive_prompt' : 'negative_prompt': positive
          ? applied.prompt
          : applied.negativePrompt,
    });
  }


  Future<AgentToolResult> _readSkill(Map<String, dynamic> args) async {
    final name = (args['name'] as String?)?.trim() ?? '';
    final skill = _skills[name];
    if (skill == null) {
      final available = _skills.keys.toList()..sort();
      return agentToolError(
        'skill_not_found',
        'Skill "$name" not found. Available skills: ${available.join(', ')}.',
      );
    }
    // 代理 的 Skill.content 即 SKILL.md 正文（加载时已剥离 frontmatter）。
    final content = PrivateDataGuard.redactAbsolutePaths(skill.content);
    return agentToolTextResult(content.isEmpty ? '(empty)' : content);
  }

  Future<AgentToolResult> _readSkillResource(Map<String, dynamic> args) async {
    final name = (args['name'] as String?)?.trim() ?? '';
    final relativePath = (args['path'] as String?)?.trim() ?? '';
    final skill = _skills[name];
    if (skill == null) {
      return agentToolError('skill_not_found', 'Skill "$name" not found.');
    }
    if (relativePath.isEmpty) {
      return agentToolError(
        'missing_skill_resource_path',
        'Parameter "path" is required.',
      );
    }
    final offset = (args['offset'] as num?)?.toInt() ?? 0;
    final limit = (args['limit'] as num?)?.toInt() ?? 200;
    if (offset < 0) {
      return agentToolError(
        'invalid_skill_resource_offset',
        'Parameter "offset" must be at least 0.',
      );
    }
    if (limit < 1 || limit > 1000) {
      return agentToolError(
        'invalid_skill_resource_limit',
        'Parameter "limit" must be between 1 and 1000.',
      );
    }

    final skillRoot = File(skill.filePath).parent.path;
    final env = DartIoExecutionEnv(workingDirectory: skillRoot);
    final resolved = await env.absolutePath(relativePath);
    final absolutePath = resolved.valueOrNull;
    if (absolutePath == null) {
      return agentToolError(
        'skill_resource_path_not_permitted',
        'Skill resource path is not permitted.',
      );
    }
    final info = await env.fileInfo(absolutePath);
    if (info.valueOrNull?.kind != FileKind.file) {
      return agentToolError(
        'skill_resource_not_readable',
        'Skill resource is not a readable text file.',
      );
    }
    final result = await env.readTextFile(absolutePath);
    final content = result.valueOrNull;
    if (content == null) {
      return agentToolError(
        'skill_resource_read_failed',
        'Failed to read skill resource.',
      );
    }
    final lines = content.split(RegExp(r'\r?\n'));
    final selected = offset >= lines.length
        ? const <String>[]
        : lines.skip(offset).take(limit).toList(growable: false);
    return agentToolJsonResult({
      'path': relativePath,
      'offset': offset,
      'returned_lines': selected.length,
      'total_lines': lines.length,
      'truncated': offset + selected.length < lines.length,
      'content': PrivateDataGuard.redactAbsolutePaths(selected.join('\n')),
    });
  }

  String _agentSafePath(String path) {
    final normalized = path.replaceAll('\\', '/');
    final segments = normalized
        .split('/')
        .where((segment) => segment.isNotEmpty && !segment.endsWith(':'))
        .toList(growable: false);
    if (segments.isEmpty) return '(unknown)';
    final start = segments.length > 3 ? segments.length - 3 : 0;
    return '.../${segments.skip(start).join('/')}';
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
