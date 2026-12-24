import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../agent/agent/agent_types.dart';
import '../../../agent/agent_chat/services/agent_image_source_loader.dart';
import '../../../agent/agent_chat/services/defined_agent_tool.dart';
import '../../../agent/agent_chat/services/generation_image_read_contract.dart';
import '../../../agent/agent_chat/services/generation_save_path_exporter.dart';
import '../../../agent/agent_chat/services/generation_save_path_validator.dart';
import '../../providers/generation/local_generation_controller.dart';
import 'agent_delivery_retry.dart';
import 'image_upscale_service.dart';

/// 将放大工具绑定到当前权限模式的文件作用域。
final class ImageUpscaleToolbox {
  ImageUpscaleToolbox(this._ref, {required this.activeSessionId});

  final Ref _ref;
  final String Function() activeSessionId;
  final _deliveries = AgentDeliveryRetryStore<UpscaleDeliveryAttempt>();
  ImageUpscaleService? _service;

  void retainDeliveryTarget(String? target) => _deliveries.retainTarget(target);

  void forgetDeliveryTarget(String target) => _deliveries.forgetTarget(target);

  void forgetDeliverySession(String sessionId) =>
      _deliveries.forgetSession(sessionId);

  /// 文件作用域随权限模式变化，每次构建注册表时重新配置。
  void configure({
    required AgentImageSourceLoader sourceLoader,
    required GenerationSavePathValidator savePathValidator,
    required GenerationSavePathExporter exporter,
    required GenerationImageReadContract readContract,
    required void Function(String) onPairingRejected,
  }) {
    _service = ImageUpscaleService(
      _ref,
      sourceLoader: sourceLoader,
      savePathValidator: savePathValidator,
      exporter: exporter,
      readContract: readContract,
      deliveries: _deliveries,
      activeSessionId: activeSessionId,
      onPairingRejected: onPairingRejected,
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
          'ID, available scale and writable fields. If delivery or export fails, '
          'pass retry_delivery_id without a source to finish the original result. '
          'Supply save_path only to change the requested export target.',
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
          'retry_delivery_id': const {'type': 'string'},
        },
        'additionalProperties': false,
      },
      executionModeOverride: ToolExecutionMode.sequential,
      prepare: (args) {
        final retryId = args['retry_delivery_id'];
        if (retryId is! String || args.containsKey('save_path')) return args;
        final pending = _deliveries.find(
          activeSessionId(),
          _ref.read(localGenerationProvider).pairingTarget,
          retryId,
        );
        return {
          ...args,
          if (pending?.savePath case final path?) 'save_path': path,
        };
      },
      executeWithControl: (callId, args, signal, onUpdate) =>
          _configured.upscale(args, signal, onUpdate, callId: callId),
    ),
  ];
}
