import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../../../infrastructure/storage/local_storage_service.dart';
import '../data/models/fixed_tag/fixed_tag_entry.dart';
import '../data/models/fixed_tag/fixed_tag_prompt_type.dart';
import '../utils/prompt_edit_document.dart';

String? studioModel(String? model, {String? workflow}) {
  if (model == null || model.isEmpty) return null;
  return jsonEncode([workflow == null ? 'novel' : 'computer', workflow, model]);
}

enum PinMode { none, model, global }

class StudioPreset {
  const StudioPreset(
    this.id,
    this.name,
    this.fields, {
    this.cover,
    this.categories = const {},
    this.favorite = false,
    this.global = false,
    this.models = const {},
    this.fixed,
  });
  final String id, name;
  final List<String> fields;
  final Uint8List? cover;
  final Set<String> categories, models;
  final bool favorite, global;
  final FixedTagEntry? fixed;

  StudioPreset copy({
    String? name,
    List<String>? fields,
    Uint8List? cover,
    Set<String>? categories,
    bool? favorite,
    bool? global,
    Set<String>? models,
  }) => StudioPreset(
    id,
    name ?? this.name,
    fields ?? this.fields,
    cover: cover ?? this.cover,
    categories: categories ?? this.categories,
    favorite: favorite ?? this.favorite,
    global: global ?? this.global,
    models: models ?? this.models,
    fixed: fixed,
  );

  factory StudioPreset.create(String name, List<String> fields) =>
      StudioPreset(const Uuid().v4(), name, fields);

  factory StudioPreset.legacy(FixedTagEntry entry) {
    final positive = entry.promptType == FixedTagPromptType.positive;
    return StudioPreset(
      'fixed:${entry.id}',
      entry.displayName,
      [
        positive ? entry.weightedContent : '',
        positive ? '' : entry.weightedContent,
      ],
      fixed: entry,
      global: true,
    );
  }

  // 采集字段仅供追溯，套用以当前目标和正负方向为准。
  List<String> get prompts => [
    for (final side in [0, 1])
      [
        for (final (i, raw) in fields.indexed)
          if (i % 2 == side && raw.trim().isNotEmpty) raw,
      ].join(', '),
  ];

  PinMode mode(String? model) => global
      ? PinMode.global
      : model != null && models.contains(model)
      ? PinMode.model
      : PinMode.none;
  StudioPreset pin(PinMode mode, String? model) {
    if (mode == PinMode.model && model == null) {
      throw ArgumentError.notNull('model');
    }
    final next = {...models};
    if (mode == PinMode.model) next.add(model!);
    if (mode == PinMode.none) next.remove(model);
    return copy(global: mode == PinMode.global, models: next);
  }

  factory StudioPreset.decode(Map data) => StudioPreset(
    data['id'] as String,
    data['name'] as String,
    List<String>.from(data['fields'] as List),
    cover: data['cover'] as Uint8List?,
    categories: Set<String>.from(data['categories'] as List),
    favorite: data['favorite'] as bool,
    global: data['global'] as bool,
    models: Set<String>.from(data['models'] as List),
  );
  Map<String, Object> encode() => {
    'id': id,
    'name': name,
    'fields': fields,
    if (cover != null) 'cover': cover!,
    'categories': categories.toList(),
    'favorite': favorite,
    'global': global,
    'models': models.toList(),
  };
}

class PresetCategory {
  const PresetCategory(this.id, this.name, this.icon);
  factory PresetCategory.create(String name, String icon) =>
      PresetCategory(const Uuid().v4(), name, icon);
  final String id, name, icon;
  Map<String, String> encode() => {'id': id, 'name': name, 'icon': icon};
  factory PresetCategory.decode(Map data) => PresetCategory(
    data['id'] as String,
    data['name'] as String,
    data['icon'] as String,
  );
}

class StudioShelf {
  const StudioShelf({
    this.presets = const {},
    this.categories = const [],
    this.recent = const [],
    this.icons = const [],
  });
  final Map<String, StudioPreset> presets;
  final List<PresetCategory> categories;
  final List<String> recent, icons;
  factory StudioShelf.decode(Map data) {
    final values = (data['presets'] as List).cast<Map>().map(
      StudioPreset.decode,
    );
    return StudioShelf(
      presets: {for (final p in values) p.id: p},
      categories: (data['categories'] as List)
          .cast<Map>()
          .map(PresetCategory.decode)
          .toList(),
      recent: List<String>.from(data['recent'] as List),
      icons: List<String>.from(data['icons'] as List),
    );
  }
  Map<String, Object> encode() => {
    'presets': presets.values.map((p) => p.encode()).toList(),
    'categories': categories.map((c) => c.encode()).toList(),
    'recent': recent,
    'icons': icons,
  };

  StudioShelf copy({
    Map<String, StudioPreset>? presets,
    List<PresetCategory>? categories,
    List<String>? recent,
    List<String>? icons,
  }) => StudioShelf(
    presets: presets ?? this.presets,
    categories: categories ?? this.categories,
    recent: recent ?? this.recent,
    icons: icons ?? this.icons,
  );
  StudioShelf putCategory(PresetCategory item) {
    final next = [...categories];
    final index = next.indexWhere((c) => c.id == item.id);
    if (index < 0) {
      next.add(item);
    } else {
      next[index] = item;
    }
    return copy(categories: next);
  }

  StudioShelf put(StudioPreset preset) =>
      copy(presets: {...presets, preset.id: preset});
  StudioShelf used(String id) => copy(recent: {id, ...recent}.toList());
  StudioShelf remove(String id) =>
      copy(presets: {...presets}..remove(id), recent: [...recent]..remove(id));
  StudioShelf withoutCategory(String id) => copy(
    categories: [...categories]..removeWhere((c) => c.id == id),
    presets: {
      for (final p in presets.values)
        p.id: p.copy(categories: {...p.categories}..remove(id)),
    },
  );

  /// 旧固定词的内容、启用、顺序及词库关联由原数据源持有。这里只叠加常驻范围和分类。
  List<StudioPreset> available(List<FixedTagEntry> entries) {
    final result = <StudioPreset>[];
    for (final entry in entries) {
      final item = StudioPreset.legacy(entry);
      final saved = presets[item.id];
      result.add(
        item.copy(
          global: saved?.global,
          models: saved?.models,
          categories: saved?.categories,
          cover: saved?.cover,
          favorite: saved?.favorite,
        ),
      );
    }
    return [
      ...result,
      ...presets.values.where((p) => !p.id.startsWith('fixed:')),
    ];
  }
}

/// 生成画布直接展开当前模型的常驻内容，不写回画布输入框。
class CanvasPresets {
  CanvasPresets(StudioShelf shelf, List<FixedTagEntry> entries, String? model)
    : active = shelf
          .available(entries)
          .where((p) => p.mode(model) != PinMode.none)
          .toList();
  final List<StudioPreset> active;
  late final entries = active
      .map((p) => p.fixed)
      .whereType<FixedTagEntry>()
      .toList();

  String expand(String text, int side) {
    final fixed = side == 0
        ? entries.applyToPrompt(text)
        : entries.applyToNegativePrompt(text);
    final seen = {for (final t in PromptEditDocument.parse(fixed)) t.raw};
    final additions = [
      for (final p in active)
        if (p.fixed == null)
          for (final term in PromptEditDocument.parse(
            PromptEditDocument.effectiveText(p.prompts[side]),
          ))
            if (term.complete && seen.add(term.raw)) term.raw,
    ];
    if (additions.isEmpty) return fixed;
    return [if (fixed.isNotEmpty) fixed, ...additions].join(', ');
  }
}

final studioShelfProvider = NotifierProvider<StudioShelfNotifier, StudioShelf>(
  StudioShelfNotifier.new,
);

class StudioShelfNotifier extends Notifier<StudioShelf> {
  static const _key = 'studio.presets';
  Future<void> _previous = Future.value();
  @override
  StudioShelf build() {
    final data = ref.watch(localStorageServiceProvider).getSetting<Map>(_key);
    return data == null ? const StudioShelf() : StudioShelf.decode(data);
  }

  Future<void> change(StudioShelf Function(StudioShelf) edit) {
    final storage = ref.read(localStorageServiceProvider);
    final write = _previous.then((_) async {
      if (!ref.mounted) return;
      final next = edit(state);
      await storage.setSetting(_key, next.encode());
      if (ref.mounted) state = next;
    });
    // 每次调用独立报告写入错误，后续队列从上次成功的状态继续。
    _previous = write.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return write;
  }
}
