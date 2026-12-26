import 'dart:convert';
import 'package:collection/collection.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';
import '../utils/prompt_edit_document.dart';
import 'studio_taxonomy.dart';

final studioReviewProvider = Provider((_) => StudioReview());

/// 分组编号只用于本次编辑。持久化的分类身份按库和分类键恢复。
abstract interface class StudioGroups {
  String get id;
  Map<int, String> get keys;
  int locate(String normalized);
}

/// 提示词修改触碰锁定词或锁定分组时的结构化明细。
class StudioLockViolation {
  const StudioLockViolation({
    this.removedTerms = const [],
    this.lockedGroups = const [],
  });

  /// 被删除或改动的锁定词 / 固定词 / 不完整片段原文（去重保序）。
  final List<String> removedTerms;

  /// 涉及锁定分组的改动项描述（去重保序）。
  final List<String> lockedGroups;

  bool get isEmpty => removedTerms.isEmpty && lockedGroups.isEmpty;

  StudioLockViolation merge(StudioLockViolation other) => StudioLockViolation(
    removedTerms: {...removedTerms, ...other.removedTerms}.toList(),
    lockedGroups: {...lockedGroups, ...other.lockedGroups}.toList(),
  );

  String describe() {
    final parts = <String>[];
    if (removedTerms.isNotEmpty) {
      parts.add(
        'Cannot remove or modify locked/protected terms: '
        '${removedTerms.join(', ')}.',
      );
    }
    if (lockedGroups.isNotEmpty) {
      parts.add(
        'Cannot add or modify terms in locked groups: '
        '${lockedGroups.join(', ')}.',
      );
    }
    parts.add('Keep every locked term verbatim and unchanged, then retry.');
    return parts.join(' ');
  }
}

class LockedTermsException implements Exception {
  const LockedTermsException(this.violation);

  final StudioLockViolation violation;

  @override
  String toString() => violation.describe();
}

typedef StudioFieldEditResult = ({
  StudioDraft? draft,
  StudioLockViolation? violation,
});

/// 每对正负原文独立保存。第 0 对属于作品，后续各对属于相应角色。
class StudioDraft {
  StudioDraft(
    List<String> fields, {
    Set<String> locks = const {},
    Map<String, int> categories = const {},
    this.library,
    this.libraryId,
    Map<int, String> groupKeys = const {},
    Set<String> groupLocks = const {},
    Set<String> randomExcludedGroups = const {},
    Map<String, StudioLink> links = const {},
    Set<String> excluded = const {},
  }) : fields = List.unmodifiable(fields),
       locks = Set.unmodifiable(locks),
       categories = Map.unmodifiable(categories),
       groupKeys = Map.unmodifiable(groupKeys),
       groupLocks = Set.unmodifiable(groupLocks),
       randomExcludedGroups = Set.unmodifiable(randomExcludedGroups),
       links = Map.unmodifiable(links),
       excluded = Set.unmodifiable(excluded);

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
      randomExcludedGroups: Set<String>.from(
        map['randomExcludedGroups'] as List? ?? [],
      ),
      links: {
        for (final e in (map['links'] as Map? ?? {}).entries)
          e.key as String: StudioLink.decode(e.value as Map),
      },
      excluded: Set<String>.from(map['excluded'] as List? ?? []),
    );
  }

  final List<String> fields;
  final Set<String> locks;
  final Map<String, int> categories;
  final StudioGroups? library;
  final String? libraryId;
  final Map<int, String> groupKeys;
  final Set<String> groupLocks;
  final Set<String> randomExcludedGroups;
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
    if (randomExcludedGroups.isNotEmpty)
      'randomExcludedGroups': randomExcludedGroups.toList()..sort(),
    if (links.isNotEmpty)
      'links': {for (final e in links.entries) e.key: e.value.encode()},
    if (excluded.isNotEmpty) 'excluded': excluded.toList()..sort(),
  });
  late final words = List<StudioWord>.unmodifiable([
    for (var field = 0; field < fields.length; field++)
      for (final span in PromptEditDocument.parse(fields[field]))
        ..._words(field, span, ''),
  ]);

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

  StudioDraft copy({
    List<String>? fields,
    Set<String>? locks,
    Map<String, int>? categories,
    Set<String>? groupLocks,
    Set<String>? randomExcludedGroups,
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
    randomExcludedGroups: randomExcludedGroups ?? this.randomExcludedGroups,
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
      randomExcludedGroups: randomExcludedGroups,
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

  /// 随机勾选独立于组锁。切换词库后，同名或同位置的分组各自保存。
  bool randomGroupEnabled(int group) =>
      !randomExcludedGroups.contains(_randomGroupKey(group));

  StudioDraft setRandomGroupEnabled(int group, bool enabled) {
    final key = _randomGroupKey(group);
    final excluded = {...randomExcludedGroups};
    if (enabled) {
      excluded.remove(key);
    } else {
      excluded.add(key);
    }
    return copy(randomExcludedGroups: excluded);
  }

  String _randomGroupKey(int group) =>
      jsonEncode([libraryId, groupKeys[group] ?? group]);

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

  /// 返回指定字段范围内的所有受保护原文（手动锁、分组锁、固定/置顶词、可选不完整语法）。
  List<String> protectedTerms({
    int? field,
    int? maxField,
    Set<String> Function(int field)? fixedTerms,
    bool protectIncomplete = true,
  }) {
    final result = <String>[];
    final cache = <int, Set<String>>{};
    for (final w in words) {
      if (field != null && w.field != field) continue;
      if (maxField != null && w.field >= maxField) continue;
      final fixedSet = fixedTerms == null
          ? const <String>{}
          : (cache[w.field] ??= fixedTerms(w.field));
      if (locked(w) ||
          fixedSet.contains(w.normalized) ||
          (protectIncomplete && !w.span.complete)) {
        result.add(w.span.raw);
      }
    }
    return result;
  }

  /// 校验并尝试改写单个字段，若违反锁定规则则返回明确明细。
  StudioFieldEditResult checkFieldEdit(
    int field,
    String value, {
    int? group,
    int Function(StudioWord)? matchGroup,
    Set<String> Function(int field)? fixedTerms,
    bool protectIncomplete = false,
  }) {
    if (fields[field] == value) return (draft: this, violation: null);
    if (group != null && groupLocked(field, group)) {
      return (
        draft: null,
        violation: StudioLockViolation(
          lockedGroups: [groupKeys[group] ?? 'group $group'],
        ),
      );
    }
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
    final fixedSet = fixedTerms?.call(field) ?? const <String>{};
    final removedLocked = <String>{
      for (final w in removed)
        if (locked(w) ||
            fixedSet.contains(w.normalized) ||
            (protectIncomplete && !w.span.complete))
          w.span.raw,
    };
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
    final addedInLockedGroup = <String>{
      for (final w in added)
        if (next.groupLocked(field, next.group(w)))
          '${groupKeys[next.group(w)] ?? 'group ${next.group(w)}'} (${w.span.raw})',
    };
    if (removedLocked.isNotEmpty || addedInLockedGroup.isNotEmpty) {
      return (
        draft: null,
        violation: StudioLockViolation(
          removedTerms: removedLocked.toList(),
          lockedGroups: addedInLockedGroup.toList(),
        ),
      );
    }
    return (draft: next, violation: null);
  }

  /// 用户明确从图库替换时，保留受保护的原词及其权重外壳，跳过锁定组的新词。
  /// 仅做候选投影，调用方仍须经 checkPromptsEdit 整组校验。
  ({String text, int kept}) imageField(
    int field,
    String incoming,
    Set<String> fixed,
  ) {
    final keep = words
        .where(
          (w) =>
              w.field == field && (locked(w) || fixed.contains(w.normalized)),
        )
        .toList();
    if (keep.isEmpty && groupLocks.isEmpty) return (text: incoming, kept: 0);
    if (incoming == fields[field]) return (text: incoming, kept: keep.length);

    String filter(String source, bool Function(StudioWord) remove) {
      final roots = PromptEditDocument.parse(source);
      final selected = {
        for (final root in roots)
          for (final w in _words(field, root, ''))
            if (remove(w)) w.span,
      };
      if (selected.isEmpty) return source;
      var text = source;
      for (final (start, end) in PromptEditDocument.deletionRanges(
        roots,
        selected,
      ).reversed) {
        text = text.replaceRange(start, end, '');
      }
      return text.trim().replaceFirst(RegExp(r',\s*$'), '');
    }

    final retained = keep.map((w) => w.key).toSet();
    final original = keep.isEmpty
        ? ''
        : filter(fields[field], (w) => !retained.contains(w.key));
    final labels = keep
        .map((w) => w.normalized)
        .where((label) => label.isNotEmpty)
        .toSet();
    final sent = filter(
      incoming,
      (w) =>
          retained.contains(w.key) ||
          labels.contains(w.normalized) ||
          groupLocked(field, group(w)),
    );
    return (
      text: [
        if (original.isNotEmpty) original,
        if (sent.isNotEmpty) sent,
      ].join(', '),
      kept: keep.length,
    );
  }

  /// 同时校验正/负字段改写，任一字段违规时整次拒绝并合并违规明细。
  StudioFieldEditResult checkPromptsEdit({
    String? positive,
    String? negative,
    Set<String> Function(int field)? fixedTerms,
    bool protectIncomplete = true,
  }) {
    var next = this;
    StudioLockViolation? violation;
    if (positive != null) {
      final result = next.checkFieldEdit(
        0,
        positive,
        fixedTerms: fixedTerms,
        protectIncomplete: protectIncomplete,
      );
      if (result.violation != null) {
        violation = result.violation;
      } else {
        next = result.draft!;
      }
    }
    if (negative != null && fields.length > 1) {
      final result = next.checkFieldEdit(
        1,
        negative,
        fixedTerms: fixedTerms,
        protectIncomplete: protectIncomplete,
      );
      if (result.violation != null) {
        violation = violation == null
            ? result.violation
            : violation.merge(result.violation!);
      } else {
        next = result.draft!;
      }
    }
    if (violation != null) return (draft: null, violation: violation);
    return (draft: next, violation: null);
  }

  StudioDraft? editField(
    int field,
    String value, {
    int? group,
    int Function(StudioWord)? matchGroup,
  }) =>
      checkFieldEdit(field, value, group: group, matchGroup: matchGroup).draft;

  StudioDraft? replaceField(int index, String text) => editField(index, text);

  StudioDraft? repairFragment(StudioWord word, String replacement) {
    if (!words.contains(word) || word.span.complete || locked(word)) {
      return null;
    }
    final source = fields[word.field];
    var start = word.span.start, end = word.span.end;
    if (replacement.isEmpty) {
      final roots = PromptEditDocument.parse(source);
      final fragment = roots
          .expand((span) => span.leaves)
          .where((span) => span.start == start && span.end == end)
          .singleOrNull;
      if (fragment == null) return null;
      (start, end) = PromptEditDocument.deletionRanges(roots, {
        fragment,
      }).single;
    }
    return replaceField(
      word.field,
      source.replaceRange(start, end, replacement),
    );
  }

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
