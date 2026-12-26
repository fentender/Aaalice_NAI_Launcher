import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:mocktail/mocktail.dart';
import 'package:nai_launcher/app/routing/app_routes.dart';
import 'package:nai_launcher/features/artwork/screens/generation/creation_home.dart';
import 'package:nai_launcher/features/artwork/artwork_repository.dart';
import 'package:nai_launcher/features/creation/application/canvas_prompt_state.dart';
import 'package:nai_launcher/features/generation/providers/generation/local_generation_controller.dart';
import 'package:nai_launcher/features/generation/providers/image_generation_provider.dart';
import 'package:nai_launcher/features/library/data/models/gallery/local_image_record.dart';
import 'package:nai_launcher/features/library/data/services/metadata/local_generation_metadata.dart';
import 'package:nai_launcher/features/library/screens/local_gallery/local_gallery_action_coordinator.dart';
import 'package:nai_launcher/features/library/services/generation_history_storage_service.dart';
import 'package:nai_launcher/features/prompt/domain/studio_draft.dart';
import 'package:nai_launcher/infrastructure/gateway/local_image_api.dart';
import 'package:nai_launcher/infrastructure/platform/platform_capabilities.dart';
import 'package:nai_launcher/infrastructure/storage/local_storage_service.dart';
import 'package:nai_launcher/l10n/app_localizations.dart';

import '../../../helpers/image_generation_test_environment.dart';
import '../../../helpers/memory_local_storage.dart';

class _File extends Mock implements File {}

class _Computer extends LocalGenerationController {
  _Computer(super.ref);
  @override
  bool get connected => true;
  @override
  bool busy = false;
  @override
  Future<void> persistCanvasSelection(String selection) async {}
  @override
  final models = [
    LocalImageModel.fromJson({
      'id': 'scene',
      'name': 'Scene',
      'description': '',
      'canvas': {
        'model': 'scene',
        'name': 'Scene',
        'operation': 'txt2img',
        'bindings': {'prompt': 'p', 'negative_prompt': 'n'},
      },
      'composition': {
        'revision': 'r1',
        'family': 'sdxl',
        'references': {'max_count': 0, 'roles': []},
        'loras': {
          'max_count': 1,
          'items': [
            {
              'id': 'detail',
              'name': 'Detail',
              'min': -2,
              'max': 2,
              'default': 0.7,
              'clip': true,
              'agent': true,
            },
          ],
        },
      },
      'inputs': [
        for (final key in ['p', 'n']) {'id': key, 'name': key, 'type': 'text'},
        {
          'id': 'post_upscale',
          'name': 'After',
          'type': 'choice',
          'default': '不放大（原尺寸）',
          'choices': ['不放大（原尺寸）', 'large'],
        },
        for (final key in ['steps', 'seed', 'width', 'height'])
          {
            'id': key,
            'name': key,
            'type': 'integer',
            'default': key == 'seed' ? -1 : 64,
          },
      ],
      'outputs': [
        {'id': 'result', 'type': 'image', 'name': 'Image', 'default': true},
        {'id': 'alternate', 'type': 'image', 'name': 'Alt', 'default': false},
      ],
    }),
    LocalImageModel.fromJson({
      'id': 'large',
      'name': 'Large',
      'description': '',
      'canvas': {
        'model': 'large',
        'name': 'Large',
        'operation': 'upscale',
        'bindings': {'image': 'source'},
      },
      'inputs': [
        {'id': 'source', 'name': 'Source', 'type': 'image'},
        {'id': 'factor', 'name': 'Factor', 'type': 'integer', 'default': 2},
      ],
      'outputs': [
        {'id': 'result', 'type': 'image', 'name': 'Image', 'default': true},
      ],
    }),
  ];
}

void main() {
  setUpImageGenerationTestEnvironment();
  testWidgets('图库新图直接编辑时保留电脑回执，仅浏览后返回不创建项目', (tester) async {
    final c = ProviderContainer(
      overrides: [
        generationSessionPersistenceEnabledProvider.overrideWithValue(true),
        localStorageServiceProvider.overrideWithValue(MemoryLocalStorage()),
        localGenerationProvider.overrideWith(_Computer.new),
      ],
    );
    addTearDown(c.dispose);
    final pc = c.read(localGenerationProvider);
    final receipt = LocalGenerationReceipt.fromJson({
      'workflow': 'scene',
      'canvas': pc.models.first.canvas!.toJson(),
      'inputs': {'p': 'sun', 'n': 'fog'},
      'output_names': {'result': 'Image'},
    });
    final bytes = LocalGenerationMetadata.embed(
      base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
      ),
      receipt,
    );
    late WidgetRef ref;
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: c,
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Consumer(
            builder: (context, r, _) {
              ref = r;
              return const Scaffold();
            },
          ),
        ),
      ),
    );
    final image = (await tester.runAsync(
      () => importedArtwork(ref.context, bytes, 'art.png'),
    ))!;
    expect(image.computerReceipt?.modelId, 'scene');
    final store = c.read(artworkRepositoryProvider).store;
    final closed = openCreation(ref.context, image);
    await tester.pumpAndSettle();
    expect(find.byType(BackButton), findsOneWidget);
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    await closed;
    expect(store.entries, isEmpty);
    expect(await store.progress(image.id), isNull);
  });

  for (final action in [
    '完整',
    '取消',
    '替代',
    '仅发词',
    '忙碌',
    '锁定模型',
    '缺少 LoRA',
    '生成后放大',
    '画板变动',
  ]) {
    testWidgets('从图库发送全部参数：$action', (tester) async {
      PlatformCapabilities.debugOverride = PlatformCapabilities.forPlatform(
        TargetPlatform.android,
      );
      addTearDown(() => PlatformCapabilities.debugOverride = null);
      final c = ProviderContainer(
        overrides: [
          localStorageServiceProvider.overrideWithValue(MemoryLocalStorage()),
          localGenerationProvider.overrideWith(_Computer.new),
        ],
      );
      addTearDown(c.dispose);
      final pc = c.read(localGenerationProvider) as _Computer;
      final prompts = c.read(canvasPromptProvider.notifier);
      final d = StudioDraft(['pinned, old', '{{{extra_finger}}],']);
      prompts.commit(d.toggle(d.words.first));
      final original = prompts.document;
      if (action == '忙碌') pc.busy = true;
      if (action == '锁定模型') {
        await pc.canvas.selectCanvas('other');
        pc.canvas.toggleModelLock();
      }
      final fallback = ['取消', '替代', '仅发词', '画板变动'].contains(action);
      final receipt = LocalGenerationReceipt.fromJson({
        'workflow': 'scene',
        'seed': 987,
        'canvas': {
          ...pc.models.first.canvas!.toJson(),
          if (fallback) 'model': 'lost-model',
        },
        'inputs': {
          'p': 'garden',
          'n': 'fog',
          'seed': -1,
          'steps': 24,
          'width': 512,
          'height': 768,
        },
        'output_names': {'alternate': 'Alt'},
        if (action == '生成后放大')
          'upscale': {
            'model_id': 'large',
            'inputs': {'factor': 3},
          },
        'composition': {
          'revision': 'r1',
          'loras': [
            {
              'id': action == '缺少 LoRA' ? 'lost-lora' : 'detail',
              'strength_model': 0.6,
              'strength_clip': 0.7,
            },
          ],
        },
      });
      final file = _File();
      final Uint8List png = base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+/aZkAAAAASUVORK5CYII=',
      );
      final bytes = LocalGenerationMetadata.embed(png, receipt);
      when(file.readAsBytes).thenAnswer((_) async => bytes);
      late LocalGalleryActionCoordinator actions;
      final router = GoRouter(
        routes: [
          GoRoute(
            path: '/',
            builder: (_, _) => Consumer(
              builder: (context, ref, _) {
                actions = LocalGalleryActionCoordinator(
                  ref: ref,
                  context: () => context,
                  mounted: () => context.mounted,
                );
                return const Scaffold();
              },
            ),
          ),
          GoRoute(
            path: AppRoutes.generation,
            builder: (_, _) => const Scaffold(body: Text('canvas')),
          ),
        ],
      );
      addTearDown(router.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: c,
          child: MaterialApp.router(
            routerConfig: router,
            locale: const Locale('zh'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
          ),
        ),
      );
      await tester.pumpAndSettle();
      final done = IOOverrides.runZoned(
        () => actions.importImageMetadata(
          LocalImageRecord(
            path: 'art.png',
            size: bytes.length,
            modifiedAt: DateTime(2026),
          ),
        ),
        createFile: (_) => file,
      );
      await tester.pumpAndSettle();
      if (action == '生成后放大') {
        expect(find.byType(AlertDialog), findsNothing);
        expect(pc.canvas.conditions.upscaler, 'large');
        expect(pc.canvas.conditions.upscaleInputs, {'factor': 3});
      }
      if (fallback || action == '缺少 LoRA') {
        expect(
          find.textContaining(fallback ? 'lost-model' : 'lost-lora'),
          findsWidgets,
        );
        expect(prompts.document, same(original));
        expect(pc.canvas.selection, isNull);
        if (action == '画板变动') prompts.editText(positive: 'pinned, changed');
        await tester.tap(
          find.text(switch (action) {
            '取消' => '取消',
            '仅发词' => '发送提示词到画板',
            '缺少 LoRA' => '使用兼容参数',
            _ => 'Scene',
          }).last,
        );
        await tester.pumpAndSettle();
      }
      await done;
      final reject = ['取消', '忙碌', '锁定模型', '画板变动'].contains(action);
      if (reject) {
        if (action == '画板变动') {
          expect(prompts.document.fields.first, 'pinned, changed');
        } else {
          expect(prompts.document, same(original));
        }
        expect(pc.canvas.selection, action == '锁定模型' ? 'other' : null);
        expect(find.text('canvas'), findsNothing);
      } else {
        expect(find.text('canvas'), findsOneWidget);
        expect(prompts.document.fields, ['pinned, garden', 'fog']);
        expect(c.read(generationParamsNotifierProvider).sourceImage, isNull);
        if (action == '仅发词') {
          expect(pc.canvas.selection, isNull);
        } else {
          expect(pc.canvas.selection, 'scene');
          final values = pc.canvas.canvasTextParameters!;
          expect(values.seed, 987);
          expect(values.values, containsPair('steps', 24));
          expect(values.values, containsPair('width', 512));
          expect(values.values, containsPair('height', 768));
          expect(values.outputs, action == '替代' ? ['result'] : ['alternate']);
          expect(
            pc.canvas.conditions.loras.map((l) => l.id),
            action == '完整' || action == '生成后放大' ? ['detail'] : isEmpty,
          );
        }
      }
      expect(pc.hasJob, isFalse);
      await tester.pump(const Duration(seconds: 6));
      await tester.pumpAndSettle();
    });
  }
}
