import 'package:flutter_test/flutter_test.dart';
import 'package:nai_launcher/features/agent/agent_chat/services/creation_command.dart';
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
    estimate: (_) async => 0,
    generate: (_) async => outcome,
    fixedOperation: 'generation',
  );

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
        (const GenerationBusy(), 'generation_page_busy', 'Another generation'),
        (
          const GenerationAuthRequired(),
          'generation_not_started',
          'authentication is required',
        ),
        (
          const GenerationCooldownActive(),
          'generation_not_started',
          'interval has not elapsed',
        ),
        (
          const GenerationRunCancelled(),
          'generation_cancelled',
          'Generation was cancelled',
        ),
        (
          const GenerationDisposed(),
          'generation_interrupted',
          'Generation was interrupted',
        ),
      ];

      for (final (outcome, expectedCode, expectedText) in cases) {
        final tool = buildCommand(outcome)
            .tools()
            .firstWhere((t) => t.name == 'submit_generation_target');
        final result = await tool.execute('call-${outcome.runtimeType}', {});
        expect(result.isError, isTrue, reason: '${outcome.runtimeType}');
        final payload = result.details as Map<String, dynamic>;
        expect(
          payload['code'],
          expectedCode,
          reason: '${outcome.runtimeType}',
        );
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
