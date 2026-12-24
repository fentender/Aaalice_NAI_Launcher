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
  test(
    'planned approval is bound to one call and target even in full access',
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
  group('full access deletions', () {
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
    test(
      'full access automatically allows an exact zero-cost submit',
      () async {
        AgentToolApprovalRequest? approval;
        final controller = _controller(
          mode: AgentAccessMode.allowWrite,
          estimate: 0,
          onApproval: (value) => approval = value,
        );

        final result = await controller.beforeToolCall(
          _context('zero-cost'),
          null,
        );

        expect(result, isNull);
        expect(approval, isNull);
      },
    );

    test('positive cost requires approval even with full access', () async {
      AgentToolApprovalRequest? approval;
      final controller = _controller(
        mode: AgentAccessMode.allowWrite,
        estimate: 4,
        onApproval: (value) => approval = value,
      );

      final pending = controller.beforeToolCall(_context('positive'), null);
      await Future<void>.delayed(Duration.zero);

      expect(approval?.estimatedAnlas, 4);
      expect(controller.resolveApproval('positive', true), isTrue);
      expect(await pending, isNull);
    });

    test('invalid negative estimate is blocked without approval', () async {
      AgentToolApprovalRequest? approval;
      final controller = _controller(
        mode: AgentAccessMode.allowWrite,
        estimate: -3,
        onApproval: (value) => approval = value,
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
      expect(approval, isNull);
    });

    test('ask mode still asks for a zero-cost mutation', () async {
      AgentToolApprovalRequest? approval;
      final controller = _controller(
        mode: AgentAccessMode.askBeforeWrite,
        estimate: 0,
        onApproval: (value) => approval = value,
      );

      final pending = controller.beforeToolCall(_context('ask-zero'), null);
      await Future<void>.delayed(Duration.zero);

      expect(approval?.estimatedAnlas, 0);
      controller.resolveApproval('ask-zero', false);
      expect((await pending)?.block, isTrue);
    });

    test('safe mode blocks submit without presenting approval', () async {
      AgentToolApprovalRequest? approval;
      final controller = _controller(
        mode: AgentAccessMode.readOnly,
        estimate: 0,
        onApproval: (value) => approval = value,
      );

      final result = await controller.beforeToolCall(_context('blocked'), null);

      expect(result?.block, isTrue);
      expect(approval, isNull);
    });

    test('an explicit save path reaches the approval request', () async {
      AgentToolApprovalRequest? approval;
      final controller = _controller(
        mode: AgentAccessMode.askBeforeWrite,
        estimate: 0,
        onApproval: (value) => approval = value,
        describeFileTargets: (toolName, args) =>
            preparedFileTargets(toolName, args),
      );

      final pending = controller.beforeToolCall(
        _context('ask-save', savePath: r'D:\art\out.png'),
        null,
      );
      await Future<void>.delayed(Duration.zero);

      expect(approval?.fileTargets, [r'D:\art\out.png']);
      expect(controller.resolveApproval('ask-save', true), isTrue);
      expect(await pending, isNull);
      expect(controller.takeDecision('ask-save'), AgentPermissionDecision.ask);
    });

    test('full access writes an explicit save path without asking', () async {
      AgentToolApprovalRequest? approval;
      final controller = _controller(
        mode: AgentAccessMode.allowWrite,
        estimate: 0,
        onApproval: (value) => approval = value,
        describeFileTargets: (_, _) => const [r'D:\art\out.png'],
      );

      final result = await controller.beforeToolCall(
        _context('allow-save'),
        null,
      );

      expect(result, isNull);
      expect(approval, isNull);
      expect(
        controller.takeDecision('allow-save'),
        AgentPermissionDecision.allow,
      );
    });

    test('autopilot submits below the threshold without approval', () async {
      AgentToolApprovalRequest? approval;
      final controller = _controller(
        mode: AgentAccessMode.allowWrite,
        estimate: 49,
        onApproval: (value) => approval = value,
        chargeApproval: AgentChargeApproval.confirmAtThreshold,
        chargeConfirmThreshold: () => 50,
      );

      final pending = controller.beforeToolCall(_context('cheap'), null);
      await Future<void>.delayed(Duration.zero);

      expect(approval, isNull);
      expect(await pending, isNull);
      expect(controller.takeDecision('cheap'), AgentPermissionDecision.allow);
    });

    test('autopilot still asks at the threshold', () async {
      AgentToolApprovalRequest? approval;
      final controller = _controller(
        mode: AgentAccessMode.allowWrite,
        estimate: 50,
        onApproval: (value) => approval = value,
        chargeApproval: AgentChargeApproval.confirmAtThreshold,
        chargeConfirmThreshold: () => 50,
      );

      final pending = controller.beforeToolCall(_context('costly'), null);
      await Future<void>.delayed(Duration.zero);

      expect(approval?.estimatedAnlas, 50);
      expect(controller.resolveApproval('costly', false), isTrue);
      expect((await pending)?.block, isTrue);
    });

    test('autopilot reads the threshold for every call', () async {
      int? threshold = 10;
      final approvals = <AgentToolApprovalRequest?>[];
      final controller = _controller(
        mode: AgentAccessMode.allowWrite,
        estimate: 20,
        onApproval: approvals.add,
        chargeApproval: AgentChargeApproval.confirmAtThreshold,
        chargeConfirmThreshold: () => threshold,
      );

      final pending = controller.beforeToolCall(_context('first'), null);
      await Future<void>.delayed(Duration.zero);
      expect(approvals.single?.estimatedAnlas, 20);
      controller.resolveApproval('first', false);
      await pending;

      threshold = null;
      final second = controller.beforeToolCall(_context('second'), null);
      await Future<void>.delayed(Duration.zero);

      expect(approvals.whereType<AgentToolApprovalRequest>(), hasLength(1));
      expect(await second, isNull);
    });

    test('autopilot never treats an unknown cost as free', () async {
      AgentToolApprovalRequest? approval;
      final controller = _controller(
        mode: AgentAccessMode.allowWrite,
        estimate: null,
        onApproval: (value) => approval = value,
        chargeApproval: AgentChargeApproval.confirmAtThreshold,
      );

      final pending = controller.beforeToolCall(_context('unknown'), null);
      await Future<void>.delayed(Duration.zero);

      expect(approval?.toolName, 'upscale_image');
      expect(approval?.estimatedAnlas, isNull);
      controller.resolveApproval('unknown', false);
      expect((await pending)?.block, isTrue);
    });

    test('stale window response cannot resolve a newer approval', () async {
      final controller = _controller(
        mode: AgentAccessMode.allowWrite,
        estimate: 2,
        onApproval: (_) {},
      );
      final pending = controller.beforeToolCall(_context('current'), null);
      await Future<void>.delayed(Duration.zero);

      expect(controller.resolveApproval('stale', true), isFalse);
      var completed = false;
      unawaited(pending.then((_) => completed = true));
      await Future<void>.delayed(Duration.zero);
      expect(completed, isFalse);

      expect(controller.resolveApproval('current', false), isTrue);
      expect((await pending)?.block, isTrue);
    });
  });

  group('AgentToolPermissionController.mergeDecisions', () {
    test('a blocked side blocks the merged decision', () {
      expect(
        AgentToolPermissionController.mergeDecisions(
          AgentPermissionDecision.confirmCharge,
          AgentPermissionDecision.block,
        ),
        AgentPermissionDecision.block,
      );
    });

    test('a charge confirmation outranks ask and allow', () {
      expect(
        AgentToolPermissionController.mergeDecisions(
          AgentPermissionDecision.confirmCharge,
          AgentPermissionDecision.ask,
        ),
        AgentPermissionDecision.confirmCharge,
      );
    });

    test('an ask outranks allow', () {
      expect(
        AgentToolPermissionController.mergeDecisions(
          AgentPermissionDecision.allow,
          AgentPermissionDecision.ask,
        ),
        AgentPermissionDecision.ask,
      );
    });

    test('allow survives only when both sides allow', () {
      expect(
        AgentToolPermissionController.mergeDecisions(
          AgentPermissionDecision.allow,
          AgentPermissionDecision.allow,
        ),
        AgentPermissionDecision.allow,
      );
    });
  });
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
