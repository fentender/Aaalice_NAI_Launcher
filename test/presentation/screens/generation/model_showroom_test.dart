import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:hive_ce_flutter/hive_ce_flutter.dart';
import 'package:nai_launcher/shared/core/constants/storage_keys.dart';
import 'package:nai_launcher/shared/core/constants/api_constants.dart';
import 'package:nai_launcher/shared/data/models/gallery/nai_image_metadata.dart';
import 'package:nai_launcher/shared/presentation/services/generation_history_storage_service.dart';
import 'package:nai_launcher/shared/core/storage/local_storage_service.dart';
import 'package:nai_launcher/shared/data/datasources/remote/local_image_api.dart';
import 'package:nai_launcher/shared/l10n/app_localizations.dart';
import 'package:nai_launcher/shared/presentation/providers/generation/local_generation_controller.dart';
import 'package:nai_launcher/shared/presentation/providers/image_generation_provider.dart';
import 'package:nai_launcher/shared/presentation/screens/generation/model_showroom.dart';
import '../../../helpers/memory_local_storage.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await Hive.openBox<dynamic>(StorageKeys.settingsBox, bytes: Uint8List(0));
  });
  tearDownAll(() async {
    await Hive.close();
  });
  test('作品按回执身份或已确认的 NovelAI 型号匹配，排除缺来源和失败预览', () {
    const cloud = ImageModels.animeDiffusionV4Full;
    GeneratedImage work({
      String? model,
      String? software,
      bool failed = false,
    }) => GeneratedImage(
      id: 'x',
      bytes: Uint8List(0),
      width: 4,
      height: 4,
      kind: failed
          ? GeneratedImageKind.failedStreamSnapshot
          : GeneratedImageKind.completed,
      metadata: NaiImageMetadata(software: software, model: cloud),
      computerReceipt: model == null
          ? null
          : LocalGenerationReceipt.fromJson({
              'workflow': 'primary',
              'inputs': <String, dynamic>{},
              'output_names': <String, String>{},
              'canvas': {
                'model': model,
                'name': 'Same name',
                'operation': 'txt2img',
                'bindings': {'prompt': 'prompt'},
              },
            }),
    );
    final pc = work(model: 'abc', software: 'NovelAI');
    expect(showroomMatches(pc, 'abc', cloud), isTrue);
    expect(showroomMatches(pc, 'def', cloud), isFalse);
    expect(showroomMatches(pc, '', cloud), isFalse);
    expect(
      showroomMatches(work(model: 'abc', failed: true), 'abc', cloud),
      isFalse,
    );
    expect(showroomMatches(work(), '', cloud), isFalse);
    final nai = work(software: 'NovelAI');
    expect(showroomMatches(nai, '', cloud), isTrue);
    expect(
      showroomMatches(nai, '', ImageModels.animeDiffusionV45Full),
      isFalse,
    );
    expect(showroomMatches(nai, 'abc', cloud), isFalse);
  });

  testWidgets('展厅按底模搜索，详情和返回不切换模型，选择才生效', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 690);
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({});
    final container = ProviderContainer(
      overrides: [
        localStorageServiceProvider.overrideWithValue(MemoryLocalStorage()),
        generationHistoryStorageServiceProvider.overrideWithValue(
          _WorkStorage(),
        ),
        localGenerationProvider.overrideWith(_ShowroomComputer.new),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          locale: const Locale('zh'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(body: ModelSwitcher(openChat: () {})),
        ),
      ),
    );
    final pc = container.read(localGenerationProvider) as _ShowroomComputer;
    Future<void> tap(Finder f) async {
      await tester.ensureVisible(f);
      await tester.pumpAndSettle();
      await tester.tap(f);
      await tester.pumpAndSettle();
    }

    await tap(find.byType(ModelSwitcher));
    expect(find.text('我的作品'), findsNothing);
    await tester.enterText(find.byType(TextField).first, 'sdxl');
    await tester.pumpAndSettle();
    expect(find.text('NovelAI'), findsNothing);
    expect(find.text('电脑尚未发布样片'), findsOneWidget);
    await tap(find.text('模型详情'));
    expect(find.text('LoRA 适配'), findsOneWidget);
    expect(find.textContaining('加载参数'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(pc.chosen, isNull);
    await tap(find.text('使用模型'));
    expect(pc.chosen, 'illustrious');
  });
}

class _WorkStorage extends GenerationHistoryStorageService {}

class _ShowroomComputer extends LocalGenerationController {
  _ShowroomComputer(super.ref);
  final _model = LocalImageModel.fromJson({
    'id': 'illustration',
    'name': 'Illustration',
    'description': '',
    'canvas': {
      'model': 'illustrious',
      'name': 'Illustrious',
      'operation': 'txt2img',
      'bindings': {'prompt': 'text_1', 'negative_prompt': 'text_2'},
    },
    'inputs': [
      {'id': 'text_1', 'name': 'Prompt', 'type': 'text', 'required': true},
      {'id': 'text_2', 'name': 'Negative', 'type': 'text', 'required': false},
    ],
    'outputs': [
      {'id': 'result', 'name': 'Image', 'type': 'image', 'default': true},
    ],
  });

  String? chosen;
  @override
  String get selection => '';
  @override
  Map<String, String> get canvasChoices => {'illustrious': 'Illustration'};
  @override
  List<LocalImageModel> get models => [_model];
  @override
  Map<String, dynamic>? showcase(String id) => id == 'illustrious'
      ? {
          'operations': ['txt2img'],
          'profile': {
            'name': 'Very long model name for a small display',
            'family': 'SDXL',
            'style': '插画',
            'usage': '角色',
            'series': 'Illustrious',
          },
        }
      : null;
  @override
  Future<void> selectCanvas(String selection) async {
    chosen = selection;
  }
}
