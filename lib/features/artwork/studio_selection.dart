import 'dart:convert';

import '../../core/storage/secure_storage_service.dart';
import '../prompt/utils/alias_parser.dart';
import '../prompt/utils/prompt_edit_document.dart';
import '../prompt/utils/sd_to_nai_converter.dart';
import 'studio_draft.dart';

/// 保持一组内的语法原样。多个普通标签可拆开去重，带权重的组合不可拆开。
class StudioSelection {
  StudioSelection(this.source, this.field, this.group, this.protected);

  final StudioDraft source;
  final int field, group;
  final bool Function(StudioWord) protected;
  final picks = <String, String>{};
  bool replace = false;

  late final current = source.words.where((w) => w.field == field).toList();
  late final existing = current.map((w) => w.normalized).toSet();
  final removable = <StudioWord>[];

  static final _tagSeparators = RegExp(r'[，|\r\n]');

  /// 单标签入口接受带权单词，整段宏和多词权重组由原文编辑器处理。
  static bool isSingleTag(String raw) {
    final value = raw.trim();
    if (_tagSeparators.hasMatch(value) || AliasParser.parse(value).isNotEmpty) {
      return false;
    }
    final syntax = SdToNaiConverter.hasSDWeightSyntax(value)
        ? SdToNaiConverter.convert(value)
        : value;
    final span = PromptEditDocument.parse(syntax).singleOrNull;
    if (span == null || span.raw != syntax || !span.complete) return false;
    final leaf = span.leaves.singleOrNull;
    return leaf != null && !leaf.disabled && leaf.label.trim().isNotEmpty;
  }

  static List<String> individualTags(String source) => [
    for (final span in PromptEditDocument.parse(source))
      if (!span.raw.contains(',') &&
          !span.raw.contains('|') &&
          isSingleTag(span.raw))
        span.raw,
  ];

  void identifyEditable(Set<String> catalog) {
    removable.clear();
    for (final w in current) {
      if (source.group(w) == group &&
          !protected(w) &&
          !w.span.disabled &&
          w.wrapper.isEmpty &&
          w.span.raw == w.label &&
          catalog.contains(w.normalized)) {
        removable.add(w);
      }
    }
  }

  static Set<String> keys(String raw) => {
    for (final span in PromptEditDocument.parse(raw))
      for (final leaf in span.leaves) PromptAudit.normalize(leaf.label),
  };

  Set<String> get selected => picks.values.expand(keys).toSet();

  // 替换时允许重新选择原词，原词留在原位，避免改变其格式或顺序。
  Set<String> get retained => {
    for (final w in current)
      if (!replace || !removable.contains(w)) w.normalized,
  };
  List<StudioWord> get deletions {
    final keep = selected;
    return replace
        ? removable.where((w) => !keep.contains(w.normalized)).toList()
        : [];
  }

  String get insertion => picks.values
      .where((v) => !existing.contains(PromptAudit.normalize(v)))
      .join(', ');

  StudioPickError? toggle(String raw) {
    final spans = PromptEditDocument.parse(raw);
    if (spans.isEmpty ||
        spans.any((s) => !s.complete) ||
        keys(raw).contains('')) {
      return StudioPickError.invalid;
    }
    if (selected.containsAll(keys(raw))) {
      final remove = keys(raw);
      picks.removeWhere((_, v) => keys(v).intersection(remove).isNotEmpty);
      return null;
    }
    final seen = {...retained, ...selected};
    final additions = <String, String>{};
    for (final span in spans) {
      final labels = span.leaves
          .map((s) => PromptAudit.normalize(s.label))
          .toList();
      if (labels.any(existing.contains) &&
          !existing.contains(PromptAudit.normalize(span.raw)) &&
          !labels.any(retained.contains)) {
        return StudioPickError.overlap;
      }
      if (labels.any(seen.contains)) {
        if (labels.length > 1) return StudioPickError.overlap;
        continue;
      }
      if (labels.toSet().length != labels.length) {
        return StudioPickError.overlap;
      }
      seen.addAll(labels);
      additions[PromptAudit.normalize(span.raw)] = span.raw;
    }
    if (additions.isEmpty) return StudioPickError.overlap;
    picks.addAll(additions);
    return null;
  }
}

enum StudioPickError { invalid, overlap }

/// 受限标记按原词和组合内的词共同过滤，包括个人预设和最近记录。
class StudioResources {
  StudioResources(this.storage, int id, {StudioGroups? library})
    : group = library == null
          ? '$id'
          : jsonEncode([library.id, library.keys[id]]);
  final SecureStorageService storage;
  final String group;
  static const key = 'studio.localResources';
  Map<String, dynamic> data = {};
  Future<void> load() async {
    final raw = await storage.read(key);
    if (raw != null) data = jsonDecode(raw) as Map<String, dynamic>;
  }

  List<String> terms(String name) =>
      (data[name] as List? ?? const []).cast<String>();
  List<String> get recent => terms('recent.$group');
  List<String> get saved => terms(group);
  Set<String> get allSaved => {
    for (final key in data.keys)
      if (!key.startsWith('recent.') && !key.startsWith('restricted.'))
        ...terms(key),
  };
  List<String> get restricted => terms('restricted.$group');
  Set<String> get hidden => {
    for (final entry in data.entries)
      if (entry.key.startsWith('restricted.'))
        for (final value in terms(entry.key)) ...StudioSelection.keys(value),
  };

  Future<void> remember(Iterable<String> values) async {
    await load();
    data['recent.$group'] = {...values, ...recent}.take(40).toList();
    await storage.write(key, jsonEncode(data));
  }

  Future<void> rate(String raw, bool sensitive) async {
    await load();
    for (final k in [group, 'restricted.$group']) {
      data[k] = [
        if (k.startsWith('restricted.') == sensitive) raw,
        ...terms(k).where((v) => v != raw),
      ];
    }
    await storage.write(key, jsonEncode(data));
  }
}
