import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../agent/agent_types.dart';
import 'agent_image_source_loader.dart';
import 'defined_agent_tool.dart';
import 'generation_image_read_contract.dart';
import 'generation_save_path_exporter.dart';
import 'generation_save_path_validator.dart';
import 'image_upscale_service.dart';

/// 跨注册表重建存活，审批阶段的报价在权限模式切换后仍归执行使用。
final class ImageUpscaleToolbox {
  ImageUpscaleToolbox(this._ref, {this.allowComputer = true});
  final bool allowComputer;

  final Ref _ref;
  ImageUpscaleService? _service;

  /// 工具串行执行，同一时刻最多一笔待执行的报价。
  ImageUpscaleQuote? _quote;

  /// 文件作用域随权限模式变化，每次构建注册表时重新配置。
  void configure({
    required AgentImageSourceLoader sourceLoader,
    required GenerationSavePathValidator savePathValidator,
    required GenerationSavePathExporter exporter,
    required GenerationImageReadContract readContract,
    required bool referencesGalleryOriginal,
  }) {
    _service = ImageUpscaleService(
      _ref,
      allowComputer: allowComputer,
      sourceLoader: sourceLoader,
      savePathValidator: savePathValidator,
      exporter: exporter,
      readContract: readContract,
      referencesGalleryOriginal: referencesGalleryOriginal,
    );
  }

  ImageUpscaleService get _configured {
    final service = _service;
    if (service == null) {
      throw StateError('ImageUpscaleToolbox used before configure().');
    }
    return service;
  }

  /// 审批前估价。参数或原图本身不成立时这次调用不会发出请求，记为 0；
  /// 原图超出计费分档返回 `AnlasCalculator.invalidCost`，由审批直接拦下。
  Future<int?> estimateAnlas(Map<String, dynamic> args) async {
    _quote = null;
    _quote = await _configured.quote(args);
    return _quote?.cost ?? 0;
  }

  Future<AgentToolResult> _upscale(
    String toolCallId,
    Map<String, dynamic> args,
    AbortSignal? signal,
    AgentToolUpdateCallback? onUpdate,
  ) {
    final quote = _quote;
    _quote = null;
    return _configured.upscale(toolCallId, args, quote, signal, onUpdate);
  }

  List<AgentTool> tools() => [
    DefinedAgentTool(
      name: 'upscale_image',
      label: 'Upscale Image',
      description:
          'Upscale one image and add the result to generation history, like '
          'the generation page Upscale panel. Provide exactly one of '
          'resource_ref (any generated, gallery, Vibe, precise-reference or '
          'inpaint-draft image) or image_path. backend novelai is the cloud '
          'upscaler: it may spend Anlas, billed by the source area (free on '
          'Opus up to 640x640), and rejects sources above 3145728 pixels. '
          'Paid calls require launcher approval. '
          '${allowComputer ? "For computer, list_local_generation_workflows first. backend computer uses workflow, scale and agent-writable inputs, waits and explicitly delivers one image. Omitted backend follows the canvas." : "Specify backend novelai."}',
      parameters: {
        'type': 'object',
        'properties': {
          'resource_ref': const {'type': 'object'},
          'image_path': const {
            'type': 'string',
            'description': 'Local image file path to upscale.',
          },
          'backend': {
            'type': 'string',
            'enum': allowComputer
                ? const ['novelai', 'computer', 'comfyui']
                : const ['novelai'],
          },
          if (allowComputer) ...{
            'workflow': const {
              'type': 'string',
              'description': 'Published upscale workflow ID.',
            },
            'scale': const {
              'type': 'number',
              'description':
                  'Computer multiplier, constrained by the published workflow.',
            },
            'inputs': const {
              'type': 'object',
              'description':
                  'Other agent-writable fields. Exclude image and scale.',
            },
          },
          'save_path': const {
            'type': 'string',
            'description':
                'Optional .png file target for the result, workspace-relative '
                'or a permitted absolute path. {id} is available; {seed} is '
                'not, because upscaled images carry no generation seed.',
          },
        },
        'required': allowComputer ? const <String>[] : const ['backend'],
        'additionalProperties': false,
      },
      executionModeOverride: ToolExecutionMode.sequential,
      executeWithControl: _upscale,
    ),
  ];
}
