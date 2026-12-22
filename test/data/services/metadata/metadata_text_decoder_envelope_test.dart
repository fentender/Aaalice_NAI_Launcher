import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:nai_launcher/core/constants/api_constants.dart';
import 'package:nai_launcher/features/generation/data/datasources/remote/local_image_api.dart';
import 'package:nai_launcher/features/gallery/data/services/metadata/comfy_generation_metadata.dart';
import 'package:nai_launcher/features/gallery/data/services/metadata/local_generation_metadata.dart';
import 'package:nai_launcher/features/generation/providers/generation/generation_models.dart';
import 'package:nai_launcher/features/gallery/data/services/metadata/unified_metadata_parser.dart';

const _inner = {'prompt': '1girl, envelope', 'uc': '', 'seed': 9, 'steps': 28};
const _source = 'NovelAI Diffusion V4.5 4BDE2A90';

void main() {
  test('离线回执按画布绑定取词，旧历史和原图展示同一组实际参数', () {
    final receipt = LocalGenerationReceipt.fromJson({
      'workflow': 'edit',
      'workflow_name': '测试重绘',
      'canvas': {
        'model': 'example',
        'name': '局部',
        'operation': 'inpaint',
        'bindings': {'prompt': 'p', 'negative_prompt': 'n'},
      },
      'inputs': {
        'p': '正向',
        'n': '负向',
        'prompt': '其他字段',
        'seed': -1,
        'width': 512,
        'steps': 20,
        'cfg': 5.5,
        'sampler': 'euler',
        'scheduler': 'normal',
        'strength': 0.45,
      },
      'seed': 123,
      'output_names': {'output': '图像'},
    });
    final bytes = LocalGenerationMetadata.embed(
      img.encodePng(img.Image(width: 23, height: 31)),
      receipt,
    );
    final metadata = UnifiedMetadataParser.parseFromPng(bytes).metadata!;
    expect(
      (metadata.prompt, metadata.negativePrompt, metadata.seed),
      ('正向', '负向', 123),
    );
    expect(
      (metadata.source, metadata.model, metadata.width, metadata.height),
      ('测试重绘', 'example', 23, 31),
    );
    expect(
      (
        metadata.sampler,
        metadata.noiseSchedule,
        metadata.steps,
        metadata.scale,
        metadata.strength,
      ),
      ('euler', 'normal', 20, 5.5, 0.45),
    );
    expect(metadata.importableModel, isNull);
    expect(metadata.importableSampler, Samplers.kEuler);
    expect(metadata.importableNoiseSchedule, isNull);
    final enlarged = ComfyGenerationMetadata.carryUpscaleSource(
      bytes,
      img.encodePng(img.Image(width: 46, height: 62)),
    )!;
    expect(LocalGenerationMetadata.read(enlarged)?.workflow, 'edit');
    expect(UnifiedMetadataParser.parseFromPng(enlarged).metadata?.width, 46);
    final history = GeneratedImage(
      id: 'old',
      bytes: bytes,
      width: 23,
      height: 31,
      computerReceipt: LocalGenerationMetadata.read(bytes),
    );
    expect(history.metadata, metadata);
  });

  test('原生和直连按采样器连线取词，跳过旁支，不写完整工作流', () {
    final graph = {
      '1': {
        'class_type': 'CLIPTextEncode',
        'inputs': {'text': 'unrelated'},
      },
      '2': {
        'class_type': 'CLIPTextEncode',
        'inputs': {'text': 'negative'},
      },
      '3': {
        'class_type': 'CLIPTextEncode',
        'inputs': {'text': 'positive'},
      },
      '4': {
        'class_type': 'KSampler',
        'inputs': {
          'positive': ['3', 0],
          'negative': ['2', 0],
          'model': ['5', 0],
          'seed': 42,
          'sampler_name': 'euler',
          'scheduler': 'normal',
        },
      },
      '5': {
        'class_type': 'CheckpointLoaderSimple',
        'inputs': {'ckpt_name': 'private/model.safetensors'},
      },
    };
    final original = img.encodePng(img.Image(width: 16, height: 32));
    final direct = ComfyGenerationMetadata.embedDirect(
      original,
      graph,
      'template',
    );
    final text = UnifiedMetadataParser.extractPngTextData(direct);
    expect(text.values.single, isNot(contains('private')));
    expect(text.values.single, isNot(contains('unrelated')));
    for (final data in [
      text,
      {'prompt': jsonEncode(graph), 'TheWorld-Generation': '{'},
    ]) {
      final metadata = UnifiedMetadataParser.parseFromTextData(data).metadata!;
      expect(
        (
          metadata.prompt,
          metadata.negativePrompt,
          metadata.model,
          metadata.seed,
        ),
        ('positive', 'negative', 'model.safetensors', 42),
      );
      expect(metadata.steps, isNull);
    }
    graph['6'] = graph['4']!;
    expect(
      UnifiedMetadataParser.parseFromTextData({
        'prompt': jsonEncode(graph),
      }).metadata,
      isNull,
    );
    expect(UnifiedMetadataParser.parseFromPng(original).metadata, isNull);
  });

  test('只有前端工作流时按连线取标准节点，未连接的文本和禁用节点不作为提示词', () {
    final result = UnifiedMetadataParser.parseFromTextData({
      'workflow': jsonEncode({
        'nodes': [
          {
            'id': 1,
            'type': 'CLIPTextEncode',
            'widgets_values': ['旁支'],
          },
          {
            'id': 2,
            'type': 'CLIPTextEncode',
            'widgets_values': ['测试正词'],
          },
          {
            'id': 3,
            'type': 'KSampler',
            'inputs': [
              {'name': 'positive', 'link': 11},
            ],
            'widgets_values': [42, 'fixed', 20, 6, 'euler', 'normal', 1],
          },
          {'id': 4, 'type': 'KSampler', 'mode': 2},
        ],
        'links': [
          [11, 2, 0, 3, 1, 'CONDITIONING'],
        ],
      }),
    });
    final metadata = result.metadata!;
    expect(
      (metadata.prompt, metadata.negativePrompt, metadata.seed),
      ('测试正词', '', 42),
    );
  });

  test(
    'parameters JSON accepts a string negative_prompt only when uc is absent',
    () {
      for (final (fields, expected) in <(Map<String, Object?>, String)>[
        ({'negative_prompt': 'blur'}, 'blur'),
        ({'uc': 'bad hands', 'negative_prompt': 'blur'}, 'bad hands'),
        ({'uc': '', 'negative_prompt': 'blur'}, ''),
        ({'uc': null, 'negative_prompt': 'blur'}, ''),
        ({'uc': 7, 'negative_prompt': 'blur'}, ''),
        ({'negative_prompt': ['blur']}, ''),
      ]) {
        final result = UnifiedMetadataParser.parseFromTextData({
          'parameters': jsonEncode({
            'prompt': 'mountains',
            'seed': 42,
            ...fields,
          }),
        });
        expect(result.sourceFormat, 'NovelAI');
        expect(result.metadata?.seed, 42);
        expect(result.metadata?.negativePrompt, expected, reason: '$fields');
      }
    },
  );

  group('NovelAI envelope attribution', () {
    test('envelope Software and Source win over side-channel fields', () {
      for (final comment in <Object>[jsonEncode(_inner), _inner]) {
        final result = UnifiedMetadataParser.parseFromTextData({
          'Comment': jsonEncode({
            'Software': 'NovelAI',
            'Source': _source,
            'Comment': comment,
          }),
          'Software': 'Other',
          'Source': 'NovelAI',
        });

        expect(result.success, isTrue, reason: result.errorMessage);
        expect(result.metadata?.source, _source);
        expect(result.metadata?.software, 'NovelAI');
        expect(result.metadata?.model, ImageModels.animeDiffusionV45Full);
      }
    });

    test('a stealth-only envelope keeps its own attribution', () {
      final result = UnifiedMetadataParser.parseFromTextData({
        'Comment': jsonEncode({
          'Software': 'NovelAI',
          'Source': _source,
          'Comment': jsonEncode(_inner),
        }),
      });

      expect(result.metadata?.source, _source);
      expect(result.metadata?.software, 'NovelAI');
    });

    test('side-channel fields fill in what the envelope lacks', () {
      final result = UnifiedMetadataParser.parseFromTextData({
        'Comment': jsonEncode({'Source': '', 'Comment': jsonEncode(_inner)}),
        'Software': 'NovelAI',
        'Source': _source,
      });

      expect(result.metadata?.source, _source);
      expect(result.metadata?.software, 'NovelAI');
    });

    test('direct comments keep the side-channel attribution', () {
      final result = UnifiedMetadataParser.parseFromTextData({
        'Comment': jsonEncode(_inner),
        'Software': 'NovelAI',
        'Source': _source,
      });

      expect(result.metadata?.source, _source);
      expect(result.metadata?.software, 'NovelAI');
    });
  });
}
