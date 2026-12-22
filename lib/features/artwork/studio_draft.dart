import 'dart:convert';
import 'package:collection/collection.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';
import '../prompt/utils/prompt_edit_document.dart';
import '../gallery/data/models/gallery/nai_image_metadata.dart';
import '../generation/data/models/image/image_params.dart';
import '../generation/providers/generation/generation_models.dart';
import 'studio_taxonomy.dart';

final studioReviewProvider = Provider((_) => StudioReview());

/// 分组编号只用于本次编辑。持久化的分类身份按库和分类键恢复。
abstract interface class StudioGroups {
  String get id;
  Map<int, String> get keys;
  int locate(String normalized);
}

/// 每对正负原文独立保存。第 0 对属于作品，后续各对属于相应角色。
class StudioDraft {
  StudioDraft(
    List<String> fields, {
    Set<String> locks = const {},
    Map<String, int> categories = const {},
    this.library,
    this.libraryId,
    this.groupKeys = const {},
    this.groupLocks = const {},
    this.links = const {},
    this.excluded = const {},
  }) : fields = List.unmodifiable(fields),
       locks = Set.unmodifiable(locks),
       categories = Map.unmodifiable(categories);

  factory StudioDraft.decode(String json) {
    final map = jsonDecode(json) as Map;
    return StudioDraft(
      List<String>.from(map['fields'] as List),
      locks: Set<String>.from(map['locks'] as List),
      categories: Map<String, int>.from(map['categories'] as Map),
      libraryId: map['library'] as String?,
      groupKeys: {
        for (final e in (map['groupKeys'] as Map? ?? {}).entries)
          int.parse(e.key as String): e.value as String,
      },
      groupLocks: Set<String>.from(map['groupLocks'] as List? ?? []),
      links: {
        for (final e in (map['links'] as Map? ?? {}).entries)
          e.key as String: StudioLink.decode(e.value as Map),
      },
      excluded: Set<String>.from(map['excluded'] as List? ?? []),
    );
  }

  static bool partial(GeneratedImage image) =>
      image.computerReceipt?.canvas?.operation == 'inpaint' &&
      (image.computerReceipt?.origin?.partial ?? true);

  factory StudioDraft.record(GeneratedImage? image, NaiImageMetadata? record) {
    final receipt = image?.computerReceipt;
    final bindings = receipt?.canvas?.bindings;
    final origin = receipt?.origin;
    final positive =
        receipt?.inputs[bindings?['prompt']] as String? ?? record?.prompt ?? '';
    final negative =
        receipt?.inputs[bindings?['negative_prompt']] as String? ??
        record?.negativePrompt ??
        '';
    if (origin != null && receipt?.canvas?.operation == 'inpaint') {
      return StudioDraft([
        {
          ...[origin.positive, positive].where((s) => s.isNotEmpty),
        }.join(', '),
        {
          ...[origin.negative, negative].where((s) => s.isNotEmpty),
        }.join(', '),
      ]);
    }
    final fields = [positive, negative];
    if (record != null && receipt == null) {
      for (
        var i = 0;
        i < record.characterInfos.length ||
            i < record.characterPrompts.length ||
            i < record.characterNegativePrompts.length;
        i++
      ) {
        final info = record.characterInfos.elementAtOrNull(i);
        fields.add(
          record.characterPrompts.elementAtOrNull(i) ?? info?.prompt ?? '',
        );
        fields.add(
          record.characterNegativePrompts.elementAtOrNull(i) ??
              info?.negativePrompt ??
              '',
        );
      }
    }
    return StudioDraft(fields);
  }

  final List<String> fields;
  final Set<String> locks;
  final Map<String, int> categories;
  final StudioGroups? library;
  final String? libraryId;
  final Map<int, String> groupKeys;
  final Set<String> groupLocks;
  final Map<String, StudioLink> links;
  final Set<String> excluded;
  late final encoded = jsonEncode({
    'fields': fields,
    'locks': locks.toList()..sort(),
    'categories': categories,
    if (libraryId != null) 'library': libraryId,
    if (groupKeys.isNotEmpty)
      'groupKeys': {
        for (final e in groupKeys.entries) e.key.toString(): e.value,
      },
    if (groupLocks.isNotEmpty) 'groupLocks': groupLocks.toList()..sort(),
    if (links.isNotEmpty)
      'links': {for (final e in links.entries) e.key: e.value.encode()},
    if (excluded.isNotEmpty) 'excluded': excluded.toList()..sort(),
  });
  late final words = [
    for (var field = 0; field < fields.length; field++)
      for (final span in PromptEditDocument.parse(fields[field]))
        ..._words(field, span, ''),
  ];

  Iterable<StudioWord> _words(
    int field,
    PromptEditSpan span,
    String wrapper,
  ) sync* {
    if (span.children.isEmpty) {
      yield StudioWord(field, span, wrapper);
    } else {
      for (final child in span.children) {
        yield* _words(field, child, '$wrapper${span.prefix}|${span.suffix}');
      }
    }
  }

  /// 记录已包含当时实际生效的预设词。重建一次纯文本请求，绝不附带画布上的图片或参考图。
  ImageParams? novelVersion(GeneratedImage image, NaiImageMetadata? metadata) {
    final model = metadata?.importableModel;
    if (image.computerReceipt != null || metadata == null || model == null) {
      return null;
    }
    final base = ImageParams(model: model);
    final characters = <CharacterPrompt>[];
    for (var i = 2; i < fields.length; i += 2) {
      final info = metadata.characterInfos.elementAtOrNull(i ~/ 2 - 1);
      characters.add(
        CharacterPrompt(
          prompt: fields[i],
          negativePrompt: fields[i + 1],
          positionX: info?.centerX,
          positionY: info?.centerY,
          position: info?.position,
        ),
      );
    }
    return base.copyWith(
      prompt: fields[0],
      negativePrompt: fields[1],
      characters: characters,
      useCoords: metadata.characterUseCoords ?? false,
      modelMode: metadata.modelMode ?? base.modelMode,
      width: metadata.width ?? image.width,
      height: metadata.height ?? image.height,
      steps: metadata.steps ?? base.steps,
      scale: metadata.scale ?? base.scale,
      sampler: metadata.importableSampler ?? base.sampler,
      noiseSchedule: metadata.importableNoiseSchedule ?? base.noiseSchedule,
      cfgRescale: metadata.cfgRescale ?? base.cfgRescale,
      qualityToggle: false,
      ucPreset: 3,
      omitQualityTagHint: true,
      omitUcPresetTagHint: true,
    );
  }

  StudioDraft copy({
    List<String>? fields,
    Set<String>? locks,
    Map<String, int>? categories,
    Set<String>? groupLocks,
    Map<String, StudioLink>? links,
    Set<String>? excluded,
  }) => StudioDraft(
    fields ?? this.fields,
    locks: locks ?? this.locks,
    categories: categories ?? this.categories,
    library: library,
    libraryId: libraryId,
    groupKeys: groupKeys,
    groupLocks: groupLocks ?? this.groupLocks,
    links: links ?? this.links,
    excluded: excluded ?? this.excluded,
  );

  /// 角色管理器按角色 ID 增删或重排，编辑器按正负词字段编号保存标记。
  /// 一起移动原文、锁和预设来源，避免删除角色后把标记留给下一位。
  StudioDraft remapFields(List<String> next, Map<int, int> moved) {
    String? remap(String? key, {int position = 0}) {
      if (key == null) return null;
      final parts = jsonDecode(key) as List;
      final field = moved[parts[position]];
      if (field == null) return null;
      parts[position] = field;
      return jsonEncode(parts);
    }

    StudioLink moveLink(StudioLink link) {
      final original = <String>[];
      final current = <String?>[];
      final following = <String, String>{};
      for (final (index, source) in link.original.indexed) {
        final key = remap(source);
        if (key == null) continue;
        original.add(key);
        current.add(remap(link.current[index]));
        final anchor = remap(link.following[source]);
        if (anchor != null) following[key] = anchor;
      }
      return StudioLink(
        original,
        current,
        link.owned.map(remap).whereType<String>().toSet(),
        following: following,
        automatic: link.automatic,
        enabled: link.enabled,
      );
    }

    return copy(
      fields: next,
      locks: locks.map(remap).whereType<String>().toSet(),
      categories: {
        for (final entry in categories.entries)
          if (remap(entry.key) case final key?) key: entry.value,
      },
      groupLocks: groupLocks
          .map((k) => remap(k, position: 1))
          .whereType<String>()
          .toSet(),
      links: {
        for (final entry in links.entries)
          if (moveLink(entry.value) case final link
              when link.original.isNotEmpty)
            entry.key: link,
      },
    );
  }

  StudioDraft useLibrary(StudioGroups next) {
    final ids = {for (final e in next.keys.entries) e.value: e.key};
    return StudioDraft(
      fields,
      locks: locks,
      library: next,
      libraryId: next.id,
      groupKeys: next.keys,
      groupLocks: groupLocks,
      links: links,
      excluded: excluded,
      categories: {
        if (libraryId == next.id)
          for (final e in categories.entries)
            if (ids[groupKeys[e.value]] case final id?) e.key: id,
      },
    );
  }

  int group(StudioWord word) =>
      categories[word.key] ??
      library?.locate(word.normalized) ??
      word.localGroup;

  String groupKey(int field, int group) =>
      jsonEncode([libraryId, field, groupKeys[group] ?? group]);
  bool groupLocked(int field, int group) =>
      groupLocks.contains(groupKey(field, group));
  bool locked(StudioWord word) =>
      locks.contains(word.key) || groupLocked(word.field, group(word));

  StudioDraft toggleGroup(int field, int group) {
    final key = groupKey(field, group);
    final next = {...groupLocks};
    if (!next.add(key)) next.remove(key);
    return copy(groupLocks: next);
  }

  StudioDraft toggle(StudioWord word) {
    final next = {...locks};
    if (!next.add(word.key)) next.remove(word.key);
    return copy(locks: next);
  }

  StudioDraft classify(Map<String, int> mapping) => copy(
    categories: {
      ...categories,
      for (final word in words)
        if (mapping[word.key] case final target?)
          if (!locked(word) && !groupLocked(word.field, target))
            word.key: target,
    },
  );

  StudioDraft? editField(
    int field,
    String value, {
    int? group,
    int Function(StudioWord)? matchGroup,
  }) {
    if (fields[field] == value) return this;
    if (group != null && groupLocked(field, group)) return null;
    var next = copy(fields: [...fields]..[field] = value);
    final previous = words.where((w) => w.field == field).toList();
    final current = next.words.where((w) => w.field == field).toList();
    final removed = [...previous], added = <StudioWord>[];
    for (final word in current) {
      final at = removed.indexWhere((w) => w.key == word.key);
      if (at < 0) {
        added.add(word);
      } else {
        removed.removeAt(at);
      }
    }
    if (removed.any(locked)) return null;
    // 随机抽取按词库顺序返回，可能与原文相反。仅在同一替换范围内按序继承来源。
    int? scope(StudioWord word) => matchGroup?.call(word);
    final additions = added.groupListsBy(scope);
    final replacements = <String, String>{};
    for (final entry in removed.groupListsBy(scope).entries) {
      final matches = additions[entry.key];
      if (matches == null || matches.length != entry.value.length) continue;
      for (final (i, word) in entry.value.indexed) {
        replacements[word.key] = matches[i].key;
      }
    }
    final retained = next.words.map((w) => w.key).toSet();
    next = next.copy(
      categories: {
        for (final e in categories.entries)
          if (retained.contains(e.key))
            e.key: e.value
          else if (replacements[e.key] case final key?)
            key: e.value,
        if (group != null)
          for (final w in added) w.key: group,
      },
      links: {
        for (final e in links.entries)
          e.key: e.value.changed(retained, replacements, previous),
      },
    );
    if (added.any((w) => next.groupLocked(field, next.group(w)))) return null;
    return next;
  }

  StudioDraft? replaceField(int index, String text) => editField(index, text);

  StudioDraft? moveToField(StudioWord word, int field) {
    if (field < 0 ||
        field >= fields.length ||
        locked(word) ||
        !word.span.complete) {
      return null;
    }
    if (word.field == field) return this;
    final fragment = project((w) => w == word)[word.field];
    final before = fields[field];
    final after = [if (before.isNotEmpty) before, fragment].join(', ');
    final changed = editField(field, after);
    if (changed == null) return null;
    final added = changed.words
        .where((w) => w.field == field && w.span.start >= before.length)
        .singleOrNull;
    if (added == null ||
        words.any((w) => w.key == added.key) ||
        groupLocked(field, group(word))) {
      return null;
    }
    final next = changed.replaceField(
      word.field,
      project((w) => w != word)[word.field],
    );
    if (next == null) return null;
    final keys = next.words.map((w) => w.key).toSet();
    return next.copy(
      categories: {...next.categories, added.key: group(word)},
      links: {
        for (final e in links.entries)
          e.key: e.value.changed(keys, {word.key: added.key}),
      },
    );
  }

  StudioDraft? shift(StudioWord word, int delta) {
    if (locked(word)) return null;
    final siblings = words
        .where((w) => w.field == word.field && group(w) == group(word))
        .toList();
    final target = siblings.indexOf(word) + delta;
    if (target < 0 || target >= siblings.length) return this;
    final other = siblings[target];
    if (locked(other) || word.wrapper != other.wrapper) return null;
    final (left, right) = delta < 0
        ? (other.span, word.span)
        : (word.span, other.span);
    final raw = fields[word.field]
        .replaceRange(right.start, right.end, left.raw)
        .replaceRange(left.start, left.end, right.raw);
    return replaceField(word.field, raw);
  }

  /// 只在需要拆分选区时重建分隔符。完整组和不透明原文直接使用原始切片。
  List<String> project(bool Function(StudioWord) include) {
    final selected = {
      for (final w in words)
        if (include(w)) w.id,
    };
    String? fragment(PromptEditSpan span, int field) {
      final leaves = span.leaves;
      bool chosen(PromptEditSpan s) => selected.contains('$field.${s.start}');
      if (leaves.every(chosen)) return span.raw;
      if (!leaves.any(chosen)) return null;
      final children = span.children
          .map((s) => fragment(s, field))
          .whereType<String>();
      return '${span.prefix}${children.join(', ')}${span.suffix}';
    }

    return [
      for (final (i, raw) in fields.indexed)
        if (words
            .where((w) => w.field == i)
            .every((w) => selected.contains(w.id)))
          raw
        else
          PromptEditDocument.parse(
            raw,
          ).map((s) => fragment(s, i)).whereType<String>().join(', '),
    ];
  }

  bool active(StudioWord word) {
    final sources = links.values.where(
      (link) => link.current.contains(word.key),
    );
    return !word.span.disabled &&
        (!sources.any((link) => link.owned.contains(word.key)) ||
            sources.any((link) => link.enabled));
  }

  List<({String id, String original, bool changed, bool enabled})> sources(
    StudioWord word,
  ) {
    return [
      for (final e in links.entries)
        for (final (i, value) in e.value.current.indexed)
          if (value == word.key)
            (
              id: e.key,
              original: (jsonDecode(e.value.original[i]) as List)[2] as String,
              changed: e.value.original[i] != word.key,
              enabled: e.value.enabled,
            ),
    ];
  }

  // 生成参数保留手动禁用词的编辑语法，真正发出请求时再展开。
  List<String> get presetFields {
    final owned = {for (final link in links.values) ...link.owned};
    final enabled = {
      for (final link in links.values)
        if (link.enabled) ...link.current,
    };
    return project((w) => !owned.contains(w.key) || enabled.contains(w.key));
  }

  List<String> get effectiveFields =>
      presetFields.map(PromptEditDocument.effectiveText).toList();

  late final issues = _audit();
  List<StudioIssue> _audit() {
    final found = <StudioIssue>[];
    final seen = <String, StudioWord>{};
    for (final w in words) {
      if (!active(w) || !w.span.complete || w.label.isEmpty) continue;
      final term = w.normalized;
      final other = seen['${w.field ^ 1}.$term'];
      final same = seen['${w.field}.$term'];
      if (other != null) {
        found.add(StudioIssue(other, w, StudioIssueKind.opposite));
      }
      if (same != null) {
        found.add(StudioIssue(same, w, StudioIssueKind.duplicate));
      }
      seen.putIfAbsent('${w.field}.$term', () => w);
    }
    return found;
  }
}

/// 原词键与当前键一一对应，删除保留空位，供恢复、更新和来源追溯。
class StudioLink {
  const StudioLink(
    this.original,
    this.current,
    this.owned, {
    this.automatic = false,
    this.enabled = true,
    this.following = const {},
  });
  factory StudioLink.decode(Map data) => StudioLink(
    List<String>.from(data['original'] as List),
    List<String?>.from(data['current'] as List),
    Set<String>.from(data['owned'] as List),
    following: Map<String, String>.from(data['following'] as Map? ?? {}),
    automatic: data['automatic'] == true,
    enabled: data['enabled'] != false,
  );
  final List<String> original;
  final List<String?> current;
  final Set<String> owned;
  final bool automatic, enabled;
  // 删除标签时记录下一项的键，即便它由另一个预设或手动输入引入。
  final Map<String, String> following;
  StudioLink switchTo(bool active) => StudioLink(
    original,
    current,
    owned,
    automatic: automatic,
    enabled: active,
    following: following,
  );
  bool get modified => original.indexed.any((e) => current[e.$1] != e.$2);
  Map<String, Object> encode() => {
    'original': original,
    'current': current,
    if (following.isNotEmpty) 'following': following,
    'owned': owned.toList(),
    'automatic': automatic,
    'enabled': enabled,
  };
  StudioLink changed(
    Set<String> retained,
    Map<String, String> replacements, [
    List<StudioWord> previous = const [],
  ]) {
    String? resolve(String? key) =>
        retained.contains(key) ? key : replacements[key];
    final anchors = <String, String>{};
    for (final (i, key) in current.indexed) {
      if (resolve(key) != null) continue;
      final old = following[original[i]];
      final kept = resolve(old);
      if (kept != null) {
        anchors[original[i]] = kept;
        continue;
      }
      final index = previous.indexWhere((w) => w.key == (old ?? key));
      if (index < 0) continue;
      for (final w in previous.skip(index + 1)) {
        if (w.wrapper.isNotEmpty) continue;
        final next = resolve(w.key);
        if (next != null) {
          anchors[original[i]] = next;
          break;
        }
      }
    }
    return StudioLink(
      original,
      current.map(resolve).toList(),
      following: anchors,
      owned.map(resolve).whereType<String>().toSet(),
      automatic: automatic,
      enabled: enabled,
    );
  }
}

class StudioWord {
  StudioWord(this.field, this.span, this.wrapper);
  final int field;
  final PromptEditSpan span;
  final String wrapper;
  String get id => '$field.${span.start}';
  String get key => jsonEncode([field, wrapper, span.raw]);
  String get label => span.label.trim();
  String get normalized => PromptAudit.normalize(label);
  String get display {
    final weight = RegExp(r'^(-?[\d.]+)::').firstMatch(span.prefix)?.group(1);
    if (weight != null) {
      return double.tryParse(weight) == 1 ? label : '$label $weight';
    }
    return span.text;
  }

  static final _patterns = {
    StudioCategory.appearance: RegExp(
      r'\b(hair|eyes?|freckles|braids?|ponytail|bangs|girl|boy|woman|man|traveler|beard|skin)\b|头发|眼睛|少女|人物',
    ),
    StudioCategory.outfit: RegExp(
      r'\b(dress|shirts?|jackets?|coat|uniform|skirt|kimono|sweater|scarf|sleeves?|pantyhose|stockings|socks|shoes|loafers|boots?|ribbon|hat|hoodie|gloves|pants|jeans|shorts|tie|blouse|suit|cape|gown|vest|sandals|heels|headwear|cardigan|clothes|clothing|belt|denim|trousers)\b|衣|裙|围巾|裤|鞋|袜|帽|袖|靴|服装',
    ),
    StudioCategory.setting: RegExp(
      r'\b(beach|forest|city|street|indoors|outdoors|mountains?|garden|snow|winter|lake|sky|background|sunset|room|clouds|trees)\b|室内|室外|雪|街|森林|海边|场景',
    ),
    StudioCategory.action: RegExp(
      r'\b(smile|smiling|running|standing|sitting|laughing|walking|blush|looking|holding|crying|pose|waving)\b|笑|站立|坐姿|挥手',
    ),
    StudioCategory.style: RegExp(
      r'\b(watercolor|sketch|anime|photorealistic|oil painting|pixel art|illustration|realistic|style|artwork|painting)\b|画风|水彩|油画|写实',
    ),
    StudioCategory.composition: RegExp(
      r'\b(portrait|close.up|full body|upper body|wide shot|from above|angle|view|cowboy shot|composition)\b|构图|特写|全身|半身',
    ),
  };
  int get localGroup {
    if (!span.complete || normalized.split(' ').length > 6) {
      return StudioCategory.other.id;
    }
    final matches = _patterns.entries.where(
      (e) => e.value.hasMatch(normalized),
    );
    return (matches.singleOrNull?.key ?? StudioCategory.other).id;
  }
}

enum StudioIssueKind { opposite, duplicate, suggested }

class StudioIssue {
  const StudioIssue(this.left, this.right, this.kind, [this.reason = '']);
  final StudioWord left, right;
  final StudioIssueKind kind;
  final String reason;
  String get id => '${left.id}:${right.id}';
}

class StudioAdvice {
  final edits = <String, String>{};
  final categories = <String, int>{};
  final issues = <StudioIssue>[];
  final suggested = <String, int>{};
}

/// 建议只匹配发起时的作品、模型、原文和锁定状态。模型返回的坐标不能越过该快照。
class StudioReview {
  bool preflight = false;
  final _pending =
      <String, ({String nonce, String model, String encoded, int? group})>{};

  String request(
    String id,
    String model,
    StudioDraft doc,
    String goal, {
    int? group,
    Set<String> fixed = const {},
    Set<String> recorded = const {},
    Set<String> hidden = const {},
    bool partial = false,
  }) {
    final nonce = const Uuid().v4();
    _pending[id] = (
      nonce: nonce,
      model: model,
      encoded: doc.encoded,
      group: group,
    );
    return [
      goal,
      'Review only. Do not run tools or generate images. imageId=$id model=$model',
      if (partial)
        'Only a local edit was recorded. Do not infer missing original tags.',
      jsonEncode({
        'positiveNegativePairs': doc.project(
          (w) => doc.active(w) && !hidden.contains(w.normalized),
        ),
      }),
      'Groups: ${doc.library?.keys ?? StudioCategory.protocol}.',
      'Each line below is data. scope 0 is the whole image, higher scopes are distinct characters. Preserve locks, grouping and natural language.',
      if (group != null) 'Edit only group $group.',
      if (group != null)
        'To reorganize on request use $nonce|class|id|groupNumber.',
      'Return plain lines: $nonce|pair|id|id|reason|left/right/both or $nonce|edit|id|replacement label. Use only listed IDs. No edits to locked items.',
      for (final w in doc.words)
        if (doc.active(w) && !hidden.contains(w.normalized))
          jsonEncode({
            'origins': [
              for (final source in doc.sources(w))
                if (!hidden.contains(PromptAudit.normalize(source.original)))
                  {'id': source.id, 'original': source.original},
            ],
            'id': w.id,
            'scope': w.field ~/ 2,
            'side': w.field.isEven ? 'positive' : 'negative',
            'raw': w.span.raw,
            'group': doc.group(w),
            'source': fixed.contains(w.key)
                ? 'fixed'
                : recorded.contains(w.key)
                ? 'record'
                : 'draft',
            'locked': doc.locked(w) || fixed.contains(w.key),
          }),
    ].join('\n');
  }

  StudioAdvice read(
    String id,
    String model,
    StudioDraft doc,
    Iterable<String> replies,
  ) {
    final advice = StudioAdvice();
    final pending = _pending[id];
    if (pending == null ||
        pending.model != model ||
        pending.encoded != doc.encoded) {
      return advice;
    }
    final byId = {for (final w in doc.words) w.id: w};
    final seen = {for (final issue in doc.issues) issue.id};
    for (final reply in replies) {
      for (final line in reply.split('\n')) {
        final cells = line.trim().split('|');
        if (cells.length < 4 || cells.first != pending.nonce) continue;
        final w = byId[cells[2]];
        if (w == null || !doc.active(w) || !w.span.complete) continue;
        final v = cells[3].trim();
        if (cells[1] == 'class') {
          final index = int.tryParse(v);
          if (index != null &&
              StudioCategory.byId.containsKey(index) &&
              !doc.locked(w)) {
            advice.categories[w.key] = index;
          }
        } else if (cells[1] == 'pair' &&
            (cells.length == 5 || cells.length == 6)) {
          final other = byId[v];
          if (other == null ||
              !doc.active(other) ||
              !other.span.complete ||
              other == w ||
              other.field ~/ 2 != w.field ~/ 2 ||
              seen.contains('$v:${w.id}')) {
            continue;
          }
          final issue = StudioIssue(
            w,
            other,
            StudioIssueKind.suggested,
            cells[4].trim(),
          );
          if (seen.add(issue.id)) advice.issues.add(issue);
          if (cells.length == 6) {
            final side = {'left': 0, 'both': 1, 'right': 2}[cells.last.trim()];
            if (side != null) advice.suggested[issue.id] = side;
          }
        } else if (cells[1] == 'edit' &&
            cells.length == 4 &&
            v.isNotEmpty &&
            PromptEditDocument.parse(v).singleOrNull?.label == v &&
            !RegExp(r'[{}\[\]|]|::|[\r\n]').hasMatch(v) &&
            !doc.locked(w) &&
            (pending.group == null || pending.group == doc.group(w))) {
          advice.edits[w.id] = v;
        }
      }
    }
    return advice;
  }
}

class PromptAudit {
  PromptAudit(this.positive, this.negative);
  final String positive;
  final String negative;

  // 原文编辑器会将标签内空格规范为下划线，检查时两者等价，保留写回时的原始拼写。
  static String normalize(String part) =>
      part.trim().toLowerCase().replaceAll(RegExp('[ _]+'), ' ');

  static List<String> terms(String value) =>
      value.split(',').map(normalize).toList();

  late final conflicts = terms(
    positive,
  ).toSet().intersection(terms(negative).toSet())..remove('');

  static String? withoutTerm(String raw, String term) {
    if (!RegExp(r'^[a-zA-Z0-9 _,\-]+$').hasMatch(raw) ||
        !terms(raw).contains(term)) {
      return null;
    }
    return raw
        .split(',')
        .where((part) => normalize(part) != term)
        .join(',')
        .trim();
  }
}
