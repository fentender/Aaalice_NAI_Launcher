import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nai_launcher/features/generation/utils/inpaint_mask_utils.dart';
import 'package:nai_launcher/features/queue/data/models/queue/replication_task.dart';
import 'package:nai_launcher/features/queue/data/models/queue/replication_task_status.dart';
import 'package:nai_launcher/features/queue/data/models/queue/replication_task_snapshot_blobs.dart';
import 'package:nai_launcher/l10n/app_localizations.dart';
import 'package:nai_launcher/features/queue/widgets/queue/task_list_item.dart';

void main() {
  final l10n = lookupAppLocalizations(const Locale('zh'));
  final failedTask = ReplicationTask(
    id: 'thin-mask',
    prompt: 'thin mask prompt',
    createdAt: DateTime(2026),
    status: ReplicationTaskStatus.failed,
    errorMessage: const EmptyInpaintMaskException().toString(),
  );

  testWidgets('failed queue items show the localized empty-mask reason', (
    tester,
  ) async {
    await tester.pumpWidget(
      _app(
        ListView(
          children: [
            FailedTaskListItem(task: failedTask),
            QueueTaskDetailView(task: failedTask),
          ],
        ),
      ),
    );
    await tester.pumpAndSettle();

    final summary =
        '${l10n.generation_emptyInpaintMask}\n'
        '${l10n.generation_emptyInpaintMaskHint(8)}';
    expect(
      find.text(summary),
      findsOneWidget,
      reason: 'failed list shows the summary',
    );
    expect(
      find.text('$summary\n\n${failedTask.errorMessage}'),
      findsOneWidget,
      reason: 'detail keeps the original error for troubleshooting',
    );
    expect(tester.takeException(), isNull);
  });

  for (final (errorMessage, title) in [
    (
      'GENERATION_ERROR_INVALID_RESOLUTION|513|768|512|768',
      l10n.generation_invalidResolution,
    ),
    (
      'GENERATION_ERROR_UNSUPPORTED_RANDOM_MODEL|future-model',
      l10n.randomPrompt_unsupportedModel,
    ),
  ]) {
    testWidgets('failed queue items localize the local rejection $title', (
      tester,
    ) async {
      await tester.pumpWidget(
        _app(
          FailedTaskListItem(
            task: failedTask.copyWith(errorMessage: errorMessage),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.textContaining(title), findsOneWidget);
      expect(find.text(errorMessage), findsNothing);
    });
  }

  testWidgets('unrecognized queue errors keep their original text', (
    tester,
  ) async {
    const message = 'Invalid generation snapshot: FormatException';
    await tester.pumpWidget(
      _app(
        FailedTaskListItem(task: failedTask.copyWith(errorMessage: message)),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text(message), findsOneWidget);
  });

  testWidgets('task detail renders the request stored with the queue task', (
    tester,
  ) async {
    final task = failedTask.copyWith(
      prompt: 'stale source display prompt',
      negativePrompt: '',
      generationSnapshot: const {
        SnapshotBlobSlots.computerMedia: [],
        'computer': {
          'target': 'queued-computer',
          'workflow': 'queued-workflow',
          'version': {
            'model': 'queued-model',
            'operation': 'txt2img',
            'revision': 'queued-version',
          },
          'definitionRevision': 'queued-definition',
          'promptField': 'positive',
          'negativeField': 'negative',
          'inputs': {
            'positive': 'frozen positive prompt',
            'negative': 'frozen negative prompt',
            'batch_size': 3,
          },
          'conditions': {
            'references': [
              {
                'id': 'r1',
                'role': 'style',
                'strength': .6,
                'image': {'media': 0},
              },
              {
                'id': 'r2',
                'role': 'subject',
                'strength': .8,
                'image': {'media': 1},
              },
            ],
            'loras': [
              {'id': 'queued-lora-1', 'strength_model': .7},
              {
                'id': 'queued-lora-2',
                'strength_model': .4,
                'strength_clip': .5,
              },
            ],
            'upscaler': 'queued-upscale',
          },
          'outputs': ['image'],
        },
      },
    );
    await tester.pumpWidget(
      _app(QueueTaskDetailView(task: task, framed: false)),
    );
    await tester.pumpAndSettle();
    expect(find.text('stale source display prompt'), findsNothing);
    expect(find.text(l10n.queue_negativePromptFromMain), findsNothing);
    for (final value in [
      'frozen positive prompt',
      'frozen negative prompt',
      'queued-computer',
      'queued-model',
      l10n.studio_labels.split(',').first,
      'style · ${l10n.composition_strength} 0.6',
      'subject · ${l10n.composition_strength} 0.8',
      'queued-lora-1 · ${l10n.composition_modelStrength} 0.7',
      'queued-lora-2 · ${l10n.composition_modelStrength} 0.4 · ${l10n.composition_clipStrength} 0.5',
      'queued-upscale',
      '${l10n.batchSize_title} · 3',
    ]) {
      expect(find.textContaining(value, findRichText: true), findsWidgets);
    }
    for (final hidden in [
      'queued-workflow',
      'queued-version',
      'queued-definition',
    ]) {
      expect(find.textContaining(hidden, findRichText: true), findsNothing);
    }
    expect(find.textContaining('media'), findsNothing);
  });
}

Widget _app(Widget child) {
  return ProviderScope(
    child: MaterialApp(
      locale: const Locale('zh'),
      supportedLocales: AppLocalizations.supportedLocales,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      home: Scaffold(body: child),
    ),
  );
}
