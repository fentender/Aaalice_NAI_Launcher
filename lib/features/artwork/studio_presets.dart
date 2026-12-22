import 'dart:convert';

import '../prompt/providers/studio_presets.dart';
import '../prompt/utils/prompt_edit_document.dart';
import 'studio_draft.dart';

export '../prompt/providers/studio_presets.dart';

extension StudioPresetEditing on StudioDraft {
  List<String> selection(Iterable<StudioWord> selected) {
    final ids = selected.map((w) => w.id).toSet();
    return project((w) => ids.contains(w.id));
  }

  List<String> linkedTerms(String id) {
    final keys = links[id]!.current.toSet();
    return project((w) => keys.contains(w.key));
  }

  StudioDraft setAutomatic(String id, bool automatic) {
    final link = links[id]!;
    return copy(
      links: {
        ...links,
        id: StudioLink(
          link.original,
          link.current,
          link.owned,
          enabled: link.enabled,
          automatic: automatic,
          following: link.following,
        ),
      },
    );
  }

  StudioDraft participation(String id, bool enabled) =>
      copy(links: {...links, id: links[id]!.switchTo(enabled)});

  StudioDraft? applyPreset(
    StudioPreset preset, {
    bool automatic = false,
    int target = 0,
  }) {
    final id = preset.id;
    if (links.containsKey(id)) {
      return automatic ? this : participation(id, true);
    }
    var next = this;
    final keys = <String>[], owned = <String>{};
    final inherited = {for (final link in links.values) ...link.owned};
    for (final (side, raw) in preset.prompts.indexed) {
      final field = preset.fixed == null ? target - target % 2 + side : side;
      if (raw.trim().isEmpty) continue;
      if (field >= fields.length) return null;
      final existing = words.where((w) => w.field == field);
      if (existing.any((w) => !w.span.complete)) return null;
      final parts = PromptEditDocument.parse(raw);
      if (parts.any((s) => !s.complete)) return null;
      final seen = {
        for (final p in PromptEditDocument.parse(fields[field])) p.raw,
      };
      final additions = [
        for (final p in parts)
          if (seen.add(p.raw)) p.raw,
      ];
      final combined = [
        if (preset.fixed?.isPrefix == true) ...additions,
        if (fields[field].trim().isNotEmpty) fields[field],
        if (preset.fixed?.isPrefix != true) ...additions,
      ].join(', ');
      final edited = next.replaceField(field, combined);
      if (edited == null) return null;
      next = edited;
      final source = StudioDraft([...fields]..[field] = raw);
      for (final w in source.words.where((w) => w.field == field)) {
        if (!keys.contains(w.key)) keys.add(w.key);
        if (inherited.contains(w.key) || !existing.any((e) => e.key == w.key)) {
          owned.add(w.key);
        }
      }
    }
    if (keys.isEmpty) return null;
    return next.copy(
      links: {
        ...next.links,
        id: StudioLink(keys, keys, owned, automatic: automatic),
      },
      excluded: {...excluded}..remove(id),
    );
  }

  StudioDraft? detach(String id, {bool remove = false}) {
    final link = links[id]!;
    final remaining = {...links}..remove(id);
    final shared = {for (final item in remaining.values) ...item.current};
    final drop = {
      for (final (i, key) in link.current.indexed)
        if (key != null &&
            link.owned.contains(key) &&
            !shared.contains(key) &&
            key == link.original[i])
          key,
    };
    var next = copy(links: remaining, excluded: {...excluded, if (remove) id});
    final result = project((w) => !drop.contains(w.key) || locked(w));
    for (final (i, text) in result.indexed) {
      final edited = next.replaceField(i, text);
      if (edited == null) return null;
      next = edited;
    }
    return next;
  }

  StudioDraft? restorePreset(StudioPreset preset) {
    final link = links[preset.id]!;
    // 只替换本次套用实际拥有的切片。共用词和原本就存在的词由其余来源继续持有。
    final shared = {
      for (final e in links.entries)
        if (e.key != preset.id) ...e.value.current,
    };
    var next = this;
    final owned = <String>{};
    for (final (i, original) in link.original.indexed) {
      final key = link.current[i];
      if (key == original) {
        if (link.owned.contains(key)) owned.add(original);
        continue;
      }
      final parts = jsonDecode(original) as List;
      final field = parts.first as int;
      final current = next.words.where((w) => w.key == key).firstOrNull;
      final exists = next.words.any((w) => w.key == original);
      final exclusive =
          current != null && link.owned.contains(key) && !shared.contains(key);
      if (exclusive && next.locked(current)) return null;
      final raw = next.fields[field];
      if (!exists &&
          exclusive &&
          current.field == field &&
          current.wrapper == parts[1]) {
        final span = current.span;
        final changed = next.replaceField(
          field,
          raw.replaceRange(span.start, span.end, parts[2] as String),
        );
        if (changed == null) return null;
        next = changed;
      } else {
        if (exclusive) {
          final remaining = next.project((w) => w != current);
          final changed = next.replaceField(
            current.field,
            remaining[current.field],
          );
          if (changed == null) return null;
          next = changed;
        }
        if (!exists) {
          final source = StudioDraft(
            [...fields]..[field] = preset.prompts[field % 2],
          );
          final fragment = source.project((w) => w.key == original)[field];
          if (fragment.isEmpty) return null;
          final after = link.following.containsKey(original)
              ? {link.following[original]!}
              : link.current.skip(i + 1).whereType<String>().toSet();
          final anchor = next.words
              .where(
                (w) =>
                    w.field == field &&
                    w.wrapper.isEmpty &&
                    after.contains(w.key),
              )
              .firstOrNull;
          final text = next.fields[field];
          final value = anchor == null
              ? [if (text.isNotEmpty) text, fragment].join(', ')
              : text.replaceRange(
                  anchor.span.start,
                  anchor.span.start,
                  '$fragment, ',
                );
          final edited = next.replaceField(field, value);
          if (edited == null) return null;
          next = edited;
        }
      }
      if (!exists || next.links.values.any((l) => l.owned.contains(original))) {
        owned.add(original);
      }
    }
    final restored = StudioLink(
      link.original,
      link.original,
      owned,
      enabled: link.enabled,
      automatic: link.automatic,
    );
    return next.copy(links: {...next.links, preset.id: restored});
  }

  StudioDraft acceptPresetUpdate(String id) {
    final link = links[id]!;
    final keys = link.current.whereType<String>().toList();
    return copy(
      links: {
        ...links,
        id: StudioLink(
          keys,
          keys,
          link.owned,
          enabled: link.enabled,
          automatic: link.automatic,
        ),
      },
    );
  }

  StudioDraft reconcile(List<StudioPreset> presets, String? model) {
    final active = {
      for (final p in presets)
        if (p.mode(model) != PinMode.none &&
            p.fixed?.enabled != false &&
            !excluded.contains(p.id))
          p.id: p,
    };
    var next = this;
    for (final e in links.entries) {
      if (!e.value.automatic || !e.value.enabled || active.containsKey(e.key)) {
        continue;
      }
      // 已独改或锁住的内容继续由该版本持有，切换模型时保持来源可追溯。
      if (e.value.modified ||
          next.words.any(
            (w) => e.value.current.contains(w.key) && next.locked(w),
          )) {
        next = next.setAutomatic(e.key, false);
      } else {
        next = next.detach(e.key) ?? next;
      }
    }
    // 前缀从后向前插入，最终顺序与原固定词列表一致。
    for (final p in [
      ...active.values
          .where((p) => p.fixed?.isPrefix == true)
          .toList()
          .reversed,
      ...active.values.where((p) => p.fixed?.isPrefix != true),
    ]) {
      next = next.applyPreset(p, automatic: true) ?? next;
    }
    return next;
  }
}
