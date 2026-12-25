import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nai_launcher/design_system/components/themed_dropdown.dart';
import 'package:nai_launcher/features/artwork/screens/generation/lora_picker.dart';
import 'package:nai_launcher/features/model_catalog/lora_catalog.dart';
import 'package:nai_launcher/infrastructure/gateway/local_composition.dart';
import 'package:nai_launcher/infrastructure/gateway/local_image_api.dart';
import 'package:nai_launcher/infrastructure/gateway/local_model_resource.dart';
import 'package:nai_launcher/features/generation/providers/generation/local_generation_controller.dart';
import 'package:nai_launcher/features/model_catalog/screens/model_registry.dart';
import 'package:nai_launcher/features/model_catalog/screens/model_showroom.dart';
import 'package:nai_launcher/l10n/app_localizations.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test('样例按回执权重身份选择，展示编辑保留未显式删除的旧权重样例', () {
    final resource = LocalModelResource.fromJson({
      'id': 'stable-resource',
      'name': 'Style',
      'family': 'SDXL',
      'kind': 'lora',
      'state': 'ready',
      'reason': '',
      'models': ['image'],
      'resource_version': 'weights-v2',
      'profile': {
        'resource_id': 'stable-resource',
        'resource_version': 'weights-v2',
        'version': 'profile-v1',
        'display_name': 'Style',
        'categories': [],
        'tags': [],
        'samples': [
          {
            'id': 'old',
            'image': 'image-old',
            'thumbnail': 'thumbnail-old',
            'resource_version': 'weights-v1',
            'x': .75,
            'y': 0,
          },
        ],
      },
    });
    LocalGenerationReceipt receipt(String version) =>
        LocalGenerationReceipt.fromJson({
          'workflow': 'image',
          'inputs': <String, Object?>{},
          'output_names': <String, Object?>{},
          'image_proofs': ['proof'],
          'composition': {
            'loras': [
              {
                'id': 'workflow-alias',
                'resource_id': 'stable-resource',
                'resource_version': version,
                'strength_model': .8,
              },
            ],
          },
        });
    final catalog = LoraCatalog([resource]);
    expect(catalog.sampleTargets(receipt('weights-v2')), [resource]);
    expect(catalog.sampleTargets(receipt('weights-v1')), isEmpty);
    final original = editLoraSamples(resource.loraProfile!).single;
    expect(original.id, 'old');
    expect(original.x, .75);
    expect(original.bytes, isNull);
  });

  testWidgets('资源展厅搜索 LoRA 触发词，详情保留多底模与空样例', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 720);
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({});
    final applications = <(String, String)>[];
    await tester.pumpWidget(
      ProviderScope(
        overrides: [localGenerationProvider.overrideWith(_RegistryComputer.new)],
        child: MaterialApp(
          locale: const Locale('en'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => openModelShowroom(
                  context,
                  current: 'image',
                  apply: (_, _, {recipe}) async => false,
                  applyLora: (_, model, lora) async {
                    applications.add((model, lora));
                    return true;
                  },
                ),
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    expect(find.text('Resource showroom'), findsOneWidget);
    await tester.tap(find.text('LoRA'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'watercolour');
    await tester.pumpAndSettle();
    await tester.tap(find.text('Watercolour finish'));
    await tester.pumpAndSettle();
    expect(find.text('No published samples yet'), findsOneWidget);
    expect(find.text('Runnable image'), findsOneWidget);
    final otherModel = find.widgetWithText(ListTile, 'Runnable video');
    expect(otherModel, findsOneWidget);
    expect(applications, isEmpty);
    await tester.ensureVisible(otherModel);
    await tester.tap(find.descendant(of: otherModel, matching: find.text('Use')));
    await tester.pumpAndSettle();
    expect(applications, [('video', '3')]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('按状态、架构和名称找资源，查看原因并选用关联模型', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 720);
    addTearDown(tester.view.reset);
    String? selected;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          localGenerationProvider.overrideWith(_RegistryComputer.new),
        ],
        child: MaterialApp(
          locale: const Locale('en'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () async =>
                    selected = await Navigator.of(context).push<String>(
                      MaterialPageRoute(
                        builder: (_) => const ModelRegistryPage(),
                      ),
                    ),
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    Future<void> chooseFilter(String field, String value) async {
      final filter = find.descendant(
        of: find.widgetWithText(Column, field).first,
        matching: find.byType(ThemedDropdown<String>),
      );
      await tester.tap(filter);
      await tester.pumpAndSettle();
      await tester.tap(find.text(value).hitTestable());
      await tester.pumpAndSettle();
    }

    await chooseFilter('Status', 'Unavailable');
    expect(find.text('Ready image'), findsNothing);
    await tester.tap(find.text('Missing video'));
    await tester.pumpAndSettle();
    expect(find.text('Missing decoder'), findsOneWidget);
    final unavailable = find.widgetWithText(ListTile, 'Runnable video');
    expect(tester.widget<ListTile>(unavailable).enabled, isFalse);

    await chooseFilter('Status', 'All');
    await chooseFilter('Architecture', 'SDXL');
    expect(find.text('Missing video'), findsNothing);
    await tester.enterText(find.byType(TextField), 'ready');
    await tester.pumpAndSettle();
    expect(find.text('Style adapter'), findsNothing);
    await tester.tap(find.byTooltip('Clear'));
    await tester.pumpAndSettle();
    expect(find.text('Style adapter'), findsOneWidget);
    expect(find.text('Missing video'), findsNothing);
    await tester.tap(find.text('Ready image'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Runnable image'));
    await tester.tap(find.text('Runnable image'));
    await tester.pumpAndSettle();
    expect(selected, 'image');
  });

  testWidgets('大量 LoRA 可以检索，并显示适用阶段及参考要求', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1180, 820);
    tester.platformDispatcher.textScaleFactorTestValue = 3;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    LocalConditionOption? selected;
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () async => selected = await pickLora(context, [
                for (var i = 0; i < 79; i++)
                  LocalConditionOption({
                    'id': 'style-$i',
                    'name': 'Style $i',
                    if (i == 78) ...{
                      'stage': 'low',
                      'requires_role': 'subject',
                    },
                  }),
              ]),
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'style 78');
    await tester.pumpAndSettle();
    expect(
      find.text('Low-noise stage · Requires exactly one subject reference'),
      findsOneWidget,
    );
    await tester.tap(find.text('Style 78'));
    await tester.pumpAndSettle();
    expect(selected?.id, 'style-78');
    expect(tester.takeException(), isNull);
  });

  test('FaceID 只消耗一张主体参考，互斥且跨架构仍按当前描述校验', () {
    final capability = LocalComposition.fromJson({
      'revision': 'v1',
      'family': 'sdxl',
      'references': {
        'max_count': 4,
        'roles': [
          {
            'id': 'subject',
            'name': 'Subject',
            'min': 0,
            'max': 1,
            'max_count': 4,
          },
          {'id': 'style', 'name': 'Style', 'min': 0, 'max': 1, 'max_count': 4},
        ],
      },
      'loras': {
        'max_count': 3,
        'items': [
          for (final id in ['face-1', 'face-2'])
            {
              'id': id,
              'name': id,
              'min': 0,
              'max': 1,
              'requires_role': 'subject',
            },
        ],
      },
    });
    final subject = LocalReference(
      'a',
      'subject',
      0.5,
      Uint8List.fromList([1]),
    );
    final style = LocalReference('b', 'style', 0.5, Uint8List.fromList([2]));
    const face = LocalLora('face-1', 0.5, null);
    expect(
      LocalConditions(
        loras: [face],
        references: [subject, style],
      ).conflict(capability),
      isNull,
    );
    expect(
      LocalConditions(loras: [face], references: [style]).conflict(capability),
      contains('一张主体'),
    );
    final duplicateSubject = LocalReference(
      'c',
      'subject',
      0.5,
      Uint8List.fromList([3]),
    );
    expect(
      LocalConditions(
        loras: [face],
        references: [subject, duplicateSubject],
      ).conflict(capability),
      contains('一张主体'),
    );
    expect(
      LocalConditions(
        loras: [face, const LocalLora('face-2', 0.5, null)],
        references: [subject],
      ).conflict(capability),
      contains('最多'),
    );
    expect(
      const LocalConditions(
        loras: [LocalLora('other', 0.5, null)],
      ).conflict(capability),
      contains('LoRA 不可用'),
    );
  });
}

class _RegistryComputer extends LocalGenerationController {
  _RegistryComputer(super.ref);

  @override
  bool get connected => true;

  @override
  Map<String, String> get canvasChoices => const {
    'image': 'Runnable image',
    'video': 'Runnable video',
  };

  @override
  final registry = [
    LocalModelResource.fromJson({
      'id': '1',
      'name': 'Ready image',
      'family': 'SDXL',
      'state': 'ready',
      'kind': 'checkpoint',
      'reason': '',
      'models': ['image'],
    }),
    LocalModelResource.fromJson({
      'id': '2',
      'name': 'Missing video',
      'family': 'Wan',
      'state': 'unavailable',
      'kind': 'diffusion',
      'reason': 'Missing decoder',
      'models': ['video'],
    }),
    LocalModelResource.fromJson({
      'id': '3',
      'name': 'Style adapter',
      'family': 'SDXL',
      'state': 'ready',
      'kind': 'lora',
      'reason': '',
      'models': ['image', 'video'],
      'resource_version': 'weights-1',
      'recommendations': {'trigger_words': ['watercolour']},
      'profile': {
        'resource_id': '3',
        'resource_version': 'weights-1',
        'version': 'display-1',
        'display_name': 'Watercolour finish',
        'categories': ['style'],
        'tags': ['paint'],
        'samples': [],
      },
    }),
  ];
}
