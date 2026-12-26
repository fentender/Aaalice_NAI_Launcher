import 'package:flutter_test/flutter_test.dart';
import 'package:nai_launcher/features/agent/agent/agent_types.dart';
import 'package:nai_launcher/features/creation/agent_chat/services/creation_command.dart';
import 'package:nai_launcher/features/generation/providers/generation/local_generation_controller.dart';
import 'package:nai_launcher/features/generation/providers/image_generation_provider.dart';

void main() {
  CreationCommand buildCommand(GenerationOutcome outcome) => CreationCommand(
    instruction: 'Generate now',
    describe: () => const {'target': 'canvas'},
    current: () => true,
    parameters: () => null,
    apply: (_) async => false,
    editPrompt: (_, _) async => false,
    generate: (_) async => outcome,
    fixedOperation: 'generation',
  );

  test('画布和作品提供目标事实，生成工具限定于用户要求的出图', () {
    for (final canvas in [true, false]) {
      final command = CreationCommand(
        instruction: '光线再亮一点',
        describe: () => {'target': canvas ? 'canvas' : 'artwork'},
        current: () => true,
        parameters: () => null,
        apply: (_) async => true,
        editPrompt: (_, _) async => true,
        generate: (_) async => const GenerationRunCompleted(),
      );
      final submit = command.tools().singleWhere(
        (t) => t.name == 'submit_generation_target',
      );
      expect(
        command.contextPrefix,
        contains(canvas ? '"canvas"' : '"artwork"'),
      );
      expect(command.contextPrefix, isNot(contains('next image')));
      expect(submit.description, contains('when the user requests an image'));
      expect(
        submit.description,
        contains('A draft-only request stays unsubmitted'),
      );
      expect(command.contextPrefix, isNot(contains('enqueue_current_canvas')));
    }
    final fixed = buildCommand(const GenerationRunCompleted());
    expect(fixed.contextPrefix, contains('Selected operation: generation'));
    expect(
      fixed.tools().single.description,
      isNot(contains('visual feedback')),
    );
  });

  test('多张提交或拒绝后不允许本轮再发起生成', () {
    for (final rejected in [true, false]) {
      final command = CreationCommand(
        instruction: '来四张',
        describe: () => {'target': 'canvas'},
        current: () => true,
        parameters: () => null,
        apply: (_) async => true,
        editPrompt: (_, _) async => true,
        generate: (_) async => const GenerationRunCompleted(),
      );
      command.observeEdit(
        AgentEventToolExecutionEnd(
          toolCallId: 'four',
          toolName: 'submit_generation_target',
          result: AgentToolResult(
            content: const [],
            details: rejected
                ? {'accepted': false, 'retryable': true}
                : {'task_count': 4},
          ),
          isError: rejected,
        ),
      );
      expect(command.available, isFalse);
    }
  });

  test(
    'submit_generation_target surfaces specific GenerationOutcome errors',
    () async {
      final cases = <(GenerationOutcome, String, String)>[
        (const GenerationRejected('电脑未上线'), 'generation_failed', '电脑未上线'),
        (
          const GenerationRunFailed('CUDA out of memory'),
          'generation_failed',
          'CUDA out of memory',
        ),
        (
          const GenerationBusy(),
          'generation_page_busy',
          'The computer is busy',
        ),
        (
          const GenerationRunCancelled(),
          'generation_cancelled',
          'Generation was cancelled',
        ),
        (
          const GenerationDisposed(),
          'generation_interrupted',
          'Generation did not complete',
        ),
      ];

      for (final (outcome, expectedCode, expectedText) in cases) {
        final tool = buildCommand(
          outcome,
        ).tools().firstWhere((t) => t.name == 'submit_generation_target');
        final result = await tool.execute('call-${outcome.runtimeType}', {});
        expect(result.isError, isTrue, reason: '${outcome.runtimeType}');
        final payload = result.details as Map<String, dynamic>;
        expect(payload['code'], expectedCode, reason: '${outcome.runtimeType}');
        expect(
          payload['message'],
          contains(expectedText),
          reason: '${outcome.runtimeType}',
        );
      }
    },
  );

  test(
    'localGenerationFallbackOutcome distinguishes offline from missing job id',
    () {
      final offlineNoJob = localGenerationFallbackOutcome(
        jobId: null,
        phase: LocalPhase.offline,
        error: null,
      );
      expect(offlineNoJob, isA<GenerationRejected>());
      expect((offlineNoJob as GenerationRejected).errorCode, '电脑未上线');

      final offlineWithJob = localGenerationFallbackOutcome(
        jobId: 'job-1',
        phase: LocalPhase.offline,
        error: null,
      );
      expect(offlineWithJob, isA<GenerationRunFailed>());
      expect((offlineWithJob as GenerationRunFailed).errorMessage, '电脑未上线');
      expect(offlineWithJob.recoverable, isTrue);

      final missingJobId = localGenerationFallbackOutcome(
        jobId: null,
        phase: LocalPhase.failed,
        error: null,
      );
      expect(missingJobId, isA<GenerationRejected>());
      expect(
        (missingJobId as GenerationRejected).errorCode,
        '未收到电脑任务编号，请先查看电脑队列',
      );
    },
  );
}
