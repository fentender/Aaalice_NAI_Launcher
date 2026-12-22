import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:nai_launcher/features/artwork/artwork_repository.dart';
import 'package:nai_launcher/features/generation/providers/image_generation_provider.dart';
import 'package:nai_launcher/features/generation/providers/generation/local_generation_controller.dart';
import 'package:nai_launcher/features/generation/data/models/image/image_params.dart'
    show ImageParams;
import 'package:nai_launcher/features/prompt/data/models/fixed_tag/fixed_tag_usage_snapshot.dart';
import 'dart:typed_data';
import 'package:nai_launcher/features/gallery/data/models/gallery/nai_image_metadata.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nai_launcher/features/artwork/studio_draft.dart';
import 'package:nai_launcher/features/artwork/studio_library.dart';
import 'package:nai_launcher/features/prompt/data/models/prompt/algorithm_config.dart';
import 'package:nai_launcher/features/artwork/screens/generation/studio_icons.dart';
import '../../../helpers/random_preset_generator_fixture.dart';
import 'package:nai_launcher/features/artwork/studio_presets.dart';
import 'package:nai_launcher/features/prompt/data/models/fixed_tag/fixed_tag_entry.dart';
import 'package:nai_launcher/features/prompt/data/models/fixed_tag/fixed_tag_prompt_type.dart';

class _VersionGeneration extends ImageGenerationNotifier {
  GenerationOutcome result = const GenerationRunCompleted();
  @override
  ImageGenerationState build() => const ImageGenerationState();

  void occupy() =>
      state = const ImageGenerationState(status: GenerationStatus.generating);

  @override
  Future<GenerationOutcome> generateArtwork(
    ImageParams params,
    FixedTagUsageSnapshot fixed, {
    required GenerationTask task,
  }) async {
    if (result.enteredGeneration) task.start();
    return task.finish(result);
  }
}

void main() {
  const winter = StudioPreset('winter', '冬日来信', [
    '飘雪',
    '',
    '红围巾',
    '',
    '黑色大衣',
    '',
  ]);
  final a = studioModel('m', workflow: 'A')!;
  final b = studioModel('m', workflow: 'B')!;
  test('指定分类与全部随机经过同一引擎，保留组锁、隐藏词和未启用配置', () async {
    final generator = createTestGenerator(
      libraryService: MockTagLibraryService(),
    );
    final preset = testPreset([
      for (final name in ['服装', '配饰', '天气', '表情'])
        testCategory(
          id: name,
          key: name,
          groups: [
            testGroup(id: name, tags: [name], enabled: name != '天气'),
          ],
        ),
    ], algorithmConfig: const AlgorithmConfig(globalEmphasisProbability: 0));
    final library = StudioLibrary(preset, [
      for (final c in preset.categories)
        StudioGroup(c.id, c.name, [
          StudioSectionTerms(
            c.name,
            (await generator.groupTerms(c.groups.single)).toList(),
          ),
        ], category: c),
    ], generator: generator);
    final initial = StudioDraft(['原词', '']).useLibrary(library);
    expect(await library.draw(initial, 0, group: 1, hidden: {}), ['配饰']);
    final locked = initial.toggleGroup(0, 1);
    expect(await library.draw(locked, 0, hidden: {'表情'}), ['服装']);
    final reopened = StudioDraft.decode(locked.encoded).useLibrary(library);
    expect(await library.draw(reopened, 0, group: 1, hidden: {}), isEmpty);
    expect(reopened.fields, initial.fields);
  });

  test('全部随机按分类继承预设来源，抽取顺序与原文相反时场景仍独立', () {
    const coat = StudioPreset('coat', '冬日来信', ['黑色大衣, 红围巾', '']);
    final library = StudioLibrary(StudioLibrary.template, const [
      StudioGroup('coat', '服装', [
        StudioSectionTerms('上衣', ['黑色大衣', '白色羽绒服']),
      ]),
      StudioGroup('scene', '场景', [
        StudioSectionTerms('街道', ['街灯', '雪夜', '路灯']),
      ]),
    ]);
    final source = StudioDraft([
      '街灯',
      '雪夜',
    ]).useLibrary(library).applyPreset(coat)!;
    for (final scene in ['雪夜', '雪夜, 路灯']) {
      final drawn = source.editField(
        0,
        '红围巾, 白色羽绒服, $scene',
        matchGroup: source.group,
      )!;
      final reopened = StudioDraft.decode(drawn.encoded);
      expect(reopened.sources(reopened.words[1]).single.original, '黑色大衣');
      expect(reopened.words.skip(2).expand(reopened.sources), isEmpty);
      expect(reopened.participation('coat', false).effectiveFields, [
        scene,
        '雪夜',
      ]);
      expect(reopened.restorePreset(coat)!.effectiveFields, [
        '红围巾, 黑色大衣, $scene',
        '雪夜',
      ]);
    }
  });

  test('仅接受有可见笔画并通过坐标校验的矢量路径', () {
    expect(studioPath('M 1 2 Q 2 8 10 8 L 12 8 Z'), isNotNull);
    for (final bad in [
      '<svg/>',
      'M 0 0',
      'M 1 1 L 1 1',
      'M 0 0 L 25 0',
      'M 0 0 Z script',
    ]) {
      expect(studioPath(bad), isNull);
    }
  });

  test('跨角色移动保留嵌套权重和来源，直接更新和另存各自独立', () {
    final preset = StudioPreset.create('衣服', ['1.2::大衣, 围巾::', '']);
    final draft = StudioDraft([
      '街灯',
      '',
      '银发',
      '',
      '绿瞳',
      '',
    ]).applyPreset(preset, target: 2)!;
    final coat = draft.words.firstWhere((w) => w.label == '大衣');
    expect(draft.toggle(coat).moveToField(coat, 4), isNull);
    final moved = draft.moveToField(coat, 4)!;
    expect(moved.fields, ['街灯', '', '银发, 1.2::围巾::', '', '绿瞳, 1.2::大衣::', '']);
    expect(moved.sources(moved.words.last).single.id, preset.id);
    final values = moved.linkedTerms(preset.id);
    final saved = StudioPreset.create('另存', values);
    expect(saved.id, isNot(preset.id));
    expect(preset.fields.first, '1.2::大衣, 围巾::');
    final accepted = moved.acceptPresetUpdate(preset.id);
    expect(accepted.links[preset.id]!.modified, isFalse);
    expect(accepted.fields, moved.fields);
    expect(accepted.sources(accepted.words.last).single.changed, isFalse);
  });

  test('套用、常驻和切库以当前库逐词归类，选择保留全图及角色原有正负顺序', () {
    StudioLibrary library(String name, Map<String, String> terms) =>
        StudioLibrary(StudioLibrary.template.copyWith(id: name), [
          for (final e in terms.entries)
            StudioGroup(e.key, e.key, [
              StudioSectionTerms(e.key, [e.value]),
            ]),
        ]);
    final first = library('A', {'配饰': '红围巾', '天气': '飘雪'});
    final second = library('B', {'服装': '红围巾'});
    final source = StudioDraft(['街灯', '红围巾', '银发', '低画质']);
    final picked = source.useLibrary(first).applyPreset(winter)!;
    expect(picked.fields, ['街灯, 飘雪, 红围巾, 黑色大衣', '红围巾', '银发', '低画质']);
    expect(picked.words.take(3).map(picked.group), [first.other, 1, 0]);
    for (final draft in [
      picked.useLibrary(second),
      source.useLibrary(second).applyPreset(winter)!,
      source.useLibrary(second).reconcile([winter.pin(PinMode.model, b)], b),
    ]) {
      expect(draft.fields, picked.fields);
      expect(draft.words.take(3).map(draft.group), [
        second.other,
        second.other,
        0,
      ]);
      expect(draft.sources(draft.words[4]), isEmpty);
      expect(
        draft.selection(draft.words.reversed.where((w) => w.field.isOdd)),
        ['', '红围巾', '', '低画质'],
      );
    }
    expect(StudioLibrary.template.categories.length, 16);
  });

  test('逐词追溯区分角色、参数、方向和其他来源，关闭与恢复只影响该稿', () {
    final source = StudioDraft(['街灯, 1.2::红围巾::', '红围巾', '红围巾', '']);
    final first = source
        .applyPreset(winter)!
        .applyPreset(const StudioPreset('other', '穿搭', ['红围巾', '']))!;
    final edited = first.replaceField(
      0,
      first.fields[0].replaceFirst('黑色大衣', '白色羽绒服'),
    )!;
    final reopened = StudioDraft.decode(edited.encoded);
    expect(reopened.sources(reopened.words.first), isEmpty);
    expect(reopened.sources(reopened.words[1]), isEmpty);
    expect(reopened.sources(reopened.words[3]), hasLength(2));
    expect(reopened.sources(reopened.words[4]).single.original, '黑色大衣');
    expect(reopened.sources(reopened.words[4]).single.changed, isTrue);
    expect(reopened.sources(reopened.words.last), isEmpty);
    expect(reopened.effectiveFields.first, '街灯, 1.2::红围巾::, 飘雪, 红围巾, 白色羽绒服');
    final muted = StudioDraft.decode(
      reopened.participation('winter', false).encoded,
    );
    expect(muted.effectiveFields.first, '街灯, 1.2::红围巾::, 红围巾');
    final active = muted.participation('winter', true).applyPreset(winter)!;
    expect(active.fields, reopened.fields);
    final restored = active.restorePreset(winter)!;
    expect(restored.effectiveFields.first, isNot(contains('白色羽绒服')));
    expect(restored.effectiveFields.first, contains('黑色大衣'));
    expect(restored.links['winter']!.modified, isFalse);
    expect(restored.fields, first.fields);
    expect(restored.links.keys, first.links.keys);
    final withTail = first.applyPreset(
      const StudioPreset('quality', '基础画质', ['基础画质', '']),
    )!;
    final changed = withTail
        .replaceField(0, withTail.fields.first.replaceFirst('黑色大衣', '白色羽绒服'))!
        .replaceField(1, '独立负词')!
        .participation('winter', false);
    final reset = StudioDraft.decode(changed.encoded).restorePreset(winter)!;
    expect(reset.links.keys, withTail.links.keys);
    expect(reset.links['winter']!.enabled, isFalse);
    expect(reset.fields.first, withTail.fields.first);
    expect(reset.fields[1], '独立负词');
    final withLast = source
        .applyPreset(winter)!
        .applyPreset(const StudioPreset('q', '基础画质', ['基础画质', '']))!;
    final missing = withLast.replaceField(
      0,
      withLast.fields.first.replaceFirst('黑色大衣, ', ''),
    )!;
    final later = missing.replaceField(
      0,
      missing.fields.first.replaceFirst('基础画质', '高画质'),
    )!;
    final back = StudioDraft.decode(later.encoded).restorePreset(winter)!;
    expect(
      back.fields.first,
      withLast.fields.first.replaceFirst('基础画质', '高画质'),
    );
    expect(back.links['q']!.modified, isTrue);
    expect(
      reset.participation('winter', true).effectiveFields.first,
      withTail.effectiveFields.first,
    );
    expect(source.links, isEmpty);
    expect(source.fields.first, '街灯, 1.2::红围巾::');
  });

  test('同一底模分工作流独立常驻，重开后只取消 B，重新选择 A 仅展开一次', () {
    final pa = winter.pin(PinMode.model, a);
    expect(pa.mode(b), PinMode.none);
    final both = pa.pin(PinMode.model, b);
    final shelf = StudioShelf.decode(const StudioShelf().put(both).encode());
    final reopened = shelf.presets.values.single;
    expect(reopened.mode(a), PinMode.model);
    expect(reopened.mode(b), PinMode.model);
    final one = reopened.pin(PinMode.none, b);
    expect(one.mode(b), PinMode.none);
    expect(one.mode(a), PinMode.model);
    expect(one.mode(studioModel('m')), PinMode.none);
    final start = StudioDraft(['街灯', '']);
    final bound = start.reconcile([one], a);
    expect(bound.reconcile([one], a).effectiveFields, bound.fields);
    expect(bound.reconcile([one], b).fields, start.fields);
    expect(CanvasPresets(shelf.put(one), [], b).expand('街灯', 0), '街灯');
    expect(
      CanvasPresets(shelf.put(one), [], a).expand('街灯, 飘雪', 0),
      bound.fields.first,
    );
    expect(
      bound.detach('winter', remove: true)!.reconcile([one], a).fields,
      start.fields,
    );
  });

  test('旧固定词的词库关联、前后缀、权重及禁用保留在生成和作品两端', () {
    final entries = [
      FixedTagEntry.create(
        name: '前',
        content: '清晰',
        weight: 1.2,
        sourceEntryId: 'library',
      ),
      FixedTagEntry.create(
        name: '后',
        content: '光线',
        position: FixedTagPosition.suffix,
      ),
      FixedTagEntry.create(
        name: '负',
        content: '模糊',
        promptType: FixedTagPromptType.negative,
      ),
      FixedTagEntry.create(name: '关', content: '暗', enabled: false),
    ];
    const shelf = StudioShelf();
    final presets = shelf.available(entries);
    expect(presets.first.fixed!.sourceEntryId, 'library');
    final canvas = CanvasPresets(shelf, entries, a);
    final doc = StudioDraft(['街灯', '']).reconcile(presets, a);
    expect(doc.fields, [canvas.expand('街灯', 0), canvas.expand('', 1)]);
    expect(doc.fields, ['${entries.first.weightedContent}, 街灯, 光线', '模糊']);
    expect(StudioDraft(doc.fields).reconcile(presets, a).fields, doc.fields);
  });

  test('版本提交只在本次受理时回调，确认期间变忙、冷却、鉴权失败均留在编辑页', () async {
    const meta = NaiImageMetadata(
      model: 'nai-diffusion-4-5-full',
      prompt: 'snow',
    );
    final image = GeneratedImage(
      id: 'source',
      width: 832,
      height: 1216,
      bytes: Uint8List(0),
      metadata: meta,
    );
    final draft = StudioDraft.record(image, meta);
    final generation = _VersionGeneration();
    final container = ProviderContainer(
      overrides: [
        imageGenerationNotifierProvider.overrideWith(() => generation),
      ],
    );
    addTearDown(container.dispose);
    final version = StudioWork(
      image,
      meta,
      draft,
      draft,
    ).version(draft, container.read(localGenerationProvider));
    int accepted = 0;
    Future<GenerationOutcome> submit({bool occupy = false}) => version.submit(
      container,
      confirmCost: (params) async {
        expect(params.prompt, 'snow');
        if (occupy) generation.occupy();
        return true;
      },
      onSubmitted: () => accepted++,
    );
    for (final rejection in [
      const GenerationCooldownActive(),
      const GenerationAuthRequired(),
    ]) {
      generation.result = rejection;
      expect(await submit(), same(rejection));
      expect(accepted, 0);
    }
    generation.result = const GenerationRunCompleted();
    expect(await submit(), isA<GenerationRunCompleted>());
    expect(accepted, 1);
    expect(await submit(occupy: true), isA<GenerationBusy>());
    expect(accepted, 1);
  });
  test('NovelAI 从作品重建单张文本请求，保留分角色正负词与坐标，不携带图片', () {
    const meta = NaiImageMetadata(
      model: 'nai-diffusion-4-5-full',
      prompt: 'snow, portrait',
      negativePrompt: 'blur',
      fixedPrefixTags: ['snow'],
      characterUseCoords: true,
      characterInfos: [
        CharacterPromptInfo(
          prompt: 'red coat',
          negativePrompt: 'ribbon',
          centerX: .2,
          centerY: .4,
        ),
        CharacterPromptInfo(
          prompt: 'black hair',
          negativePrompt: 'hat',
          centerX: .7,
          centerY: .4,
        ),
      ],
    );
    final image = GeneratedImage(
      id: 'a',
      width: 832,
      height: 1216,
      bytes: Uint8List(0),
      metadata: meta,
    );
    final source = StudioDraft.record(image, meta);
    final result = source
        .replaceField(2, 'wool coat')!
        .novelVersion(image, meta)!;
    expect(result.prompt, 'snow, portrait');
    expect(result.characters.first.prompt, 'wool coat');
    expect(result.characters.first.negativePrompt, 'ribbon');
    expect(result.characters.last.prompt, 'black hair');
    expect(result.characters.last.positionX, .7);
    expect(result.sourceImage, isNull);
    expect(result.vibeReferencesV4, isEmpty);
    expect(result.nSamples, 1);
    expect(source.fields[2], 'red coat');
  });
  test('识别键盘自动格式化的同词，只从负向原文删除该独立词，复杂语法保持人工处理', () {
    const negative = 'blur, denim_jacket, dark_denim_jacket';
    final audit = PromptAudit('denim jacket, portrait', negative);
    expect(audit.conflicts, {'denim jacket'});
    expect(
      PromptAudit.withoutTerm(negative, audit.conflicts.single),
      'blur, dark_denim_jacket',
    );
    expect(
      PromptAudit.withoutTerm('{blur}, denim_jacket', 'denim jacket'),
      isNull,
    );
  });

  test('分组权重、自然语言、同名角色与锁定按原文隔离', () {
    final record = StudioDraft([
      '1.2::black hair, white dress::, A girl on the beach.',
      'white_dress',
      'white dress',
      'blur',
      'snow',
      'white dress',
    ]);
    final word = record.words.firstWhere((w) => w.label == 'white dress');
    final doc = record.toggle(word);
    expect(doc.issues.single.right.field, 1);
    expect(doc.replaceField(0, 'black hair, white dress'), isNull);
    final next = doc.replaceField(2, 'blue shirt')!;
    expect(StudioDraft.decode(next.encoded).fields, [
      record.fields.first,
      'white_dress',
      'blue shirt',
      'blur',
      'snow',
      'white dress',
    ]);
    expect(next.locked(word), isTrue);
    expect(next.group(word), 1);
  });

  test('模拟聊天回复只采用同一作品、模型、范围的建议，保留锁定项', () {
    final review = StudioReview();
    final record = StudioDraft([
      'red jacket, scarf, snow',
      'gloves',
      'ribbon',
      '',
    ]);
    final draft = record.toggle(record.words.first);
    final request = review.request('id', 'pc', draft, 'outfit', group: 1);
    expect(request, contains('"locked":true'));
    expect(request, contains('"scope":1'));
    final key = RegExp(r'([a-f0-9-]+)\|class').firstMatch(request)!.group(1);
    final response = [
      '$key|edit|0.0|shirt\n$key|edit|0.12|tie\n$key|edit|0.19|night\n$key|class|0.19|2\n$key|pair|0.12|1.0|reason\n$key|pair|0.12|2.0|invalid',
    ];
    final result = review.read('id', 'pc', draft, response);
    expect(result.edits, {'0.12': 'tie'});
    expect(result.issues.single.reason, 'reason');
    expect(result.categories.values, [2]);
    expect(review.read('id', 'other', draft, response).edits, isEmpty);
    expect(review.read('other', 'pc', draft, response).edits, isEmpty);
    expect(review.read('id', 'pc', record, response).edits, isEmpty);
  });
}
