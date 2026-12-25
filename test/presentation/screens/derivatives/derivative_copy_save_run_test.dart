import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nai_launcher/features/library/derivatives/derivative_registry.dart';
import 'package:nai_launcher/features/library/derivatives/derivative_render.dart';
import 'package:nai_launcher/features/library/screens/derivatives/derivative_copy_save_run.dart';

import '../../../helpers/pending_derivative_copy_saver.dart';

void main() {
  final sourceBytes = Uint8List.fromList([1, 2, 3]);
  final copy = _Copy(Uint8List.fromList([4, 5, 6]), 'source_watermarked.png');

  late PendingDerivativeCopySaver pending;
  late DerivativeCopySaveRun run;
  late String output;
  DerivativeRenderCancellationToken? cancellationToken;

  void prepare({
    bool holdGalleryRoot = false,
    bool holdWrites = false,
    String? galleryRootPath = PendingDerivativeCopySaver.galleryRoot,
    OverlayState? overlay,
  }) {
    pending = PendingDerivativeCopySaver(
      DerivativeKind.watermark,
      holdGalleryRoot: holdGalleryRoot,
      holdWrites: holdWrites,
      galleryRootPath: galleryRootPath,
    );
    addTearDown(pending.releaseAll);
    run = DerivativeCopySaveRun(
      saver: pending.saver,
      notices: DerivativeCopySaveNotices(
        overlay: overlay,
        saveDirectoryNotSet: 'Save folder is not set',
        saved: 'Copy saved',
        failed: 'Copy failed',
        systemGalleryFailed: 'System gallery failed',
        galleryIndexFailed: 'Gallery index failed',
      ),
    );
    output = pending.outputPathFor(copy.fileName);
    cancellationToken = null;
  }

  Future<DerivativeCopySaveOutcome> start(
    Future<DerivativeRenderedCopy> Function() render,
  ) => run.save(
    render: (token) {
      cancellationToken = token;
      return render();
    },
    sourceBytes: sourceBytes,
    sourcePath: 'source.png',
  );

  test(
    'closing while rendering ends the save at once and never writes',
    () async {
      prepare();
      final rendering = Completer<DerivativeRenderedCopy>();
      final entered = Completer<void>();
      final saving = start(() {
        entered.complete();
        return rendering.future;
      });
      await entered.future;

      run.close();
      expect(
        await saving.timeout(const Duration(seconds: 2)),
        isA<DerivativeCopyCancelled>(),
      );
      expect(rendering.isCompleted, isFalse);
      expect(cancellationToken!.isCancelled, isTrue);
      rendering.complete(copy);
      await rendering.future;
      expect(pending.writeRequests, isEmpty);
    },
  );

  test('closing while the gallery folder resolves still cancels', () async {
    prepare(holdGalleryRoot: true);
    final saving = start(() async => copy);
    await pending.rootRequested.future.timeout(const Duration(seconds: 2));

    run.close();
    expect(
      await saving.timeout(const Duration(seconds: 2)),
      isA<DerivativeCopyCancelled>(),
    );
    expect(pending.resolvingRoot.isCompleted, isFalse);
    pending.resolvingRoot.complete();
    await pending.resolvingRoot.future;
    expect(pending.writeRequests, isEmpty);
  });

  test('closing once writing started lets the copy finish saving', () async {
    prepare(holdWrites: true);
    final saving = start(() async => copy).then((outcome) {
      expect(pending.writes, [output], reason: '实际写入完成前不能报告保存成功');
      return outcome;
    });
    await pending.writeRequested.future.timeout(const Duration(seconds: 2));
    expect(pending.writeRequests, [output]);

    run.close();
    expect(cancellationToken!.isCancelled, isFalse);
    expect(pending.writes, isEmpty);
    expect(pending.admissions, isEmpty);
    pending.writing.complete();

    expect(
      await saving,
      isA<DerivativeCopySaved>().having((o) => o.outputPath, 'path', output),
    );
    expect(pending.writes, [output]);
    expect(pending.admissions, [
      [output],
    ]);
    expect(run.isClosed, isTrue);
  });

  test(
    'a saved copy carries the rendered bytes and starts follow-up',
    () async {
      prepare();
      final outcome = await start(() async => copy);

      expect(
        outcome,
        isA<DerivativeCopySaved>()
            .having((o) => o.copy, 'copy', same(copy))
            .having((o) => o.outputPath, 'path', output),
      );
      expect(pending.writes, [output]);
      expect(pending.writtenBytes.single, [4, 5, 6]);
      expect(pending.admissions, [
        [output],
      ]);
      expect(run.isClosed, isFalse);

      run
        ..close()
        ..close();
      expect(run.isClosed, isTrue);
    },
  );

  test('a cancellation raised by the renderer is a cancellation', () async {
    prepare();
    final outcome = await start(
      () async => throw const DerivativeRenderCancelledException(),
    );

    expect(outcome, isA<DerivativeCopyCancelled>());
    expect(run.isClosed, isFalse);
    expect(pending.writeRequests, isEmpty);
  });

  test('a failed render reports its error and writes nothing', () async {
    prepare();
    final error = StateError('decode failed');
    final outcome = await start(() async => throw error);

    expect(
      outcome,
      isA<DerivativeCopyFailed>().having((o) => o.error, 'error', same(error)),
    );
    expect(pending.writeRequests, isEmpty);
  });

  test('a missing gallery folder fails with the captured message', () async {
    prepare(galleryRootPath: null);
    final outcome = await start(() async => copy);

    expect(
      outcome,
      isA<DerivativeCopyFailed>().having(
        (o) => o.error,
        'error',
        isA<StateError>().having(
          (e) => e.message,
          'message',
          'Save folder is not set',
        ),
      ),
    );
    expect(pending.writeRequests, isEmpty);
  });

  testWidgets('a write failing after the editor closed is announced', (
    tester,
  ) async {
    await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
    prepare(
      holdWrites: true,
      overlay: tester.state<OverlayState>(find.byType(Overlay)),
    );
    final saving = start(() async => copy);
    await tester.pump();
    expect(pending.writeRequests, [output]);

    run.close();
    pending.writing.completeError(const FileSystemException('disk full'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(await saving, isA<DerivativeCopyFailed>());
    expect(pending.writes, isEmpty);
    expect(pending.admissions, isEmpty);
    expect(find.text('Copy failed'), findsOneWidget);
    expect(find.text('Copy saved'), findsNothing);

    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
}

class _Copy implements DerivativeRenderedCopy {
  _Copy(this.bytes, this.fileName);

  @override
  final Uint8List bytes;
  @override
  final String fileName;
}
