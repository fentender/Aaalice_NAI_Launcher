import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:uuid/uuid.dart';

import 'image_peer.dart';
import 'local_composition.dart';
import 'local_model_resource.dart';

/// 公开参数只带业务字段，节点绑定由发布工作流的电脑维护。
class LocalImageModel {
  const LocalImageModel._(
    this.id,
    this.name,
    this.description,
    this.inputs,
    this.outputs,
    this.canvas,
    this.fixedScale,
    this.creationModes,
    this.defaultCreationMode,
    this.composition,
  );

  factory LocalImageModel.fromJson(Object? json) {
    if (json case {
      'id': final String id,
      'name': final String name,
      'description': final String description,
      'inputs': final List inputs,
      'outputs': final List outputs,
    }) {
      final fields = _fields(inputs);
      final modes = {
        for (final entry
            in (json['creation_modes'] as Map? ?? const {}).entries)
          entry.key as String: CreationMode.fromJson(entry.value as Map),
      };
      String? defaultMode;
      if (modes.isNotEmpty) {
        final selector = fields
            .where((f) => f['id'] == 'creation_mode')
            .firstOrNull;
        if (selector == null || !modes.containsKey(selector['default'])) {
          throw const FormatException(
            '电脑未提供此模型操作的默认创作档位，请更新生图网关并刷新模型',
          );
        }
        defaultMode = selector['default'] as String;
      }
      return LocalImageModel._(
        id,
        name,
        description,
        fields,
        _fields(outputs),
        json['canvas'] == null
            ? null
            : LocalCanvasOperation.fromJson(json['canvas'] as Map),
        json['fixed_scale'] as num?,
        Map.unmodifiable(modes),
        defaultMode,
        json['composition'] == null
            ? null
            : LocalComposition.fromJson(json['composition'] as Map),
      );
    }
    throw const FormatException('Invalid /models entry');
  }

  final String id;
  final num? fixedScale;
  final Map<String, CreationMode> creationModes;
  final String? defaultCreationMode;
  final String name;
  final String description;
  final List<Map<String, dynamic>> inputs;
  final List<Map<String, dynamic>> outputs;
  final LocalCanvasOperation? canvas;
  final LocalComposition? composition;

  Map<String, dynamic>? get postUpscaleField {
    final op = operationVersion;
    if (op == null || op.operation == 'img2video') {
      return null;
    }
    // 自定义工作流可以使用同名字段。网关的生成后放大选项带有原尺寸默认项。
    return inputs
        .where(
          (field) =>
              field['id'] == 'post_upscale' &&
              field['type'] == 'choice' &&
              field['default'] == '不放大（原尺寸）',
        )
        .firstOrNull;
  }

  LocalOperationVersion? get operationVersion {
    final capability = composition;
    if (capability == null) return null;
    if (canvas case final operation?) {
      return (
        model: operation.model,
        operation: operation.operation,
        revision: capability.revision,
      );
    }
    if ((capability.modelId, capability.operation) case (
      final String modelId,
      final String operation,
    )) {
      return (
        model: modelId,
        operation: operation,
        revision: capability.revision,
      );
    }
    return null;
  }

  /// 当前能力对应的服务端唯一策略错误；非空时表示存在未消解的多实现歧义。
  String? get selectionError => composition?.selectionError;

  bool get agentRunnable => !inputs.any(
    (field) => field['required'] == true && field['agent'] != true,
  );

  Map<String, Map<String, dynamic>> get agentInputs => {
    for (final field in inputs)
      if (field['agent'] == true) field['id'] as String: field,
  };

  static List<Map<String, dynamic>> _fields(List fields) => List.unmodifiable(
    fields.map((field) {
      if (field case {'id': String(), 'name': String(), 'type': String()}) {
        return _freezeMap(field);
      }
      throw const FormatException('Invalid workflow field');
    }),
  );

  static Map<String, dynamic> _freezeMap(Map source) => Map.unmodifiable({
    for (final entry in source.entries)
      entry.key as String: _freezeValue(entry.value),
  });

  static Object? _freezeValue(Object? value) => switch (value) {
    final Map map => _freezeMap(map),
    final List list => List.unmodifiable(list.map(_freezeValue)),
    _ => value,
  };

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'description': description,
    'inputs': inputs,
    'outputs': outputs,
    if (fixedScale != null) 'fixed_scale': fixedScale,
    if (creationModes.isNotEmpty)
      'creation_modes': creationModes.map(
        (id, mode) => MapEntry(id, mode.toJson()),
      ),
    if (canvas != null) 'canvas': canvas!.toJson(),
    if (composition != null) 'composition': composition!.toJson(),
  };
}

/// 客户端只需要各档可选的画幅。采样参数由电脑在执行时展开。
class CreationMode {
  CreationMode.fromJson(Map json)
    : sizes = Map.unmodifiable({
        for (final entry in (json['sizes'] as Map).entries)
          entry.key as String: (entry.value[0] as int, entry.value[1] as int),
      });

  final Map<String, (int, int)> sizes;

  Map<String, Object> toJson() => {
    'sizes': sizes.map((ratio, size) => MapEntry(ratio, [size.$1, size.$2])),
  };
}

class LocalCanvasOperation {
  LocalCanvasOperation.fromJson(Map json)
    : model = json['model'] as String,
      name = json['name'] as String,
      operation = json['operation'] as String,
      bindings = Map<String, String>.unmodifiable(json['bindings'] as Map);

  final String model;
  final String name;
  final String operation;
  final Map<String, String> bindings;

  Map<String, dynamic> toJson() => {
    'model': model,
    'name': name,
    'operation': operation,
    'bindings': bindings,
  };
}

/// 仅写入客户端的父图记录，不作为工作流输入发送。
class LocalImageOrigin {
  const LocalImageOrigin(
    this.id,
    this.positive,
    this.negative,
    this.partial, {
    this.project,
    this.revision,
  });
  final String? project;
  final int? revision;
  final String id, positive, negative;
  final bool partial;
  factory LocalImageOrigin.fromJson(Map data) => LocalImageOrigin(
    data['id'] as String,
    data['positive'] as String,
    data['negative'] as String,
    data['partial'] as bool,
    project: data['project'] as String?,
    revision: data['revision'] as int?,
  );
  Map<String, dynamic> toJson() => {
    'id': id,
    'positive': positive,
    'negative': negative,
    'partial': partial,
    if (project != null) 'project': project,
    if (revision != null) 'revision': revision,
  };
}

/// 电脑返回的已执行参数。新回执仅保存业务身份与公开参数，旧历史保留只读兼容。
class LocalGenerationReceipt {
  LocalGenerationReceipt.fromJson(Map<String, dynamic> json)
    : source = json['upscaleSource'] as Map<String, dynamic>?,
      origin = json['studioOrigin'] == null
          ? null
          : LocalImageOrigin.fromJson(json['studioOrigin'] as Map),
      workflow = json['workflow'] as String?,
      workflowName =
          json['workflow_name'] as String? ?? json['workflow'] as String?,
      modelId =
          json['model_id'] as String? ??
          (json['canvas'] as Map?)?['model'] as String? ??
          (json['composition'] as Map?)?['model_id'] as String?,
      operation =
          json['operation'] as String? ??
          (json['canvas'] as Map?)?['operation'] as String? ??
          (json['composition'] as Map?)?['operation'] as String?,
      operationName = json['operation_name'] as String?,
      canvas = json['canvas'] == null
          ? null
          : LocalCanvasOperation.fromJson(json['canvas'] as Map),
      seed = json['seed'] as int?,
      imageProofs = List<String>.unmodifiable(
        json['image_proofs'] as List? ?? const [],
      ),
      composition = (json['composition'] as Map?)?.cast<String, Object?>(),
      upscale = (json['upscale'] as Map?)?.cast<String, Object?>(),
      inputs = Map<String, dynamic>.unmodifiable(json['inputs'] as Map),
      outputs = List<String>.unmodifiable((json['output_names'] as Map).keys);

  final String? workflow;
  final String? workflowName;
  final String? modelId;
  final String? operation;
  final String? operationName;
  final LocalImageOrigin? origin;
  final Map<String, dynamic>? source;
  final LocalCanvasOperation? canvas;
  final int? seed;
  final List<String> imageProofs;
  final Map<String, dynamic> inputs;
  final List<String> outputs;
  final Map<String, Object?>? composition, upscale;

  LocalOperationVersion? get operationVersion {
    final capability = composition;
    if (capability case {'revision': final String revision}) {
      if (canvas case final operation?) {
        return (
          model: operation.model,
          operation: operation.operation,
          revision: revision,
        );
      }
      if (capability case {
        'model_id': final String modelId,
        'operation': final String operation,
      }) {
        return (model: modelId, operation: operation, revision: revision);
      }
    }
    return null;
  }

  LocalConditions get conditions => LocalConditions.fromJson({
    ...?composition,
    if (upscale case {
      'model_id': final String id,
      'inputs': final Map inputs,
    }) ...{
      'upscaler': id,
      'upscale_inputs': inputs,
    } else if (upscale case {
      'canvas': {'model': final String id},
      'inputs': final Map inputs,
    }) ...{
      'upscaler': id,
      'upscale_inputs': inputs,
    },
  });

  Map<String, dynamic> toJson() => {
    if (workflow != null) 'workflow': workflow,
    if (workflowName != null) 'workflow_name': workflowName,
    if (modelId != null) 'model_id': modelId,
    if (operation != null) 'operation': operation,
    if (operationName != null) 'operation_name': operationName,
    if (source != null) 'upscaleSource': source,
    if (origin != null) 'studioOrigin': origin!.toJson(),
    if (canvas case final operation?) 'canvas': operation.toJson(),
    'seed': seed,
    if (imageProofs.isNotEmpty) 'image_proofs': imageProofs,
    'inputs': inputs,
    'output_names': {for (final output in outputs) output: output},
    if (composition != null) 'composition': composition,
    if (upscale != null) 'upscale': upscale,
  };
}

class CatalogResponse {
  const CatalogResponse({
    required this.notModified,
    this.models = const [],
    this.showcase = const {},
    this.registry = const [],
    this.version,
  });

  final bool notModified;
  final List<LocalImageModel> models;
  final Map<String, Map<String, dynamic>> showcase;
  final List<LocalModelResource> registry;
  final String? version;
}

/// 请求可能已被受理，只能按原编号查询或取消，不能视作提交失败而重发。
final class UnconfirmedImageSubmission implements Exception {
  const UnconfirmedImageSubmission(this.requestId);
  final String requestId;
}

/// 发送前发现 LoRA 样例同步请求超过传输上限。
final class LoraSampleUploadTooLarge extends FormatException {
  const LoraSampleUploadTooLarge() : super('LoRA 样例同步请求超过 48 MiB');
}

/// 电脑生图独立管理连接码和本地网络路由。
class LocalImageApi {
  LocalImageApi(String address, String code) {
    final paired = address.startsWith('theworld://');
    _dio = Dio(
      BaseOptions(
        baseUrl: paired ? '' : address,
        headers: {if (!paired) 'Authorization': 'Bearer $code'},
        followRedirects: false,
        connectTimeout: const Duration(seconds: 8),
        receiveTimeout: const Duration(seconds: 45),
        sendTimeout: const Duration(seconds: 45),
      ),
    );
    if (paired) {
      final pair = ImagePair.parse('$address/$code');
      if (pair == null) throw const FormatException('Invalid pairing');
      _dio.httpClientAdapter = ImagePeer(pair);
    } else if (_isLocalGateway(Uri.parse(address))) {
      _dio.httpClientAdapter = IOHttpClientAdapter(
        createHttpClient: () => HttpClient()..findProxy = (_) => 'DIRECT',
      );
    }
  }

  late final Dio _dio;
  Map<String, Map<String, dynamic>> showcase = const {};
  bool? get relayed {
    final adapter = _dio.httpClientAdapter;
    return adapter is ImagePeer ? adapter.relayed : null;
  }

  void close() => _dio.close(force: true);

  static bool _isLocalGateway(Uri uri) {
    final host = uri.host;
    if (host == 'localhost' ||
        host == 'localhost.' ||
        host.endsWith('.local') ||
        host.endsWith('.local.')) {
      return true;
    }
    final address = InternetAddress.tryParse(host);
    if (address == null) return false;
    if (address.isLoopback || address.isLinkLocal) return true;

    final bytes = address.rawAddress;
    if (address.type == InternetAddressType.IPv6) {
      // IPv6 唯一本地地址 fc00::/7。
      return bytes[0] & 0xfe == 0xfc;
    }
    return bytes[0] == 10 ||
        (bytes[0] == 172 && bytes[1] >= 16 && bytes[1] <= 31) ||
        (bytes[0] == 192 && bytes[1] == 168);
  }

  static String _stripEtag(String? raw) {
    if (raw == null) return '';
    final trimmed = raw.trim();
    final unwrapped = trimmed.startsWith('W/')
        ? trimmed.substring(2).trim()
        : trimmed;
    return unwrapped.replaceAll('"', '');
  }

  static String catalogContentVersion(
    List<dynamic> models,
    List<dynamic> showcase, [
    List<dynamic> registry = const [],
  ]) => sha256
      .convert(
        utf8.encode(
          jsonEncode({
            'models': models,
            'showcase': showcase,
            if (registry.isNotEmpty) 'registry': registry,
          }),
        ),
      )
      .toString();

  Future<CatalogResponse> fetchModels({String? ifNoneMatch}) async {
    final trimmedTag = ifNoneMatch?.trim();
    final response = await _dio.get<Object>(
      '/models',
      options: Options(
        headers: {
          if (trimmedTag != null && trimmedTag.isNotEmpty)
            'If-None-Match': '"${_stripEtag(trimmedTag)}"',
        },
        validateStatus: (status) => status == 200 || status == 304,
      ),
    );
    final headerVersion = _stripEtag(response.headers.value('etag'));
    if (response.statusCode == 304) {
      return CatalogResponse(
        notModified: true,
        version: headerVersion.isNotEmpty
            ? headerVersion
            : _stripEtag(trimmedTag),
      );
    }
    if (response.data case {'models': final List models}) {
      final map = response.data as Map;
      final cards = map['showcase'] as List? ?? const [];
      final registry = map['registry'] as List? ?? const [];
      final parsedShowcase = <String, Map<String, dynamic>>{
        for (final card in cards.cast<Map<String, dynamic>>())
          card['id'] as String: card,
      };
      showcase = parsedShowcase;
      final bodyVersion = map['version'] as String?;
      final version = (bodyVersion != null && bodyVersion.isNotEmpty)
          ? bodyVersion
          : (headerVersion.isNotEmpty
                ? headerVersion
                : catalogContentVersion(models, cards, registry));
      return CatalogResponse(
        notModified: false,
        models: models.map(LocalImageModel.fromJson).toList(),
        showcase: parsedShowcase,
        registry: LocalModelResource.readList(registry),
        version: version,
      );
    }
    throw const FormatException('Invalid /models response');
  }

  Future<List<LocalImageModel>> models() async => (await fetchModels()).models;

  Future<Map<String, dynamic>> updateDisplay(
    String model,
    String version,
    List<Map<String, Object>?> slots,
  ) async {
    final response = await _dio.post<Map<String, dynamic>>(
      '/showcase',
      data: {'model': model, 'version': version, 'slots': slots},
    );
    if (response.data case {
      'id': final String id,
      'version': String(),
      'featured': final List featured,
    } when id == model && featured.length >= 3) {
      final card = response.data!;
      if (showcase[id]?['version'] == version) {
        showcase = {...showcase, id: card};
      }
      return card;
    }
    throw const FormatException('Invalid /showcase response');
  }

  Future<LoraProfile> updateLoraProfile(
    LoraProfile profile, {
    required List<LoraSampleEdit> samples,
  }) async {
    final payload = jsonEncode(profile.toUpdateJson(samples));
    if (utf8.encode(payload).length > 48 * 1024 * 1024) {
      throw const LoraSampleUploadTooLarge();
    }
    final response = await _dio.post<Map<String, dynamic>>(
      '/lora-showcase',
      data: payload,
      options: Options(contentType: Headers.jsonContentType),
    );
    if (response.data case final Map<String, dynamic> data
        when data['resource_id'] == profile.resourceId &&
            data['resource_version'] == profile.resourceVersion) {
      return LoraProfile.fromJson(data);
    }
    throw const FormatException('Invalid /lora-showcase response');
  }

  static String newRequestId() => 'req-${const Uuid().v4()}';

  Future<String> submit({
    required String mode,
    required String requestId,
    bool strictMask = false,
    required Map<String, dynamic> inputs,
    List<String>? outputs,
    required LocalOperationVersion? version,
    LocalConditions conditions = const LocalConditions(),
  }) async {
    if (version == null) {
      throw const FormatException('缺少模型操作版本，请刷新模型能力');
    }
    final payload = jsonEncode({
      'model_id': version.model,
      'operation': version.operation,
      'revision': version.revision,
      'mode': mode,
      'request_id': requestId,
      if (strictMask) 'strict_mask': true,
      if (inputs.isNotEmpty || conditions.upscaler != null)
        'inputs': _encodeInput({
          ...inputs,
          if (conditions.upscaler case final id?) 'post_upscale': id,
        }),
      if (conditions.references.isNotEmpty)
        'references': conditions.references
            .map((r) => _encodeInput(r.toJson()))
            .toList(),
      if (conditions.loras.isNotEmpty)
        'loras': conditions.loras.map((l) => l.toRequestJson()).toList(),
      if (conditions.upscaleInputs.isNotEmpty)
        'upscale_inputs': _encodeInput(conditions.upscaleInputs),
      if (outputs != null) 'outputs': outputs,
    });
    if (utf8.encode(payload).length > 48 * 1024 * 1024) {
      throw const FormatException('请求超过电脑传输上限 48 MiB');
    }
    try {
      final response = await _dio.post<Object?>(
        '/generate',
        data: payload,
        options: Options(contentType: Headers.jsonContentType),
      );
      if (response.data case {
        'id': final String id,
      } when _validId.hasMatch(id)) {
        return id;
      }
    } on DioException catch (error, stack) {
      final status = error.response?.statusCode;
      final rejected =
          status != null && status >= 400 && status < 500 && status != 408;
      if (rejected ||
          error.type == DioExceptionType.connectionTimeout ||
          error.error is ComputerOffline) {
        rethrow;
      }
      Error.throwWithStackTrace(UnconfirmedImageSubmission(requestId), stack);
    }
    throw UnconfirmedImageSubmission(requestId);
  }

  static Object? _encodeInput(Object? value) => switch (value) {
    final Uint8List bytes => {'base64': base64Encode(bytes)},
    final List values => values.map(_encodeInput).toList(),
    final Map values => values.map(
      (key, item) => MapEntry(key, _encodeInput(item)),
    ),
    _ => value,
  };

  // 智能体可传入的任务和资源标识只能占用一个路径段。
  static final _validId = RegExp(r'^[a-zA-Z0-9_-]+$');

  static String _id(String value) {
    if (!_validId.hasMatch(value)) {
      throw const FormatException('Invalid task or resource ID');
    }
    return value;
  }

  Future<Map<String, dynamic>> status(String id) async {
    final response = await _dio.get<Map<String, dynamic>>('/tasks/${_id(id)}');
    return response.data!;
  }

  Future<Uint8List> resource(String id) async {
    final response = await _dio.get<List<int>>(
      '/images/${_id(id)}',
      options: Options(responseType: ResponseType.bytes),
    );
    return Uint8List.fromList(response.data!);
  }

  Future<void> cancel(String id) => _dio.delete<void>('/tasks/${_id(id)}');

  Future<void> confirmDelivery(List<String> resources) async {
    await _dio.post<void>('/delivered', data: resources);
  }
}
