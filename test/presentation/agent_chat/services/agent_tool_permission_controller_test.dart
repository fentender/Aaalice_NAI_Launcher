import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:nai_launcher/features/agent/agent/agent.dart';
import 'package:nai_launcher/features/agent/agent/audit/audit_sink.dart';
import 'package:nai_launcher/features/agent/agent/permissions/permissions.dart';
import 'package:nai_launcher/features/agent/agent_chat/providers/agent_chat_state.dart';
import 'package:nai_launcher/features/agent/agent_chat/services/agent_prepared_file_targets.dart';
import 'package:nai_launcher/features/agent/agent_chat/services/agent_tool_permission_controller.dart';
import 'package:nai_launcher/features/agent/agent_chat/services/agent_tool_registry_builder.dart';
import 'package:nai_launcher/features/agent/agent_chat/services/defined_agent_tool.dart';

void main() {
  test('完全访问直接允许入队、删除、扣点和高消耗，但不放行禁止、只读和无效费用', () {
    final policy = agentPermissionPolicy(
      safeMode: false,
      fullAccess: true,
      skipApprovals: true,
      domainOverrides: const {
        AgentPermissionDomain.generationQueue: AgentAccessMode.askBeforeWrite,
        AgentPermissionDomain.file: AgentAccessMode.blocked,
        AgentPermissionDomain.generation: AgentAccessMode.readOnly,
      },
    );
    final descriptors = [
      for (final name in [
        'enqueue_current_canvas',
        'delete_fixed_tag',
        'start_generation_queue',
        'submit_generation_target',
      ])
        describeAgentToolPermission(name),
      const AgentToolPermissionDescriptor(
        toolName: 'paid',
        domain: AgentPermissionDomain.inpaint,
        operation: AgentPermissionOperation.execute,
        mayConsumeAnlas: true,
      ),
    ];
    final catalog = AgentToolPermissionCatalog(
      toolNames: descriptors.map((d) => d.toolName),
      descriptors: descriptors,
    );
    AgentPermissionDecision decide(String name, [int? cost]) => catalog.decide(
      toolName: name,
      policy: policy,
      estimatedAnlas: cost,
      chargeConfirmThreshold: 5,
    );
    expect(decide('delete_fixed_tag'), AgentPermissionDecision.allow);
    expect(decide('enqueue_current_canvas'), AgentPermissionDecision.allow);
    expect(decide('start_generation_queue'), AgentPermissionDecision.allow);
    expect(decide('paid', 50), AgentPermissionDecision.allow);
    expect(decide('paid'), AgentPermissionDecision.allow);
    expect(decide('paid', -1), AgentPermissionDecision.block);
    expect(decide('submit_generation_target'), AgentPermissionDecision.block);
    expect(
      policy.decide(AgentPermissionDomain.file, AgentPermissionOperation.read),
      AgentPermissionDecision.block,
    );
  });

  test('画布 LoRA 与随机词按查询和写入的原权限裁决', () {
    final safe = agentPermissionPolicy(safeMode: true, fullAccess: false);
    final ask = agentPermissionPolicy(safeMode: false, fullAccess: false);
    final list = describeAgentToolPermission('list_canvas_loras');
    expect(list.domain, AgentPermissionDomain.generation);
    expect(list.operation, AgentPermissionOperation.read);
    expect(list.access(safe).$2, AgentPermissionDecision.allow);
    for (final (name, domain) in [
      ('set_canvas_loras', AgentPermissionDomain.generation),
      ('draw_canvas_random_tags', AgentPermissionDomain.prompt),
    ]) {
      final write = describeAgentToolPermission(name);
      expect(write.domain, domain);
      expect(write.target, AgentToolTarget.boundCreation);
      expect(write.operation, AgentPermissionOperation.update);
      expect(write.access(safe).$2, AgentPermissionDecision.block);
      expect(write.access(ask).$2, AgentPermissionDecision.ask);
    }
  });
  test(
    'planned approval is bound to one call and target under a prompting policy',
    () async {
      final approvals = <AgentToolApprovalRequest>[];
      final controller = AgentToolPermissionController(
        auditSink: MemoryAgentAuditSink(),
        estimateAnlas: (_, _) async => null,
        describeFileTargets: (_, _) => const [],
        chargeConfirmThreshold: () => null,
        onApprovalChanged: (request) {
          if (request != null) approvals.add(request);
        },
        isMounted: () => true,
      );
      addTearDown(controller.dispose);
      var version = 1;
      final written = <int>[];
      final tool = DefinedAgentTool(
        name: 'update_generation_target',
        description: 'Edit the test target.',
        label: 'Edit target',
        parameters: const {'type': 'object'},
        plan: (_, args, _) {
          final target = version;
          final value = args['seed'] as int;
          return AgentToolPlan(
            current: () => version == target,
            approvalArgs: {'target_version': target, 'locked_seed': value},
            execute: (_, _) async {
              written.add(value);
              return agentToolJsonResult({'ok': true});
            },
          );
        },
      );
      const name = 'update_generation_target';
      controller.configure(
        AgentToolRegistry(
          tools: [tool],
          catalog: AgentToolPermissionCatalog(
            toolNames: const [name],
            descriptors: [describeAgentToolPermission(name)],
          ),
          policy: agentPermissionPolicy(safeMode: false, fullAccess: true),
        ),
      );
      Future<BeforeToolCallResult?> authorize(Map<String, dynamic> args) {
        final call = ToolCallContent(
          id: 'model-reused-id',
          name: name,
          arguments: args,
        );
        return controller.beforeToolCall(
          BeforeToolCallContext(
            assistantMessage: AssistantMessage(
              content: [call],
              stopReason: StopReason.toolUse,
            ),
            toolCall: call,
            args: args,
            context: AgentContext(
              systemPrompt: '',
              messages: const [],
              tools: [tool],
            ),
          ),
          null,
        );
      }

      final firstArgs = tool.prepareArguments({'seed': 12});
      final secondArgs = tool.prepareArguments({'seed': 42});
      final first = authorize(firstArgs);
      await pumpEventQueue();
      final second = authorize(secondArgs);
      await pumpEventQueue();
      expect(approvals[0].responseId, isNot(approvals[1].responseId));
      expect(
        controller.resolveApproval(approvals[0].responseId, true),
        isFalse,
      );
      expect(controller.resolveApproval(approvals[1].responseId, true), isTrue);
      expect((await first)?.block, isTrue);
      expect(await second, isNull);
      expect(
        (await tool.execute('model-reused-id', firstArgs)).isError,
        isTrue,
      );
      expect(
        (await tool.execute('model-reused-id', Map.of(secondArgs))).isError,
        isTrue,
      );
      expect(
        (await tool.execute('model-reused-id', secondArgs)).isError,
        isFalse,
      );
      expect(
        (await tool.execute('model-reused-id', secondArgs)).isError,
        isTrue,
      );
      expect(written, [42]);

      final thirdArgs = tool.prepareArguments({'seed': 99});
      final third = authorize(thirdArgs);
      await pumpEventQueue();
      expect(
        controller.resolveApproval(approvals.last.responseId, true),
        isTrue,
      );
      expect(await third, isNull);
      version++;
      expect(
        (await tool.execute('model-reused-id', thirdArgs)).isError,
        isTrue,
      );
      expect(written, [42]);
    },
  );

  test(
    'ask mode permits read-only image interrogation without approval',
    () async {
      final descriptor = describeAgentToolPermission('interrogate_image');
      final audit = MemoryAgentAuditSink();
      final controller = AgentToolPermissionController(
        auditSink: audit,
        estimateAnlas: (_, _) async => throw StateError('Read does not bill'),
        describeFileTargets: (_, _) => const [],
        chargeConfirmThreshold: () => null,
        onApprovalChanged: (_) =>
            fail('Read should not request write approval'),
        isMounted: () => true,
      );
      addTearDown(controller.dispose);
      controller.configure(
        AgentToolRegistry(
          tools: const [],
          catalog: AgentToolPermissionCatalog(
            toolNames: ['interrogate_image'],
            descriptors: [descriptor],
          ),
          policy: agentPermissionPolicy(safeMode: false, fullAccess: false),
        ),
      );
      const call = ToolCallContent(
        id: 'read',
        name: 'interrogate_image',
        arguments: {
          'resource_ref': {'resourceId': 'library-image'},
        },
      );
      final assistant = AssistantMessage(
        content: [call],
        stopReason: StopReason.toolUse,
      );
      expect(
        await controller.beforeToolCall(
          BeforeToolCallContext(
            assistantMessage: assistant,
            toolCall: call,
            args: call.arguments,
            context: AgentContext(
              systemPrompt: '',
              messages: [assistant],
              tools: const [],
            ),
          ),
          null,
        ),
        isNull,
      );
      expect(controller.takeDecision('read'), AgentPermissionDecision.allow);
    },
  );
  group('deletions with file access but without unattended approval', () {
    AgentToolPermissionController fullAccessController(
      String toolName,
      void Function(AgentToolApprovalRequest? request) onApprovalChanged,
    ) {
      final controller = AgentToolPermissionController(
        auditSink: MemoryAgentAuditSink(),
        estimateAnlas: (_, _) async => null,
        describeFileTargets: (_, _) => const [],
        chargeConfirmThreshold: () => null,
        onApprovalChanged: onApprovalChanged,
        isMounted: () => true,
      );
      addTearDown(controller.dispose);
      controller.configure(
        AgentToolRegistry(
          tools: const [],
          catalog: AgentToolPermissionCatalog(
            toolNames: [toolName],
            descriptors: [describeAgentToolPermission(toolName)],
          ),
          policy: agentPermissionPolicy(safeMode: false, fullAccess: true),
        ),
      );
      return controller;
    }

    Future<BeforeToolCallResult?> gate(
      AgentToolPermissionController controller,
      ToolCallContent call,
    ) {
      final assistant = AssistantMessage(
        content: [call],
        stopReason: StopReason.toolUse,
      );
      return controller.beforeToolCall(
        BeforeToolCallContext(
          assistantMessage: assistant,
          toolCall: call,
          args: call.arguments,
          context: AgentContext(
            systemPrompt: '',
            messages: [assistant],
            tools: const [],
          ),
        ),
        null,
      );
    }

    test('still ask before deleting saved data', () async {
      final requests = <AgentToolApprovalRequest?>[];
      final controller = fullAccessController('delete_fixed_tag', requests.add);
      const call = ToolCallContent(
        id: 'delete',
        name: 'delete_fixed_tag',
        arguments: {'entry_id': 'vibe-1'},
      );

      final pending = gate(controller, call);
      await pumpEventQueue();
      expect(requests.single?.toolName, 'delete_fixed_tag');
      expect(requests.single?.estimatedAnlas, isNull);

      expect(controller.resolveApproval('delete', false), isTrue);
      expect((await pending)?.block, isTrue);
      expect(requests.last, isNull);
      expect(controller.takeDecision('delete'), AgentPermissionDecision.block);
    });

    test('run page-state removals without approval', () async {
      final controller = fullAccessController(
        'clear_generation_source_image',
        (_) => fail('Clearing the canvas source must not ask in full access'),
      );
      const call = ToolCallContent(
        id: 'remove',
        name: 'clear_generation_source_image',
        arguments: {},
      );

      expect(await gate(controller, call), isNull);
      expect(controller.takeDecision('remove'), AgentPermissionDecision.allow);
    });
  });

  group('AgentToolPermissionController billing decisions', () {
    test('逐次计费确认策略自动放行零费用请求', () async {
      final controller = _controller(
        mode: AgentAccessMode.allowWrite,
        estimate: 0,
        onApproval: (_) => fail('零费用请求不应要求确认'),
      );
      expect(
        await controller.beforeToolCall(_context('zero-cost'), null),
        isNull,
      );
      expect(
        controller.takeDecision('zero-cost'),
        AgentPermissionDecision.allow,
      );
    });

    for (final (name, mode, cost, policy, threshold, accept) in [
      (
        '逐次计费确认策略仍需确认付费',
        AgentAccessMode.allowWrite,
        4,
        AgentChargeApproval.confirmEach,
        null,
        true,
      ),
      (
        '询问模式拒绝免费写入',
        AgentAccessMode.askBeforeWrite,
        0,
        AgentChargeApproval.confirmEach,
        null,
        false,
      ),
      (
        '达到费用阈值时拒绝',
        AgentAccessMode.allowWrite,
        50,
        AgentChargeApproval.confirmAtThreshold,
        50,
        false,
      ),
      (
        '未知费用不得自动放行',
        AgentAccessMode.allowWrite,
        null,
        AgentChargeApproval.confirmAtThreshold,
        null,
        false,
      ),
    ]) {
      test(name, () async {
        final approval = _Approval();
        final controller = _controller(
          mode: mode,
          estimate: cost,
          onApproval: approval.changed,
          chargeApproval: policy,
          chargeConfirmThreshold: () => threshold,
        );
        final pending = controller.beforeToolCall(_context('submit'), null);
        final request = await approval.presentedBefore(pending);
        expect(request.toolName, 'upscale_image');
        expect(request.toolCallId, 'submit');
        expect(request.estimatedAnlas, cost);
        expect(controller.resolveApproval(request.responseId, accept), isTrue);
        final result = await pending;
        if (accept) {
          expect(result, isNull);
          expect(
            controller.takeDecision('submit'),
            AgentPermissionDecision.confirmCharge,
          );
        } else {
          expect(result?.block, isTrue);
          expect(
            controller.takeDecision('submit'),
            AgentPermissionDecision.block,
          );
        }
        expect(approval.closed, isTrue);
        expect(controller.resolveApproval(request.responseId, true), isFalse);
      });
    }

    test('invalid negative estimate is blocked without approval', () async {
      final controller = _controller(
        mode: AgentAccessMode.allowWrite,
        estimate: -3,
        onApproval: (_) => fail('无效费用必须直接阻止'),
      );

      final result = await controller.beforeToolCall(
        _context('invalid-cost'),
        null,
      );

      expect(result?.block, isTrue);
      expect(
        result?.reason,
        contains('cost of this call cannot be calculated'),
      );
      expect(
        controller.takeDecision('invalid-cost'),
        AgentPermissionDecision.block,
      );
    });

    test('safe mode blocks submit without presenting approval', () async {
      final controller = _controller(
        mode: AgentAccessMode.readOnly,
        estimate: 0,
        onApproval: (_) => fail('只读模式不得通过询问放行写入'),
      );

      final result = await controller.beforeToolCall(_context('blocked'), null);

      expect(result?.block, isTrue);
      expect(controller.takeDecision('blocked'), AgentPermissionDecision.block);
    });

    test('an explicit save path reaches the approval request', () async {
      final approval = _Approval();
      final controller = _controller(
        mode: AgentAccessMode.askBeforeWrite,
        estimate: 0,
        onApproval: approval.changed,
        describeFileTargets: (toolName, args) =>
            preparedFileTargets(toolName, args),
      );

      final pending = controller.beforeToolCall(
        _context('ask-save', savePath: r'D:\art\out.png'),
        null,
      );
      final request = await approval.presentedBefore(pending);

      expect(request.fileTargets, [r'D:\art\out.png']);
      expect(controller.resolveApproval('ask-save', true), isTrue);
      expect(await pending, isNull);
      expect(controller.takeDecision('ask-save'), AgentPermissionDecision.ask);
    });

    test('full access writes an explicit save path without asking', () async {
      final controller = _controller(
        mode: AgentAccessMode.allowWrite,
        estimate: 0,
        onApproval: (_) => fail('完全访问模式下免费保存不应要求确认'),
        describeFileTargets: (toolName, args) =>
            preparedFileTargets(toolName, args),
      );

      final result = await controller.beforeToolCall(
        _context('allow-save', savePath: r'D:\art\out.png'),
        null,
      );

      expect(result, isNull);
      expect(
        controller.takeDecision('allow-save'),
        AgentPermissionDecision.allow,
      );
    });

    test('autopilot submits below the threshold without approval', () async {
      final controller = _controller(
        mode: AgentAccessMode.allowWrite,
        estimate: 49,
        onApproval: (_) => fail('低于阈值的请求不应要求确认'),
        chargeApproval: AgentChargeApproval.confirmAtThreshold,
        chargeConfirmThreshold: () => 50,
      );

      final pending = controller.beforeToolCall(_context('cheap'), null);
      expect(await pending, isNull);
      expect(controller.takeDecision('cheap'), AgentPermissionDecision.allow);
    });

    test('同一会话关闭费用阈值后，下一次请求使用新策略', () async {
      int? threshold = 10;
      final approval = _Approval();
      final controller = _controller(
        mode: AgentAccessMode.allowWrite,
        estimate: 20,
        onApproval: approval.changed,
        chargeApproval: AgentChargeApproval.confirmAtThreshold,
        chargeConfirmThreshold: () => threshold,
      );

      final first = controller.beforeToolCall(_context('first'), null);
      expect((await approval.presentedBefore(first)).estimatedAnlas, 20);
      expect(controller.resolveApproval('first', false), isTrue);
      expect((await first)?.block, isTrue);

      threshold = null;
      expect(await controller.beforeToolCall(_context('second'), null), isNull);
      expect(controller.takeDecision('second'), AgentPermissionDecision.allow);
    });

    test('旧窗口的批准不能替代当前请求的拒绝', () async {
      final approval = _Approval();
      final controller = _controller(
        mode: AgentAccessMode.allowWrite,
        estimate: 2,
        onApproval: approval.changed,
      );
      final pending = controller.beforeToolCall(_context('current'), null);
      final request = await approval.presentedBefore(pending);
      expect(controller.resolveApproval('stale', true), isFalse);
      expect(approval.closed, isFalse);
      expect(controller.resolveApproval(request.responseId, false), isTrue);
      expect((await pending)?.block, isTrue);
      expect(controller.takeDecision('current'), AgentPermissionDecision.block);
    });
  });

  test('生成和文件权限合并时，两种顺序均执行限制更严格的决定', () {
    const allow = AgentPermissionDecision.allow;
    const ask = AgentPermissionDecision.ask;
    const charge = AgentPermissionDecision.confirmCharge;
    const block = AgentPermissionDecision.block;
    for (final (left, right, expected) in [
      (charge, block, block),
      (charge, ask, charge),
      (charge, allow, charge),
      (allow, ask, ask),
      (allow, allow, allow),
    ]) {
      expect(
        AgentToolPermissionController.mergeDecisions(left, right),
        expected,
        reason: '$left + $right',
      );
      expect(
        AgentToolPermissionController.mergeDecisions(right, left),
        expected,
        reason: '$right + $left',
      );
    }
  });
}

class _Approval {
  final _presented = Completer<AgentToolApprovalRequest>();
  bool closed = false;

  void changed(AgentToolApprovalRequest? request) {
    if (request == null) {
      closed = true;
    } else {
      _presented.complete(request);
    }
  }

  Future<AgentToolApprovalRequest> presentedBefore(
    Future<BeforeToolCallResult?> call,
  ) async {
    final request = await Future.any<AgentToolApprovalRequest?>([
      _presented.future,
      call.then((_) => null),
    ]);
    return request ?? fail('请求在展示审批前已结束');
  }
}

AgentToolPermissionController _controller({
  required AgentAccessMode mode,
  required int? estimate,
  required void Function(AgentToolApprovalRequest?) onApproval,
  List<String> Function(String, Map<String, dynamic>)? describeFileTargets,
  AgentChargeApproval chargeApproval = AgentChargeApproval.confirmEach,
  int? Function()? chargeConfirmThreshold,
}) {
  const descriptor = AgentToolPermissionDescriptor(
    toolName: 'upscale_image',
    domain: AgentPermissionDomain.generation,
    operation: AgentPermissionOperation.update,
    mayConsumeAnlas: true,
  );
  final catalog = AgentToolPermissionCatalog(
    toolNames: const ['upscale_image'],
    descriptors: [descriptor],
  );
  final controller = AgentToolPermissionController(
    auditSink: MemoryAgentAuditSink(),
    estimateAnlas: (_, _) async => estimate,
    describeFileTargets: describeFileTargets ?? ((_, _) => const []),
    chargeConfirmThreshold: chargeConfirmThreshold ?? () => null,
    onApprovalChanged: onApproval,
    isMounted: () => true,
  );
  addTearDown(controller.dispose);
  controller.configure(
    AgentToolRegistry(
      tools: const [],
      catalog: catalog,
      policy: AgentPermissionPolicy({
        descriptor.domain: mode,
        AgentPermissionDomain.file: mode,
        AgentPermissionDomain.highImpact: mode,
      }, chargeApproval: chargeApproval),
    ),
  );
  return controller;
}

BeforeToolCallContext _context(String id, {String? savePath}) {
  final toolCall = ToolCallContent(
    id: id,
    name: 'upscale_image',
    arguments: {if (savePath != null) 'save_path': savePath},
  );
  final assistant = AssistantMessage(
    content: [toolCall],
    stopReason: StopReason.toolUse,
  );
  return BeforeToolCallContext(
    assistantMessage: assistant,
    toolCall: toolCall,
    args: toolCall.arguments,
    context: AgentContext(
      systemPrompt: '',
      messages: [assistant],
      tools: const [],
    ),
  );
}
