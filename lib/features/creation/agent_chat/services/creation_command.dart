import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import '../../../prompt/domain/studio_draft.dart';
import '../../../model_catalog/model_recommendations.dart';
import '../../../model_catalog/model_selection.dart';
import '../../../agent/agent/agent_types.dart';
import '../../domain/creation_parameters.dart';
import '../../application/model_edit_locks.dart';
import '../../../generation/providers/image_generation_provider.dart';
import '../../../generation/application/generation_parameter_rejection.dart';
import '../../../generation/application/generation_plan.dart';
import '../../../agent/agent_chat/services/defined_agent_tool.dart';
import '../../../agent/agent_chat/services/toolbox_json.dart';
import 'agent_parameter_edit.dart';
import 'generation_target.dart';

const _artworkTargetPrefix = 'artwork:';
const newImageTarget = 'generation';
String artworkTarget(String id) => '$_artworkTargetPrefix$id';
bool isArtworkTarget(String? target) =>
    target?.startsWith(_artworkTargetPrefix) == true;
String? artworkVersionId(String? target) => isArtworkTarget(target)
    ? target!.substring(_artworkTargetPrefix.length)
    : null;

AgentToolResult lockedTermsError(StudioLockViolation violation) =>
    agentToolError(
      'locked_terms_violation',
      violation.describe(),
      details: {
        'locked_terms': [...violation.removedTerms, ...violation.lockedGroups],
        if (violation.removedTerms.isNotEmpty)
          'removed_locked_terms': violation.removedTerms,
        if (violation.lockedGroups.isNotEmpty)
          'locked_groups': violation.lockedGroups,
      },
    );

/// 仅在发起指令的这一轮可用。每次调用工具时重新核对目标。
class CreationCommand {
  CreationCommand({
    required this.instruction,
    List<Uint8List> references = const [],
    required this.describe,
    required this.current,
    required this.parameters,
    required this.apply,
    required this.editPrompt,
    this.generate,
    this.generationTarget,
    this.boundNewImageCanvas = false,
    this.canvasTargetInvalidation,
    this.selectModel,
    this.switchModel,
    this.prepareModelSwitch,
    this.options,
    this.recommend,
    this.onlyTools,
    this.fixedOperation,
    this.promptTools,
    this.scopedInstructions,
    this.canvasTools = const [],
  }) : assert(generate != null || generationTarget != null),
       references = List.unmodifiable(references);

  /// 专用操作面板只允许确认当前方案，不能改动其他画布参数。
  final String? fixedOperation;
  final String? scopedInstructions;
  final List<AgentTool>? onlyTools;
  final List<AgentTool> canvasTools;
  final List<AgentTool> Function(bool Function() available)? promptTools;
  final ModelOptions? options;
  final void Function(List<SuggestedModel>)? recommend;
  final String instruction;
  final List<Uint8List> references;
  final Map<String, Object?> Function() describe;
  final bool Function() current;
  final CreationParameters? Function() parameters;
  final Future<bool> Function(CreationParameters) apply;
  final Future<bool> Function(String?, String?) editPrompt;
  final Future<bool> Function(String)? selectModel;
  final AgentToolPlan Function(
    ModelSwitchRequest request,
    Set<String> requestedLocks,
    AgentToolResult Function() applied,
  )?
  prepareModelSwitch;
  final Future<ModelSwitchOutcome> Function(ModelSwitchRequest)? switchModel;
  final Future<GenerationOutcome> Function(AbortSignal?)? generate;
  final GenerationTarget? generationTarget;
  final bool boundNewImageCanvas;
  final ({String code, String message})? Function()? canvasTargetInvalidation;
  // 领用或结束提交机会后禁止重投，只有明确受理的回执能确认入队。
  bool _submitted = false;
  bool _canvasSubmissionAccepted = false;
  ({String code, String message})? _firstCanvasBlock;
  bool _advice = false;
  bool _modelRejected = false;
  bool _submitAttemptedThisTurn = false;
  final _submitCallIds = <String>{};
  ({String id, AgentToolResult result})? _correctableRejection;
  final _failedEdits = <String>{};
  final _batchFailedEdits = <String>{};
  Set<String> _editScopes = const {};
  bool get available => !_submitted && !_advice && current();

  // 执行结束事件同时覆盖参数校验、权限拒绝和工具自身的失败。
  void observeEdit(AgentEvent event) {
    switch (event) {
      case AgentEventTurnStart():
        _batchFailedEdits.clear();
        _submitAttemptedThisTurn = false;
      case AgentEventToolExecutionStart(:final toolName, :final args):
        _editScopes = switch (toolName) {
          'update_generation_target' => {
            for (final key in ['model', 'mode', 'ratio', 'batch_size'])
              if (args is Map && args.containsKey(key)) '$toolName:$key',
            if (args is Map && args['values'] is Map)
              for (final key in (args['values'] as Map).keys) '$toolName:$key',
          },
          'set_creation_prompt' => {
            for (final key in ['positive', 'negative'])
              if (args is Map && args.containsKey(key)) '$toolName:$key',
          },
          'edit_creation_tags' => {
            if (args is Map && args['action'] is String)
              '$toolName:${args['action']}',
          },
          _ => const {},
        };
        if (_editScopes.isEmpty &&
            const {
              'update_generation_target',
              'set_creation_prompt',
              'edit_creation_tags',
              'set_canvas_loras',
              'draw_canvas_random_tags',
            }.contains(toolName)) {
          _editScopes = {toolName};
        }
      case AgentEventToolExecutionEnd(
        toolName: 'submit_generation_target',
        :final toolCallId,
        :final result,
        :final isError,
      ):
        final rejection = _correctableRejection;
        _correctableRejection = null;
        if (rejection?.id != toolCallId ||
            !identical(rejection?.result, result)) {
          _submitted = true;
          if (result.details case {
            'accepted': true,
          } when boundNewImageCanvas && !isError) {
            _canvasSubmissionAccepted = true;
          }
        }
      case AgentEventToolExecutionEnd(:final toolName, :final isError):
        if (isError) {
          _failedEdits.addAll(_editScopes);
          _batchFailedEdits.addAll(_editScopes);
        } else if (_editScopes.isNotEmpty) {
          _failedEdits.removeAll(
            {..._editScopes, toolName}.difference(_batchFailedEdits),
          );
        }
      default:
        break;
    }
  }

  String? get submissionBlock => _failedEdits.isEmpty
      ? null
      : 'A requested edit failed or was declined. Correct the specific edit '
            'before generating, or stop and ask the user how to proceed.';

  AgentToolResult? canvasSubmissionRejection() {
    if (!boundNewImageCanvas) return null;
    if (_submitted) {
      if (_canvasSubmissionAccepted) {
        return agentToolError(
          'canvas_already_submitted',
          '本次请求的生成任务已受理，已拦截重复提交。',
          details: {'retryable': false},
        );
      }
      final first = _firstCanvasBlock;
      return agentToolError(
        'canvas_submission_blocked',
        first == null
            ? '本次请求已有一次提交尝试，当前不可再次提交。请查看前一次工具结果。'
            : '本次请求此前已被拦截，当前不可再次提交。首次原因：${first.message}',
        details: {
          if (first != null) 'previous_code': first.code,
          'retryable': false,
        },
      );
    }
    final failure = _advice
        ? (
            code: 'canvas_advice_already_given',
            message: '本次请求已给出推荐，当前不可直接提交生成。',
          )
        : canvasTargetInvalidation?.call() ??
              (submissionBlock == null
                  ? null
                  : (
                      code: 'edit_not_applied',
                      message: '本次请求中的画板修改失败或被拒绝。请查看对应的工具结果。',
                    ));
    if (failure == null) return null;
    _firstCanvasBlock ??= failure;
    return agentToolError(
      failure.code,
      failure.message,
      details: {'accepted': false, 'retryable': false},
    );
  }

  Map<String, Object?> get context {
    final p = parameters();
    return {
      ...describe(),
      if (options != null) 'models': options!.describe(),
      if (p != null) ...{
        'values': p.values,
        'locks': p.locks.toList(),
        if (p.mode != null) 'mode': p.mode,
        if (p.canAgentWrite('ratio')) 'ratios': p.sizes.keys.toList(),
        if (p.canAgentWrite('mode')) 'modes': p.modes.keys.toList(),
        'writable_prompts': p.definition.agentPromptBindings.keys.toList(),
        'allowed': {
          for (final e in p.parameterFields.entries)
            if (p.canAgentWrite(e.key) &&
                !(p.fixedSize && CreationParameters.dimensions.contains(e.key)))
              e.key: e.value,
        },
      },
    };
  }

  String? get contextPrefix =>
      scopedInstructions ?? (onlyTools == null ? _contextText : null);

  String get _contextText => [
    if (fixedOperation != null) 'Selected operation: $fixedOperation',
    'Target data: ${jsonEncode(fixedOperation == null ? context : describe())}',
    if (references.isNotEmpty)
      'Attached references in canvas order: ${references.length}.',
    '',
  ].join('\n');

  AgentToolResult get stale => agentToolError(
    'target_changed',
    'Target closed, changed or already submitted.',
  );
  AgentToolResult result(bool ok) =>
      ok && current() ? agentToolJsonResult({'ok': true, ...context}) : stale;

  List<AgentTool> tools() =>
      onlyTools ??
      (fixedOperation == null
          ? [..._canvasTools(), ...canvasTools]
          : [_submitTool()]);

  List<AgentTool> _canvasTools() => [
    DefinedAgentTool(
      name: 'update_generation_target',
      label: 'Adjust generation settings',
      description:
          'Edit settings on the current target. Use the intended model ID and '
          'include requested settings so compatibility is checked before applying. '
          'Only include explicit_locked for fields the user explicitly asks to override.',
      parameters: toolboxObject(
        properties: {
          'model': {'type': 'string'},
          'mode': {
            'type': 'string',
            'enum': ['fast', 'daily', 'fine'],
          },
          'ratio': {'type': 'string'},
          'batch_size': {'type': 'integer', 'minimum': 1},
          'values': {
            'type': 'object',
            'description': 'Other exact allowed scalar field IDs and values.',
          },
          'explicit_locked': {
            'type': 'array',
            'items': {'type': 'string'},
          },
        },
      ),
      executionModeOverride: ToolExecutionMode.sequential,
      plan: (_, args, _) => _planUpdate(args),
    ),
    DefinedAgentTool(
      name: 'set_creation_prompt',
      label: 'Edit current prompt',
      description:
          'Edit the current draft by setting its complete positive and/or negative '
          'prompt. Later generation can inherit this draft. Queued tasks and long-term '
          'memory are unchanged. '
          'Every locked or protected term must be preserved verbatim; edits that '
          'remove, modify, or violate locked groups are rejected with '
          'locked_terms_violation.',
      parameters: toolboxObject(
        properties: {
          'positive': {'type': 'string'},
          'negative': {'type': 'string'},
        },
      ),
      executionModeOverride: ToolExecutionMode.sequential,
      executeFn: (_, args) async {
        if (!available || args.isEmpty) return stale;
        try {
          final intent = GenerationIntent(
            positive: args['positive'] as String?,
            negative: args['negative'] as String?,
          );
          if (parameters() case final p? when generationTarget != null) {
            intent.checkPromptBindings(p.definition);
          }
          return result(await editPrompt(intent.positive, intent.negative));
        } on GenerationParameterRejection catch (error) {
          return agentToolError(
            error.code,
            error.message,
            details: error.details,
          );
        } on LockedTermsException catch (e) {
          return lockedTermsError(e.violation);
        }
      },
    ),
    if (options != null && recommend != null)
      DefinedAgentTool(
        name: 'preview_generation_models',
        label: 'Recommend generation models',
        description:
            'Show suitable model cards without changing the target. Only use known ids and published information.',
        parameters: toolboxObject(
          properties: {
            'items': {
              'type': 'array',
              'items': toolboxObject(
                properties: {
                  'id': {'type': 'string'},
                  'reason': {'type': 'string'},
                  'theme': {'type': 'string'},
                },
                required: ['id', 'reason'],
              ),
            },
          },
          required: ['items'],
        ),
        executionModeOverride: ToolExecutionMode.sequential,
        executeFn: (_, args) async {
          if (!available) return stale;
          final items = args['items'];
          if (items is! List) {
            return agentToolError(
              'invalid_value',
              'Expected model recommendations.',
            );
          }
          final cards = options!.resolve(items);
          if (cards.isEmpty) {
            return agentToolError(
              'no_matches',
              'No matching models available.',
            );
          }
          _advice = true;
          recommend!(cards);
          return agentToolJsonResult({
            'shown': [for (final card in cards) card.model.id],
          });
        },
      ),
    ...?promptTools?.call(() => available),
    _submitTool(),
  ];

  AgentToolPlan _planUpdate(Map<String, dynamic> args) {
    if (!available) {
      return AgentToolPlan.rejected(
        'target_changed',
        'Target closed, changed or already submitted.',
      );
    }
    if (args.containsKey('model')) _modelRejected = true;
    final AgentParameterEdit edit;
    try {
      edit = AgentParameterEdit(args);
    } on FormatException catch (error) {
      return AgentToolPlan.rejected('invalid_value', error.message);
    }
    final before = parameters();
    if (edit.model case final model?) {
      final lookup = options?.find(model);
      if (lookup case ModelLookupAmbiguous(:final candidates)) {
        return AgentToolPlan.rejected(
          'model_ambiguous',
          'The model name matches multiple models. Choose one exact id.',
          details: {
            'candidates': [
              for (final candidate in candidates)
                ModelOptions.candidateSummary(candidate),
            ],
          },
        );
      }
      if (lookup case ModelLookupNotFound(:final candidates)) {
        return AgentToolPlan.rejected(
          'model_not_found',
          'The requested model is not available for this target.',
          details: {
            'query': model,
            'candidates': [
              for (final candidate in candidates)
                ModelOptions.candidateSummary(candidate),
            ],
          },
        );
      }
      final modelId = switch (lookup) {
        ModelLookupMatched(:final model) => model.id,
        _ => model,
      };
      final request = ModelSwitchRequest(
        modelId: modelId,
        tier: edit.mode,
        aspect: edit.ratio,
        patch: edit.values,
      );
      if (prepareModelSwitch case final prepare?) {
        return prepare(request, edit.requestedLocks, () {
          _modelRejected = false;
          return result(true);
        });
      }
      final Set<String> locks;
      try {
        locks = edit.lockedFieldsFor(before);
      } on FormatException catch (error) {
        return AgentToolPlan.rejected('invalid_value', error.message);
      }
      if (switchModel == null &&
          (selectModel == null ||
              edit.mode != null ||
              edit.ratio != null ||
              edit.values.isNotEmpty ||
              (before?.locks.contains('model') == true &&
                  !locks.contains('model')))) {
        return AgentToolPlan.rejected('model', 'Model unavailable or locked.');
      }
      return AgentToolPlan(
        current: () => available,
        approvalArgs: locks.isEmpty
            ? null
            : {
                'target': describe(),
                ...edit.describe(resolvedModel: modelId, lockedFields: locks),
              },
        execute: (_, _) async {
          if (switchModel case final change?) {
            final outcome = await change(
              ModelSwitchRequest(
                modelId: request.modelId,
                tier: request.tier,
                aspect: request.aspect,
                patch: request.patch,
                explicitLocked: locks,
              ),
            );
            if (!outcome.ok) {
              return agentToolError(
                outcome.code!,
                outcome.message!,
                details: outcome.details,
              );
            }
          } else if (!await selectModel!(modelId)) {
            return agentToolError(
              'model',
              'The requested model could not be applied to the current target.',
            );
          }
          _modelRejected = false;
          return result(true);
        },
      );
    }
    if (before == null) {
      return AgentToolPlan.rejected(
        'model',
        'Choose a model for this image first.',
      );
    }
    final CreationParameters next;
    final Set<String> locks;
    final model = describe()['model'] as String? ?? '';
    try {
      locks = requestedModelEditLocks(
        ModelSwitchRequest(
          modelId: model,
          tier: edit.mode,
          aspect: edit.ratio,
          patch: edit.values,
        ),
        model: model,
        locks: before.locks,
        requested: edit.requestedLocks,
        previous: before,
        destination: before,
      );
      next = before.change(
        edit.values,
        tier: edit.mode,
        aspect: edit.ratio,
        agent: true,
        explicit: locks,
      );
    } on FormatException catch (error) {
      return AgentToolPlan.rejected('locked_or_invalid', error.message);
    }
    final changedLocks = changedModelEditLocks(
      locks,
      previousModel: model,
      nextModel: model,
      previous: before,
      next: next,
    );
    return AgentToolPlan(
      current: () => available,
      approvalArgs: changedLocks.isEmpty
          ? null
          : {
              'target': describe(),
              'locked_changes': changedLocks,
              'model': model,
              if (next.definition.model.operationVersion
                  case final version?) ...{
                'operation': version.operation,
                'operation_revision': version.revision,
              },
              'definition_revision': next.definition.revision,
              'inputs': {
                ...next.values,
                if (next.mode case final mode?) 'creation_mode': mode,
              },
            },
      execute: (_, _) async => result(await apply(next)),
    );
  }

  AgentToolResult? _beginSubmission(String id) {
    if (!available) return canvasSubmissionRejection() ?? stale;
    if (_submitAttemptedThisTurn || !_submitCallIds.add(id)) {
      return agentToolError(
        'duplicate_submission',
        'Use a new tool call after reading the previous result.',
        details: {'accepted': false, 'retryable': false},
      );
    }
    _submitAttemptedThisTurn = true;
    if (submissionBlock case final reason?) {
      return canvasSubmissionRejection() ??
          agentToolError(
            'edit_not_applied',
            reason,
            details: {'accepted': false, 'retryable': false},
          );
    }
    if (_modelRejected || parameters() == null) {
      return agentToolError(
        'model',
        'Select a compatible model first.',
        details: {'accepted': false, 'retryable': false},
      );
    }
    return null;
  }

  AgentToolResult _rejectSubmissionSchema(
    String id,
    ToolArgumentSchemaViolation violation,
  ) {
    if (_beginSubmission(id) case final rejection?) return rejection;
    final planIndex = switch (violation.path) {
      ['plans', final int index, ...] => index + 1,
      _ => null,
    };
    final rejection = agentToolError(
      'invalid_tool_arguments',
      violation.reason,
      details: {
        'field': violation.field,
        'path': violation.path,
        if (planIndex != null) 'plan_index': planIndex,
        'constraint': violation.constraint,
        'accepted': false,
        'retryable': true,
      },
    );
    _correctableRejection = (id: id, result: rejection);
    return rejection;
  }

  AgentTool _submitTool() => generationTarget != null
      ? DefinedAgentTool(
          name: 'submit_generation_target',
          label: 'Generate',
          description:
              'Generate when requested. Use count for multiple images of one design '
              'and plans for separate designs (different people, scenes, outfits, or poses). '
              'For example, the same girl in a forest and at the beach needs two plans '
              'with one image each. Write a complete positive prompt for each design, '
              'repeating shared details. Avoid "or" and random alternatives in one '
              'prompt with count: the image model may blend them. Keep elements in '
              'one design when the user wants them combined. Omitted fields inherit '
              'the target, not the preceding plan. Set negative only if the workflow supports it. '
              'Explicit prompts apply only to their plan and leave the draft and long-term memory unchanged. '
              'A draft-only request stays unsubmitted. Retry only when the result '
              'reports accepted=false and retryable=true. If the user asks to retry an earlier '
              'request and acceptance is unclear, check its receipts and queue first. '
              'If it is still unclear whether the user wants an additional batch, ask.',
          parameters: GenerationTarget.schema,
          executionModeOverride: ToolExecutionMode.sequential,
          schemaRejection: _rejectSubmissionSchema,
          plan: (id, args, signal) async {
            if (_beginSubmission(id) case final rejection?) {
              return AgentToolPlan.rejectedResult(rejection);
            }
            final plan = await generationTarget!.plan(
              args,
              available: () => available && submissionBlock == null,
              onInvalidated: boundNewImageCanvas
                  ? () => canvasSubmissionRejection() ?? stale
                  : null,
              claim: () => _submitted = true,
            );
            if (plan.correctable) {
              _correctableRejection = (id: id, result: plan.rejection!);
            }
            return plan;
          },
        )
      : DefinedAgentTool(
          name: 'submit_generation_target',
          label: 'Generate current selection',
          description: fixedOperation != null
              ? 'Run the selected operation if the user requests execution.'
              : 'Generate from the current target when the user requests an image. '
                    'A draft-only request stays unsubmitted.',
          parameters: toolboxObject(),
          executionModeOverride: ToolExecutionMode.sequential,
          executeWithControl: (_, args, signal, _) async {
            if (!available) return stale;
            if (submissionBlock case final reason?) {
              return agentToolError('edit_not_applied', reason);
            }
            if (_modelRejected ||
                fixedOperation == null && parameters() == null) {
              return agentToolError(
                'model',
                'Select a compatible model before generating.',
              );
            }
            throwIfAborted(signal);
            _submitted = true;
            final outcome = await generate!(signal);
            if (outcome is! GenerationRunCompleted) {
              final (code, message) = switch (outcome) {
                GenerationBusy() => (
                  'generation_page_busy',
                  'The computer is busy.',
                ),
                GenerationRejected(:final errorCode) => (
                  'generation_failed',
                  errorCode,
                ),
                GenerationRunFailed(:final errorMessage) => (
                  'generation_failed',
                  errorMessage,
                ),
                GenerationCancelledBeforeStart() || GenerationRunCancelled() =>
                  ('generation_cancelled', 'Generation was cancelled.'),
                _ => ('generation_interrupted', 'Generation did not complete.'),
              };
              return agentToolError(code, message);
            }
            return agentToolJsonResult({
              'ok': true,
              'images': outcome.images.map((e) => e.id).toList(),
            });
          },
        );

  static Future<GenerationOutcome> run(
    GenerationTask task,
    AbortSignal? signal,
    Future<GenerationOutcome> Function() start,
  ) async {
    void cancel(String? reason) => unawaited(task.cancel());
    throwIfAborted(signal);
    signal?.addListener(cancel);
    try {
      return await start();
    } finally {
      signal?.removeListener(cancel);
    }
  }
}
