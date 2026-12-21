import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart';
import 'package:path/path.dart' as p;
import 'package:uuid/uuid.dart';

import '../../../core/services/file_export_service.dart';
import '../../../core/storage/secure_storage_service.dart';
import '../../../core/utils/decoded_image_size.dart';
import '../../../core/utils/prompt_edit_document.dart';
import 'studio_draft.dart';
import '../../../core/utils/prompt_effective_params.dart';
import '../../../data/datasources/remote/image_peer.dart';
import '../../../data/datasources/remote/local_image_api.dart';
import '../../../data/models/image/image_params.dart';
import '../image_generation_provider.dart';
import '../image_save_settings_provider.dart';
import '../alias_resolver_service.dart';
import '../character_prompt_provider.dart';
import '../fixed_tags_provider.dart';
import '../queue_execution_provider.dart';
import 'image_workflow_models.dart';
import 'local_workflow_draft.dart';

// 面板关闭后仍由同一控制器收取图片，避免重新打开时再次提交。
final localGenerationProvider =
    ChangeNotifierProvider<LocalGenerationController>(
      LocalGenerationController.new,
    );

enum LocalPhase {
  idle,
  connecting,
  submitting,
  pending,
  running,
  saving,
  done,
  offline,
  failed,
}

typedef LocalVideoOutput = ({String resource, String filename});

class LocalGenerationController extends ChangeNotifier {
  LocalGenerationController(this._ref);

  static const _connectionKey = 'theworld.connection';
  static const _jobKey = 'theworld.pendingJob';
  static const _selectionKey = 'theworld.canvasSelection';
  final Ref _ref;
  LocalImageApi? _api;
  final _agentReceipts = <String, LocalGenerationReceipt>{};
  String? _job;
  String? _queueTask;
  Uint8List? _comparisonSource;
  LocalImageOrigin? _origin;
  LocalPhase _phase = LocalPhase.idle;
  String? _error;
  List<LocalImageModel> _models = const [];
  Map<String, List<Object>> _results = const {};
  String _address = '';
  String _code = '';
  String? _target;
  String? _selection;
  bool _restored = false;
  Future<void>? _restoring;
  final _drafts = <LocalImageModel, LocalWorkflowDraft>{};
  final _variantByOperation = <String, String>{};
  final _samples = <String, Future<Uint8List>>{};
  final _pins = <String, Set<String>>{};
  final _characterModels = <String>{};

  Map<String, dynamic>? showcase(String id) => _api?.showcase[id];

  Future<Uint8List> sample(String resource) {
    if (!_samples.containsKey(resource) && _samples.length >= 36) {
      _samples.remove(_samples.keys.first);
    }
    return _samples.putIfAbsent(resource, () => _api!.resource(resource));
  }

  SecureStorageService get _storage => _ref.read(secureStorageServiceProvider);
  String get address => _address;
  bool get paired => _address.startsWith('theworld://');
  bool? get relayed => _api?.relayed;
  String get code => _code;
  LocalPhase get phase => _phase;
  String? get error => _error;
  List<LocalImageModel> get models => _models;
  bool get connected => _api != null;
  bool get restoringConnection => _restoring != null;
  Map<String, List<Object>> get results => _results;
  bool get hasJob => _job != null || _queueTask != null;
  String? get queueTask => _queueTask;
  String get target => _target!;
  bool get canCancel =>
      _phase == LocalPhase.pending || _phase == LocalPhase.running;
  bool get usesComputer => _selection != null && _selection != '';

  /// 选择保存在本机，切换渠道不会改变原画布的提示词及 NovelAI 参数。
  String? get selection => _selection;

  // 电脑画布只接受整段正负词。角色合并需明确开启，切换配对后不沿用。
  bool get includeCharacters => _characterModels.contains(selection);
  Set<String> get pinnedTerms =>
      Set.unmodifiable(_pins[selection] ?? const <String>{});

  void useCharacters(bool value) {
    if (value) {
      _characterModels.add(selection!);
    } else {
      _characterModels.remove(selection);
    }
    notifyListeners();
  }

  void toggleTerm(String value) {
    final terms = _pins.putIfAbsent(selection!, () => <String>{});
    if (!terms.add(value)) terms.remove(value);
    notifyListeners();
  }

  Map<String, String> get canvasChoices => {
    for (final model in _models)
      if (model.canvas?.operation != 'upscale')
        model.canvas?.model ?? '#${model.id}': model.canvas?.name ?? model.name,
  };

  String canvasOperation(ImageWorkflowState workflow, ImageParams params) =>
      switch (workflow.mode) {
        ImageWorkflowMode.upscale => 'upscale',
        ImageWorkflowMode.inpaint => 'inpaint',
        ImageWorkflowMode.enhance => 'enhance',
        ImageWorkflowMode.base =>
          params.sourceImage == null ? 'txt2img' : 'img2img',
      };

  List<LocalImageModel> canvasWorkflows(String operation) => [
    for (final model in _models)
      if (operation == 'upscale'
          ? model.canvas?.operation == 'upscale'
          : model.canvas == null
          ? selection == '#${model.id}'
          : model.canvas!.model == selection &&
                model.canvas!.operation == operation)
        model,
  ];

  LocalWorkflowDraft? canvasDraft(String operation) {
    final workflows = canvasWorkflows(operation);
    final model =
        workflows
            .where((m) => m.id == _variantByOperation[operation])
            .firstOrNull ??
        workflows.firstOrNull;
    return model == null
        ? null
        : _drafts.putIfAbsent(model, () => LocalWorkflowDraft(model));
  }

  void selectWorkflow(String operation, String id) {
    _variantByOperation[operation] = id;
    notifyListeners();
  }

  Future<void> selectCanvas(String selection) async {
    _selection = selection;
    notifyListeners();
    await _storage.write(_selectionKey, selection);
  }

  bool hasReceiptWorkflow(LocalGenerationReceipt receipt) =>
      _models.any((model) => model.id == receipt.workflow);

  Future<void> restoreReceipt(LocalGenerationReceipt receipt) async {
    if (busy || hasJob) throw const FormatException('电脑任务仍在进行');
    if (_api == null) await restore();
    final model = _models.where((m) => m.id == receipt.workflow).firstOrNull;
    if (model == null) throw FormatException(receipt.workflow);
    final canvas = model.canvas;
    final draft = LocalWorkflowDraft(model)..restore(receipt);
    _drafts[model] = draft;
    if (canvas != null) {
      _variantByOperation[canvas.operation] = model.id;
      final editor = _ref.read(generationParamsNotifierProvider.notifier);
      if (receipt.inputs[canvas.bindings['prompt']] case final String prompt) {
        editor.updatePrompt(prompt);
      }
      if (receipt.inputs[canvas.bindings['negative_prompt']]
          case final String prompt) {
        editor.updateNegativePrompt(prompt);
      }
    }
    if (canvas?.operation == 'upscale' && usesComputer) {
      notifyListeners();
    } else {
      await selectCanvas(
        canvas?.operation == 'upscale'
            ? canvasChoices.keys.firstOrNull ?? '#${model.id}'
            : canvas?.model ?? '#${model.id}',
      );
    }
  }

  bool get busy => switch (_phase) {
    LocalPhase.idle ||
    LocalPhase.done ||
    LocalPhase.offline ||
    LocalPhase.failed => false,
    _ => true,
  };

  @override
  void dispose() {
    _api?.close();
    super.dispose();
  }

  Future<void> restore() => _restoring ??= _restore().whenComplete(() {
    _restoring = null;
  });

  Future<void> _restore() async {
    if (busy || _api != null) return;
    await _run(LocalPhase.idle, () async {
      if (!_restored) {
        _selection = await _storage.read(_selectionKey);
        _restored = true;
      }
      final saved = await _storage.read(_connectionKey);
      if (saved == null) return;
      _setPhase(LocalPhase.connecting);
      final pending = await _storage.read(_jobKey);
      if (pending != null && pending.startsWith('{')) {
        final record = jsonDecode(pending) as Map<String, dynamic>;
        _job = record['job'] as String?;
        _queueTask = record['queue'] as String?;
        if (record['origin'] case final Map data) {
          _origin = LocalImageOrigin.fromJson(data);
        }
      } else {
        _job = pending;
      }
      await _connectSaved(saved);
      _setPhase(LocalPhase.idle);
    });
  }

  Future<void> _connectSaved(String saved) async {
    final connection = jsonDecode(saved) as Map<String, dynamic>;
    // 已验证的配对即使暂时离线，也要能直接重连或恢复待收取任务。
    _address = connection['address'] as String;
    _code = connection['code'] as String;
    _target = connection['target'] as String?;
    await _connect(_address, _code);
    if (_target == null) {
      _target = const Uuid().v4();
      await _saveConnection();
    }
  }

  Future<void> connect(String address, String code) async {
    if (_restoring case final restoring?) await restoring;
    if (busy || hasJob) return;
    await _run(LocalPhase.connecting, () async {
      final sameComputer = _address == address && _code == code;
      await _connect(address, code);
      if (!sameComputer) {
        _pins.clear();
        _characterModels.clear();
      }
      if (!sameComputer || _target == null) _target = const Uuid().v4();
      await _saveConnection();
      _setPhase(LocalPhase.idle);
    });
  }

  Future<void> _saveConnection() => _storage.write(
    _connectionKey,
    jsonEncode({'address': _address, 'code': _code, 'target': _target}),
  );

  Future<void> _savePending() => _storage.write(
    _jobKey,
    jsonEncode({
      'job': _job,
      'queue': _queueTask,
      if (_origin != null) 'origin': _origin!.toJson(),
    }),
  );

  Future<void> _connect(String address, String code) async {
    final api = LocalImageApi(address, code);
    try {
      final models = await _manualModels(api);
      _api?.close();
      _agentReceipts.clear();
      _api = api;
      _samples.clear();
      _address = address;
      _code = code;
      _models = models;
      _drafts.clear();
      _selection ??= canvasChoices.keys.firstOrNull;
      _results = const {};
    } finally {
      if (_api != api) api.close();
    }
  }

  Future<List<LocalImageModel>> _manualModels(LocalImageApi api) async =>
      List.unmodifiable(
        (await api.models()).where(
          (model) => !model.inputs.any(
            (field) =>
                field['required'] == true && field['display'] == 'hidden',
          ),
        ),
      );

  Future<void> refresh() async {
    if (busy || hasJob) return;
    await _run(LocalPhase.connecting, () async {
      _models = await _manualModels(_api!);
      _samples.clear();
      _drafts.clear();
      _selection ??= canvasChoices.keys.firstOrNull;
      _setPhase(LocalPhase.idle);
    });
  }

  ({String positive, String negative}) canvasPrompts(ImageParams params) {
    final effective = effectivePromptParams(params);
    final aliases = _ref.read(aliasResolverServiceProvider.notifier);
    final fixedTags = _ref.read(fixedTagsNotifierProvider);
    final characters = includeCharacters
        ? _ref
              .read(characterPromptNotifierProvider)
              .characters
              .where((c) => c.enabled)
        : null;
    String expand(List<String> parts) => parts
        .where((part) => part.trim().isNotEmpty)
        .map(aliases.resolveAliases)
        .join(', ');
    final positive = expand([
      effective.prompt,
      ...pinnedTerms.where(
        (term) =>
            !effective.prompt.split(',').map((s) => s.trim()).contains(term),
      ),
      if (characters != null)
        for (final c in characters) c.prompt,
    ]);
    final negative = expand([
      effective.negativePrompt,
      if (characters != null)
        for (final c in characters) c.negativePrompt,
    ]);
    return (
      positive: fixedTags.applyToPrompt(positive),
      negative: fixedTags.applyToNegativePrompt(negative),
    );
  }

  LocalWorkflowRequest prepareCanvas(
    ImageWorkflowState workflow,
    ImageParams params,
  ) {
    final operation = canvasOperation(workflow, params);
    final draft = canvasDraft(operation);
    if (draft == null) throw FormatException(operation);
    if (workflow.focusedInpaintEnabled || workflow.isOutpaint) {
      throw const FormatException('电脑工作流仅支持整张原图与等尺寸蒙版');
    }
    final prompts = canvasPrompts(params);
    return draft.snapshot({
      'prompt': prompts.positive,
      'negative_prompt': prompts.negative,
      'image': params.sourceImage,
      'mask': params.maskImage,
    });
  }

  Map<String, dynamic> prepareQueuedCanvas(
    ImageWorkflowState workflow,
    ImageParams params,
  ) {
    if (!connected) throw const FormatException('电脑未连接');
    final request = prepareCanvas(workflow, params);
    final draft = canvasDraft(canvasOperation(workflow, params))!;
    return encodeComputerQueueSnapshot(
      request,
      target,
      ImageParams(
        prompt: params.prompt,
        negativePrompt: params.negativePrompt,
      ).toJson(),
      draft.model.canvas?.bindings,
    );
  }

  // 电脑任务独立于页面生命周期，以网关返回的终态结束。
  Future<void> generateCanvas(
    ImageWorkflowState workflow,
    ImageParams params,
  ) => _submit(() async {
    final draft = canvasDraft(canvasOperation(workflow, params))!;
    if (draft.model.canvas?.bindings.containsKey('prompt') == true &&
        _ref.read(randomPromptModeProvider)) {
      final prompt = await _ref
          .read(imageGenerationNotifierProvider.notifier)
          .generateAndApplyRandomPrompt();
      if (prompt.isNotEmpty) params = params.copyWith(prompt: prompt);
    }
    return prepareCanvas(workflow, params);
  });

  LocalImageModel? versionWorkflow(GeneratedImage image) {
    final receipt = image.computerReceipt;
    final canvas = receipt?.canvas;
    if (!connected || canvas == null) return null;
    final operation = canvas.operation == 'txt2img' ? 'txt2img' : 'img2img';
    final matches = _models.where(
      (m) =>
          m.canvas?.model == canvas.model && m.canvas?.operation == operation,
    );
    return matches.where((m) => m.id == receipt!.workflow).firstOrNull ??
        matches.firstOrNull;
  }

  // 作品记录已有展开后的词，不再套用下次生成的固定词、角色和随机规则。
  Future<void> generateVersion(
    GeneratedImage image,
    StudioDraft doc,
    LocalImageModel model,
  ) => _submit(
    () {
      final draft = LocalWorkflowDraft(model);
      final receipt = image.computerReceipt!;
      if (receipt.workflow == model.id) draft.restore(receipt);
      return draft.snapshot({
        'prompt': PromptEditDocument.effectiveText(doc.fields[0]),
        'negative_prompt': PromptEditDocument.effectiveText(doc.fields[1]),
        'image': image.bytes,
      });
    },
    origin: LocalImageOrigin(
      image.id,
      doc.fields[0],
      doc.fields[1],
      StudioDraft.partial(image),
    ),
  );

  Future<void> renderInpaint(
    LocalWorkflowDraft draft,
    GeneratedImage image,
    Uint8List mask,
    bool strict,
    StudioDraft record,
    String instruction,
  ) => _submit(
    () {
      final request = draft.snapshot({
        'image': image.bytes,
        'mask': mask,
        'prompt': instruction,
        'negative_prompt': PromptEditDocument.effectiveText(record.fields[1]),
      });
      return (
        workflow: request.workflow,
        inputs: request.inputs,
        outputs: request.outputs,
        strictMask: strict,
      );
    },
    origin: LocalImageOrigin(
      image.id,
      record.fields[0],
      record.fields[1],
      StudioDraft.partial(image),
    ),
  );

  Future<void> generateQueued(LocalWorkflowRequest request, String taskId) =>
      _submit(() => request, queueTask: taskId);

  Future<void> _submit(
    FutureOr<LocalWorkflowRequest> Function() prepare, {
    String? queueTask,
    LocalImageOrigin? origin,
  }) async {
    if (busy || hasJob) return;
    await _run(LocalPhase.submitting, () async {
      _results = const {};
      _queueTask = queueTask;
      _origin = origin;
      _comparisonSource = null;
      if (queueTask != null) await _savePending();
      final request = await prepare();
      final canvas = _models
          .where((m) => m.id == request.workflow)
          .firstOrNull
          ?.canvas;
      if (canvas?.operation == 'inpaint' || canvas?.operation == 'img2img') {
        _comparisonSource =
            request.inputs[canvas!.bindings['image']] as Uint8List?;
      }
      _job = await _api!.submit(
        model: request.workflow,
        strictMask: request.strictMask,
        mode: 'manual',
        inputs: request.inputs,
        outputs: request.outputs,
      );
      await _savePending();
      await _receive();
    });
    if (_queueTask != null && _job == null) {
      await _finish(LocalPhase.failed, _error);
    }
  }

  Future<void> resume() async {
    if (busy) return;
    if (_job == null) {
      await _finish(LocalPhase.failed, '未收到电脑任务编号，请先查看电脑队列');
      return;
    }
    await _run(LocalPhase.pending, () async {
      if (_api == null) {
        final saved = await _storage.read(_connectionKey);
        await _connectSaved(saved!);
      }
      await _receive();
    });
  }

  Future<void> _receive() async {
    final id = _job!;
    while (_ref.mounted) {
      final result = await _api!.status(id);
      final status = result['status'] as String;
      switch (status) {
        case 'pending':
        case 'in_progress':
          _setPhase(
            status == 'pending' ? LocalPhase.pending : LocalPhase.running,
          );
          await Future<void>.delayed(const Duration(seconds: 1));
        case 'completed':
          _setPhase(LocalPhase.saving);
          await _collectResults(
            result['outputs'] as Map<String, dynamic>,
            result['output_names'] as Map<String, dynamic>,
            result.containsKey('workflow')
                ? LocalGenerationReceipt.fromJson({
                    ...result,
                    if (_origin != null) 'studioOrigin': _origin!.toJson(),
                  })
                : null,
          );
          await _finish(LocalPhase.done);
          return;
        case 'cancelled':
          await _finish(LocalPhase.idle);
          return;
        case 'failed':
          await _finish(LocalPhase.failed, result['error'] as String);
          return;
        default:
          throw FormatException(status);
      }
    }
  }

  Future<void> cancel() async {
    try {
      // 取消和完成可能相遇，以轮询到的任务终态为准。
      await _api!.cancel(_job!);
    } on DioException catch (e) {
      _setPhase(_phase, e.message);
    }
  }

  Future<void> forget() => _finish(LocalPhase.idle);

  Future<void> _finish(LocalPhase phase, [String? error]) async {
    final queueTask = _queueTask;
    if (queueTask != null) {
      await _ref
          .read(queueExecutionNotifierProvider.notifier)
          .settleComputerTask(
            queueTask,
            completed: phase == LocalPhase.done,
            error: error,
          );
    }
    await _storage.delete(_jobKey);
    _job = null;
    _origin = null;
    _comparisonSource = null;
    _queueTask = null;
    _setPhase(phase, error);
  }

  // 智能体自行选择中间结果，显式交付时才写入历史。
  Future<LocalImageApi> _agentConnection() async {
    if (_api == null) await restore();
    final api = _api;
    if (api == null) {
      throw const FormatException(
        'Connect to the computer in Local Generation first.',
      );
    }
    return api;
  }

  Future<List<LocalImageModel>> agentModels() async =>
      (await _agentConnection()).models();

  Future<String> agentSubmit(
    String model,
    Map<String, dynamic> inputs, {
    List<String>? outputs,
  }) async {
    final api = await _agentConnection();
    if (busy || hasJob) {
      throw const FormatException('Finish the pending local generation first.');
    }
    return api.submit(
      model: model,
      mode: 'agent',
      inputs: inputs,
      outputs: outputs,
    );
  }

  Future<Map<String, dynamic>> agentStatus(String id) async {
    final api = await _agentConnection();
    final result = await api.status(id);
    // Agent 可以从多个任务中挑选结果，资源 ID 只在当前连接内有效。
    if (api == _api &&
        result['status'] == 'completed' &&
        result.containsKey('workflow')) {
      final receipt = LocalGenerationReceipt.fromJson(result);
      for (final group in (result['outputs'] as Map).values) {
        for (final item in group as List) {
          if (item case {
            'resource': final String key,
            'type': 'image' || 'mask',
          }) {
            _agentReceipts[key] = receipt;
          }
        }
      }
    }
    return result;
  }

  Future<void> agentCancel(String id) async =>
      (await _agentConnection()).cancel(id);

  Future<Uint8List> agentResource(String resource) async =>
      (await _agentConnection()).resource(resource);

  Future<List<GeneratedImage>> deliverAgentImages(
    List<String> resources,
  ) async => _registerImages(await _agentConnection(), resources);

  // 收取具名输出。纯图片单组交给画布，其余结果在面板内按输出 ID 分组。
  Future<void> _collectResults(
    Map<String, dynamic> outputs,
    Map<String, dynamic> names,
    LocalGenerationReceipt? receipt,
  ) async {
    // 输出名称取自本次任务，工作流重新发布或下架后仍能恢复同一组结果。
    final groups = outputs.map(
      (key, value) => MapEntry(
        '${names[key] as String} ($key)',
        (value as List).cast<Object>(),
      ),
    );
    final resources = <String>[];
    for (final item in groups.values.expand((items) => items)) {
      if (item case {'resource': final String id, 'type': 'image' || 'mask'}) {
        resources.add(id);
      }
    }
    final images = await _registerImages(
      _api!,
      resources,
      receipt: receipt,
      source: _comparisonSource,
    );
    if (groups.length == 1 && images.length == groups.values.single.length) {
      return;
    }
    var index = 0;
    _results = Map.unmodifiable(
      groups.map(
        (key, items) => MapEntry(
          key,
          List<Object>.unmodifiable([
            for (final item in items)
              switch (item) {
                {'type': 'image' || 'mask'} => images[index++],
                {
                  'type': 'video',
                  'resource': final String resource,
                  'filename': final String filename,
                } =>
                  (resource: resource, filename: filename),
                _ => item,
              },
          ]),
        ),
      ),
    );
  }

  Future<List<GeneratedImage>> _registerImages(
    LocalImageApi api,
    List<String> resources, {
    LocalGenerationReceipt? receipt,
    Uint8List? source,
  }) async {
    if (resources.isEmpty) return const [];
    // 全部下载成功后再登记，避免网络中断后恢复任务时重复写入前几张。
    final downloads = <(Uint8List, LocalGenerationReceipt?)>[];
    for (final id in resources) {
      downloads.add((await api.resource(id), receipt ?? _agentReceipts[id]));
    }
    return _registerResults(downloads, source: source);
  }

  Future<void> useDirectResults(List<Uint8List> images) async {
    await _registerResults([for (final bytes in images) (bytes, null)]);
  }

  Future<List<GeneratedImage>> _registerResults(
    List<(Uint8List, LocalGenerationReceipt?)> results, {
    Uint8List? source,
  }) async {
    final downloads = <(Uint8List, int, int, LocalGenerationReceipt?)>[];
    for (final (bytes, receipt) in results) {
      final size = DecodedImageSize.readDeclaredSize(bytes);
      if (size == null) {
        throw const FormatException('Invalid image resource');
      }
      downloads.add((bytes, size.$1, size.$2, receipt));
    }
    final generation = _ref.read(imageGenerationNotifierProvider.notifier);
    await generation.ensureGenerationHistoryRestored();
    final save = _ref.read(imageSaveSettingsNotifierProvider).autoSave;
    final images = <GeneratedImage>[];
    // addToDisplay 在队首插入，反序登记才能保持电脑返回的顺序。
    for (final (bytes, width, height, receipt) in downloads.reversed) {
      final image = await generation.registerExternalImageEntry(
        bytes,
        // 原图登记从编码头读取实际尺寸，不带入画布草稿的生成参数。
        params: ImageParams(width: width, height: height),
        computerReceipt: receipt,
        comparisonSourceImage: source,
        embedNaiMetadata: false,
        saveToLocal: save,
        replaceCurrentDisplay: images.isEmpty,
        addToDisplay: images.isNotEmpty,
      );
      if (image == null) {
        throw const FormatException('Image is no longer available');
      }
      images.add(image);
    }
    await generation.flushGenerationHistory();
    return images.reversed.toList();
  }

  Future<void> saveVideo(LocalVideoOutput video, String dialogTitle) =>
      _run(LocalPhase.saving, () async {
        final bytes = await _api!.resource(video.resource);
        final ext = p.extension(video.filename).substring(1);
        await FileExportService.saveBytes(
          bytes: bytes,
          fileName: video.filename,
          dialogTitle: dialogTitle,
          mimeType: 'video/$ext',
          allowedExtensions: [ext],
        );
        _setPhase(LocalPhase.idle);
      });

  Future<void> _run(LocalPhase phase, Future<void> Function() action) async {
    _setPhase(phase);
    try {
      await action();
    } on DioException catch (e) {
      if (e.error is ComputerOffline) {
        _setPhase(LocalPhase.offline);
        return;
      }
      final detail = e.response?.data;
      _setPhase(LocalPhase.failed, detail is String ? detail : e.message);
    } on PlatformException catch (e) {
      _setPhase(LocalPhase.failed, e.message);
    } on FileSystemException catch (e) {
      _setPhase(LocalPhase.failed, e.message);
    } on FormatException catch (e) {
      _setPhase(LocalPhase.failed, e.message);
    }
  }

  void _setPhase(LocalPhase phase, [String? error]) {
    _phase = phase;
    _error = error;
    notifyListeners();
  }
}
