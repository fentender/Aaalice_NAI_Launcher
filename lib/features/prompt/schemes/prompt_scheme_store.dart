import 'dart:convert';
import 'dart:io';

import 'package:collection/collection.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';
import 'package:synchronized/synchronized.dart';
import 'package:uuid/uuid.dart';

import '../../../infrastructure/storage/local_storage_service.dart';
import '../../../core/utils/app_logger.dart';
import '../domain/studio_draft.dart';
import '../../library/data/models/gallery/nai_image_metadata.dart';
import '../../generation/providers/generation/generation_models.dart';
import '../../generation/providers/generation/local_workflow_draft.dart';

typedef SchemeImageSource = ({
  String? filePath,
  Future<List<int>> Function() readBytes,
});

SchemeImageSource schemeResultImage(GeneratedImage image) =>
    (filePath: image.filePath, readBytes: () async => image.bytes);

class SchemeImage {
  const SchemeImage(this.id, this.path, {this.owned = false});

  factory SchemeImage.fromJson(Map<String, dynamic> json) => SchemeImage(
    json['id'] as String,
    json['path'] as String,
    owned: json['owned'] == true,
  );

  final String id;
  final String path;
  final bool owned;

  Map<String, Object> toJson() => {'id': id, 'path': path, 'owned': owned};
}

class PromptScheme {
  const PromptScheme({
    required this.id,
    required this.name,
    required this.draft,
    this.notes = '',
    this.categories = const {},
    this.images = const [],
    this.coverId,
    this.favorite = false,
    this.settings,
    this.workflow,
    this.characters = const [],
    this.useCoords = false,
  });

  factory PromptScheme.fromJson(Map<String, dynamic> json) => PromptScheme(
    id: json['id'] as String,
    name: json['name'] as String,
    draft: StudioDraft.decode(json['draft'] as String),
    notes: json['notes'] as String,
    categories: Set.unmodifiable((json['categories'] as List).cast<String>()),
    images: List.unmodifiable(
      (json['images'] as List).cast<Map<String, dynamic>>().map(
        SchemeImage.fromJson,
      ),
    ),
    coverId: json['cover'] as String?,
    favorite: json['favorite'] as bool,
    settings: switch (json['settings']) {
      final Map<String, dynamic> value => NaiImageMetadata.fromJson(value),
      _ => null,
    },
    workflow: switch (json['workflow']) {
      final Map<String, dynamic> value => (
        id: value['id'] as String,
        name: value['name'] as String,
        values: Map<String, Object?>.unmodifiable(value['values'] as Map),
        outputs: List<String>.unmodifiable(value['outputs'] as List),
        seed: value['seed'] as int?,
        modelId: value['model_id'] as String?,
        operation: value['operation'] as String?,
        revision: value['revision'] as String?,
      ),
      _ => null,
    },
    characters: List.unmodifiable(
      (json['characters'] as List).cast<Map<String, dynamic>>().map(
        CharacterPromptInfo.fromJson,
      ),
    ),
    useCoords: json['useCoords'] as bool,
  );

  final String id, name, notes;
  final StudioDraft draft;
  final Set<String> categories;
  final List<SchemeImage> images;
  final String? coverId;
  final bool favorite;
  final NaiImageMetadata? settings;
  final LocalWorkflowParameters? workflow;
  final List<CharacterPromptInfo> characters;
  final bool useCoords;

  SchemeImage? get cover =>
      images.firstWhereOrNull((image) => image.id == coverId) ??
      images.firstOrNull;
  bool get hasParameters => settings != null || workflow != null;
  int? get seed {
    final value = workflow?.seed ?? settings?.seed;
    return value != null && value >= 0 ? value : null;
  }

  bool hasSamePrompt(PromptScheme other) =>
      const ListEquality<String>().equals(draft.fields, other.draft.fields) &&
      const DeepCollectionEquality().equals(
        characters
            .map((info) => [info.position, info.centerX, info.centerY])
            .toList(),
        other.characters
            .map((info) => [info.position, info.centerX, info.centerY])
            .toList(),
      ) &&
      useCoords == other.useCoords;

  PromptScheme copyWith({
    String? id,
    String? name,
    StudioDraft? draft,
    String? notes,
    Set<String>? categories,
    List<SchemeImage>? images,
    String? coverId,
    bool? favorite,
  }) {
    final nextImages = images ?? this.images;
    final requestedCover = coverId ?? this.coverId;
    return PromptScheme(
      id: id ?? this.id,
      name: name ?? this.name,
      draft: draft ?? this.draft,
      notes: notes ?? this.notes,
      categories: categories ?? this.categories,
      images: nextImages,
      coverId: nextImages.any((image) => image.id == requestedCover)
          ? requestedCover
          : nextImages.firstOrNull?.id,
      favorite: favorite ?? this.favorite,
      settings: settings,
      workflow: workflow,
      characters: characters,
      useCoords: useCoords,
    );
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'draft': draft.encoded,
    'notes': notes,
    'categories': categories.toList(),
    'images': images.map((image) => image.toJson()).toList(),
    'cover': coverId,
    'favorite': favorite,
    'settings': settings?.toJson(),
    if (workflow case final value?)
      'workflow': {
        'id': value.id,
        'name': value.name,
        'values': value.values,
        'outputs': value.outputs,
        'seed': value.seed,
        if (value.modelId != null) 'model_id': value.modelId,
        if (value.operation != null) 'operation': value.operation,
        if (value.revision != null) 'revision': value.revision,
      },
    'characters': characters.map((info) => info.toJson()).toList(),
    'useCoords': useCoords,
  };
}

typedef PromptSchemeShelf = ({
  Map<String, String> categories,
  List<PromptScheme> schemes,
});

final promptSchemeShelfProvider =
    NotifierProvider<PromptSchemeStore, PromptSchemeShelf>(
      PromptSchemeStore.new,
    );

/// 方案有自己的库存和素材引用。近期生成历史与旧词库均可独立清理。
class PromptSchemeStore extends Notifier<PromptSchemeShelf> {
  static const _key = 'promptSchemeShelf';
  static final _imageId = RegExp(r'^[a-f0-9]{64}$');
  final _writes = Lock();

  @override
  PromptSchemeShelf build() {
    final value = ref
        .watch(localStorageServiceProvider)
        .getSetting<String>(_key);
    if (value == null) return (categories: const {}, schemes: const []);
    final data = jsonDecode(value) as Map<String, dynamic>;
    return (
      categories: Map.unmodifiable(
        (data['categories'] as Map).cast<String, String>(),
      ),
      schemes: List.unmodifiable(
        (data['schemes'] as List).cast<Map<String, dynamic>>().map(
          PromptScheme.fromJson,
        ),
      ),
    );
  }

  Future<void> _commit(
    PromptSchemeShelf next, {
    Iterable<SchemeImage> removed = const [],
  }) async {
    await ref
        .read(localStorageServiceProvider)
        .setSetting(
          _key,
          jsonEncode({
            'categories': next.categories,
            'schemes': next.schemes.map((scheme) => scheme.toJson()).toList(),
          }),
        );
    state = next;
    await _reclaimImages(removed);
  }

  Future<void> save(PromptScheme scheme) =>
      _writes.synchronized(() => _put(scheme));

  Future<void> update(String id, PromptScheme Function(PromptScheme) edit) =>
      _writes.synchronized(
        () => _put(edit(state.schemes.firstWhere((s) => s.id == id))),
      );

  Future<void> _put(
    PromptScheme scheme, {
    Iterable<SchemeImage> removed = const [],
  }) {
    final normalized = scheme.copyWith(
      categories: Set.unmodifiable(
        scheme.categories.where(state.categories.containsKey),
      ),
    );
    return _commit((
      categories: state.categories,
      schemes: List.unmodifiable(
        state.schemes.any((s) => s.id == scheme.id)
            ? [
                for (final s in state.schemes)
                  s.id == scheme.id ? normalized : s,
              ]
            : [normalized, ...state.schemes],
      ),
    ), removed: removed);
  }

  Future<void> removeImage(String id, String imageId) =>
      _writes.synchronized(() {
        final scheme = state.schemes.firstWhere((item) => item.id == id);
        return _put(
          scheme.copyWith(
            images: List.unmodifiable(
              scheme.images.where((image) => image.id != imageId),
            ),
          ),
          removed: scheme.images.where((image) => image.id == imageId),
        );
      });

  Future<void> delete(String id) => _writes.synchronized(() async {
    final deleted = state.schemes.firstWhere((scheme) => scheme.id == id);
    final remaining = state.schemes.where((scheme) => scheme.id != id).toList();
    await _commit((
      categories: state.categories,
      schemes: List.unmodifiable(remaining),
    ), removed: deleted.images);
  });

  /// 写锁内按提交后的库存查共享引用，只回收方案创建的独立副本。
  Future<void> _reclaimImages(Iterable<SchemeImage> removed) async {
    final owned = removed.where((image) => image.owned);
    if (owned.isEmpty) return;
    final used = {
      for (final scheme in state.schemes)
        for (final image in scheme.images) path.normalize(image.path),
    };
    final unreferenced = owned.where(
      (image) => !used.contains(path.normalize(image.path)),
    );
    if (unreferenced.isEmpty) return;
    final folder = await _imageFolder();
    if (await FileSystemEntity.type(folder.path, followLinks: false) !=
        FileSystemEntityType.directory) {
      return;
    }
    for (final image in unreferenced) {
      if (!_imageId.hasMatch(image.id)) continue;
      final ownedPath = path.join(folder.path, image.id);
      if (!path.equals(image.path, ownedPath)) continue;
      if (await FileSystemEntity.type(ownedPath, followLinks: false) !=
          FileSystemEntityType.file) {
        continue;
      }
      try {
        await File(ownedPath).delete();
      } on FileSystemException catch (error, stackTrace) {
        AppLogger.e(
          '方案示例图回收失败',
          error.runtimeType,
          stackTrace,
          'PromptSchemeStore',
        );
      }
    }
  }

  Future<void> setCategory(String id, String? name) => _writes.synchronized(() {
    final categories = {...state.categories};
    if (name == null) {
      categories.remove(id);
    } else {
      categories[id] = name;
    }
    return _commit((
      categories: Map.unmodifiable(categories),
      schemes: name != null
          ? state.schemes
          : List.unmodifiable(
              state.schemes.map(
                (s) => s.copyWith(
                  categories: Set.unmodifiable({...s.categories}..remove(id)),
                ),
              ),
            ),
    ));
  });

  Future<void> saveImages(
    PromptScheme scheme,
    List<SchemeImageSource> sources, {
    int? cover = 0,
    String? appendTo,
  }) => _writes.synchronized(() async {
    final target = appendTo == null
        ? scheme
        : state.schemes.firstWhere((s) => s.id == appendTo);
    if (appendTo != null && !target.hasSamePrompt(scheme)) {
      throw StateError(appendTo);
    }
    final images = <String, SchemeImage>{
      for (final image in target.images) image.id: image,
    };
    final added = <SchemeImage>[];
    for (final source in sources) {
      final image = await _persistImage(source, images);
      images.putIfAbsent(image.id, () => image);
      added.add(image);
    }
    await _put(
      target.copyWith(
        images: List.unmodifiable(images.values),
        coverId:
            target.cover?.id ??
            (cover == null ? null : added.elementAtOrNull(cover)?.id),
      ),
    );
  });

  Future<SchemeImage> _persistImage(
    SchemeImageSource source,
    Map<String, SchemeImage> targetImages,
  ) async {
    final existing = source.filePath;
    final saved = existing != null && await File(existing).exists();
    final bytes = saved
        ? await File(existing).readAsBytes()
        : await source.readBytes();
    final id = sha256.convert(bytes).toString();
    if (targetImages[id] case final duplicate?) return duplicate;
    if (saved) return SchemeImage(id, existing);
    final folder = await (await _imageFolder()).create(recursive: true);
    final image = File(path.join(folder.path, id));
    if (!await image.exists()) {
      final staging = File('${image.path}.${const Uuid().v4()}.tmp');
      await staging.writeAsBytes(bytes, flush: true);
      await staging.rename(image.path);
    }
    return SchemeImage(id, image.path, owned: true);
  }

  Future<Directory> _imageFolder() async => Directory(
    path.join((await getApplicationSupportDirectory()).path, 'scheme-images'),
  );
}
