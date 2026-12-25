import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:nai_launcher/features/library/derivatives/derivative_render.dart';

void main() {
  group('DerivativeRenderCancellationToken', () {
    test('cancel is idempotent and completes whenCancelled', () async {
      final token = DerivativeRenderCancellationToken();
      expect(token.isCancelled, isFalse);
      expect(token.throwIfCancelled, returnsNormally);

      token
        ..cancel()
        ..cancel();

      expect(token.isCancelled, isTrue);
      await expectLater(token.whenCancelled, completes);
      expect(
        token.throwIfCancelled,
        throwsA(isA<DerivativeRenderCancelledException>()),
      );
    });

    test('已完成的结果保留原值或异常，不受之后的取消影响', () async {
      final token = DerivativeRenderCancellationToken();
      final success = token.race(Future.value(7));
      expect(await success, 7);
      final error = StateError('decode');
      await expectLater(
        token.race(Future<int>.error(error)),
        throwsA(same(error)),
      );
      token.cancel();
      expect(await success, 7);
    });

    test('取消后立即结束等待，无需先完成渲染', () async {
      final token = DerivativeRenderCancellationToken();
      final work = Completer<int>();
      final raced = token.race(work.future);
      token.cancel();

      await expectLater(
        raced.timeout(const Duration(seconds: 2)),
        throwsA(isA<DerivativeRenderCancelledException>()),
      );
      expect(work.isCompleted, isFalse);
      work.complete(1);
    });

    test('abandoned work that fails later is not an unhandled error', () async {
      final token = DerivativeRenderCancellationToken();
      final work = Completer<int>.sync();
      final raced = token.race(work.future);

      token.cancel();
      await expectLater(
        raced,
        throwsA(isA<DerivativeRenderCancelledException>()),
      );
      work.completeError(StateError('late failure'));
    });

    test(
      'racing after cancellation fails at once and drops the work',
      () async {
        final token = DerivativeRenderCancellationToken()..cancel();

        await expectLater(
          token.race(Future<int>.error(StateError('ignored'))),
          throwsA(isA<DerivativeRenderCancelledException>()),
        );
      },
    );
  });
}
