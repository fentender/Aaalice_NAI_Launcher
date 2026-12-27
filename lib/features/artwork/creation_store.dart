import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:hive_ce/hive_ce.dart' show HiveError;
import 'package:uuid/uuid.dart';

import '../library/services/generation_history_storage_service.dart';
import '../library/storage/generation_history_box_storage.dart';
import '../generation/providers/generation/generation_models.dart';
import '../../infrastructure/gateway/local_composition.dart';
import '../../infrastructure/gateway/local_image_api.dart';
import '../generation/providers/generation/local_workflow_draft.dart';
import '../creation/domain/lora_selection.dart';
import 'creation_material.dart';
import '../library/utils/recorded_studio_draft.dart';

enum CreationEdit { prompt, mask, reference, version, restored, parameters }

/// 每个项目仅在首页出现一次。版本顺序按接收时间，父图可以是任意旧版本。
class Creation {
  Creation(this.current, {String? identity})
    : token = identity ?? const Uuid().v4(),
      parents = {current: null};

  Creation.read(Map data)
    : token = data['token'] as String,
      current = data['current'] as String,
      name = data['name'] as String,
      revision = data['revision'] as int,
      modified = DateTime.parse(data['modified'] as String),
      edit = CreationEdit.values.byName(data['edit'] as String),
      parents = Map<String, String?>.from(data['parents'] as Map);

  final String token;
  final Map<String, String?> parents;
  String get id => parents.keys.first;
  String current;
  String name = '';
  // 同一时钟刻度内也可能先提交再修改，回执归属不能依赖墙钟。
  int revision = 0;
  DateTime modified = DateTime.now();
  CreationEdit edit = CreationEdit.prompt;

  Map<String, Object> encode() => {
    'token': token,
    'parents': parents,
    'current': current,
    'name': name,
    'revision': revision,
    // 旧版本仍读取此字段；已有待编辑记录直接作为作品加载，沿用原 token。
    'pending': false,
    'modified': modified.toIso8601String(),
    'edit': edit.name,
  };
}

/// 仅保存显式使用的模型。电脑模型还记录工作流，云端记录具体型号。
typedef ModelBinding = ({String model, String? workflow});

/// 版本的原始参数和角色位置由图片回执持有，修改只覆盖本版本的输入。
class CreationProgress {
  const CreationProgress(
    this.prompt, {
    this.tab = 0,
    this.field = 0,
    this.references = const [],
    this.mask,
    this.strict = true,
    this.parameters = const {},
    this.binding,
    this.conditions,
    this.loraMemory,
    this.operationVersion,
  });
  CreationProgress.read(Map data)
    : prompt = data['prompt'] as String,
      tab = data['tab'] as int,
      field = data['field'] as int,
      references = List<Uint8List>.unmodifiable(
        data['references'] as List? ??
            [if (data['reference'] case final Uint8List image) image],
      ),
      mask = data['mask'] as Uint8List?,
      binding = data['model'] == null
          ? null
          : (
              model: data['model'] as String,
              workflow: data['workflow'] as String?,
            ),
      parameters = Map<String, Map>.from(
        data['parameters'] as Map? ?? const {},
      ),
      conditions = data['conditions'] == null
          ? null
          : LocalConditions.fromJson(data['conditions'] as Map),
      loraMemory = data['loraMemory'] == null
          ? null
          : LoraMemory.fromJson(data['loraMemory'] as Map),
      operationVersion = switch (data['operationVersion']) {
        {
          'model': final String model,
          'operation': final String operation,
          'revision': final String revision,
        } =>
          (model: model, operation: operation, revision: revision),
        _ => null,
      },
      strict = data['strict'] as bool;

  final String prompt;
  final int tab, field;
  final List<Uint8List> references;
  final Uint8List? mask;
  Uint8List? get reference => references.singleOrNull;
  final LocalConditions? conditions;
  final LoraMemory? loraMemory;
  final LocalOperationVersion? operationVersion;
  final bool strict;
  final Map<String, Map> parameters;
  final ModelBinding? binding;
  Map<String, Object?> encode() => {
    'prompt': prompt,
    'tab': tab,
    'field': field,
    'references': references,
    'mask': mask,
    'strict': strict,
    if (binding case final value?) ...{
      'model': value.model,
      if (value.workflow != null) 'workflow': value.workflow,
    },
    if (parameters.isNotEmpty) 'parameters': parameters,
    if (conditions != null) 'conditions': conditions!.toJson(),
    if (loraMemory != null) 'loraMemory': loraMemory!.toJson(),
    if (operationVersion case final version?)
      'operationVersion': {
        'model': version.model,
        'operation': version.operation,
        'revision': version.revision,
      },
  };
}

/// 与近期历史共用已打开的本机存储。独立的项目、图片和进度键只由创作操作清理。
class CreationStore extends ChangeNotifier {
  CreationStore(this._box, {required this.enabled});
  final GenerationHistoryBoxStorage _box;
  final bool enabled;
  static const _project = 'creation_project_';
  static const _image = 'creation_image_';
  static const _progress = 'creation_progress_';
  static const _legacy = 'studio_prompt_';
  static const _recent = 'creation_material_order';
  static const _recentMaterialLimit = 50;
  static const _photo = 'creation_material_photo_';
  static const _submission = 'creation_pending_materials';
  final _projects = <String, Creation>{};
  // 回执到达时编辑页可能已经关闭。写盘失败时保留图像，供首页重试。
  final _unsavedResults = <String, Map<String, Object?>>{};
  bool get hasUnsavedResults => _unsavedResults.isNotEmpty;
  Future<void> _pending = Future.value();
  bool _ready = false;

  List<Creation> get entries =>
      _projects.values.toList()
        ..sort((a, b) => b.modified.compareTo(a.modified));

  Creation? find(String version) =>
      _projects[version] ??
      _projects.values.where((p) => p.parents.containsKey(version)).firstOrNull;

  Future<T> _run<T>(Future<T> Function() action) {
    final next = _pending.then((_) async {
      if (!enabled || !_box.isOpen) throw const FileSystemException('创作存储未打开');
      if (!_ready) await _restore();
      return action();
    });
    // 调用者收到原始失败，后续写入和用户重试仍可继续。
    _pending = next.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return next;
  }

  Future<void> initialize() => _ready ? Future.value() : _run(() async {});

  Future<void> _restore() async {
    for (final key in _box.keysWithPrefix(_project)) {
      final entry = Creation.read(await _box.read(key) as Map);
      _projects[entry.id] = entry;
    }
    for (final key in _box.keysWithPrefix(_legacy)) {
      final id = key.substring(_legacy.length);
      if (find(id) == null) {
        final raw = await _box.read('generation_history_v1_record_$id');
        if (raw is! Map) continue;
        final source = GenerationHistoryStorageService.decodeRecord(id, raw);
        if (source == null) continue;
        final entry = Creation(id)..modified = source.createdAt;
        final prompt = await _box.read(key) as String;
        await _box.putAll({
          '$_image$id': raw,
          '$_progress$id': CreationProgress(prompt).encode(),
          '$_project$id': entry.encode(),
        });
        _projects[id] = entry;
      }
      await _box.deleteAll([key]);
    }
    _ready = true;
  }

  Future<GeneratedImage> image(String id) async {
    final data =
        _unsavedResults[find(id)?.id]?['$_image$id'] ??
        await _box.read('$_image$id');
    if (data is! Map) throw const FormatException('缺少创作图片');
    return GenerationHistoryStorageService.decodeRecord(id, data) ??
        (throw const FormatException('无法读取创作图片'));
  }

  // 图库关联不属于提示词编辑，不切换当前版本，也不推进草稿修订号。
  final _linkedPaths = <String, String>{};
  String? linkedPath(String id) => _linkedPaths[id];

  Future<void> linkGalleryFile(String id, String path) async {
    final project = find(id);
    if (project == null) return;
    await _run(() async {
      if (find(id)?.token != project.token) return;
      final key = '$_image$id';
      final pending = _unsavedResults[project.id];
      final record = pending?[key] ?? await _box.read(key);
      if (record is! Map || record['filePath'] == path) return;
      final updated = {...record, 'filePath': path};
      if (pending != null && pending.containsKey(key)) {
        pending[key] = updated;
      } else {
        await _box.putAll({key: updated});
      }
      _linkedPaths[id] = path;
    });
  }

  Future<CreationProgress?> progress(String id) => _run(() async {
    final raw = await _box.read('$_progress$id');
    return raw == null ? null : CreationProgress.read(raw as Map);
  });

  /// 保存任务发起时的本机素材，回执和 PNG 始终只保存公开参数。
  Future<void> saveSubmission(
    LocalImageOrigin origin,
    LocalWorkflowRequest request,
    LocalCanvasOperation canvas,
  ) => _run(
    () => _box.putAll({
      _submission: {
        'origin': origin.toJson(),
        'conditions': request.conditions.toJson(),
        'image': request.inputs[canvas.bindings['image']],
        'mask': request.inputs[canvas.bindings['mask']],
        'strict': request.strictMask,
      },
    }),
  );

  Future<void> clearSubmission() => _run(() => _box.deleteAll([_submission]));

  Future<List<Map>> _materialOrder() async =>
      List<Map>.from(await _box.read(_recent) as List? ?? const []);

  /// 与图库和生成历史分别管理。只有设备选取的图片需要保留独立原件。
  Future<void> rememberMaterials(List<CreationMaterial> images) =>
      _run(() async {
        final order = await _materialOrder();
        final writes = <String, Object>{};
        final time = DateTime.now().microsecondsSinceEpoch;
        for (final image in images.reversed) {
          final id = sha256.convert(image.bytes).toString();
          final previous = order.where((item) => item['id'] == id).firstOrNull;
          if (previous != null) order.remove(previous);
          final photo = image.device || previous?['photo'] == true;
          if (image.device && previous?['photo'] != true) {
            writes['$_photo$id'] = image.bytes;
          }
          order.insert(0, {
            'id': id,
            'time': time,
            if (photo) 'photo': true,
            if (!image.device && image.path != null) 'path': image.path,
            if (image.generated != null) 'generated': image.generated!.id,
          });
        }
        final retained = order.take(_recentMaterialLimit).toList();
        await _box.putAll({...writes, _recent: retained});
        final photos = {
          for (final item in retained)
            if (item['photo'] == true) '$_photo${item['id']}',
        };
        final expired = _box
            .keysWithPrefix(_photo)
            .where((key) => !photos.contains(key))
            .toList();
        if (expired.isNotEmpty) await _box.deleteAll(expired);
      });

  Future<List<MaterialCandidate>> recentMaterials(
    List<GeneratedImage> history,
  ) => _run(() async {
    final items = <MaterialCandidate>[];
    final generated = {
      for (final image in history)
        if (image.canUseAsGenerationInput) image.id: image,
    };
    for (final entry in await _materialOrder()) {
      final time = DateTime.fromMicrosecondsSinceEpoch(entry['time'] as int);
      final id = entry['generated'] as String?;
      var image = generated[id];
      if (image == null && id != null) {
        final raw = await _box.read('generation_history_v1_record_$id');
        if (raw is Map) image = GenerationHistoryStorageService.decodeRecord(id, raw);
      }
      if (image != null && image.canUseAsGenerationInput) {
        items.add(
          MaterialCandidate.memory(CreationMaterial.generated(image), time),
        );
      } else if (entry['photo'] == true) {
        final bytes = await _box.read('$_photo${entry['id']}') as Uint8List;
        items.add(
          MaterialCandidate.memory(CreationMaterial(bytes, device: true), time),
        );
      } else if (entry['path'] case final String path) {
        final stat = await FileStat.stat(path);
        if (stat.type == FileSystemEntityType.file) {
          items.add(MaterialCandidate.file(path, stat.size, time));
        }
      }
    }
    return items;
  });

  Future<void> addProjects(Iterable<GeneratedImage> images) => _run(() async {
    final added = <String, Creation>{};
    final writes = <String, Object>{};
    for (final image in images) {
      if (find(image.id) != null || added.containsKey(image.id)) continue;
      final entry = Creation(image.id);
      added[image.id] = entry;
      writes['$_image${image.id}'] =
          GenerationHistoryStorageService.encodeRecord(image);
      writes['$_project${image.id}'] = entry.encode();
    }
    if (added.isEmpty) return;
    await _box.putAll(writes);
    _projects.addAll(added);
    notifyListeners();
  });

  Future<void> _commit(
    Creation entry, [
    Map<String, Object?> changes = const {},
  ]) async {
    await _box.putAll({
      ...?_unsavedResults[entry.id],
      ...changes,
      '$_project${entry.id}': entry.encode(),
    });
    _unsavedResults.remove(entry.id);
    _projects[entry.id] = entry;
    notifyListeners();
  }

  Future<void> _receive(Creation entry, Map<String, Object?> images) async {
    try {
      await _commit(entry, images);
      return;
    } on FileSystemException {
      // 受理任务的回执无法通过再次生成来重试。
    } on HiveError {
      // 存储恢复后与已有结果一同重写。
    }
    (_unsavedResults[entry.id] ??= {}).addAll(images);
    _projects[entry.id] = entry;
    notifyListeners();
  }

  Future<void> retryResults() => _run(() async {
    for (final id in _unsavedResults.keys.toList()) {
      await _commit(_projects[id]!);
    }
  });

  Future<void> accept(GeneratedImage image, String token) => _run(() async {
    if (find(image.id) != null) return;
    final entry = Creation(image.id, identity: token)
      ..edit = CreationEdit.version;
    await _receive(entry, {
      '$_image${image.id}': GenerationHistoryStorageService.encodeRecord(image),
    });
  });

  Future<void> save(
    GeneratedImage image,
    CreationProgress progress,
    CreationEdit edit,
  ) => _run(() => _save(image, progress, edit));

  Future<bool> saveIfCurrent(
    GeneratedImage image,
    CreationProgress progress,
    CreationEdit edit, {
    required bool Function() current,
  }) => _run(() async {
    if (!current()) return false;
    await _save(image, progress, edit);
    return true;
  });

  Future<void> _save(
    GeneratedImage image,
    CreationProgress progress,
    CreationEdit edit,
  ) async {
    final previous = find(image.id);
    final entry = previous == null
        ? Creation(image.id)
        : Creation.read(previous.encode());
    entry
      ..current = image.id
      ..revision = (previous?.revision ?? 0) + 1
      ..edit = edit
      ..modified = DateTime.now();
    await _commit(entry, {
      if (previous == null)
        '$_image${image.id}': GenerationHistoryStorageService.encodeRecord(
          image,
        ),
      '$_progress${image.id}': progress.encode(),
    });
  }

  /// 恢复编辑面板属于已有草稿的进度，浏览不改变首页排序或版本选择。
  Future<void> rememberPosition(String id, CreationProgress progress) =>
      _run(() async {
        if (find(id) == null) return;
        await _box.putAll({'$_progress$id': progress.encode()});
      });

  Future<void> select(String id) => _run(() async {
    final previous = find(id)!;
    if (previous.current == id) return;
    await _commit(
      Creation.read(previous.encode())
        ..current = id
        ..revision = previous.revision + 1,
    );
  });

  Future<void> rename(String id, String name) => _run(() async {
    final entry = Creation.read(_projects[id]!.encode())
      ..name = name
      ..modified = DateTime.now();
    await _commit(entry);
  });

  /// 删除作品中的派生版本，子版本继承它的父图，图库文件保留原有归属。
  Future<Creation?> removeVersion(
    String version,
    String token,
  ) => _run(() async {
    final previous = find(version);
    if (previous == null || previous.token != token || previous.id == version) {
      return null;
    }
    final entry = Creation.read(previous.encode());
    final parent = entry.parents.remove(version)!;
    entry.parents.updateAll((_, value) => value == version ? parent : value);
    if (entry.current == version) entry.current = parent;
    entry
      ..revision = previous.revision + 1
      ..modified = DateTime.now()
      ..edit = CreationEdit.restored;
    await _commit(entry, {'$_image$version': null, '$_progress$version': null});
    _linkedPaths.remove(version);
    return entry;
  });

  Future<void> remove(String id) => _run(() async {
    final entry = _projects[id]!;
    await _box.deleteAll([
      '$_project$id',
      for (final version in entry.parents.keys) ...[
        '$_image$version',
        '$_progress$version',
      ],
    ]);
    _unsavedResults.remove(id);
    _projects.remove(id);
    _linkedPaths.removeWhere((key, _) => entry.parents.containsKey(key));
    notifyListeners();
  });

  /// 迟到的回执只追加到提交时的项目。期间有编辑或切换时保留用户选择。
  Future<void> append(
    String parent,
    String token,
    int revision,
    List<GeneratedImage> images,
  ) => _run(() async {
    final previous = find(parent);
    if (previous == null || previous.token != token) return;
    final entry = Creation.read(previous.encode());
    final changes = <String, Object>{};
    final submission = await _box.read(_submission);
    final materials = switch (submission) {
      {
        'origin': {
          'id': final String id,
          'project': final String project,
          'revision': final int version,
        },
      }
          when id == parent && project == token && version == revision =>
        submission as Map,
      _ => null,
    };
    for (final result in images) {
      if (find(result.id) != null) continue;
      entry.parents[result.id] = parent;
      changes['$_image${result.id}'] =
          GenerationHistoryStorageService.encodeRecord(result);
      if (result.computerReceipt case final receipt? when materials != null) {
        final conditions = receipt.conditions;
        final submitted = LocalConditions.fromJson(
          materials['conditions'] as Map,
        );
        final byId = {
          for (final reference in submitted.references)
            reference.id: reference.image,
        };
        changes['$_progress${result.id}'] = CreationProgress(
          recordedStudioDraft(result, null).encoded,
          binding: (
            model: receipt.modelId ?? receipt.canvas!.model,
            workflow: null,
          ),
          operationVersion: receipt.operationVersion,
          references: [
            if (materials['image'] case final Uint8List bytes) bytes,
          ],
          mask: materials['mask'] as Uint8List?,
          strict: materials['strict'] as bool,
          loraMemory: const LoraMemory(),
          conditions: LocalConditions(
            references: [
              for (final item in conditions.references)
                LocalReference(
                  item.id,
                  item.role,
                  item.strength,
                  byId[item.id],
                ),
            ],
            upscaler: conditions.upscaler,
            upscaleInputs: conditions.upscaleInputs,
          ),
        ).encode();
      }
    }
    if (changes.isEmpty) return;
    if (entry.current == parent && entry.revision == revision) {
      entry.current = entry.parents.keys.last;
      entry.revision++;
      entry.edit = CreationEdit.version;
    }
    entry.modified = DateTime.now();
    await _receive(entry, changes);
  });
}
