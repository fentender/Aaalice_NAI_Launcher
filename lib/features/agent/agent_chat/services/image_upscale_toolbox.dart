import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../agent/agent_types.dart';
import 'agent_image_source_loader.dart';
import 'defined_agent_tool.dart';
import 'generation_image_read_contract.dart';
import 'generation_save_path_exporter.dart';
import 'generation_save_path_validator.dart';
import 'image_upscale_service.dart';

/// 将放大工具绑定到当前权限模式的文件作用域。
final class ImageUpscaleToolbox {
  ImageUpscaleToolbox(this._ref);

  final Ref _ref;
  ImageUpscaleService? _service;

  /// 文件作用域随权限模式变化，每次构建注册表时重新配置。
  void configure({
    required AgentImageSourceLoader sourceLoader,
    required GenerationSavePathValidator savePathValidator,
    required GenerationSavePathExporter exporter,
    required GenerationImageReadContract readContract,
  }) {
    _service = ImageUpscaleService(
      _ref,
      sourceLoader: sourceLoader,
      savePathValidator: savePathValidator,
      exporter: exporter,
      readContract: readContract,
    );
  }

  ImageUpscaleService get _configured {
    final service = _service;
    if (service == null) {
      throw StateError('ImageUpscaleToolbox used before configure().');
    }
    return service;
  }

  List<AgentTool> tools() => [
    DefinedAgentTool(
      name: 'upscale_image',
      label: 'Upscale Image',
      description:
          'Upscale one image and add the result to generation history, like '
          'the canvas. Provide exactly one resource_ref or image_path. '
          'Use list_local_generation_workflows to find the computer workflow '
          'ID, available scale and writable fields.',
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
            'enum': const ['computer', 'comfyui'],
          },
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
          'save_path': const {
            'type': 'string',
            'description':
                'Optional .png file target for the result, workspace-relative '
                'or a permitted absolute path. {id} is available; {seed} is '
                'not, because upscaled images carry no generation seed.',
          },
        },
        'additionalProperties': false,
      },
      executionModeOverride: ToolExecutionMode.sequential,
      executeWithControl: (_, args, signal, onUpdate) =>
          _configured.upscale(args, signal, onUpdate),
    ),
  ];
}
