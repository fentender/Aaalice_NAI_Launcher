import 'dart:typed_data';
import 'package:nai_launcher/shared/data/models/gallery/nai_image_metadata.dart';
import 'package:nai_launcher/shared/presentation/providers/generation/generation_models.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nai_launcher/shared/presentation/providers/generation/studio_draft.dart';

void main() {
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
